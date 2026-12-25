import 'dart:io';

import 'package:flutter/services.dart';

class SystemChannel {
  static const MethodChannel _ch = MethodChannel('av_pocket/system');

  static void Function(String event, String action)? _trayEventHandler;
  static void Function()? _audioNoisyHandler;
  static bool _channelHandlerBound = false;

  static void _ensureNativeHandler() {
    if (_channelHandlerBound) return;
    _channelHandlerBound = true;
    _ch.setMethodCallHandler(_handleNativeCall);
  }

  /// Registers the callback that receives tray events pushed from Win32
  /// (`hidden`, `shown`, `action`, `balloon_click`).
  static void setTrayEventHandler(
    void Function(String event, String action)? handler,
  ) {
    _trayEventHandler = handler;
    if (Platform.isWindows) {
      _ensureNativeHandler();
    }
  }

  /// Registers the callback invoked on Android when headphones / Bluetooth
  /// audio disconnect (`ACTION_AUDIO_BECOMING_NOISY`).
  static void setAudioBecomingNoisyHandler(void Function()? handler) {
    _audioNoisyHandler = handler;
    if (Platform.isAndroid) {
      _ensureNativeHandler();
    }
  }

  static Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onTrayEvent') {
      var event = '';
      var action = '';
      final args = call.arguments;
      if (args is Map) {
        event = (args['event'] ?? '').toString();
        action = (args['action'] ?? '').toString();
      }
      _trayEventHandler?.call(event, action);
    } else if (call.method == 'onAudioBecomingNoisy') {
      _audioNoisyHandler?.call();
    }
    return null;
  }

  static Future<bool> setPrivacyScreen(bool enabled) async {
    if (!Platform.isAndroid) return false;
    try {
      final res = await _ch.invokeMethod<bool>(
        'setPrivacyScreen',
        {'enabled': enabled},
      );
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<String> getDeviceName() async {
    if (Platform.isWindows) return Platform.localHostname;
    try {
      final res = await _ch.invokeMethod<String>('getDeviceName');
      final trimmed = (res ?? '').trim();
      if (trimmed.isNotEmpty) return trimmed;
    } catch (_) {}
    return 'Android 手机';
  }

  static Future<void> setCloseToTray(bool enabled) async {
    if (!Platform.isWindows) return;
    try {
      await _ch.invokeMethod('setCloseToTray', {'enabled': enabled});
    } catch (_) {}
  }

  static Future<void> hideToTray() async {
    if (!Platform.isWindows) return;
    try {
      await _ch.invokeMethod('hideToTray');
    } catch (_) {}
  }

  static Future<void> showMainWindow() async {
    if (!Platform.isWindows) return;
    try {
      await _ch.invokeMethod('showMainWindow');
    } catch (_) {}
  }

  static Future<void> updateTrayState({
    required String tooltip,
    required bool serverRunning,
    required bool hasPlayback,
    required bool playing,
    required String playbackTitle,
  }) async {
    if (!Platform.isWindows) return;
    try {
      await _ch.invokeMethod('setTrayState', {
        'tooltip': tooltip,
        'serverRunning': serverRunning,
        'hasPlayback': hasPlayback,
        'playing': playing,
        'playbackTitle': playbackTitle,
      });
    } catch (_) {}
  }

  static Future<void> showTrayBalloon({
    required String title,
    required String body,
    String action = '',
  }) async {
    if (!Platform.isWindows) return;
    try {
      await _ch.invokeMethod('showTrayBalloon', {
        'title': title,
        'body': body,
        'action': action,
      });
    } catch (_) {}
  }

  static Future<void> quitApp() async {
    if (!Platform.isWindows) return;
    try {
      await _ch.invokeMethod('quitApp');
    } catch (_) {}
  }

  static Future<double> getBrightness() async {
    try {
      final res = await _ch.invokeMethod<double>('getBrightness');
      return (res ?? 0.5).clamp(0.01, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  static Future<void> setBrightness(double value) async {
    try {
      await _ch.invokeMethod('setBrightness', {'value': value.clamp(0.01, 1.0)});
    } catch (_) {}
  }

  static Future<void> resetBrightness() async {
    try {
      await _ch.invokeMethod('resetBrightness');
    } catch (_) {}
  }

  static Future<double> getVolume() async {
    try {
      final res = await _ch.invokeMethod<double>('getVolume');
      return (res ?? 0.5).clamp(0.0, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  static Future<double> setVolume(double value) async {
    try {
      final res = await _ch.invokeMethod<double>('setVolume', {'value': value.clamp(0.0, 1.0)});
      return (res ?? value).clamp(0.0, 1.0);
    } catch (_) {
      return value.clamp(0.0, 1.0);
    }
  }

  static Future<bool> openExternal(String url, String mimeType) async {
    try {
      final res = await _ch.invokeMethod<bool>('openExternal', {
        'url': url,
        'mimeType': mimeType,
      });
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<({String versionName, int versionCode})> getAppVersion() async {
    try {
      final res = await _ch.invokeMethod<Map<dynamic, dynamic>>('getAppVersion');
      if (res != null) {
        return (
          versionName: (res['versionName'] ?? '1.0.0').toString(),
          versionCode: (res['versionCode'] as num?)?.toInt() ?? 1,
        );
      }
    } catch (_) {}
    return (versionName: '1.0.0', versionCode: 1);
  }

  static Future<bool> installApk(String filePath) async {
    try {
      final res = await _ch.invokeMethod<bool>('installApk', {'path': filePath});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  /// Launches the detached Windows package-replacement helper for self-update.
  static Future<bool> launchWindowsUpdateHelper(String scriptPath) async {
    if (!Platform.isWindows) return false;
    try {
      final res = await _ch.invokeMethod<bool>(
        'launchWindowsUpdateHelper',
        {'scriptPath': scriptPath},
      );
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openUrl(String url) async {
    try {
      final res = await _ch.invokeMethod<bool>('openUrl', {'url': url});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> acquireMulticastLock() async {
    try {
      await _ch.invokeMethod('acquireMulticastLock');
    } catch (_) {}
  }

  static Future<void> releaseMulticastLock() async {
    try {
      await _ch.invokeMethod('releaseMulticastLock');
    } catch (_) {}
  }

  static Future<bool> setFullscreen(bool value) async {
    if (!Platform.isWindows) return false;
    try {
      final res = await _ch.invokeMethod<bool>('setFullscreen', {'value': value});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> isFullscreen() async {
    if (!Platform.isWindows) return false;
    try {
      final res = await _ch.invokeMethod<bool>('isFullscreen');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> revealInExplorer(String path) async {
    if (!Platform.isWindows) return false;
    try {
      final res = await _ch.invokeMethod<bool>('revealInExplorer', {'path': path});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> openInExplorer(String path) async {
    if (!Platform.isWindows) return false;
    try {
      final res = await _ch.invokeMethod<bool>('openInExplorer', {'path': path});
      return res == true;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> pickFolderWindows({String initialPath = ''}) async {
    if (!Platform.isWindows) return null;
    // Prefer modern native Win32 COM IFileOpenDialog (FOS_PICKFOLDERS)
    try {
      final native = await _ch.invokeMethod<String>(
        'pickFolder',
        {'initialPath': initialPath},
      );
      if (native != null && native.trim().isNotEmpty) {
        return native.trim();
      }
      return null;
    } on MissingPluginException {
      // Fallback to PowerShell below if running against an older runner binary
    } catch (_) {
      return null;
    }
    try {
      final escaped = initialPath.replaceAll("'", "''");
      final script =
          "Add-Type -AssemblyName System.Windows.Forms; "
          "\$d = New-Object System.Windows.Forms.FolderBrowserDialog; "
          "\$d.Description = '选择 AV Pocket 媒体库根目录'; "
          "${escaped.isNotEmpty ? "\$d.SelectedPath = '$escaped'; " : ''}"
          "if (\$d.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { "
          "[Console]::OutputEncoding = [System.Text.Encoding]::UTF8; "
          "Write-Output \$d.SelectedPath }";
      final res = await Process.run(
        'powershell',
        ['-NoProfile', '-STA', '-Command', script],
        runInShell: false,
      );
      if (res.exitCode == 0) {
        final out = res.stdout.toString().trim();
        if (out.isNotEmpty) return out;
      }
    } catch (_) {}
    return null;
  }
}
