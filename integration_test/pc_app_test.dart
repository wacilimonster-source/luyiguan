import 'dart:io';
import 'dart:ui' as ui;

import 'package:av_pocket/main.dart' as app;
import 'package:av_pocket/screens/lan_host_tab.dart';
import 'package:av_pocket/screens/settings_tab.dart';
import 'package:av_pocket/widgets/qr_code_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _fixtureRoot = r'F:\AV_Pocket_PC_Test_20261221\fixture';
const _artifactDir = r'F:\AV_Pocket_PC_Test_20261221\artifacts\ui';
const _port = 28765;

int _stepNo = 0;

void _step(String text) {
  _stepNo++;
  debugPrint('E2E STEP ${_stepNo.toString().padLeft(2, '0')}: $text');
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 20),
  String label = 'condition',
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TestFailure('Timed out waiting for $label');
    }
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _capture(WidgetTester tester, String name) async {
  await tester.pump(const Duration(milliseconds: 160));
  final view = tester.binding.renderViews.first;
  // RenderView.layer is protected, but rasterizing the root layer is the
  // supported way for an on-device integration test to save its own frame.
  // ignore: invalid_use_of_protected_member
  final layer = view.layer! as OffsetLayer;
  // The live root layer already carries the display transform, so rasterize
  // its physical bounds at 1:1 to avoid cropping the right/bottom 20%.
  final physicalBounds =
      Offset.zero & (view.size * tester.view.devicePixelRatio);
  final image = await layer.toImage(physicalBounds, pixelRatio: 1.0);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  if (data == null) throw StateError('PNG encoding failed for $name');
  final dir = Directory(_artifactDir)..createSync(recursive: true);
  File('${dir.path}${Platform.pathSeparator}$name.png')
      .writeAsBytesSync(data.buffer.asUint8List());
}

Future<void> _tapText(
  WidgetTester tester,
  String text, {
  bool last = false,
}) async {
  final f = find.text(text);
  expect(f, findsWidgets, reason: 'text "$text" should be on screen');
  final target = last ? f.last : f.first;
  await tester.ensureVisible(target);
  await tester.pump(const Duration(milliseconds: 120));
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _tapTooltip(WidgetTester tester, String tooltip) async {
  final f = find.byTooltip(tooltip);
  expect(f, findsOneWidget, reason: 'tooltip "$tooltip" should be unique');
  await tester.ensureVisible(f);
  await tester.pump(const Duration(milliseconds: 120));
  await tester.tap(f);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _back(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pump(const Duration(milliseconds: 550));
}

double _sliderValue(WidgetTester tester) {
  final f = find.byType(Slider);
  if (f.evaluate().isEmpty) return -1;
  return tester.widget<Slider>(f.first).value;
}

Future<void> _waitPlayback(
  WidgetTester tester,
  String fileName, {
  double minSeconds = 0.45,
  double? expectedDuration,
  bool requireTitle = true,
  Duration timeout = const Duration(seconds: 25),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (true) {
    if (find.text('播放遇到问题').evaluate().isNotEmpty) {
      throw TestFailure('Player error while opening $fileName');
    }
    // Controls auto-hide after 4s, which also removes the Slider from the
    // tree. Wake them with a center tap whenever needed so progress and
    // duration can be asserted for every format.
    if (find.byTooltip('暂停').evaluate().isEmpty &&
        find.byTooltip('播放').evaluate().isEmpty) {
      await tester.tapAt(const Offset(700, 380));
      await tester.pump(const Duration(milliseconds: 550));
    }
    final sliders = find.byType(Slider).evaluate();
    if (sliders.isNotEmpty) {
      final slider = tester.widget<Slider>(find.byType(Slider).first);
      final titleOk =
          !requireTitle || find.text(fileName).evaluate().isNotEmpty;
      final durationOk =
          expectedDuration == null ||
          (slider.max - expectedDuration).abs() < 0.75;
      if (titleOk && durationOk && slider.value >= minSeconds) break;
    }
    if (DateTime.now().isAfter(deadline)) {
      throw TestFailure(
        'Timed out waiting for actual playback progress for $fileName',
      );
    }
    await tester.pump(const Duration(milliseconds: 120));
  }
  expect(find.text('播放遇到问题'), findsNothing);
}

Future<void> _ensurePlayerControls(WidgetTester tester) async {
  if (find.byTooltip('暂停').evaluate().isEmpty &&
      find.byTooltip('播放').evaluate().isEmpty) {
    await tester.tapAt(const Offset(700, 380));
    // The player also listens for double-tap seek, so a single tap is
    // dispatched after the double-tap timeout (~300ms).
    await tester.pump(const Duration(milliseconds: 550));
  }
  expect(
    find.byTooltip('暂停').evaluate().isNotEmpty ||
        find.byTooltip('播放').evaluate().isNotEmpty,
    isTrue,
    reason: 'player controls should be visible',
  );
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('PC full real-app acceptance on isolated fixture', (
    tester,
  ) async {
    // Match the default 1360x860 Windows client at 125% DPI.
    tester.view.physicalSize = const Size(1360, 860);
    tester.view.devicePixelRatio = 1.25;
    addTearDown(tester.view.reset);
    // Keep the acceptance run deterministic and do not pollute the desktop
    // profile shared with the already-running LAN host instance.
    SharedPreferences.setMockInitialValues({
      'avp.blur_covers': true,
      'avp.read_only': false,
      'avp.desktop_card_extent': 240.0,
      'avp.active_group': 'all',
      'avp.sort_mode': 'size',
      'avp.desktop.lan_enabled': true,
      'avp.desktop.lan_port': _port,
      'avp.update.last_check_ms': DateTime.now().millisecondsSinceEpoch,
    });

    try {
      _step('launch real Windows app on port $_port');
      app.main(['--media-root=$_fixtureRoot', '--lan-port=$_port']);
      await _pumpUntil(
        tester,
        () =>
            find.text('目录导航').evaluate().isNotEmpty &&
            find.text('ALPHA-001').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 35),
        label: 'desktop home + scanned fixture',
      );
      await tester.pump(const Duration(seconds: 2));

      // 01 — Home, font rendering, responsive toolbar
      _step('home, Simplified Chinese typography and default-window toolbar');
      expect(find.text('媒体库合集'), findsWidgets);
      expect(find.text('全局秒搜 (Ctrl+F)'), findsOneWidget);
      expect(find.text('9 合集 · 21 视频 · 26 图片 · 48.2 MB'), findsOneWidget);
      for (final tip in ['重新扫描媒体库 (F5)', '卡片密度']) {
        final r = tester.getRect(find.byTooltip(tip));
        expect(r.right, lessThanOrEqualTo(1088.0), reason: '$tip must fit');
      }
      final searchRect = tester.getRect(find.text('全局秒搜 (Ctrl+F)'));
      expect(searchRect.right, lessThanOrEqualTo(1088.0));
      expect(find.text('ALPHA-001'), findsOneWidget);
      expect(find.text('测试博主C'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(tester, '01_home_default');

      // Top bar controls: blur toggle, density popup, rescan
      _step('toolbar blur toggle, density popup and rescan');
      if (find.byTooltip('封面模糊已关闭').evaluate().isNotEmpty) {
        await _tapTooltip(tester, '封面模糊已关闭');
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.byTooltip('封面模糊已开启（悬停可预览）'), findsOneWidget);
      await _capture(tester, '02_home_blur_on');
      await _tapTooltip(tester, '封面模糊已开启（悬停可预览）');
      expect(find.byTooltip('封面模糊已关闭'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '02b_home_blur_off');
      await _tapTooltip(tester, '封面模糊已关闭');
      expect(find.byTooltip('封面模糊已开启（悬停可预览）'), findsOneWidget);
      await _tapTooltip(tester, '卡片密度');
      await _tapText(tester, '大图网格');
      await tester.pump(const Duration(milliseconds: 500));
      await _tapTooltip(tester, '卡片密度');
      await _tapText(tester, '标准网格');
      await tester.pump(const Duration(milliseconds: 500));
      await _tapTooltip(tester, '重新扫描媒体库 (F5)');
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('9 合集 · 21 视频 · 26 图片 · 48.2 MB'), findsOneWidget);

      // Group filter
      _step('group capsule filter');
      await _tapText(tester, '01_JAV测试 (5)');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('ALPHA-001'), findsOneWidget);
      expect(find.text('测试博主C'), findsNothing);
      await _capture(tester, '03_group_filter_jav');
      // Selecting a right-side capsule scrolled the horizontal bar; drag it
      // back to the first capsule before restoring "全部".
      final chipBar = find.byWidgetPredicate(
        (w) => w is ListView && w.scrollDirection == Axis.horizontal,
      );
      expect(chipBar, findsOneWidget);
      await tester.drag(chipBar.first, const Offset(700, 0));
      await tester.pump(const Duration(milliseconds: 500));
      await _tapText(tester, '全部 (9)');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('测试博主C'), findsOneWidget);

      // 03 — Collection detail embedded while sidebar tree remains
      _step('open ALPHA-001 collection detail');
      await _tapText(tester, 'ALPHA-001');
      await _pumpUntil(
        tester,
        () => find.text('预览图集 (3)').evaluate().isNotEmpty,
        label: 'ALPHA detail controls',
      );
      expect(find.text('目录导航'), findsOneWidget);
      expect(find.text('3×3 画廊'), findsOneWidget);
      expect(find.text('同步目录'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '04_collection_detail_grid');

      _step('detail list/grid toggle and sync directory');
      await _tapTooltip(tester, '切换列表视图');
      expect(find.byTooltip('切换网格视图'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      await _capture(tester, '05_collection_detail_list');
      await _tapTooltip(tester, '切换网格视图');
      expect(find.byTooltip('切换列表视图'), findsOneWidget);
      await _tapText(tester, '同步目录');
      await _pumpUntil(
        tester,
        () => find.textContaining('已同步目录明细').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 10),
        label: 'sync directory snackbar',
      );
      await _capture(tester, '06_collection_synced');

      // Preview gallery + 3x3 gallery
      _step('preview gallery and 3x3 gallery');
      await _tapText(tester, '预览图集 (3)');
      await _pumpUntil(
        tester,
        () => find.text('ALPHA-001 · 预览图集 (3)').evaluate().isNotEmpty,
        label: 'preview gallery title',
      );
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '07_preview_gallery');
      await _back(tester);
      await _pumpUntil(
        tester,
        () => find.text('3×3 画廊').evaluate().isNotEmpty,
        label: 'back to detail',
      );
      await _tapText(tester, '3×3 画廊');
      await _pumpUntil(
        tester,
        () =>
            find.text('ALPHA 3x3 Fixture Gallery').evaluate().isNotEmpty &&
            find.text('ALPHA-001_01_landscape.mp4').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 15),
        label: '3x3 gallery loaded from embedded server',
      );
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '08_gallery_3x3');
      await tester.drag(find.byType(ListView).first, const Offset(0, -600));
      await tester.pump(const Duration(milliseconds: 700));
      await _pumpUntil(
        tester,
        () => find.text('ALPHA-001_02_portrait.mp4').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 8),
        label: 'second 3x3 gallery card after scroll',
      );
      await _capture(tester, '08b_gallery_3x3_second');
      await _back(tester);
      await _pumpUntil(
        tester,
        () => find.text('预览图集 (3)').evaluate().isNotEmpty,
        label: 'back to detail from gallery',
      );

      // Rename validation + delete confirmation cancel (no file is changed)
      _step('rename validation and delete confirmation cancel (no mutation)');
      await tester.tap(find.byType(PopupMenuButton<String>).first);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('重命名合集'), findsOneWidget);
      expect(find.text('删除合集文件夹'), findsOneWidget);
      await _tapText(tester, '重命名合集');
      await _pumpUntil(
        tester,
        () => find.text('确认重命名').evaluate().isNotEmpty,
        label: 'rename dialog',
      );
      await tester.enterText(find.byType(TextField).last, 'bad/name');
      await tester.pump(const Duration(milliseconds: 150));
      await _tapText(tester, '确认重命名');
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.textContaining('不能包含'), findsOneWidget);
      await _capture(tester, '09_rename_validation_cancel');
      await _tapText(tester, '取消');
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('确认重命名'), findsNothing);

      await tester.tap(find.byType(PopupMenuButton<String>).first);
      await tester.pump(const Duration(milliseconds: 350));
      await _tapText(tester, '删除合集文件夹');
      await _pumpUntil(
        tester,
        () => find.text('默认移入 PC 的 Windows 回收站，可随时恢复。').evaluate().isNotEmpty,
        label: 'delete confirmation dialog',
      );
      expect(find.text('ALPHA-001'), findsWidgets);
      await _capture(tester, '10_delete_confirm_cancel');
      await _tapText(tester, '取消');
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('移入回收站'), findsNothing);
      expect(
        Directory('$_fixtureRoot\\01_JAV测试\\ALPHA-001').existsSync(),
        isTrue,
      );

      await _tapTooltip(tester, '返回');
      await _pumpUntil(
        tester,
        () => find.text('测试纯图F').evaluate().isNotEmpty,
        label: 'home after ALPHA detail',
      );

      // Image viewer via pure image collection
      _step('image viewer: open, keyboard next, filmstrip, slideshow');
      await _tapText(tester, '测试纯图F');
      await _pumpUntil(
        tester,
        () => find.text('F_01.jpg').evaluate().isNotEmpty,
        label: 'pure image collection detail',
      );
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '11_pure_images_detail');
      await _tapText(tester, 'F_01.jpg');
      await _pumpUntil(
        tester,
        () =>
            find.text('1 / 5').evaluate().isNotEmpty &&
            find.text('F_01.jpg').evaluate().isNotEmpty,
        label: 'image viewer first image',
      );
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '12_image_viewer_jpg');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _pumpUntil(
        tester,
        () => find.text('2 / 5').evaluate().isNotEmpty,
        label: 'image viewer keyboard next',
      );
      await tester.pump(const Duration(milliseconds: 500));
      await _capture(tester, '13_image_viewer_next');
      await _tapText(tester, '展开缩略图胶片条');
      await _pumpUntil(
        tester,
        () => find.text('收起胶片条').evaluate().isNotEmpty,
        label: 'filmstrip expanded',
      );
      await tester.pump(const Duration(milliseconds: 600));
      await _capture(tester, '14_image_filmstrip');
      await _tapTooltip(tester, '幻灯片');
      await _pumpUntil(
        tester,
        () => find.textContaining('幻灯片自动翻页').evaluate().isNotEmpty,
        label: 'slideshow enabled snackbar',
      );
      await _capture(tester, '15_image_slideshow_on');
      await _pumpUntil(
        tester,
        () => find.text('3 / 5').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 6),
        label: 'slideshow auto advance',
      );
      await _capture(tester, '16_image_slideshow_advanced');
      // 2s -> 3s -> 5s -> off
      for (var i = 0; i < 3; i++) {
        await _tapTooltip(tester, '幻灯片');
        await tester.pump(const Duration(milliseconds: 180));
      }
      // SnackBars are queued, so wait for the final "off" message to surface.
      await _pumpUntil(
        tester,
        () => find.textContaining('已关闭幻灯片').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 7),
        label: 'slideshow off snackbar',
      );
      await _capture(tester, '16b_image_slideshow_off');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _pumpUntil(
        tester,
        () =>
            find.text('F_01.jpg').evaluate().isNotEmpty &&
            find.text('1 / 5').evaluate().isEmpty,
        label: 'back to pure image detail',
      );
      await _tapTooltip(tester, '返回');
      await _pumpUntil(
        tester,
        () => find.text('ALPHA-001').evaluate().isNotEmpty,
        label: 'home after pure image detail',
      );

      // Actual libmpv playback
      _step('real libmpv playback: MP4, pause, resume, seek, volume, speed');
      await _tapText(tester, 'ALPHA-001');
      await _pumpUntil(
        tester,
        () => find.text('ALPHA-001_01_landscape.mp4').evaluate().isNotEmpty,
        label: 'ALPHA file cards',
      );
      await _tapText(tester, 'ALPHA-001_01_landscape.mp4');
      await _waitPlayback(
        tester,
        'ALPHA-001_01_landscape.mp4',
        expectedDuration: 30.0,
      );
      await _capture(tester, '17_video_mp4_playing');
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _pumpUntil(
        tester,
        () =>
            find.text('暂停').evaluate().isNotEmpty &&
            find.byTooltip('播放').evaluate().isNotEmpty,
        label: 'pause HUD and tooltip via Space',
      );
      final pausedAt = _sliderValue(tester);
      await _capture(tester, '18_video_paused_hud');
      await tester.pump(const Duration(milliseconds: 900));
      expect((_sliderValue(tester) - pausedAt).abs(), lessThan(0.25));
      expect(find.byTooltip('播放'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _pumpUntil(
        tester,
        () => _sliderValue(tester) > pausedAt + 0.45,
        label: 'resume via Space',
      );
      final beforeSeek = _sliderValue(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await _pumpUntil(
        tester,
        () => find.textContaining('+10s ·').evaluate().isNotEmpty,
        label: 'seek forward HUD',
      );
      await _pumpUntil(
        tester,
        () => _sliderValue(tester) > beforeSeek + 5,
        label: 'seek applied to player',
      );
      await _capture(tester, '19_video_seek_hud');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await _pumpUntil(
        tester,
        () => find.text('已静音').evaluate().isNotEmpty,
        label: 'mute HUD',
      );
      await _capture(tester, '20_video_mute_hud');
      await tester.sendKeyEvent(LogicalKeyboardKey.keyM);
      await _pumpUntil(
        tester,
        () => find.text('音量 100%').evaluate().isNotEmpty,
        label: 'unmute HUD',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await _pumpUntil(
        tester,
        () => find.textContaining('倍速 1.25x').evaluate().isNotEmpty,
        label: 'speed up HUD',
      );
      await _capture(tester, '21_video_speed_hud');
      await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
      await tester.pump(const Duration(milliseconds: 400));

      _step(
        'next/previous episode and multi-format playback (MP4/MKV/AVI/MOV/WebM)',
      );
      final formats = <(String, String)>[
        ('ALPHA-001_02_portrait.mp4', '22_video_portrait_mp4_playing'),
        ('ALPHA-001_03_mkv.mkv', '23_video_mkv_playing'),
        ('ALPHA-001_04_avi.avi', '24_video_avi_playing'),
        ('ALPHA-001_05_mov.mov', '25_video_mov_playing'),
        ('ALPHA-001_06_webm.webm', '26_video_webm_playing'),
      ];
      const durations = <String, double>{
        'ALPHA-001_02_portrait.mp4': 16.0,
        'ALPHA-001_03_mkv.mkv': 10.023,
        'ALPHA-001_04_avi.avi': 8.02,
        'ALPHA-001_05_mov.mov': 8.0,
        'ALPHA-001_06_webm.webm': 8.008,
      };
      for (final (name, shot) in formats) {
        await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
        await tester.pump(const Duration(milliseconds: 350));
        await _ensurePlayerControls(tester);
        await _waitPlayback(
          tester,
          name,
          expectedDuration: durations[name],
          requireTitle: false,
        );
        await _capture(tester, shot);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
      await tester.pump(const Duration(milliseconds: 350));
      await _ensurePlayerControls(tester);
      await _waitPlayback(
        tester,
        'ALPHA-001_05_mov.mov',
        expectedDuration: 8.0,
        requireTitle: false,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.pump(const Duration(milliseconds: 350));
      await _ensurePlayerControls(tester);
      await _waitPlayback(
        tester,
        'ALPHA-001_06_webm.webm',
        expectedDuration: 8.008,
        requireTitle: false,
      );
      await _tapTooltip(tester, '选集 (10)');
      await _pumpUntil(
        tester,
        () => find.textContaining('/10)').evaluate().isNotEmpty,
        label: 'episode drawer',
      );
      await _capture(tester, '27_video_episode_drawer');
      await tester.tap(find.byIcon(Icons.close_rounded).last);
      await tester.pump(const Duration(milliseconds: 400));
      await _ensurePlayerControls(tester);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded).first);
      await _pumpUntil(
        tester,
        () =>
            find.text('ALPHA-001_01_landscape.mp4').evaluate().isNotEmpty &&
            find.byType(Slider).evaluate().isEmpty,
        label: 'return from player to ALPHA detail',
      );
      expect(find.text('ALPHA-001'), findsWidgets);
      expect(find.text('播放遇到问题'), findsNothing);

      await _tapTooltip(tester, '返回');
      await _pumpUntil(
        tester,
        () => find.text('测试纯图F').evaluate().isNotEmpty,
        label: 'home after playback',
      );

      // All videos tab
      _step('All Videos: format/status filters, search, sort, batch select');
      await _tapText(tester, '全部视频');
      await _pumpUntil(
        tester,
        () => find.text('共 21 个视频').evaluate().isNotEmpty,
        label: 'all videos count',
      );
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '28_all_videos');
      await _tapText(tester, 'AVI');
      await _pumpUntil(
        tester,
        () => find.text('共 1 个视频').evaluate().isNotEmpty,
        label: 'AVI filter',
      );
      await _capture(tester, '29_all_videos_filter_avi');
      await _tapText(tester, '全部格式');
      await tester.pump(const Duration(milliseconds: 400));
      await _tapText(tester, '有断点');
      await _pumpUntil(
        tester,
        () => find.text('共 3 个视频').evaluate().isNotEmpty,
        label: 'resume filter',
      );
      expect(find.text('ALPHA-001_01_landscape.mp4'), findsOneWidget);
      expect(find.text('ALPHA-001_02_portrait.mp4'), findsOneWidget);
      expect(find.text('C_S01_01.mp4'), findsOneWidget);
      await _capture(tester, '30_all_videos_resume_filter');
      await _tapText(tester, '全部状态');
      await tester.pump(const Duration(milliseconds: 400));
      await tester.enterText(find.byType(TextField).first, 'landscape');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('共 1 个视频'), findsOneWidget);
      expect(find.text('ALPHA-001_01_landscape.mp4'), findsOneWidget);
      await _capture(tester, '31_all_videos_search');
      await tester.enterText(find.byType(TextField).first, '');
      await tester.pump(const Duration(milliseconds: 500));
      await _tapText(tester, '体积 大→小');
      await _tapText(tester, '按名称');
      await tester.pump(const Duration(milliseconds: 500));
      await _tapText(tester, '批量管理');
      await _pumpUntil(
        tester,
        () => find.text('已选 0 项').evaluate().isNotEmpty,
        label: 'batch toolbar',
      );
      expect(find.text('移入回收站'), findsOneWidget);
      await _tapText(tester, '全选前200');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('已选 21 项'), findsOneWidget);
      await _capture(tester, '32_all_videos_batch_select');
      await _tapText(tester, '取消多选');
      await tester.pump(const Duration(milliseconds: 400));

      // Albums
      _step('Albums tab');
      await _tapText(tester, '图集相册');
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('测试纯图F'), findsWidgets);
      expect(find.text('测试混合E'), findsWidgets);
      await _capture(tester, '33_albums');

      // History
      _step('History and discovery tab');
      await _tapText(tester, '历史与发现');
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('观看历史'), findsOneWidget);
      expect(find.textContaining('C_S01_01.mp4'), findsWidgets);
      await _capture(tester, '34_history_top');
      await _tapText(tester, '换一批');
      await tester.pump(const Duration(milliseconds: 500));
      await _tapText(tester, '图片');
      await tester.pump(const Duration(milliseconds: 500));
      await _capture(tester, '35_history_images_filter');
      await _tapText(tester, '全部');
      await tester.pump(const Duration(milliseconds: 400));

      // Favorites
      _step('Favorites and watch-later tabs');
      await _tapText(tester, '收藏与片单');
      await _pumpUntil(
        tester,
        () => find.textContaining('稍后再看 (').evaluate().isNotEmpty,
        label: 'favorites tabs',
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('收藏媒体 ('), findsOneWidget);
      expect(find.textContaining('收藏合集 ('), findsOneWidget);
      expect(find.text('全部连播 (2)'), findsOneWidget);
      await _capture(tester, '36_favorites_watch_later');
      await tester.tap(find.textContaining('收藏媒体 ('));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('ALPHA-001_01_landscape.mp4'), findsOneWidget);
      await _capture(tester, '37_favorites_files');
      await tester.tap(find.textContaining('收藏合集 ('));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('ALPHA-001'), findsWidgets);
      await _capture(tester, '38_favorites_collections');

      // LAN host
      _step('LAN host: server status, QR codes, paired devices, stop/start');
      await _tapText(tester, '手机互联');
      await _pumpUntil(
        tester,
        () => find
            .textContaining('监听端口：HTTP $_port / UDP ${_port + 1}')
            .evaluate()
            .isNotEmpty,
        label: 'LAN host status',
      );
      expect(find.text('内置局域网服务运行中（已替代 Python 脚本）'), findsOneWidget);
      expect(find.byType(QrCodeWidget), findsNWidgets(2));
      expect(find.text('重新生成 PIN'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await _capture(tester, '39_lan_host');
      await tester.tap(find.byType(Switch).first);
      await _pumpUntil(
        tester,
        () => find.text('局域网服务已停止').evaluate().isNotEmpty,
        label: 'LAN server stopped',
      );
      await _capture(tester, '40_lan_stopped');
      await tester.tap(find.byType(Switch).first);
      await _pumpUntil(
        tester,
        () => find.text('内置局域网服务运行中（已替代 Python 脚本）').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 10),
        label: 'LAN server restarted',
      );
      await tester.drag(
        find.descendant(
          of: find.byType(LanHostTab),
          matching: find.byType(ListView),
        ),
        const Offset(0, -620),
      );
      await tester.pump(const Duration(milliseconds: 650));
      await _pumpUntil(
        tester,
        () =>
            find.text('PC测试设备').evaluate().isNotEmpty &&
            find.text('Android 手机').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 8),
        label: 'paired devices list after scroll',
      );
      expect(find.text('PC测试设备'), findsOneWidget);
      expect(find.text('Android 手机'), findsOneWidget);
      expect(find.text('已配对手机设备 (2)'), findsOneWidget);
      await _capture(tester, '39b_lan_paired_devices');

      // Settings
      _step('Settings: root, switches, player options, update check');
      await _tapText(tester, '设置与更新');
      await _pumpUntil(
        tester,
        () => find.text('本地媒体库目录（PC 宿主模式）').evaluate().isNotEmpty,
        label: 'settings tab',
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(_fixtureRoot), findsOneWidget);
      expect(find.text('已索引：9 合集 · 21 视频 · 26 图片 · 48.2 MB'), findsOneWidget);
      expect(find.text('只读保护模式'), findsOneWidget);
      await _capture(tester, '41_settings_top');
      final settingsList = find.descendant(
        of: find.byType(SettingsTab),
        matching: find.byType(ListView),
      );
      await tester.drag(settingsList.first, const Offset(0, -520));
      await tester.pump(const Duration(milliseconds: 600));
      await _capture(tester, '42_settings_player');
      await tester.drag(settingsList.first, const Offset(0, -520));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('检查更新'), findsOneWidget);
      await _capture(tester, '43_settings_update_section');

      _step('manual update check returns to a usable state');
      await _tapText(tester, '检查更新');
      await _pumpUntil(
        tester,
        () =>
            find.text('发现新版本').evaluate().isNotEmpty ||
            find.textContaining('已是最新版本').evaluate().isNotEmpty ||
            find.textContaining('检查更新失败').evaluate().isNotEmpty,
        timeout: const Duration(seconds: 20),
        label: 'update check result',
      );
      await _capture(tester, '44_update_check_result');
      if (find.text('发现新版本').evaluate().isNotEmpty) {
        await _tapText(tester, '稍后');
        await tester.pump(const Duration(milliseconds: 400));
      }

      // Scroll back up and enable read-only protection
      await tester.drag(settingsList.first, const Offset(0, 1100));
      await tester.pump(const Duration(milliseconds: 600));
      await _tapText(tester, '只读保护模式');
      await tester.pump(const Duration(milliseconds: 500));
      await _capture(tester, '45_readonly_enabled');

      // Read-only hides destructive actions
      _step('read-only protection hides rename/delete in collection menu');
      await _tapText(tester, '媒体库合集');
      await _pumpUntil(
        tester,
        () => find.text('ALPHA-001').evaluate().isNotEmpty,
        label: 'home after settings',
      );
      await _tapText(tester, 'ALPHA-001');
      await _pumpUntil(
        tester,
        () => find.text('预览图集 (3)').evaluate().isNotEmpty,
        label: 'ALPHA detail in read-only',
      );
      await tester.tap(find.byType(PopupMenuButton<String>).first);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('同步目录明细'), findsOneWidget);
      expect(find.text('复制 PC 路径'), findsOneWidget);
      expect(find.text('重命名合集'), findsNothing);
      expect(find.text('删除合集文件夹'), findsNothing);
      await _capture(tester, '46_readonly_collection_menu');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 350));
      await _tapTooltip(tester, '返回');
      await _pumpUntil(
        tester,
        () => find.text('测试纯图F').evaluate().isNotEmpty,
        label: 'home after readonly detail',
      );

      // Disable read-only again
      await _tapText(tester, '设置与更新');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.drag(
        find
            .descendant(
              of: find.byType(SettingsTab),
              matching: find.byType(ListView),
            )
            .first,
        const Offset(0, 1100),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await _tapText(tester, '只读保护模式');
      await tester.pump(const Duration(milliseconds: 500));

      // Search screen
      _step('global search and no-result state');
      await _tapText(tester, '媒体库合集');
      await _pumpUntil(
        tester,
        () => find.text('全局秒搜 (Ctrl+F)').evaluate().isNotEmpty,
        label: 'home before search',
      );
      await _tapText(tester, '全局秒搜 (Ctrl+F)');
      await _pumpUntil(
        tester,
        () => find.byType(TextField).evaluate().isNotEmpty,
        label: 'search screen',
      );
      await tester.enterText(find.byType(TextField).first, 'ALPHA');
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.textContaining('合集 ('), findsWidgets);
      await _capture(tester, '47_search_results');
      await tester.enterText(find.byType(TextField).first, 'zzz_no_such_media');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('没有匹配的结果'), findsOneWidget);
      await _capture(tester, '48_search_empty');
      await _back(tester);
      await _pumpUntil(
        tester,
        () => find.text('全局秒搜 (Ctrl+F)').evaluate().isNotEmpty,
        label: 'home after search',
      );

      // Collapse sidebar
      _step('collapse and expand persistent sidebar');
      await _tapTooltip(tester, '收起侧边栏');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byTooltip('展开侧边栏'), findsOneWidget);
      await _capture(tester, '49_sidebar_collapsed');
      await _tapTooltip(tester, '展开侧边栏');
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byTooltip('收起侧边栏'), findsOneWidget);

      // Final sanity
      _step('final sanity: no Flutter exceptions, catalog intact');
      expect(find.text('9 合集 · 21 视频 · 26 图片 · 48.2 MB'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _capture(tester, '50_final_home');
      debugPrint('E2E COMPLETE: all $_stepNo steps passed');
    } catch (e) {
      try {
        await _capture(tester, '99_failure_state');
      } catch (_) {}
      debugPrint('E2E FAILED at step $_stepNo: $e');
      rethrow;
    }
  });
}
