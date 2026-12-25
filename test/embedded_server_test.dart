import 'dart:convert';
import 'dart:io';

import 'package:av_pocket/server/embedded_lan_server.dart';
import 'package:av_pocket/server/local_library_scanner.dart';
import 'package:av_pocket/server/local_media_store.dart';
import 'package:av_pocket/server/local_thumb_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('EmbeddedLanServer serves ping, pair, catalog gzip+304, range, imgthumb, version, and UDP', () async {
    final tmp = await Directory.systemTemp.createTemp('avp_srv_test_');
    final colDir = Directory('${tmp.path}/01_JAV/TestCol');
    await colDir.create(recursive: true);
    final videoFile = File('${colDir.path}/sample.mp4');
    await videoFile.writeAsBytes(List<int>.generate(4096, (i) => i % 256));

    // Create a real tiny PNG image for imgthumb test
    final sampleImg = img.Image(width: 800, height: 600);
    img.fill(sampleImg, color: img.ColorRgb8(45, 212, 191));
    final imgFile = File('${colDir.path}/cover.png');
    await imgFile.writeAsBytes(img.encodePng(sampleImg));
    // Hidden/ignored files must also be skipped by /api/list (BUG-07 parity)
    await File('${colDir.path}/.keep').writeAsString('hidden');
    await File('${colDir.path}/Thumbs.db').writeAsBytes([1, 2, 3]);
    await Directory('${colDir.path}/.hidden_dir').create();
    await File('${colDir.path}/.hidden_dir/secret.mp4').writeAsBytes([1, 2, 3]);

    final dataDir = Directory('${tmp.path}/_工具');
    await dataDir.create(recursive: true);
    final store = await LocalMediaStore.open(tmp.path, overrideDataDir: dataDir.path);
    final thumbs = await LocalThumbService.create(customCacheDir: '${tmp.path}/thumbcache');
    final server = EmbeddedLanServer(
      mediaRoot: tmp.path,
      store: store,
      thumbs: thumbs,
      httpPort: 28865,
      udpPort: 28866,
    );

    final raw = await LocalLibraryScanner.scanToRawJson(tmp.path);
    server.updateCatalog(raw);
    await server.start();

    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      // 1. Ping
      var req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/ping'));
      var resp = await req.close();
      expect(resp.statusCode, 200);
      final ping = jsonDecode(await utf8.decoder.bind(resp).join()) as Map<String, dynamic>;
      expect(ping['ok'], isTrue);
      expect(ping['version'], 10);

      // 2. Pair
      req = await client.postUrl(Uri.parse('http://127.0.0.1:28865/api/auth/pair'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({'pin': store.pin, 'device_name': 'DartTestPhone'}));
      resp = await req.close();
      expect(resp.statusCode, 200);
      final pair = jsonDecode(await utf8.decoder.bind(resp).join()) as Map<String, dynamic>;
      expect(pair['ok'], isTrue);
      final tok = pair['token'] as String;
      expect(store.verifyToken(tok), isTrue);

      // 3. Catalog Gzip + ETag + 304
      req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/catalog'));
      req.headers.set('Accept-Encoding', 'gzip');
      resp = await req.close();
      expect(resp.statusCode, 200);
      final etag = resp.headers.value('etag');
      expect(etag, isNotNull);
      await resp.drain<void>();

      req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/catalog'));
      req.headers.set('If-None-Match', etag!);
      resp = await req.close();
      expect(resp.statusCode, 304);
      await resp.drain<void>();

      // 4. Media Range 206
      req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/media?path=01_JAV/TestCol/sample.mp4'));
      req.headers.set('Range', 'bytes=0-1023');
      resp = await req.close();
      expect(resp.statusCode, 206);
      final rangeBytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(rangeBytes.length, 1024);

      // 5. Image thumbnail conversion
      req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/imgthumb?path=01_JAV/TestCol/cover.png&w=480'));
      resp = await req.close();
      expect(resp.statusCode, 200);
      final jpgBytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(jpgBytes.length > 100 && jpgBytes[0] == 0xFF && jpgBytes[1] == 0xD8, isTrue);

      // 6. App version API
      req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/app/version'));
      resp = await req.close();
      expect(resp.statusCode, 200);
      final ver = jsonDecode(await utf8.decoder.bind(resp).join()) as Map<String, dynamic>;
      expect(ver['ok'], isTrue);
      expect(ver['repo'], 'wacilimonster-source/luyiguan');

      // 7. Protected path blocked
      req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/media?path=_工具/mobile_auth.json'));
      resp = await req.close();
      expect(resp.statusCode, 403);
      await resp.drain<void>();

      // 7b. /api/list skips hidden files and ignored dirs (BUG-07 parity)
      req = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/list?path=01_JAV/TestCol'));
      resp = await req.close();
      expect(resp.statusCode, 200);
      final listBody = jsonDecode(await utf8.decoder.bind(resp).join()) as Map<String, dynamic>;
      final listedNames = (listBody['files'] as List).map((e) => (e as List)[0]).toList();
      expect(listedNames, ['cover.png', 'sample.mp4']);
      expect(listBody['subdir_names'], isEmpty);

      // 8. UDP discovery
      final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      udp.send(utf8.encode('AV_POCKET_DISCOVER'), InternetAddress.loopbackIPv4, 28866);
      Datagram? reply;
      await for (final ev in udp) {
        if (ev == RawSocketEvent.read) {
          reply = udp.receive();
          if (reply != null) break;
        }
      }
      udp.close();
      expect(reply, isNotNull);
      final disc = jsonDecode(utf8.decode(reply!.data)) as Map<String, dynamic>;
      expect(disc['type'], 'av_pocket_server');
      expect(disc['port'], 28865);

      // 9. SSE /api/events + batch favorites/views
      final sseReq = await client.getUrl(Uri.parse('http://127.0.0.1:28865/api/events'));
      final sseResp = await sseReq.close();
      expect(sseResp.statusCode, 200);
      final sseLines = <String>[];
      final sseSub = sseResp
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(sseLines.add);

      req = await client.postUrl(Uri.parse('http://127.0.0.1:28865/api/favorites'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode({
        'action': 'add',
        'bucket': 'watch_later',
        'keys': ['01_JAV/TestCol/sample.mp4'],
      }));
      resp = await req.close();
      expect(resp.statusCode, 200);
      await resp.drain<void>();

      await Future<void>.delayed(const Duration(milliseconds: 120));
      await sseSub.cancel();
      expect(sseLines.any((l) => l.contains('favorites_updated')), isTrue);

      // 10. Direct local operations still work even after LAN server is stopped
      await server.stop();
      expect(server.isRunning, isFalse);
      final scanned = server.scanDirLocal('01_JAV/TestCol');
      expect((scanned['files'] as List).length, 2);
      final delCount = await server.deletePathsLocal(
        ['01_JAV/TestCol/sample.mp4'],
        permanent: true,
      );
      expect(delCount, 1);
      expect(await videoFile.exists(), isFalse);
    } finally {
      client.close(force: true);
      await server.stop();
      store.flushSync();
      await tmp.delete(recursive: true);
    }
  });
}
