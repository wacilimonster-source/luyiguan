import 'dart:io';

import 'package:av_pocket/models/catalog_models.dart';
import 'package:av_pocket/models/server_profile.dart';
import 'package:av_pocket/server/local_library_scanner.dart';
import 'package:av_pocket/server/local_media_store.dart';
import 'package:av_pocket/services/update_service.dart';
import 'package:av_pocket/utils/formatters.dart';
import 'package:av_pocket/utils/media_sort.dart';
import 'package:av_pocket/widgets/qr_code_widget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PairUriPayload', () {
    test('parses avpocket://pair URI', () {
      final p = PairUriPayload.tryParse(
        'avpocket://pair?host=192.168.1.100&port=8765&pin=654321&name=%E6%88%91%E7%9A%84PC&sid=srv-1',
      );
      expect(p, isNotNull);
      expect(p!.host, '192.168.1.100');
      expect(p.port, 8765);
      expect(p.pin, '654321');
      expect(p.name, '我的PC');
      expect(p.serverId, 'srv-1');
    });

    test('parses http apk QR URI with pin', () {
      final p = PairUriPayload.tryParse('http://192.168.1.10:9000/apk?pin=112233');
      expect(p, isNotNull);
      expect(p!.host, '192.168.1.10');
      expect(p.port, 9000);
      expect(p.pin, '112233');
    });

    test('rejects invalid URIs', () {
      expect(PairUriPayload.tryParse('https://example.com'), isNull);
      expect(PairUriPayload.tryParse('not a uri'), isNull);
    });
  });

  group('media_sort', () {
    test('naturalCompare orders numeric names properly', () {
      final list = ['vid10.mp4', 'vid2.mp4', 'vid1.mp4', 'vid20.mp4'];
      list.sort(naturalCompare);
      expect(list, ['vid1.mp4', 'vid2.mp4', 'vid10.mp4', 'vid20.mp4']);
    });

    test('classifies video/image/heic/gif extensions', () {
      expect(isVideoName('a.AVI'), isTrue);
      expect(isVideoName('b.mov'), isTrue);
      expect(isVideoName('c.mkv'), isTrue);
      expect(isImageName('d.heic'), isTrue);
      expect(needsServerImageConvert('d.heic'), isTrue);
      expect(needsServerImageConvert('e.bmp'), isTrue);
      expect(needsServerImageConvert('f.gif'), isFalse);
      expect(isGifName('f.GIF'), isTrue);
    });

    test('buildSubdirTree puts video dirs first and videos before images', () {
      final entries = [
        FileEntry.fromTuple('col', ['photos\\1.jpg', 100]),
        FileEntry.fromTuple('col', ['clips\\b.png', 100]),
        FileEntry.fromTuple('col', ['clips\\a10.mp4', 200]),
        FileEntry.fromTuple('col', ['clips\\a2.avi', 200]),
      ];
      final tree = buildSubdirTree(entries);
      expect(tree.sortedDirs.map((d) => d.name).toList(), ['clips', 'photos']);
      expect(
        tree.sortedDirs.first.sortedFiles.map((f) => f.name).toList(),
        ['a2.avi', 'a10.mp4', 'b.png'],
      );
    });
  });

  group('CatalogData and ViewFilter', () {
    test('parses catalog JSON and builds indices', () {
      final j = {
        'ok': true,
        'version': 9,
        'stats': {'cols': 1, 'subs': 1, 'vids': 1, 'imgs': 1, 'other': 0, 'size': 3072},
        'tree': {'name': 'F:\\AV', 'path': '', 'ncol': 1, 'nchild': 1, 'size': 3072, 'children': []},
        'data': [
          {
            'name': 'demo',
            'group': 'jav',
            'group_label': '01_JAV番号',
            'rel_path': '01_JAV番号/demo',
            'win_path': r'F:\AV\01_JAV番号\demo',
            'cover_href': '01_JAV%E7%95%AA%E5%8F%B7/demo/_cover.jpg',
            'vids': 1,
            'imgs': 1,
            'size': 3072,
            'files': [
              ['sub\\a.mp4', 2048]
            ],
            'children': [
              {
                'name': 'kid',
                'rel_path': '01_JAV番号/demo/kid',
                'win_path': r'F:\AV\01_JAV番号\demo\kid',
                'files': [
                  ['b.jpg', 1024]
                ],
                'children': [],
              }
            ],
          }
        ],
      };
      final cat = CatalogData.fromJson(j);
      expect(cat.data.length, 1);
      expect(cat.nodeIndex.containsKey('01_JAV番号/demo'), isTrue);
      expect(cat.nodeIndex.containsKey('01_JAV番号/demo/kid'), isTrue);
      expect(cat.data.first.coverRelPath, '01_JAV番号/demo/_cover.jpg');
      expect(cat.fileIndex.containsKey('01_JAV番号/demo/sub/a.mp4'), isTrue);
      expect(cat.fileIndex.containsKey('01_JAV番号/demo/kid/b.jpg'), isTrue);
    });

    test('ViewFilterMode matches correctly', () {
      const now = 1700000000000;
      const recent = ViewRecord(lastViewedAt: now - 86400000, viewCount: 1);
      const old = ViewRecord(lastViewedAt: now - 40 * 86400000, viewCount: 1);
      expect(ViewFilterMode.unviewed.matches(null, nowMs: now), isTrue);
      expect(ViewFilterMode.unviewed.matches(recent, nowMs: now), isFalse);
      expect(ViewFilterMode.week.matches(recent, nowMs: now), isTrue);
      expect(ViewFilterMode.week.matches(old, nowMs: now), isFalse);
      expect(ViewFilterMode.month.matches(old, nowMs: now), isFalse);
      expect(ViewFilterMode.year.matches(old, nowMs: now), isTrue);
    });

    test('decodeHrefToRelPath decodes once cleanly', () {
      expect(
        decodeHrefToRelPath('02_%E5%9B%BD%E4%BA%A7/a%20%281%29.jpg'),
        '02_国产/a (1).jpg',
      );
    });
  });

  group('UpdateService', () {
    test('compareSemVer handles prefixes, multi-digit parts, and build tie-breaks', () {
      expect(UpdateService.compareSemVer('1.0.1', 0, '1.0.0', 0), greaterThan(0));
      expect(UpdateService.compareSemVer('v1.10.0', 0, 'v1.2.0', 0), greaterThan(0));
      expect(UpdateService.compareSemVer('1.0.0', 2, '1.0.0', 1), greaterThan(0));
      expect(UpdateService.compareSemVer('v1.0.0', 1, '1.0.0', 1), 0);
      expect(UpdateService.compareSemVer('1.0.0', 1, '1.2.0', 0), lessThan(0));
    });

    test('parseGithubRelease extracts version, APK asset, and notes', () {
      final info = UpdateService.parseGithubRelease(
        {
          'tag_name': 'v1.2.3',
          'body': 'New player improvements',
          'html_url': 'https://github.com/wacilimonster-source/luyiguan/releases/tag/v1.2.3',
          'published_at': '2026-12-20T08:00:00Z',
          'assets': [
            {
              'name': 'AV_Pocket-v1.2.3.apk',
              'browser_download_url': 'https://github.com/wacilimonster-source/luyiguan/releases/download/v1.2.3/AV_Pocket-v1.2.3.apk',
              'size': 12345678,
            },
          ],
        },
        currentVersion: '1.0.0',
        currentBuild: 1,
      );
      expect(info, isNotNull);
      expect(info!.hasUpdate, isTrue);
      expect(info.latestVersion, '1.2.3');
      expect(info.source, 'github');
      expect(info.assetSize, 12345678);
      expect(info.downloadUrl, contains('AV_Pocket-v1.2.3.apk'));
      expect(info.releaseNotes, 'New player improvements');
    });
  });

  group('Pure-Dart PC Engine', () {
    test('QrCodeEncoder places ISO/IEC 18004 MSB-first format bits accurately', () {
      final fmt0 = QrCodeEncoder.bchFormat(0);
      expect(fmt0, 0x5412);
      final expected = fmt0.toRadixString(2).padLeft(15, '0');
      const size = 21;
      final mat = List.generate(size, (_) => List<int>.filled(size, 0));
      QrCodeEncoder.applyFormat(mat, size, 0);
      final copy1 = [
        for (var i = 0; i < 6; i++) mat[8][i],
        mat[8][7],
        mat[8][8],
        mat[7][8],
        for (var i = 0; i < 6; i++) mat[5 - i][8],
      ].join();
      final copy2 = [
        for (var i = 0; i < 7; i++) mat[size - 1 - i][8],
        for (var i = 0; i < 8; i++) mat[8][size - 8 + i],
      ].join();
      expect(copy1, expected);
      expect(copy2, expected);
      expect(mat[size - 8][8], 1);

      final qr = QrCodeEncoder.encode('avpocket://pair?host=192.168.1.100&port=8765&pin=123456');
      expect(qr.length >= 21 && (qr.length - 17) % 4 == 0, isTrue);
    });

    test('LocalLibraryScanner scans dynamic groups, covers, and files', () async {
      final tmp = await Directory.systemTemp.createTemp('avp_scan_test_');
      try {
        final colDir = Directory('${tmp.path}/01_JAV番号/DemoCol');
        final prevDir = Directory('${colDir.path}/_预览图集');
        await prevDir.create(recursive: true);
        await File('${prevDir.path}/_cover.jpg').writeAsBytes([1, 2, 3]);
        await File('${colDir.path}/video1.mp4').writeAsBytes(List.filled(100, 7));

        final raw = await LocalLibraryScanner.scanToRawJson(tmp.path);
        final cat = CatalogData.fromJson(raw);
        expect(cat.stats.cols, 1);
        expect(cat.stats.vids, 1);
        expect(cat.data.first.name, 'DemoCol');
        expect(cat.data.first.coverRelPath, '01_JAV番号/DemoCol/_预览图集/_cover.jpg');
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('LocalMediaStore preserves progress on recordView and handles favorites/auth', () async {
      final tmp = await Directory.systemTemp.createTemp('avp_store_test_');
      try {
        final store = await LocalMediaStore.open(tmp.path, overrideDataDir: tmp.path);
        expect(store.pin.length, 6);
        expect(store.verifyPin(store.pin), isTrue);
        final tok = store.issueToken('TestPhone');
        expect(store.verifyToken(tok), isTrue);

        store.recordProgress('a/v.mp4', positionSec: 90, durationSec: 300, markViewed: true);
        final vrec = store.recordView('a/v.mp4');
        expect(vrec['position_sec'], 90);
        expect(vrec['view_count'], 2);

        final fRes = store.updateFavorite('toggle', 'watch_later', 'a/v.mp4');
        expect(fRes.active, isTrue);
        expect((fRes.favorites['watch_later'] as List), contains('a/v.mp4'));
      } finally {
        await tmp.delete(recursive: true);
      }
    });
  });
}
