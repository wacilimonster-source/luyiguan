import 'dart:async';
import 'dart:io';

import '../state/app_state.dart';
import 'system_channel.dart';
import 'update_service.dart';

/// Bridges the Windows system tray with [AppState].
///
/// Owns three things:
///  - pushing tooltip/menu state to the native tray icon,
///  - handling tray menu and balloon actions coming from Win32,
///  - forwarding navigation intents (`open_lan_host`, `open_settings`, ...)
///    to the desktop shell.
class TrayService {
  TrayService._(this._state) {
    SystemChannel.setTrayEventHandler(_onNativeEvent);
    _state.addListener(_onStateChanged);
    unawaited(SystemChannel.setCloseToTray(_state.closeToTray));
    unawaited(_loadVersion());
    _syncTrayState(force: true);
  }

  static TrayService? _instance;

  static TrayService? get instance => _instance;

  static bool get isHidden => _instance?._hidden ?? false;

  /// Attaches the tray bridge for the Windows desktop host. Safe to call more
  /// than once during hot restart.
  static void attach(AppState state) {
    if (!Platform.isWindows) return;
    final existing = _instance;
    if (existing != null) {
      if (identical(existing._state, state)) return;
      existing._detach();
    }
    _instance = TrayService._(state);
  }

  final AppState _state;
  final StreamController<String> _actions =
      StreamController<String>.broadcast();

  /// Navigation intents for [DesktopShell].
  Stream<String> get actions => _actions.stream;

  bool _hidden = false;
  bool get hidden => _hidden;

  bool _quitting = false;
  String _version = '';
  String _lastPayload = '';
  bool _lastCloseToTray = true;
  bool _wasScanning = false;
  String? _lastNotifiedScanError;
  Set<String>? _knownDeviceIds;
  UpdateInfo? _pendingUpdate;

  /// Update discovered while the window was hidden, waiting for the user to
  /// click the tray balloon (or re-check manually).
  UpdateInfo? get pendingUpdate => _pendingUpdate;

  void clearPendingUpdate() {
    _pendingUpdate = null;
  }

  void _detach() {
    _state.removeListener(_onStateChanged);
    _actions.close();
  }

  Future<void> _loadVersion() async {
    if (!Platform.isWindows) return;
    final info = await SystemChannel.getAppVersion();
    _version = info.versionName;
    _syncTrayState(force: true);
  }

  void _onStateChanged() {
    if (_lastCloseToTray != _state.closeToTray) {
      _lastCloseToTray = _state.closeToTray;
      unawaited(SystemChannel.setCloseToTray(_state.closeToTray));
    }
    _syncTrayState();
    _trackScanErrors();
    _trackPairedDevices();
  }

  void _syncTrayState({bool force = false}) {
    final state = _state;
    final lanRunning = state.isLanServerRunning;
    final lines = <String>[
      'AV Pocket${_version.isEmpty ? '' : ' $_version'}',
    ];
    if (lanRunning) {
      final ip = state.lanIps.isNotEmpty ? state.lanIps.first : '127.0.0.1';
      lines.add('局域网服务：运行中 · $ip:${state.lanPort}');
    } else {
      lines.add('局域网服务：已停止');
    }
    final extras = <String>[];
    final deviceCount = state.pairedDevices.length;
    if (deviceCount > 0) extras.add('已配对 $deviceCount 台设备');
    final title = state.playbackTitle;
    if (title != null && title.isNotEmpty) {
      extras.add('正在播放：${_shorten(title, 18)}');
    }
    if (extras.isNotEmpty) lines.add(extras.join(' · '));
    var tooltip = lines.join('\n');
    if (tooltip.length > 127) {
      tooltip = '${tooltip.substring(0, 126)}…';
    }
    final menuTitle = _shorten(title ?? '', 28);
    final payload = [
      tooltip,
      lanRunning,
      state.hasActivePlayback,
      state.playbackPlaying,
      menuTitle,
    ].join('|');
    if (!force && payload == _lastPayload) return;
    _lastPayload = payload;
    unawaited(
      SystemChannel.updateTrayState(
        tooltip: tooltip,
        serverRunning: lanRunning,
        hasPlayback: state.hasActivePlayback,
        playing: state.playbackPlaying,
        playbackTitle: menuTitle,
      ),
    );
  }

  void _trackScanErrors() {
    final scanning = _state.isScanning;
    final was = _wasScanning;
    _wasScanning = scanning;
    if (!was || scanning || !_hidden) return;
    final error = _state.lastError;
    if (error == null ||
        error == _lastNotifiedScanError ||
        !error.startsWith('扫描媒体库失败')) {
      return;
    }
    _lastNotifiedScanError = error;
    unawaited(
      SystemChannel.showTrayBalloon(
        title: '媒体库扫描失败',
        body: '点击查看详情',
        action: 'open_settings',
      ),
    );
  }

  void _trackPairedDevices() {
    if (!_state.initialized) return;
    final devices = _state.pairedDevices;
    final ids = devices.map((d) => d.id).toSet();
    final previous = _knownDeviceIds;
    _knownDeviceIds = ids;
    if (previous == null || !_hidden) return;
    final added = devices.where((d) => !previous.contains(d.id)).toList();
    if (added.isEmpty) return;
    final name = added.first.deviceName.trim();
    unawaited(
      SystemChannel.showTrayBalloon(
        title: '手机已连接：${name.isEmpty ? 'Android 设备' : _shorten(name, 20)}',
        body: '点击打开手机互联页面',
        action: 'open_lan_host',
      ),
    );
  }

  void _onNativeEvent(String event, String action) {
    switch (event) {
      case 'hidden':
        _hidden = true;
        _maybeShowHideHint();
        break;
      case 'shown':
        _hidden = false;
        break;
      case 'action':
        _handleAction(action);
        break;
      case 'balloon_click':
        _handleBalloonClick(action);
        break;
    }
  }

  void _maybeShowHideHint() {
    if (_state.trayHintShown) return;
    _state.markTrayHintShown();
    unawaited(
      SystemChannel.showTrayBalloon(
        title: 'AV Pocket 已隐藏到托盘',
        body: '局域网服务继续运行，手机仍可连接。右键托盘图标可退出。',
      ),
    );
  }

  void _handleAction(String action) {
    switch (action) {
      case 'open_lan_host':
      case 'open_settings':
      case 'check_update':
        _emit(action);
        break;
      case 'rescan':
        unawaited(_state.rescanLibrary());
        break;
      case 'toggle_lan':
        unawaited(_state.toggleLanServer(!_state.isLanServerRunning));
        break;
      case 'toggle_play_pause':
        _state.toggleActivePlayback();
        break;
      case 'quit':
        unawaited(_quit());
        break;
    }
  }

  void _handleBalloonClick(String action) {
    switch (action) {
      case 'update':
        _emit('show_update');
        break;
      case 'open_settings':
      case 'open_lan_host':
        _emit(action);
        break;
    }
  }

  void _emit(String action) {
    if (!_actions.isClosed) _actions.add(action);
  }

  /// Called by the desktop shell when a hidden auto-update check finds a new
  /// version. The native side shows a clickable balloon instead of popping a
  /// dialog into a hidden window.
  void notifyUpdateAvailable(UpdateInfo info) {
    _pendingUpdate = info;
    unawaited(
      SystemChannel.showTrayBalloon(
        title: '发现新版本 v${info.latestVersion}',
        body: '点击查看并安装',
        action: 'update',
      ),
    );
  }

  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    try {
      await _state.shutdown();
    } catch (_) {}
    await SystemChannel.quitApp();
  }

  static String _shorten(String value, int maxChars) {
    final trimmed = value.trim();
    if (trimmed.length <= maxChars) return trimmed;
    if (maxChars <= 1) return '…';
    return '${trimmed.substring(0, maxChars - 1)}…';
  }
}
