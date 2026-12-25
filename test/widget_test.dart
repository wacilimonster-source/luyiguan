import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:av_pocket/main.dart' show parseLanPortArg, parseMediaRootArg;
import 'package:av_pocket/models/catalog_models.dart';
import 'package:av_pocket/models/server_profile.dart';
import 'package:av_pocket/screens/all_videos_tab.dart';
import 'package:av_pocket/screens/collection_detail_screen.dart';
import 'package:av_pocket/screens/desktop_shell.dart';
import 'package:av_pocket/screens/image_viewer_screen.dart';
import 'package:av_pocket/screens/search_screen.dart';
import 'package:av_pocket/screens/video_player_screen.dart';
import 'package:av_pocket/server/embedded_lan_server.dart';
import 'package:av_pocket/server/local_library_scanner.dart';
import 'package:av_pocket/server/local_media_store.dart';
import 'package:av_pocket/services/update_service.dart';
import 'package:av_pocket/state/app_state.dart';
import 'package:av_pocket/theme/app_theme.dart';
import 'package:av_pocket/utils/formatters.dart';
import 'package:av_pocket/utils/media_sort.dart';
import 'package:av_pocket/widgets/qr_code_widget.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('Simplified Chinese typography', () {
    testWidgets('theme applies bundled Noto Sans SC to Material text styles', (
      tester,
    ) async {
      final theme = buildAppTheme();
      for (final style in [
        theme.textTheme.bodyMedium,
        theme.textTheme.titleLarge,
        theme.textTheme.labelLarge,
        theme.appBarTheme.titleTextStyle,
      ]) {
        expect(style?.fontFamily, AppFonts.sans);
        expect(style?.fontFamilyFallback, contains('Microsoft YaHei UI'));
      }

      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: const Scaffold(
            body: Text('简体中文测试：媒体库合集、收藏与片单', key: Key('zh_sample')),
          ),
        ),
      );
      final paragraph = tester.widget<RichText>(
        find.descendant(
          of: find.byKey(const Key('zh_sample')),
          matching: find.byType(RichText),
        ),
      );
      expect(paragraph.text.style?.fontFamily, AppFonts.sans);
      expect(
        paragraph.text.style?.fontFamilyFallback,
        contains('Microsoft YaHei UI'),
      );
    });

    test('bundled font faces exist for regular, medium, and bold weights', () {
      for (final name in [
        'NotoSansSC-Regular.otf',
        'NotoSansSC-Medium.otf',
        'NotoSansSC-Bold.otf',
        'OFL.txt',
      ]) {
        expect(File('assets/fonts/$name').existsSync(), isTrue, reason: name);
      }
    });
  });

  group('PairUriPayload', () {
    test('parses avpocket://pair URI with multi-IP fallback list', () {
      final p = PairUriPayload.tryParse(
        'avpocket://pair?host=192.168.1.100&ips=192.168.1.100,10.0.0.5&port=8765&pin=654321&name=%E6%88%91%E7%9A%84PC&sid=srv-1',
      );
      expect(p, isNotNull);
      expect(p!.host, '192.168.1.100');
      expect(p.allHosts, ['192.168.1.100', '10.0.0.5']);
      expect(p.port, 8765);
      expect(p.pin, '654321');
      expect(p.name, '我的PC');
      expect(p.serverId, 'srv-1');
    });

    test('parses http apk QR URI with pin', () {
      final p = PairUriPayload.tryParse(
        'http://192.168.1.10:9000/apk?pin=112233',
      );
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
      expect(tree.sortedDirs.first.sortedFiles.map((f) => f.name).toList(), [
        'a2.avi',
        'a10.mp4',
        'b.png',
      ]);
    });
  });

  group('CatalogData and ViewFilter', () {
    test('parses catalog JSON and builds indices', () {
      final j = {
        'ok': true,
        'version': 9,
        'stats': {
          'cols': 1,
          'subs': 1,
          'vids': 1,
          'imgs': 1,
          'other': 0,
          'size': 3072,
        },
        'tree': {
          'name': 'F:\\AV',
          'path': '',
          'ncol': 1,
          'nchild': 1,
          'size': 3072,
          'children': [],
        },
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
              ['sub\\a.mp4', 2048],
            ],
            'children': [
              {
                'name': 'kid',
                'rel_path': '01_JAV番号/demo/kid',
                'win_path': r'F:\AV\01_JAV番号\demo\kid',
                'files': [
                  ['b.jpg', 1024],
                ],
                'children': [],
              },
            ],
          },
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
    test(
      'compareSemVer handles prefixes, multi-digit parts, and build tie-breaks',
      () {
        expect(
          UpdateService.compareSemVer('1.0.1', 0, '1.0.0', 0),
          greaterThan(0),
        );
        expect(
          UpdateService.compareSemVer('v1.10.0', 0, 'v1.2.0', 0),
          greaterThan(0),
        );
        expect(
          UpdateService.compareSemVer('1.0.0', 2, '1.0.0', 1),
          greaterThan(0),
        );
        expect(UpdateService.compareSemVer('v1.0.0', 1, '1.0.0', 1), 0);
        expect(
          UpdateService.compareSemVer('1.0.0', 1, '1.2.0', 0),
          lessThan(0),
        );
      },
    );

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
              'digest': 'sha256:${'a' * 64}',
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
      expect(info.downloadSha256, 'a' * 64);
    });

    test('parseGithubRelease with preferWindowsAsset picks .exe over .apk', () {
      final info = UpdateService.parseGithubRelease(
        {
          'tag_name': 'v1.2.4',
          'body': 'Windows single exe',
          'html_url': 'https://github.com/wacilimonster-source/luyiguan/releases/tag/v1.2.4',
          'assets': [
            {
              'name': 'AV_Pocket-v1.2.4.apk',
              'browser_download_url':
                  'https://example.com/AV_Pocket-v1.2.4.apk',
              'size': 111,
              'digest': 'sha256:${'b' * 64}',
            },
            {
              'name': 'AV_Pocket-windows-v1.2.4.exe',
              'browser_download_url':
                  'https://example.com/AV_Pocket-windows-v1.2.4.exe',
              'size': 222,
              'digest': 'sha256:${'c' * 64}',
            },
          ],
        },
        currentVersion: '1.1.0',
        currentBuild: 2,
        preferWindowsAsset: true,
      );
      expect(info, isNotNull);
      expect(info!.downloadUrl, contains('AV_Pocket-windows-v1.2.4.exe'));
      expect(info.assetSize, 222);
      expect(info.downloadSha256, 'c' * 64);
    });

    test('Windows update helper escapes paths and includes atomic replacement', () {
      final hash = 'd' * 64;
      final script = buildWindowsUpdateHelperScript(
        oldPid: 43210,
        packagePath: r"C:\Temp\O'Brien\AV_Pocket.exe",
        targetPath: r'F:\AV\_工具\AV_Pocket.exe',
        expectedSha256: hash,
        logPath: r'C:\Temp\update.log',
      );
      expect(script, contains(r"C:\Temp\O''Brien\AV_Pocket.exe"));
      expect(script, contains(r'F:\AV\_工具\AV_Pocket.exe'));
      expect(script, contains('\$oldPid = 43210'));
      expect(script, contains(hash));
      expect(script, contains('[System.IO.File]::Replace(\$stage, \$target'));
      expect(script, contains('Start-Process -FilePath \$target'));
    });

    test('downloaded Windows EXE is verified and handed to the in-app installer', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final tempDir = await Directory.systemTemp.createTemp('avp_win_upd_');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final payload = List<int>.generate(256 * 1024, (i) => i & 0xff);
        final digest = crypto.sha256.convert(payload).toString();
        server.listen((req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        });
        try {
          String? installedPath;
          var lastReceived = 0;
          var lastTotal = 0;
          final ok = await UpdateService.downloadAndInstall(
            UpdateInfo(
              currentVersion: '1.1.4',
              currentBuild: 6,
              latestVersion: '1.1.5',
              latestBuild: 7,
              hasUpdate: true,
              source: 'github',
              releaseNotes: '',
              downloadUrl:
                  'http://127.0.0.1:${server.port}/AV_Pocket-windows-v1.1.5.exe',
              htmlUrl: 'https://example.com',
              assetSize: payload.length,
              publishedAt: '',
              downloadSha256: digest,
            ),
            downloadDirOverride: tempDir,
            onProgress: (received, total) {
              lastReceived = received;
              lastTotal = total;
            },
            installOverride: (path) async {
              installedPath = path;
              return true;
            },
          );
          expect(ok, isTrue);
          expect(installedPath, isNotNull);
          final installed = File(installedPath!);
          expect(installed.path.toLowerCase(), endsWith('av_pocket_1.1.5.exe'));
          expect(installed.path.toLowerCase(), isNot(contains('\\downloads\\')));
          expect(await installed.readAsBytes(), payload);
          expect(crypto.sha256.convert(await installed.readAsBytes()).toString(), digest);
          expect(lastReceived, payload.length);
          expect(lastTotal, payload.length);
        } finally {
          await server.close(force: true);
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        }
      }, _RealHttpOverrides());
    });

    test('tampered Windows update is rejected, deleted, and never installed', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final tempDir = await Directory.systemTemp.createTemp('avp_bad_upd_');
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final payload = List<int>.filled(64 * 1024, 0x5a);
        server.listen((req) async {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          req.response.add(payload);
          await req.response.close();
        });
        try {
          var installCalls = 0;
          await expectLater(
            UpdateService.downloadAndInstall(
              UpdateInfo(
                currentVersion: '1.1.4',
                currentBuild: 6,
                latestVersion: '1.1.5',
                latestBuild: 7,
                hasUpdate: true,
                source: 'github',
                releaseNotes: '',
                downloadUrl:
                    'http://127.0.0.1:${server.port}/AV_Pocket-windows-v1.1.5.exe',
                htmlUrl: 'https://example.com',
                assetSize: payload.length,
                publishedAt: '',
                downloadSha256: '0' * 64,
              ),
              downloadDirOverride: tempDir,
              onProgress: (_, _) {},
              installOverride: (_) async {
                installCalls++;
                return true;
              },
            ),
            throwsA(isA<FormatException>()),
          );
          expect(installCalls, 0);
          final remainingExe = tempDir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.toLowerCase().endsWith('.exe'));
          expect(remainingExe, isEmpty);
        } finally {
          await server.close(force: true);
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        }
      }, _RealHttpOverrides());
    });

    test('Windows helper atomically replaces the target, keeps backup, and verifies hash', () async {
      if (!Platform.isWindows) return;
      final tempDir = await Directory.systemTemp.createTemp('avp_helper_');
      try {
        final packageDir = Directory('${tempDir.path}\\下载_更新')..createSync();
        final targetDir = Directory('${tempDir.path}\\_工具')..createSync();
        final package = File('${packageDir.path}\\AV_Pocket-new.exe');
        final target = File('${targetDir.path}\\AV_Pocket.exe');
        final oldBytes = [1, 2, 3, 4];
        final newBytes = [9, 8, 7, 6, 5];
        package.writeAsBytesSync(newBytes, flush: true);
        target.writeAsBytesSync(oldBytes, flush: true);
        final script = buildWindowsUpdateHelperScript(
          oldPid: 2147483647,
          packagePath: package.path,
          targetPath: target.path,
          expectedSha256: crypto.sha256.convert(newBytes).toString(),
          logPath: '${tempDir.path}\\helper.log',
        );
        final scriptFile = File('${tempDir.path}\\helper.ps1');
        scriptFile.writeAsBytesSync(
          [0xef, 0xbb, 0xbf, ...utf8.encode(script)],
          flush: true,
        );
        final result = await Process.run(
          'powershell.exe',
          [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
            scriptFile.path,
          ],
          environment: {
            ...Platform.environment,
            'AVP_UPDATE_HELPER_NO_RELAUNCH': '1',
          },
        );
        expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
        expect(target.readAsBytesSync(), newBytes);
        expect(
          File('${target.path}.avp_backup').readAsBytesSync(),
          oldBytes,
        );
        expect(File('${target.path}.avp_new').existsSync(), isFalse);
        final log = File('${tempDir.path}\\helper.log').readAsStringSync();
        expect(log, contains('staged package verified'));
        expect(log, contains('installed new package'));
      } finally {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      }
    });
  });

  group('DesktopShell persistent tree', () {
    testWidgets(
      'keeps left directory tree visible after selecting a collection',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'avp.update.last_check_ms': DateTime.now().millisecondsSinceEpoch,
        });
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final state = AppState();
        state.initialized = true;
        state.catalog = CatalogData.fromJson({
          'ok': true,
          'version': 10,
          'stats': {
            'cols': 2,
            'subs': 0,
            'vids': 2,
            'imgs': 0,
            'other': 0,
            'size': 2048,
            'size_str': '2 KB',
          },
          'groups': [
            {'key': 'all', 'label': '全部'},
            {'key': 'jav', 'label': '01_JAV番号'},
          ],
          'tree': {
            'name': 'F:\\AV',
            'path': '',
            'ncol': 2,
            'nchild': 2,
            'size': 2048,
            'children': [
              {
                'name': '01_JAV番号',
                'path': '01_JAV番号',
                'ncol': 2,
                'nchild': 2,
                'size': 2048,
                'children': [
                  {
                    'name': 'ColAlpha',
                    'path': '01_JAV番号/ColAlpha',
                    'ncol': 1,
                    'nchild': 0,
                    'size': 1024,
                    'children': [],
                  },
                  {
                    'name': 'ColBeta',
                    'path': '01_JAV番号/ColBeta',
                    'ncol': 1,
                    'nchild': 0,
                    'size': 1024,
                    'children': [],
                  },
                ],
              },
            ],
          },
          'data': [
            {
              'name': 'ColAlpha',
              'group': 'jav',
              'group_label': '01_JAV番号',
              'rel_path': '01_JAV番号/ColAlpha',
              'win_path': r'F:\AV\01_JAV番号\ColAlpha',
              'vids': 1,
              'imgs': 0,
              'size': 1024,
              'files': [
                ['a.mp4', 1024],
              ],
              'children': [],
            },
            {
              'name': 'ColBeta',
              'group': 'jav',
              'group_label': '01_JAV番号',
              'rel_path': '01_JAV番号/ColBeta',
              'win_path': r'F:\AV\01_JAV番号\ColBeta',
              'vids': 1,
              'imgs': 0,
              'size': 1024,
              'files': [
                ['b.mp4', 1024],
              ],
              'children': [],
            },
          ],
        });

        await tester.pumpWidget(
          ChangeNotifierProvider<AppState>.value(
            value: state,
            child: const MaterialApp(home: DesktopShell()),
          ),
        );
        await tester.pumpAndSettle();

        // Tree is visible initially
        expect(find.text('目录导航'), findsOneWidget);
        expect(find.text('ColAlpha'), findsWidgets);

        // Top bar offers segmented library switch and restored PC sort button
        expect(find.text('合集'), findsOneWidget);
        expect(find.text('全部视频'), findsOneWidget);
        expect(find.text('图集'), findsOneWidget);
        expect(find.byTooltip('合集排序'), findsOneWidget);

        // Tap ColAlpha in the tree (first occurrence is inside the left sidebar tree)
        await tester.tap(find.text('ColAlpha').first);
        await tester.pumpAndSettle();

        // Left directory tree must STILL be visible, and detail view is embedded on the right
        expect(find.text('目录导航'), findsOneWidget);
        expect(find.text('ColBeta'), findsOneWidget);
        expect(find.byType(CollectionDetailScreen), findsOneWidget);

        // Switching directly to ColBeta from the left tree updates embedded view without hiding tree
        await tester.tap(find.text('ColBeta').first);
        await tester.pumpAndSettle();
        expect(find.text('目录导航'), findsOneWidget);
        expect(find.byType(CollectionDetailScreen), findsOneWidget);
        expect(find.text('b.mp4'), findsOneWidget);

        // Switching to History & Favorites renders single clean header (no duplicate nested AppBar)
        await tester.tap(find.text('历史'));
        await tester.pumpAndSettle();
        expect(find.text('观看记录 & 发现'), findsNothing);
        expect(find.text('历史与发现'), findsOneWidget);

        await tester.tap(find.text('收藏'));
        await tester.pumpAndSettle();
        expect(find.text('收藏与稍后再看'), findsNothing);
        expect(find.text('收藏与片单'), findsOneWidget);

        // Switching sidebar nav tab keeps directory tree visible too
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(find.text('目录导航'), findsOneWidget);
        expect(find.text('ColAlpha'), findsOneWidget);
        expect(find.text('ColBeta'), findsOneWidget);
      },
    );
  });

  group('Pure-Dart PC Engine', () {
    test(
      'QrCodeEncoder places ISO/IEC 18004 MSB-first format bits accurately',
      () {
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

        final qr = QrCodeEncoder.encode(
          'avpocket://pair?host=192.168.1.100&port=8765&pin=123456',
        );
        expect(qr.length >= 21 && (qr.length - 17) % 4 == 0, isTrue);
      },
    );

    test(
      'LocalLibraryScanner scans dynamic groups, covers, and files',
      () async {
        final tmp = await Directory.systemTemp.createTemp('avp_scan_test_');
        try {
          final colDir = Directory('${tmp.path}/01_JAV番号/DemoCol');
          final prevDir = Directory('${colDir.path}/_预览图集');
          await prevDir.create(recursive: true);
          await File('${prevDir.path}/_cover.jpg').writeAsBytes([1, 2, 3]);
          await File('${colDir.path}/video1.mp4')
              .writeAsBytes(List.filled(100, 7));

          final raw = await LocalLibraryScanner.scanToRawJson(tmp.path);
          final cat = CatalogData.fromJson(raw);
          expect(cat.stats.cols, 1);
          expect(cat.stats.vids, 1);
          expect(cat.data.first.name, 'DemoCol');
          expect(
            cat.data.first.coverRelPath,
            '01_JAV番号/DemoCol/_预览图集/_cover.jpg',
          );
        } finally {
          await tmp.delete(recursive: true);
        }
      },
    );

    test('LocalMediaStore preserves progress on recordView and handles favorites/auth', () async {
      final tmp = await Directory.systemTemp.createTemp('avp_store_test_');
      try {
        final store = await LocalMediaStore.open(
          tmp.path,
          overrideDataDir: tmp.path,
        );
        expect(store.pin.length, 6);
        expect(store.verifyPin(store.pin), isTrue);
        final tok = store.issueToken('TestPhone');
        expect(store.verifyToken(tok), isTrue);

        store.recordProgress(
          'a/v.mp4',
          positionSec: 90,
          durationSec: 300,
          markViewed: true,
        );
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

  group('Regression fixes (v1.1.2)', () {
    test('buildDoubleTapZoomMatrix anchors focal point and clamps within viewport', () {
      const vp = Size(1000, 2000);
      final center = buildDoubleTapZoomMatrix(
        focalPoint: const Offset(500, 1000),
        viewportSize: vp,
        scale: 2.4,
      );
      expect(center.getMaxScaleOnAxis(), closeTo(2.4, 0.001));
      final mappedCenter = MatrixUtils.transformPoint(center, const Offset(500, 1000));
      expect(mappedCenter.dx, closeTo(500, 0.5));
      expect(mappedCenter.dy, closeTo(1000, 0.5));

      final topLeft = buildDoubleTapZoomMatrix(
        focalPoint: const Offset(0, 0),
        viewportSize: vp,
        scale: 2.4,
      );
      expect(topLeft.storage[12], 0.0);
      expect(topLeft.storage[13], 0.0);

      final bottomRight = buildDoubleTapZoomMatrix(
        focalPoint: const Offset(1000, 2000),
        viewportSize: vp,
        scale: 2.4,
      );
      expect(bottomRight.storage[12], closeTo(-1400, 0.01));
      expect(bottomRight.storage[13], closeTo(-2800, 0.01));
    });

    test('UpdateCancelToken cancels download early without installing', () async {
      final token = UpdateCancelToken();
      expect(token.isCancelled, isFalse);
      token.cancel();
      expect(token.isCancelled, isTrue);

      final res = await UpdateService.downloadAndInstall(
        const UpdateInfo(
          currentVersion: '1.1.1',
          currentBuild: 3,
          latestVersion: '1.1.2',
          latestBuild: 4,
          hasUpdate: true,
          source: 'lan',
          releaseNotes: '',
          downloadUrl: 'http://127.0.0.1:1/unused.apk',
          htmlUrl: 'https://example.com',
          assetSize: 100,
          publishedAt: '',
        ),
        cancelToken: token,
        onProgress: (_, _) {},
      );
      expect(res, isFalse);
    });

    test('LocalLibraryScanner ignores hidden dot files and system metadata', () {
      expect(LocalLibraryScanner.isIgnoredFile('.keep'), isTrue);
      expect(LocalLibraryScanner.isIgnoredFile('.DS_Store'), isTrue);
      expect(LocalLibraryScanner.isIgnoredFile('Thumbs.db'), isTrue);
      expect(LocalLibraryScanner.isIgnoredFile('video.mp4'), isFalse);
      expect(LocalLibraryScanner.isIgnoredDir('.hidden'), isTrue);
      expect(LocalLibraryScanner.isIgnoredDir('_预览图集'), isTrue);
      expect(LocalLibraryScanner.isIgnoredDir('EP01'), isFalse);
    });

    test('seek icons match configured step and resolveCodecLabel skips placeholders', () {
      expect(seekRewindIconForStep(5), Icons.replay_5_rounded);
      expect(seekForwardIconForStep(5), Icons.forward_5_rounded);
      expect(seekRewindIconForStep(10), Icons.replay_10_rounded);
      expect(seekForwardIconForStep(10), Icons.forward_10_rounded);
      expect(seekRewindIconForStep(30), Icons.replay_30_rounded);
      expect(seekForwardIconForStep(30), Icons.forward_30_rounded);
      expect(seekRewindIconForStep(15), Icons.fast_rewind_rounded);
      expect(seekForwardIconForStep(15), Icons.fast_forward_rounded);

      expect(resolveCodecLabel([null, '', 'no', 'unknown', 'h264']), 'h264');
      expect(resolveCodecLabel(['', 'none'], fallback: '未知'), '未知');
    });

    test('androidVideoControllerConfig switches emulator to mediacodec_embed', () {
      final emuCfg = androidVideoControllerConfig(useMediaCodecEmbed: true);
      expect(emuCfg.vo, 'mediacodec_embed');
      expect(emuCfg.hwdec, 'mediacodec');

      final deviceCfg = androidVideoControllerConfig(useMediaCodecEmbed: false);
      expect(deviceCfg.vo, isNull);
      expect(deviceCfg.hwdec, isNull);
    });

    test('parseMediaRootArg and parseLanPortArg prefer the last passed value', () {
      expect(
        parseMediaRootArg([
          '--media-root=F:\\AV',
          '--media-root=C:\\Temp\\fixture',
        ]),
        r'C:\Temp\fixture',
      );
      expect(
        parseMediaRootArg([
          '--media-root',
          r'F:\AV',
          '--media-root',
          r'D:\Isolated',
        ]),
        r'D:\Isolated',
      );
      expect(
        parseLanPortArg(['--lan-port=8765', '--lan-port', '18769']),
        18769,
      );
      expect(parseMediaRootArg(['--other=1']), isNull);
    });

    testWidgets(
      'ImageViewerScreen handles Escape even after tapping slideshow button',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final appState = AppState();
        await tester.pumpWidget(
          ChangeNotifierProvider<AppState>.value(
            value: appState,
            child: MaterialApp(
              theme: buildAppTheme(),
              home: Builder(
                builder: (ctx) => Scaffold(
                  body: ElevatedButton(
                    onPressed: () {
                      Navigator.of(ctx).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const ImageViewerScreen(
                            relPaths: ['a/1.jpg', 'a/2.jpg'],
                            recordViews: false,
                            allowDelete: false,
                          ),
                        ),
                      );
                    },
                    child: const Text('打开图片'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('打开图片'));
        await tester.pumpAndSettle();
        expect(find.byType(ImageViewerScreen), findsOneWidget);

        await tester.tap(find.byTooltip('幻灯片'));
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(ImageViewerScreen), findsNothing);
      },
    );

    test(
      'UpdateService.downloadAndInstall aborts mid-stream download and deletes partial APK',
      () async {
        await HttpOverrides.runWithHttpOverrides(() async {
          final tempDir = await Directory.systemTemp.createTemp('avp_upd_test_');
          final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          final holdOpen = Completer<void>();
          server.listen((req) async {
            req.response.statusCode = HttpStatus.ok;
            req.response.contentLength = 10 * 1024 * 1024;
            req.response.add(List<int>.filled(64 * 1024, 0x41));
            await req.response.flush();
            await holdOpen.future.timeout(
              const Duration(seconds: 5),
              onTimeout: () {},
            );
            try {
              await req.response.close();
            } catch (_) {}
          });

          try {
            final token = UpdateCancelToken();
            var receivedBytes = 0;
            final res = await UpdateService.downloadAndInstall(
              UpdateInfo(
                currentVersion: '1.1.1',
                currentBuild: 3,
                latestVersion: '1.1.2',
                latestBuild: 4,
                hasUpdate: true,
                source: 'lan',
                releaseNotes: '',
                downloadUrl: 'http://127.0.0.1:${server.port}/test.apk',
                htmlUrl: 'https://example.com',
                assetSize: 10 * 1024 * 1024,
                publishedAt: '',
              ),
              cancelToken: token,
              downloadDirOverride: tempDir,
              onProgress: (received, _) {
                receivedBytes = received;
                if (received > 0 && !token.isCancelled) {
                  token.cancel();
                }
              },
            );
            expect(res, isFalse);
            expect(receivedBytes, greaterThan(0));
            final remaining = tempDir
                .listSync()
                .whereType<File>()
                .where((f) => f.path.toLowerCase().endsWith('.apk'))
                .toList();
            expect(remaining, isEmpty);
          } finally {
            if (!holdOpen.isCompleted) holdOpen.complete();
            await server.close(force: true);
            if (await tempDir.exists()) {
              await tempDir.delete(recursive: true);
            }
          }
        }, _RealHttpOverrides());
      },
    );

    test('video auto-landscape is opt-in and defaults to off', () {
      final state = AppState();
      expect(state.autoLandscapePlayback, isFalse);

      var notifications = 0;
      state.addListener(() => notifications++);
      state.setAutoLandscapePlayback(false);
      expect(notifications, 0);

      state.setAutoLandscapePlayback(true);
      expect(state.autoLandscapePlayback, isTrue);
      expect(notifications, 1);

      // A landscape video must not take over the screen with the default
      // preference. Only an explicit opt-in enables automatic orientation.
      expect(
        shouldAutoOrientForPlayback(
          autoLandscapePlayback: false,
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        isFalse,
      );
      expect(
        shouldAutoOrientForPlayback(
          autoLandscapePlayback: true,
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        isTrue,
      );
      expect(
        shouldAutoOrientForPlayback(
          autoLandscapePlayback: true,
          videoWidth: 0,
          videoHeight: 0,
        ),
        isFalse,
      );
    });

    test('video player routes use a lightweight fade for smooth exit', () {
      final route = VideoPlayerScreen.route(queue: const [], initialIndex: 0);
      expect(route, isA<PageRouteBuilder<void>>());
      expect(route.transitionDuration, const Duration(milliseconds: 220));
      expect(
        route.reverseTransitionDuration,
        const Duration(milliseconds: 180),
      );
    });

    test('desktop media root prefers CLI override, then saved UI root, then launcher default', () {
      const overrideRoot = r'F:\ExplicitLibrary';
      const savedRoot = r'F:\';
      const launcherDefault = r'F:\AV';
      final existing = <String>{overrideRoot, savedRoot, launcherDefault};
      String? pick({String? overrideRoot, String? savedRoot, String? envRoot}) {
        return pickExistingMediaRoot(
          overrideRoot: overrideRoot,
          savedRoot: savedRoot,
          envRoot: envRoot,
          exists: existing.contains,
        );
      }

      // An explicit command-line library always wins, including for tests.
      expect(
        pick(
          overrideRoot: overrideRoot,
          savedRoot: savedRoot,
          envRoot: launcherDefault,
        ),
        overrideRoot,
      );

      // A root selected in the UI survives the launcher's fallback default.
      expect(
        pick(savedRoot: savedRoot, envRoot: launcherDefault),
        savedRoot,
      );

      // First launch has no saved preference: use the packaged default.
      expect(pick(envRoot: launcherDefault), launcherDefault);

      // A moved/deleted saved folder must not strand the app.
      expect(
        pick(savedRoot: r'F:\MovedLibrary', envRoot: launcherDefault),
        launcherDefault,
      );
      expect(
        pick(savedRoot: r'F:\MovedLibrary', envRoot: r'F:\Missing'),
        isNull,
      );
    });

    test('slicePlaybackQueue centers window around tapped index past 200', () {
      final items = List.generate(
        450,
        (i) => FileEntry(
          nodeRel: 'col',
          fileRel: 'v$i.mp4',
          name: 'v$i.mp4',
          size: 100,
        ),
      );
      final sliced = slicePlaybackQueue(items, 250, windowSize: 200);
      expect(sliced.queue.length, 200);
      expect(sliced.queue[sliced.initialIndex].name, 'v250.mp4');

      final nearEnd = slicePlaybackQueue(items, 449, windowSize: 200);
      expect(nearEnd.queue.length, 200);
      expect(nearEnd.queue[nearEnd.initialIndex].name, 'v449.mp4');
    });

    test('scoreLanInterface prefers physical LAN over virtual and VPN NICs', () {
      final wifi = scoreLanInterface('Wi-Fi', '192.168.1.42');
      final eth = scoreLanInterface('以太网', '10.0.0.15');
      final wsl = scoreLanInterface('vEthernet (WSL)', '172.24.80.1');
      final vmware = scoreLanInterface('VMware Network Adapter VMnet8', '192.168.184.1');
      final clash = scoreLanInterface('Meta', '198.18.0.1');
      final tailscale = scoreLanInterface('Tailscale', '100.90.1.2');

      expect(wifi, greaterThan(wsl));
      expect(wifi, greaterThan(vmware));
      expect(eth, greaterThan(clash));
      expect(eth, greaterThan(tailscale));
    });

    test('LocalMediaStore batch mutations and flushSync persist cleanly', () async {
      final tmp = await Directory.systemTemp.createTemp('avp_batch_store_');
      try {
        final store = await LocalMediaStore.open(
          tmp.path,
          overrideDataDir: tmp.path,
        );
        final favs = store.batchUpdateFavorite('add', 'watch_later', [
          'a/1.mp4',
          'a/2.mp4',
          'a/3.mp4',
        ]);
        expect((favs['watch_later'] as List).length, 3);
        expect(store.batchRecordViews(['a/1.mp4', 'a/2.mp4']), 2);
        store.flushSync();

        final reloaded = await LocalMediaStore.open(
          tmp.path,
          overrideDataDir: tmp.path,
        );
        expect((reloaded.getAllFavorites()['watch_later'] as List).length, 3);
        expect(reloaded.getAllViews().keys, containsAll(['a/1.mp4', 'a/2.mp4']));
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('shouldIgnoreWatchedPath only inspects segments relative to mediaRoot', () {
      const fixtureRoot = r'F:\AV\av_pocket_e2e_test_20261225\fixture_media';
      // Parent folder contains "av_pocket" — must NOT suppress events inside mediaRoot!
      expect(
        shouldIgnoreWatchedPath(
          fixtureRoot,
          r'F:\AV\av_pocket_e2e_test_20261225\fixture_media\01_JAV番号\Col_Alpha\auto_watch_test.mp4',
        ),
        isFalse,
      );
      // Internal directories inside mediaRoot MUST still be ignored
      expect(
        shouldIgnoreWatchedPath(r'F:\AV', r'F:\AV\av_pocket\lib\main.dart'),
        isTrue,
      );
      expect(
        shouldIgnoreWatchedPath(fixtureRoot, '$fixtureRoot\\_工具\\view_history.json'),
        isTrue,
      );
      expect(
        shouldIgnoreWatchedPath(fixtureRoot, '$fixtureRoot\\01_JAV番号\\x.tmp'),
        isTrue,
      );
    });

    test('QrCodeEncoder supports long multi-NIC pair URIs (Versions 11-15)', () {
      const longPairUri =
          'avpocket://pair?host=192.168.1.178&ips=192.168.1.178%2C192.168.1.216%2C172.25.144.1%2C172.28.32.1%2C100.69.220.4%2C198.18.0.1&port=18765&pin=343565&name=%E9%87%8C%E6%80%AA%E5%85%BD%E7%9A%84PC&sid=0123456789abcdef0123456789abcdef';
      expect(utf8.encode(longPairUri).length, greaterThan(216));
      final matrix = QrCodeEncoder.encode(longPairUri);
      expect(matrix.length, greaterThanOrEqualTo(61));
      expect((matrix.length - 17) % 4, 0);
    });

    testWidgets(
      'DesktopShell handles B shortcut without prior click and expands tree after late catalog load',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'avp.update.last_check_ms': DateTime.now().millisecondsSinceEpoch,
        });
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final state = AppState();
        state.initialized = true;
        // Start with an empty tree (simulating cold start before scan completes)
        state.catalog = CatalogData.fromJson({
          'ok': true,
          'version': 10,
          'stats': {'cols': 0, 'subs': 0, 'vids': 0, 'imgs': 0, 'other': 0, 'size': 0},
          'groups': [
            {'key': 'all', 'label': '全部'},
          ],
          'tree': {'name': 'root', 'path': '', 'ncol': 0, 'nchild': 0, 'size': 0, 'children': []},
          'data': [],
        });

        await tester.pumpWidget(
          ChangeNotifierProvider<AppState>.value(
            value: state,
            child: const MaterialApp(home: DesktopShell()),
          ),
        );
        await tester.pumpAndSettle();

        // Single-key B toggles blur without clicking any widget first
        expect(state.blurCovers, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.pump();
        expect(state.blurCovers, isFalse);

        // Now deliver real scanned catalog — root nodes must auto-expand!
        state.catalog = CatalogData.fromJson({
          'ok': true,
          'version': 10,
          'stats': {'cols': 1, 'subs': 0, 'vids': 1, 'imgs': 0, 'other': 0, 'size': 100},
          'groups': [
            {'key': 'all', 'label': '全部'},
          ],
          'tree': {
            'name': 'root',
            'path': '',
            'ncol': 1,
            'nchild': 1,
            'size': 100,
            'children': [
              {
                'name': '99_CustomLib',
                'path': '99_CustomLib',
                'ncol': 1,
                'nchild': 1,
                'size': 100,
                'children': [
                  {
                    'name': 'SubMix',
                    'path': '99_CustomLib/SubMix',
                    'ncol': 1,
                    'nchild': 0,
                    'size': 100,
                    'children': [],
                  },
                ],
              },
            ],
          },
          'data': [
            {
              'name': 'SubMix',
              'group': 'grp_99',
              'group_label': '99_CustomLib',
              'rel_path': '99_CustomLib/SubMix',
              'win_path': r'F:\Test\99_CustomLib\SubMix',
              'vids': 1,
              'imgs': 0,
              'size': 100,
              'files': [
                ['v.mp4', 100],
              ],
              'children': [],
            },
          ],
        });
        state.notifyListeners();
        await tester.pumpAndSettle();

        // Child node SubMix must be visible because 99_CustomLib auto-expanded
        expect(find.text('SubMix'), findsWidgets);

        // Open SearchScreen via Ctrl+F and verify Escape closes it
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byType(SearchScreen), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byType(SearchScreen), findsNothing);

        // Simulate active playback on a pushed child route (e.g. VideoPlayerScreen)
        // and verify Ctrl+Shift+H Boss Key still pauses playback and forces blur on.
        var pauseCalled = false;
        state.registerPlaybackControls(
          onToggle: () => pauseCalled = true,
          onStop: () {},
        );
        state.setPlaybackStatus(title: 'test.mp4', playing: true);
        state.setBlurCovers(false);

        final nav = tester.state<NavigatorState>(find.byType(Navigator));
        nav.push(MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('ChildPlayerRoute')),
        ));
        await tester.pumpAndSettle();
        expect(find.text('ChildPlayerRoute'), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyH);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyH);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        expect(pauseCalled, isTrue);
        expect(state.blurCovers, isTrue);
      },
    );
  });
}

class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    return super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
  }
}
