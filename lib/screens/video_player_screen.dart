import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../services/system_channel.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';
import '../widgets/blur_cover_image.dart';
import '../widgets/confirm_dialogs.dart';

enum _GestureMode { none, brightness, volume, seek, pinch }

enum _FitMode { contain, cover, fill }

/// Returns a matching rewind icon for common seek step sizes.
IconData seekRewindIconForStep(int step) {
  return switch (step) {
    5 => Icons.replay_5_rounded,
    10 => Icons.replay_10_rounded,
    30 => Icons.replay_30_rounded,
    _ => Icons.fast_rewind_rounded,
  };
}

/// Returns a matching forward icon for common seek step sizes.
IconData seekForwardIconForStep(int step) {
  return switch (step) {
    5 => Icons.forward_5_rounded,
    10 => Icons.forward_10_rounded,
    30 => Icons.forward_30_rounded,
    _ => Icons.fast_forward_rounded,
  };
}

/// Picks the first meaningful codec identifier from [candidates].
String resolveCodecLabel(
  Iterable<String?> candidates, {
  String fallback = '未知',
}) {
  for (final raw in candidates) {
    final s = (raw ?? '').trim();
    if (s.isEmpty) continue;
    final lower = s.toLowerCase();
    if (lower == 'no' || lower == 'none' || lower == 'null' || lower == 'unknown') {
      continue;
    }
    return s;
  }
  return fallback;
}

/// Automatic playback orientation is strictly opt-in. With the default
/// setting, only the user (by rotating the device or tapping the rotate
/// button) may change the screen direction.
bool shouldAutoOrientForPlayback({
  required bool autoLandscapePlayback,
  required int videoWidth,
  required int videoHeight,
}) {
  return autoLandscapePlayback && videoWidth > 0 && videoHeight > 0;
}

/// Selects the Android [VideoControllerConfiguration] for media_kit.
/// Emulators (and devices where vo=gpu EGL init fails) use mediacodec_embed
/// direct-to-Surface rendering; physical devices default to vo=gpu.
VideoControllerConfiguration androidVideoControllerConfig({
  required bool useMediaCodecEmbed,
}) {
  if (useMediaCodecEmbed) {
    return const VideoControllerConfiguration(
      vo: 'mediacodec_embed',
      hwdec: 'mediacodec',
    );
  }
  return const VideoControllerConfiguration();
}

class VideoPlayerScreen extends StatefulWidget {
  final List<FileEntry> queue;
  final int initialIndex;

  const VideoPlayerScreen({
    super.key,
    required this.queue,
    this.initialIndex = 0,
  });

  /// A lightweight fade avoids the default Android zoom transition flashing
  /// the list behind the opaque video surface when playback starts or ends.
  static PageRoute<void> route({
    required List<FileEntry> queue,
    int initialIndex = 0,
  }) {
    return PageRouteBuilder<void>(
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, _, _) => VideoPlayerScreen(
        queue: queue,
        initialIndex: initialIndex,
      ),
      transitionsBuilder: (_, animation, _, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(opacity: curved, child: child);
      },
    );
  }

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final FocusNode _focusNode = FocusNode();
  late final AppState _appState;
  bool _desktopFullscreen = false;
  bool _muted = false;
  double _desktopVolume = 100;

  late List<FileEntry> _queue;
  late int _index;
  static bool? _cachedAndroidEmulator;
  late Player _player;
  late VideoController _controller;
  bool _playerReady = false;
  bool _forceMediaCodecEmbed = false;
  bool _voFallbackAttempted = false;
  int _playerGen = 0;
  int _openSeq = 0;
  String _cachedVideoCodec = '';
  String _cachedAudioCodec = '';

  bool get _useMediaCodecEmbed =>
      Platform.isAndroid &&
      (_forceMediaCodecEmbed || (_cachedAndroidEmulator ?? false));

  final List<StreamSubscription> _subs = [];
  Timer? _hideControlsTimer;
  Timer? _progressSyncTimer;
  Timer? _hudHideTimer;

  bool _playing = false;
  bool _buffering = true;
  bool _completedHandled = false;
  bool _controlsVisible = true;
  bool _locked = false;
  bool _viewRecordedForCurrent = false;
  bool _autoRotatedForCurrent = false;
  bool _orientationLocked = false;
  bool? _enteredPortrait;
  bool _leaving = false;
  bool _finalProgressReported = false;
  bool _platformChromeRestored = false;
  bool _seekingBySlider = false;
  double _sliderValueSec = 0;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _playbackRate = 1.0;
  double _rateBeforeLongPress = 1.0;
  bool _longPressBoostActive = false;
  _FitMode _fitMode = _FitMode.contain;

  // Stream metadata badges
  int _videoWidth = 0;
  int _videoHeight = 0;
  String _hwdecLabel = '';

  // Pinch zoom & pan
  double _zoomScale = 1.0;
  double _zoomStartScale = 1.0;
  Offset _zoomOffset = Offset.zero;
  Offset _zoomStartFocal = Offset.zero;
  Offset _zoomStartOffset = Offset.zero;

  // Single-finger gesture tracking
  _GestureMode _gestureMode = _GestureMode.none;
  Offset _gestureStartPos = Offset.zero;
  double _gestureStartBrightness = 0.5;
  double _gestureStartVolume = 0.5;
  Duration _gestureStartSeekPos = Duration.zero;
  Duration _gestureTargetSeekPos = Duration.zero;
  double _currentBrightness = 0.5;
  double _currentVolume = 0.5;
  Offset? _lastDoubleTapPos;

  // Resume banner
  double? _pendingResumeSec;
  bool _showResumeToast = false;
  Timer? _resumeToastTimer;

  // HUD overlay
  String? _hudText;
  IconData? _hudIcon;
  double? _hudProgress;

  // Error message
  String? _errorMsg;
  Timer? _errorDelayTimer;

  FileEntry? get _current =>
      (_queue.isNotEmpty && _index >= 0 && _index < _queue.length)
      ? _queue[_index]
      : null;

  @override
  void initState() {
    super.initState();
    _appState = context.read<AppState>();
    _desktopVolume = _appState.desktopVolume;
    _fitMode = _FitMode.values[_appState.playerFitModeIndex.clamp(0, _FitMode.values.length - 1)];
    if (Platform.isWindows) {
      _appState.registerPlaybackControls(
        onToggle: _togglePlaybackFromTray,
        onStop: _stopPlaybackFromTray,
      );
    }
    if (Platform.isAndroid) {
      SystemChannel.setAudioBecomingNoisyHandler(_onAudioBecomingNoisy);
    }
    WidgetsBinding.instance.addObserver(this);
    _queue = List<FileEntry>.from(widget.queue);
    _index = widget.initialIndex.clamp(0, math.max(0, _queue.length - 1));

    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      _initSystemLevels();
    }

    if (!Platform.isAndroid || _cachedAndroidEmulator != null) {
      _createPlayerInstance();
      _playerReady = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focusNode.requestFocus();
          if (_current != null) _openCurrent();
        }
      });
    } else {
      _playerReady = false;
      _initAndroidPlayer();
    }

    _progressSyncTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_playing && _duration.inSeconds > 0 && _position.inSeconds >= 3) {
        _syncProgressNow();
      }
    });
    _scheduleHideControls();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!Platform.isWindows) {
      // Capture the orientation of the list we came from before the opt-in
      // auto-landscape rotates the device. The first value wins.
      _enteredPortrait ??=
          MediaQuery.orientationOf(context) == Orientation.portrait;
    }
  }

  Future<void> _initAndroidPlayer() async {
    bool isEmu = false;
    try {
      const ch = MethodChannel('com.alexmercerind/media_kit_video');
      isEmu = (await ch.invokeMethod<bool>('Utils.IsEmulator')) ?? false;
    } catch (_) {}
    _cachedAndroidEmulator = isEmu;
    if (!mounted) return;
    _createPlayerInstance();
    setState(() => _playerReady = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && _current != null) {
      _focusNode.requestFocus();
      _openCurrent();
    }
  }

  void _togglePlaybackFromTray() {
    if (!_playerReady || _leaving) return;
    try {
      _player.playOrPause();
    } catch (_) {}
  }

  void _stopPlaybackFromTray() {
    if (!_playerReady) return;
    try {
      unawaited(_player.stop());
    } catch (_) {}
  }

  void _onAudioBecomingNoisy() {
    if (!mounted || !_playerReady || _leaving || !_playing) return;
    unawaited(_player.pause());
    setState(() {
      _controlsVisible = true;
      _hudIcon = Icons.headset_off_rounded;
      _hudText = '耳机已断开 · 已暂停';
      _hudProgress = null;
    });
    _scheduleHideHud(ms: 1800);
  }

  void _createPlayerInstance() {
    _player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 64 * 1024 * 1024,
        logLevel: MPVLogLevel.warn,
      ),
    );
    final videoConfig = Platform.isAndroid
        ? androidVideoControllerConfig(useMediaCodecEmbed: _useMediaCodecEmbed)
        : const VideoControllerConfiguration();
    _controller = VideoController(_player, configuration: videoConfig);
    _bindStreams();
  }

  Future<void> _disposeCurrentPlayer() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _player.dispose();
  }

  Future<void> _recreatePlayerInstance() async {
    await _disposeCurrentPlayer();
    if (!mounted) return;
    _playerGen++;
    _createPlayerInstance();
    setState(() {});
    await WidgetsBinding.instance.endOfFrame;
  }

  Future<void> _configureNativeMpv() async {
    final plat = _player.platform;
    if (plat is NativePlayer) {
      Future<void> safeSet(String k, String v) async {
        try {
          await plat.setProperty(k, v);
        } catch (_) {}
      }

      if (Platform.isWindows) {
        await safeSet('hwdec', 'auto-safe');
      } else if (Platform.isAndroid) {
        if (_useMediaCodecEmbed) {
          // vo=mediacodec_embed requires hwdec=mediacodec for all supported
          // codecs (including MPEG-4 AVI via c2.android.mpeg4.decoder).
          await safeSet('hwdec-codecs', 'all');
          // Use Android NDK MediaCodec (AMediaCodec_createDecoderByType) so software
          // C2 codecs like c2.android.mpeg4.decoder (AVI/MPEG-4) are not filtered out
          // by FFmpeg's Java MediaCodecList isSoftwareOnly() check.
          await safeSet('vd-lavc-o', 'ndk_codec=1');
        } else {
          // On physical devices with vo=gpu, restrict hwdec-codecs to modern
          // codecs so legacy MPEG-4/MPEG-2 AVI uses FFmpeg software decode.
          await safeSet('hwdec-codecs', 'h264,hevc,vp8,vp9,av1');
          await safeSet('gpu-sw', 'yes');
        }
      }
      await safeSet('cache-on-disk', 'no');
      await safeSet('demuxer-max-bytes', '67108864');
      await safeSet('demuxer-max-back-bytes', '16777216');
      await safeSet('network-timeout', '15');
      await safeSet('cache', 'yes');
    }
  }

  Future<void> _initSystemLevels() async {
    final b = await SystemChannel.getBrightness();
    final v = await SystemChannel.getVolume();
    if (mounted) {
      setState(() {
        _currentBrightness = b;
        _currentVolume = v;
      });
    }
  }

  void _bindStreams() {
    _subs.add(
      _player.stream.playing.listen((v) {
        if (!mounted) return;
        final wasPlaying = _playing;
        setState(() => _playing = v);
        if (Platform.isWindows) {
          _appState.setPlaybackStatus(title: _current?.name, playing: v);
        }
        if (wasPlaying && !v && _position.inSeconds >= 3 && !_leaving) {
          _syncProgressNow();
        }
      }),
    );

    _subs.add(
      _player.stream.buffering.listen((v) {
        if (mounted) setState(() => _buffering = v);
      }),
    );

    _subs.add(
      _player.stream.position.listen((pos) {
        if (!mounted) return;
        if (pos.inMilliseconds >= 200) {
          _errorDelayTimer?.cancel();
        }
        setState(() {
          _position = pos;
          if (!_seekingBySlider) {
            _sliderValueSec = pos.inMilliseconds / 1000.0;
          }
          if (_errorMsg != null && pos.inMilliseconds >= 200) {
            _errorMsg = null;
          }
        });
        if (!_viewRecordedForCurrent && pos.inSeconds >= 3) {
          final cur = _current;
          if (cur != null) {
            _viewRecordedForCurrent = true;
            context.read<AppState>().markViewed(cur.viewKey);
          }
        }
      }),
    );

    _subs.add(
      _player.stream.duration.listen((dur) {
        if (!mounted) return;
        setState(() => _duration = dur);
        if (_pendingResumeSec != null && dur.inSeconds > 10) {
          final target = _pendingResumeSec!;
          _pendingResumeSec = null;
          if (target > 5 && target / (dur.inMilliseconds / 1000.0) < 0.95) {
            _player.seek(Duration(milliseconds: (target * 1000).round()));
            _showResumeHint(target);
          }
        }
      }),
    );

    _subs.add(
      _player.stream.width.listen((w) {
        if (!mounted || w == null || w <= 0) return;
        setState(() {
          _videoWidth = w;
          if (_playing && _videoHeight > 0) _errorMsg = null;
        });
        _maybeAutoRotate();
      }),
    );

    _subs.add(
      _player.stream.height.listen((h) {
        if (!mounted || h == null || h <= 0) return;
        setState(() {
          _videoHeight = h;
          if (_playing && _videoWidth > 0) _errorMsg = null;
        });
        _maybeAutoRotate();
      }),
    );

    _subs.add(
      _player.stream.track.listen((t) {
        if (!mounted) return;
        final vc = resolveCodecLabel([t.video.codec], fallback: '');
        final ac = resolveCodecLabel([t.audio.codec], fallback: '');
        if (vc.isNotEmpty) _cachedVideoCodec = vc;
        if (ac.isNotEmpty) _cachedAudioCodec = ac;
      }),
    );

    _subs.add(
      _player.stream.tracks.listen((tracks) {
        if (!mounted) return;
        if (_cachedVideoCodec.isEmpty) {
          final vc = resolveCodecLabel(
            tracks.video.map((e) => e.codec),
            fallback: '',
          );
          if (vc.isNotEmpty) _cachedVideoCodec = vc;
        }
        if (_cachedAudioCodec.isEmpty) {
          final ac = resolveCodecLabel(
            tracks.audio.map((e) => e.codec),
            fallback: '',
          );
          if (ac.isNotEmpty) _cachedAudioCodec = ac;
        }
      }),
    );

    _subs.add(
      _player.stream.log.listen((log) {
        if (log.level == 'error' || log.level == 'fatal' || log.level == 'warn') {
          debugPrint('[mpv ${log.level}/${log.prefix}] ${log.text}');
        }
        if (Platform.isAndroid &&
            !_useMediaCodecEmbed &&
            !_voFallbackAttempted &&
            (log.text.contains(
                  'Error opening/initializing the selected video_out',
                ) ||
                log.text.contains(
                  'Failed initializing any suitable GPU context',
                ))) {
          _voFallbackAttempted = true;
          _forceMediaCodecEmbed = true;
          debugPrint(
            '[VideoPlayer] vo=gpu failed; falling back to vo=mediacodec_embed',
          );
          Future<void>.microtask(() {
            if (mounted) _openCurrent(recreateAndroidPlayer: true);
          });
        }
      }),
    );

    _subs.add(
      _player.stream.completed.listen((done) {
        if (!mounted || !done || _completedHandled) return;
        _completedHandled = true;
        final cur = _current;
        if (cur != null) {
          context.read<AppState>().reportProgress(
            viewKey: cur.viewKey,
            positionSec: _duration.inMilliseconds / 1000.0,
            durationSec: _duration.inMilliseconds / 1000.0,
            markViewed: true,
          );
        }
        final autoNext = context.read<AppState>().autoPlayNext;
        if (autoNext && _index + 1 < _queue.length) {
          _playIndex(_index + 1);
        } else {
          setState(() => _controlsVisible = true);
        }
      }),
    );

    _subs.add(
      _player.stream.error.listen((err) {
        if (!mounted || err.isEmpty) return;
        // Ignore benign mpv option / hwdec-fallback probe messages that do not
        // prevent playback (otherwise they flash an error card on startup).
        if (err.contains('AVOption') ||
            err.contains('Error setting option') ||
            err.contains('Unsupported or unknown profile') ||
            err.contains('osc')) {
          return;
        }
        _errorDelayTimer?.cancel();
        _errorDelayTimer = Timer(const Duration(milliseconds: 500), () {
          if (!mounted || _position.inMilliseconds >= 200) return;
          setState(() {
            _errorMsg = err;
            _buffering = false;
          });
        });
      }),
    );
  }

  void _maybeAutoRotate() {
    if (!Platform.isAndroid) return;
    if (_autoRotatedForCurrent || _videoWidth <= 0 || _videoHeight <= 0) return;
    _autoRotatedForCurrent = true;
    if (!shouldAutoOrientForPlayback(
      autoLandscapePlayback: _appState.autoLandscapePlayback,
      videoWidth: _videoWidth,
      videoHeight: _videoHeight,
    )) {
      return;
    }
    final landscape = _videoWidth >= _videoHeight;
    _applyOrientation(landscape);
  }

  void _applyOrientation(bool landscape) {
    if (!Platform.isAndroid) return;
    _orientationLocked = true;
    if (landscape) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    }
    if (mounted) setState(() {});
  }

  void _toggleOrientation() {
    if (Platform.isWindows) {
      _toggleDesktopFullscreen();
      return;
    }
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    _applyOrientation(!isLandscape);
  }

  Future<void> _toggleDesktopFullscreen() async {
    final next = !_desktopFullscreen;
    await SystemChannel.setFullscreen(next);
    if (mounted) setState(() => _desktopFullscreen = next);
  }

  void _showResumeHint(double sec) {
    _resumeToastTimer?.cancel();
    setState(() {
      _showResumeToast = true;
      _hudText = '已从 ${fmtDuration(sec)} 续播';
      _hudIcon = Icons.history_rounded;
      _hudProgress = null;
    });
    _resumeToastTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _showResumeToast = false);
    });
    _scheduleHideHud(ms: 1600);
  }

  Future<void> _openCurrent({bool recreateAndroidPlayer = false}) async {
    final cur = _current;
    final state = context.read<AppState>();
    final api = state.api;
    if (cur == null || api == null) return;
    if (Platform.isWindows) {
      _appState.setPlaybackStatus(title: cur.name, playing: _playing);
    }

    final seq = ++_openSeq;
    final keepRate = _playbackRate;

    if (Platform.isAndroid && recreateAndroidPlayer) {
      await _recreatePlayerInstance();
      if (!mounted || seq != _openSeq) return;
    }

    final rec = state.viewFor(cur.viewKey);
    _pendingResumeSec = (rec != null && rec.hasResumeProgress)
        ? rec.positionSec
        : null;

    setState(() {
      _errorMsg = null;
      _buffering = true;
      _completedHandled = false;
      _viewRecordedForCurrent = false;
      _autoRotatedForCurrent = false;
      _position = Duration.zero;
      _duration = Duration.zero;
      _sliderValueSec = 0;
      _videoWidth = 0;
      _videoHeight = 0;
      _hwdecLabel = '';
      _cachedVideoCodec = '';
      _cachedAudioCodec = '';
      _zoomScale = 1.0;
      _zoomOffset = Offset.zero;
      _playbackRate = keepRate;
      _showResumeToast = false;
    });

    await _configureNativeMpv();
    if (!mounted || seq != _openSeq) return;

    if (state.isDesktopHost) {
      final absPath = state.resolveLocalPath(cur.viewKey);
      await _player.open(Media(absPath), play: true);
      await _player.setVolume(_muted ? 0 : _desktopVolume);
    } else {
      final url = api.fullMediaUrl(cur.viewKey);
      await _player.open(Media(url, httpHeaders: api.authHeaders), play: true);
    }
    if (!mounted || seq != _openSeq) return;
    if ((keepRate - 1.0).abs() > 0.01) {
      await _player.setRate(keepRate);
    }

    // Poll hwdec badge and codec names shortly after playback starts
    Future.delayed(const Duration(milliseconds: 1500), () async {
      if (!mounted || seq != _openSeq) return;
      final plat = _player.platform;
      if (plat is NativePlayer) {
        try {
          final hw = await plat.getProperty('hwdec-current');
          if (mounted && seq == _openSeq) {
            setState(() {
              _hwdecLabel = (hw.isNotEmpty && hw != 'no') ? 'HW' : 'SW';
            });
          }
        } catch (_) {}
        try {
          final vc = await plat.getProperty('video-codec-name');
          if (mounted && seq == _openSeq) {
            final resolved = resolveCodecLabel([vc], fallback: '');
            if (resolved.isNotEmpty) _cachedVideoCodec = resolved;
          }
        } catch (_) {}
        try {
          final ac = await plat.getProperty('audio-codec-name');
          if (mounted && seq == _openSeq) {
            final resolved = resolveCodecLabel([ac], fallback: '');
            if (resolved.isNotEmpty) _cachedAudioCodec = resolved;
          }
        } catch (_) {}
      }
    });
  }

  Future<void> _playIndex(int newIdx) async {
    if (newIdx < 0 || newIdx >= _queue.length) return;
    await _syncProgressNow();
    setState(() => _index = newIdx);
    await _openCurrent(recreateAndroidPlayer: Platform.isAndroid);
  }

  Future<void> _syncProgressNow({bool forceMarkViewed = false}) async {
    final cur = _current;
    if (cur == null) return;
    final pos = _position.inMilliseconds / 1000.0;
    final dur = _duration.inMilliseconds / 1000.0;
    if (pos < 1.0 && !forceMarkViewed) return;
    await _appState.reportProgress(
      viewKey: cur.viewKey,
      positionSec: pos,
      durationSec: dur,
      markViewed: forceMarkViewed || _viewRecordedForCurrent,
    );
  }

  /// Publishes the final position while the opaque player still covers the
  /// list. Updating AppState later (during route disposal) made progress
  /// badges and "已看" markers visibly jump during the back transition.
  void _reportFinalProgressBeforeExit() {
    if (_finalProgressReported) return;
    _finalProgressReported = true;
    final cur = _current;
    if (cur == null || _position.inSeconds < 2) return;
    unawaited(
      _appState.reportProgress(
        viewKey: cur.viewKey,
        positionSec: _position.inMilliseconds / 1000.0,
        durationSec: _duration.inMilliseconds / 1000.0,
        markViewed: _viewRecordedForCurrent,
      ),
    );
  }

  /// Restores brightness, system bars and sensor-driven orientation before
  /// the player route is revealed as gone. If we forced landscape on a phone
  /// that entered from portrait, wait (bounded) for the rotation to finish so
  /// the list is not shown for a frame while the display is still sideways.
  Future<void> _restorePlatformChrome({required bool waitForPortrait}) async {
    if (_platformChromeRestored) return;
    _platformChromeRestored = true;
    if (Platform.isWindows) {
      if (_desktopFullscreen) {
        await SystemChannel.setFullscreen(false);
        _desktopFullscreen = false;
      }
      return;
    }
    await SystemChannel.resetBrightness();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    if (!waitForPortrait) return;
    final deadline = DateTime.now().add(const Duration(milliseconds: 600));
    while (mounted && DateTime.now().isBefore(deadline)) {
      final views = WidgetsBinding.instance.platformDispatcher.views;
      if (views.isNotEmpty &&
          views.first.physicalSize.height > views.first.physicalSize.width) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }

  /// Coordinates a single smooth exit for hardware/system back, the in-player
  /// back button, desktop Escape, and deletion of the last queued video.
  Future<void> _leavePlayer() async {
    if (_leaving) return;
    _leaving = true;
    _hideControlsTimer?.cancel();
    _progressSyncTimer?.cancel();
    _hudHideTimer?.cancel();
    _resumeToastTimer?.cancel();
    _errorDelayTimer?.cancel();
    if (_playerReady) {
      try {
        await _player.pause();
      } catch (_) {}
    }
    if (!mounted) return;
    _reportFinalProgressBeforeExit();
    await _restorePlatformChrome(
      waitForPortrait: _orientationLocked && (_enteredPortrait ?? false),
    );
    if (!mounted) return;
    // Let updated progress badges/list layout settle behind the opaque route.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _syncProgressNow();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      SystemChannel.setAudioBecomingNoisyHandler(null);
    }
    _hideControlsTimer?.cancel();
    _progressSyncTimer?.cancel();
    _hudHideTimer?.cancel();
    _resumeToastTimer?.cancel();
    _errorDelayTimer?.cancel();
    // Fire-and-forget final progress report. Defer it to a microtask: desktop
    // reporting updates AppState synchronously, and notifying listeners while
    // this route is being unmounted triggers "widget tree was locked".
    final cur = _current;
    if (!_finalProgressReported &&
        cur != null &&
        _position.inSeconds >= 2) {
      _finalProgressReported = true;
      final report = (
        viewKey: cur.viewKey,
        pos: _position.inMilliseconds / 1000.0,
        dur: _duration.inMilliseconds / 1000.0,
        markViewed: _viewRecordedForCurrent,
      );
      final appState = _appState;
      Future<void>.microtask(() {
        appState.reportProgress(
          viewKey: report.viewKey,
          positionSec: report.pos,
          durationSec: report.dur,
          markViewed: report.markViewed,
        );
      });
    }
    for (final s in _subs) {
      s.cancel();
    }
    _focusNode.dispose();
    if (_playerReady) {
      _player.dispose();
    }
    if (!_platformChromeRestored) {
      unawaited(_restorePlatformChrome(waitForPortrait: false));
    }
    if (Platform.isWindows) {
      final appStateForPlayback = _appState;
      Future<void>.microtask(() {
        appStateForPlayback.unregisterPlaybackControls();
        appStateForPlayback.setPlaybackStatus(title: null, playing: false);
      });
    }
    super.dispose();
  }

  KeyEventResult _handleDesktopKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final step = shift ? 30 : _appState.seekStepSeconds;

    if (key == LogicalKeyboardKey.space) {
      _player.playOrPause();
      setState(() {
        _controlsVisible = true;
        _hudIcon = _playing ? Icons.pause_rounded : Icons.play_arrow_rounded;
        _hudText = _playing ? '暂停' : '播放';
        _hudProgress = null;
      });
      _scheduleHideControls();
      _scheduleHideHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowRight) {
      final maxMs = _duration.inMilliseconds > 0
          ? _duration.inMilliseconds
          : _position.inMilliseconds + step * 1000;
      final t = Duration(
        milliseconds: math.min(maxMs, _position.inMilliseconds + step * 1000),
      );
      _player.seek(t);
      setState(() {
        _hudIcon = Icons.fast_forward_rounded;
        _hudText = '+${step}s · ${fmtDurationFromDuration(t)}';
        _hudProgress = _duration.inMilliseconds > 0
            ? t.inMilliseconds / _duration.inMilliseconds
            : null;
      });
      _scheduleHideHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      final t = Duration(
        milliseconds: math.max(0, _position.inMilliseconds - step * 1000),
      );
      _player.seek(t);
      setState(() {
        _hudIcon = Icons.fast_rewind_rounded;
        _hudText = '-${step}s · ${fmtDurationFromDuration(t)}';
        _hudProgress = _duration.inMilliseconds > 0
            ? t.inMilliseconds / _duration.inMilliseconds
            : null;
      });
      _scheduleHideHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _adjustDesktopVolume(5);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.arrowDown) {
      _adjustDesktopVolume(-5);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyM) {
      _muted = !_muted;
      _player.setVolume(_muted ? 0 : _desktopVolume);
      setState(() {
        _hudIcon = _muted ? Icons.volume_off_rounded : Icons.volume_up_rounded;
        _hudText = _muted ? '已静音' : '音量 ${_desktopVolume.round()}%';
        _hudProgress = _muted ? 0 : _desktopVolume / 100.0;
      });
      _scheduleHideHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyF) {
      _toggleDesktopFullscreen();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.bracketRight) {
      final next = (_playbackRate + 0.25).clamp(0.5, 3.0);
      setState(() {
        _playbackRate = next;
        _hudIcon = Icons.speed_rounded;
        _hudText = '倍速 ${next}x';
        _hudProgress = null;
      });
      _player.setRate(next);
      _scheduleHideHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.bracketLeft) {
      final next = (_playbackRate - 0.25).clamp(0.5, 3.0);
      setState(() {
        _playbackRate = next;
        _hudIcon = Icons.speed_rounded;
        _hudText = '倍速 ${next}x';
        _hudProgress = null;
      });
      _player.setRate(next);
      _scheduleHideHud();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyN) {
      if (_index + 1 < _queue.length) _playIndex(_index + 1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.keyP) {
      if (_index > 0) _playIndex(_index - 1);
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.delete) {
      if (!_appState.readOnlyMode) _deleteCurrentVideo();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.question ||
        (shift && key == LogicalKeyboardKey.slash)) {
      _showShortcutsDialog();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.escape) {
      if (_desktopFullscreen) {
        _toggleDesktopFullscreen();
      } else {
        unawaited(_leavePlayer());
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _adjustDesktopVolume(double delta) {
    _muted = false;
    _desktopVolume = (_desktopVolume + delta).clamp(0, 100);
    _appState.setDesktopVolume(_desktopVolume);
    _player.setVolume(_desktopVolume);
    setState(() {
      _hudIcon = _desktopVolume <= 0
          ? Icons.volume_off_rounded
          : Icons.volume_up_rounded;
      _hudText = '音量 ${_desktopVolume.round()}%';
      _hudProgress = _desktopVolume / 100.0;
    });
    _scheduleHideHud();
  }

  // ---------- Controls visibility ----------
  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) {
      _scheduleHideControls();
    } else {
      _hideControlsTimer?.cancel();
    }
  }

  void _scheduleHideControls() {
    _hideControlsTimer?.cancel();
    _hideControlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _controlsVisible && _playing && !_seekingBySlider) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _scheduleHideHud({int ms = 750}) {
    _hudHideTimer?.cancel();
    _hudHideTimer = Timer(Duration(milliseconds: ms), () {
      if (mounted &&
          _gestureMode == _GestureMode.none &&
          !_longPressBoostActive) {
        setState(() {
          _hudText = null;
          _hudIcon = null;
          _hudProgress = null;
        });
      }
    });
  }

  // ---------- Gestures (unified scale handler avoids GestureArena fight) ----------
  void _onScaleStart(ScaleStartDetails details) {
    if (_locked) return;
    _gestureStartPos = details.localFocalPoint;
    if (details.pointerCount >= 2) {
      _gestureMode = _GestureMode.pinch;
      _zoomStartScale = _zoomScale;
      _zoomStartFocal = details.localFocalPoint;
      _zoomStartOffset = _zoomOffset;
    } else {
      _gestureMode = _GestureMode.none;
      _gestureStartBrightness = _currentBrightness;
      _gestureStartVolume = _currentVolume;
      _gestureStartSeekPos = _position;
      _gestureTargetSeekPos = _position;
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails details, Size size) {
    if (_locked) return;

    if (details.pointerCount >= 2 || _gestureMode == _GestureMode.pinch) {
      if (_gestureMode != _GestureMode.pinch) {
        _gestureMode = _GestureMode.pinch;
        _zoomStartScale = _zoomScale;
        _zoomStartFocal = details.localFocalPoint;
        _zoomStartOffset = _zoomOffset;
      }
      final nextScale = (_zoomStartScale * details.scale).clamp(1.0, 4.0);
      final delta = details.localFocalPoint - _zoomStartFocal;
      setState(() {
        _zoomScale = nextScale;
        _zoomOffset = nextScale <= 1.01
            ? Offset.zero
            : _zoomStartOffset + delta;
      });
      return;
    }

    final dx = details.localFocalPoint.dx - _gestureStartPos.dx;
    final dy = details.localFocalPoint.dy - _gestureStartPos.dy;

    if (_gestureMode == _GestureMode.none) {
      if (dx.abs() < 12 && dy.abs() < 12) return;
      if (dx.abs() > dy.abs() * 1.2) {
        _gestureMode = _GestureMode.seek;
      } else if (_gestureStartPos.dx < size.width / 2) {
        _gestureMode = _GestureMode.brightness;
      } else {
        _gestureMode = _GestureMode.volume;
      }
    }

    if (_gestureMode == _GestureMode.brightness) {
      final delta = -dy / (size.height * 0.72);
      final next = (_gestureStartBrightness + delta).clamp(0.01, 1.0);
      _currentBrightness = next;
      SystemChannel.setBrightness(next);
      setState(() {
        _hudIcon = Icons.brightness_6_rounded;
        _hudText = '亮度 ${(next * 100).round()}%';
        _hudProgress = next;
      });
    } else if (_gestureMode == _GestureMode.volume) {
      final delta = -dy / (size.height * 0.72);
      final next = (_gestureStartVolume + delta).clamp(0.0, 1.0);
      _currentVolume = next;
      SystemChannel.setVolume(next);
      setState(() {
        _hudIcon = next <= 0.01
            ? Icons.volume_off_rounded
            : (next < 0.5
                  ? Icons.volume_down_rounded
                  : Icons.volume_up_rounded);
        _hudText = '音量 ${(next * 100).round()}%';
        _hudProgress = next;
      });
    } else if (_gestureMode == _GestureMode.seek &&
        _duration.inMilliseconds > 0) {
      // Full width swipe ~ 120 seconds (capped nicely to video duration)
      final spanSec = math.min(
        180.0,
        math.max(30.0, _duration.inSeconds * 0.25),
      );
      final offsetSec = (dx / size.width) * spanSec;
      final targetMs =
          (_gestureStartSeekPos.inMilliseconds + (offsetSec * 1000).round())
              .clamp(0, _duration.inMilliseconds);
      _gestureTargetSeekPos = Duration(milliseconds: targetMs);
      final diffSec = ((targetMs - _gestureStartSeekPos.inMilliseconds) / 1000)
          .round();
      final sign = diffSec >= 0 ? '+' : '';
      setState(() {
        _hudIcon = diffSec >= 0
            ? Icons.fast_forward_rounded
            : Icons.fast_rewind_rounded;
        _hudText =
            '${fmtDurationFromDuration(_gestureTargetSeekPos)}  ($sign${diffSec}s)';
        _hudProgress = targetMs / _duration.inMilliseconds;
      });
    }
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (_locked) return;
    if (_gestureMode == _GestureMode.seek) {
      _player.seek(_gestureTargetSeekPos);
    }
    _gestureMode = _GestureMode.none;
    _scheduleHideHud();
  }

  void _onDoubleTapDown(TapDownDetails details) {
    _lastDoubleTapPos = details.localPosition;
  }

  void _onDoubleTap(Size size) {
    if (_locked) return;
    final pos = _lastDoubleTapPos ?? Offset(size.width / 2, size.height / 2);
    final step = context.read<AppState>().seekStepSeconds;
    if (pos.dx < size.width * 0.34) {
      final target = Duration(
        milliseconds: math.max(0, _position.inMilliseconds - step * 1000),
      );
      _player.seek(target);
      setState(() {
        _hudIcon = seekRewindIconForStep(step);
        _hudText = '快退 ${step}s';
        _hudProgress = null;
      });
      _scheduleHideHud();
    } else if (pos.dx > size.width * 0.66) {
      final maxMs = _duration.inMilliseconds > 0
          ? _duration.inMilliseconds
          : _position.inMilliseconds + step * 1000;
      final target = Duration(
        milliseconds: math.min(maxMs, _position.inMilliseconds + step * 1000),
      );
      _player.seek(target);
      setState(() {
        _hudIcon = seekForwardIconForStep(step);
        _hudText = '快进 ${step}s';
        _hudProgress = null;
      });
      _scheduleHideHud();
    } else {
      _player.playOrPause();
      setState(() {
        _hudIcon = _playing ? Icons.pause_rounded : Icons.play_arrow_rounded;
        _hudText = _playing ? '暂停' : '播放';
        _hudProgress = null;
      });
      _scheduleHideHud();
    }
  }

  void _onLongPressStart(LongPressStartDetails _) {
    if (_locked) return;
    final boost = context.read<AppState>().longPressSpeed;
    _rateBeforeLongPress = _playbackRate;
    _longPressBoostActive = true;
    _player.setRate(boost);
    setState(() {
      _hudIcon = Icons.speed_rounded;
      _hudText = '${boost.toStringAsFixed(1)}x 倍速中';
      _hudProgress = null;
    });
  }

  void _onLongPressEnd(LongPressEndDetails _) {
    if (!_longPressBoostActive) return;
    _longPressBoostActive = false;
    _player.setRate(_rateBeforeLongPress);
    setState(() {
      _hudText = null;
      _hudIcon = null;
    });
  }

  // ---------- Actions ----------
  void _cycleFitMode() {
    setState(() {
      _zoomScale = 1.0;
      _zoomOffset = Offset.zero;
      _fitMode = _FitMode.values[(_fitMode.index + 1) % _FitMode.values.length];
    });
    _appState.setPlayerFitModeIndex(_fitMode.index);
    final label = switch (_fitMode) {
      _FitMode.contain => '画面：适应',
      _FitMode.cover => '画面：铺满',
      _FitMode.fill => '画面：拉伸',
    };
    setState(() {
      _hudIcon = Icons.aspect_ratio_rounded;
      _hudText = label;
      _hudProgress = null;
    });
    _scheduleHideHud();
  }

  BoxFit get _boxFit => switch (_fitMode) {
    _FitMode.contain => BoxFit.contain,
    _FitMode.cover => BoxFit.cover,
    _FitMode.fill => BoxFit.fill,
  };

  Future<void> _pickSpeed() async {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0];
    final chosen = await showModalBottomSheet<double>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(14),
              child: Text(
                '播放倍速',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
            const Divider(),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: speeds.map((s) {
                final sel = (_playbackRate - s).abs() < 0.01;
                return ChoiceChip(
                  label: Text('${s}x'),
                  selected: sel,
                  onSelected: (_) => Navigator.of(ctx).pop(s),
                );
              }).toList(),
            ),
            const SizedBox(height: 18),
          ],
        ),
      ),
    );
    if (chosen != null) {
      setState(() => _playbackRate = chosen);
      await _player.setRate(chosen);
    }
  }

  Future<void> _pickTracks() async {
    final tracks = _player.state.tracks;
    final active = _player.state.track;
    final audioList = tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    final subList = tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();

    String trackLabel(String id, String? title, String? lang, String fallback) {
      final parts = <String>[];
      if (title != null && title.trim().isNotEmpty) parts.add(title.trim());
      if (lang != null && lang.trim().isNotEmpty) parts.add(lang.trim().toUpperCase());
      if (parts.isEmpty) return '$fallback #$id';
      return parts.join(' · ');
    }

    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '音轨与字幕',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              const Text(
                '音轨',
                style: TextStyle(
                  color: AppColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              if (audioList.isEmpty)
                const Text(
                  '仅检测到默认音轨',
                  style: TextStyle(color: AppColors.muted, fontSize: 12.5),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final a in audioList)
                      ChoiceChip(
                        label: Text(trackLabel(a.id, a.title, a.language, '音轨')),
                        selected: active.audio.id == a.id,
                        onSelected: (_) {
                          _player.setAudioTrack(a);
                          Navigator.of(ctx).pop();
                        },
                      ),
                  ],
                ),
              const SizedBox(height: 16),
              const Text(
                '字幕',
                style: TextStyle(
                  color: AppColors.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              if (subList.isEmpty)
                const Text(
                  '未检测到内封字幕轨',
                  style: TextStyle(color: AppColors.muted, fontSize: 12.5),
                )
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('关闭字幕'),
                      selected: active.subtitle.id == 'no',
                      onSelected: (_) {
                        _player.setSubtitleTrack(SubtitleTrack.no());
                        Navigator.of(ctx).pop();
                      },
                    ),
                    for (final s in subList)
                      ChoiceChip(
                        label: Text(trackLabel(s.id, s.title, s.language, '字幕')),
                        selected: active.subtitle.id == s.id,
                        onSelected: (_) {
                          _player.setSubtitleTrack(s);
                          Navigator.of(ctx).pop();
                        },
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showShortcutsDialog() {
    const rows = [
      ('Space', '播放 / 暂停'),
      ('← / →', '快退 / 快进（Shift 加大至 30s）'),
      ('↑ / ↓ / 滚轮', '调节音量'),
      ('M', '静音切换'),
      ('[ / ]', '降低 / 提高播放倍速'),
      ('F', '全屏切换'),
      ('N / P', '下一集 / 上一集'),
      ('Delete', '删除当前视频'),
      ('Esc', '退出全屏 / 返回'),
    ];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('播放器快捷键'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final r in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 112,
                      child: Text(
                        r.$1,
                        style: const TextStyle(
                          color: AppColors.accent,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(r.$2, style: const TextStyle(fontSize: 12.5)),
                    ),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  Future<void> _showStreamInfo() async {
    final cur = _current;
    if (cur == null) return;
    String? propVCodecName;
    String? propVFormat;
    String? propVCodec;
    String? propACodecName;
    String? propACodec;
    String hwdec = '';
    String cacheSpeed = '';
    final plat = _player.platform;
    if (plat is NativePlayer) {
      Future<String?> safeGet(String key) async {
        try {
          return await plat.getProperty(key);
        } catch (_) {
          return null;
        }
      }

      propVCodecName = await safeGet('video-codec-name');
      propVFormat = await safeGet('video-format');
      propVCodec = await safeGet('video-codec');
      propACodecName = await safeGet('audio-codec-name');
      propACodec = await safeGet('audio-codec');
      hwdec = await safeGet('hwdec-current') ?? '';
      final rawSpeed = await safeGet('cache-speed') ?? '';
      final bytesPerSec = double.tryParse(rawSpeed) ?? 0;
      if (bytesPerSec > 0) cacheSpeed = '${fmtSize(bytesPerSec)}/s';
    }

    final vcodec = resolveCodecLabel([
      propVCodecName,
      propVFormat,
      _player.state.track.video.codec,
      ..._player.state.tracks.video.map((t) => t.codec),
      _cachedVideoCodec,
      propVCodec,
    ]);
    final acodec = resolveCodecLabel([
      propACodecName,
      _player.state.track.audio.codec,
      ..._player.state.tracks.audio.map((t) => t.codec),
      _cachedAudioCodec,
      propACodec,
    ], fallback: '无 / 未知');

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('实时流信息'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _infoRow('文件名', cur.name),
            _infoRow('体积', fmtSize(cur.size)),
            _infoRow(
              '分辨率',
              (_videoWidth > 0 && _videoHeight > 0)
                  ? '${_videoWidth}x$_videoHeight'
                  : '探测中',
            ),
            _infoRow('视频编码', vcodec),
            _infoRow('音频编码', acodec),
            _infoRow(
              '解码模式',
              (hwdec.isNotEmpty && hwdec != 'no')
                  ? '硬解 ($hwdec)'
                  : '软解 (FFmpeg)',
            ),
            if (cacheSpeed.isNotEmpty) _infoRow('实时网速', cacheSpeed),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              k,
              style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
            ),
          ),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 12.5))),
        ],
      ),
    );
  }

  Future<void> _openExternalPlayer() async {
    final cur = _current;
    final state = context.read<AppState>();
    final api = state.api;
    if (cur == null || api == null) return;
    await _syncProgressNow();
    await _player.pause();
    final target = state.isDesktopHost
        ? state.resolveLocalPath(cur.viewKey)
        : api.externalMediaUrl(cur.viewKey);
    final ok = await SystemChannel.openExternal(
      target,
      guessVideoMimeType(cur.name),
    );
    if (!ok && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('未找到可用的外部视频播放器')));
    }
  }

  Future<void> _deleteCurrentVideo() async {
    final cur = _current;
    if (cur == null) return;
    await _player.pause();
    if (!mounted) return;
    final res = await showDeleteConfirmDialog(
      context,
      title: '边看边删 · 删除当前视频',
      targetName: cur.name,
      pathText: cur.viewKey,
      sizeBytes: cur.size,
    );
    if (!res.confirmed || !mounted) return;

    // Release file handle before asking Windows PC to recycle/delete it
    await _player.stop();
    await Future.delayed(const Duration(milliseconds: 220));
    if (!mounted) return;

    try {
      await context.read<AppState>().deleteMediaOrDir(
        cur.viewKey,
        permanent: res.permanent,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            res.permanent ? '已彻底删除：${cur.name}' : '已移入 PC 回收站：${cur.name}',
          ),
        ),
      );
      setState(() {
        _queue.removeAt(_index);
      });
      if (_queue.isEmpty) {
        await _leavePlayer();
      } else {
        if (_index >= _queue.length) _index = _queue.length - 1;
        await _openCurrent(recreateAndroidPlayer: Platform.isAndroid);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('删除失败：$e')));
      await _openCurrent(recreateAndroidPlayer: Platform.isAndroid);
    }
  }

  // ---------- Build ----------
  @override
  Widget build(BuildContext context) {
    if (!_playerReady) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: CircularProgressIndicator(
            color: AppColors.accent,
            strokeWidth: 3,
          ),
        ),
      );
    }
    final state = context.watch<AppState>();
    final cur = _current;
    final durSec = math.max(1.0, _duration.inMilliseconds / 1000.0);
    final resLabel = (_videoWidth > 0 && _videoHeight > 0)
        ? '${_videoHeight >= 2160 ? "4K" : "${math.min(_videoWidth, _videoHeight)}P"}${_hwdecLabel.isNotEmpty ? " $_hwdecLabel" : ""}'
        : _hwdecLabel;
    final isLandscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;

    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_leavePlayer());
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleDesktopKey,
        child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: Colors.black,
        endDrawer: _buildEpisodeDrawer(state),
        body: LayoutBuilder(
          builder: (context, constraints) {
            final size = Size(constraints.maxWidth, constraints.maxHeight);
            return Listener(
              onPointerSignal: (event) {
                if (Platform.isWindows && event is PointerScrollEvent) {
                  _adjustDesktopVolume(event.scrollDelta.dy < 0 ? 5 : -5);
                }
              },
              child: MouseRegion(
                cursor: (Platform.isWindows && !_controlsVisible && _playing)
                    ? SystemMouseCursors.none
                    : SystemMouseCursors.basic,
                onHover: (_) {
                  if (Platform.isWindows && !_controlsVisible) {
                    setState(() => _controlsVisible = true);
                  }
                  if (Platform.isWindows) _scheduleHideControls();
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 1. Video surface with pinch zoom/pan transform
                    Transform(
                      alignment: Alignment.center,
                      transform: Matrix4.identity()
                        ..translateByDouble(
                          _zoomOffset.dx,
                          _zoomOffset.dy,
                          0,
                          1,
                        )
                        ..scaleByDouble(_zoomScale, _zoomScale, 1, 1),
                      child: Video(
                        key: ValueKey(_playerGen),
                        controller: _controller,
                        fit: _boxFit,
                        fill: Colors.black,
                        controls: NoVideoControls,
                        wakelock: true,
                      ),
                    ),

                    // 2. Gesture capture layer
                    GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: _toggleControls,
                      onDoubleTapDown: _onDoubleTapDown,
                      onDoubleTap: () => _onDoubleTap(size),
                      onLongPressStart: _onLongPressStart,
                      onLongPressEnd: _onLongPressEnd,
                      onScaleStart: _onScaleStart,
                      onScaleUpdate: (d) => _onScaleUpdate(d, size),
                      onScaleEnd: _onScaleEnd,
                    ),

                    // 3. Buffering indicator
                    if (_buffering && _errorMsg == null)
                      const Center(
                        child: CircularProgressIndicator(
                          color: AppColors.accent,
                          strokeWidth: 3,
                        ),
                      ),

                    // 4. Error panel with external player fallback
                    if (_errorMsg != null)
                      Center(
                        child: Container(
                          margin: const EdgeInsets.all(28),
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            color: AppColors.panel.withValues(alpha: 0.94),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.error_outline_rounded,
                                color: AppColors.amber,
                                size: 36,
                              ),
                              const SizedBox(height: 10),
                              const Text(
                                '播放遇到问题',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _errorMsg!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: AppColors.muted,
                                  fontSize: 12,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  OutlinedButton(
                                    onPressed: () => _openCurrent(
                                      recreateAndroidPlayer: Platform.isAndroid,
                                    ),
                                    child: const Text('重试'),
                                  ),
                                  const SizedBox(width: 10),
                                  FilledButton(
                                    onPressed: _openExternalPlayer,
                                    child: const Text('外部播放器打开'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),

                    // 5. Center HUD overlay (brightness / volume / seek / boost)
                    if (_hudText != null)
                      Center(
                        child: IgnorePointer(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (_hudIcon != null)
                                  Icon(_hudIcon, color: Colors.white, size: 28),
                                const SizedBox(height: 6),
                                Text(
                                  _hudText!,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (_hudProgress != null) ...[
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    width: 130,
                                    child: LinearProgressIndicator(
                                      value: _hudProgress!.clamp(0.0, 1.0),
                                      minHeight: 4,
                                      backgroundColor: Colors.white24,
                                      color: AppColors.accent,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),

                    // 6. Resume from start quick chip
                    if (_showResumeToast)
                      Positioned(
                        left: 16,
                        bottom: _controlsVisible ? 112 : 30,
                        child: Material(
                          color: Colors.black.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(999),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () {
                              _player.seek(Duration.zero);
                              setState(() => _showResumeToast = false);
                            },
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              child: Text(
                                '↻ 从头播放',
                                style: TextStyle(
                                  color: AppColors.green,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    // 7. Touch lock button (mobile only; desktop mouse never needs touch lock)
                    if (!Platform.isWindows && (_controlsVisible || _locked))
                      Positioned(
                        left: 14,
                        top: size.height / 2 - 22,
                        child: SafeArea(
                          child: IconButton(
                            style: IconButton.styleFrom(
                              backgroundColor: Colors.black.withValues(
                                alpha: 0.55,
                              ),
                              foregroundColor: _locked
                                  ? AppColors.green
                                  : Colors.white,
                            ),
                            icon: Icon(
                              _locked
                                  ? Icons.lock_rounded
                                  : Icons.lock_open_rounded,
                            ),
                            onPressed: () {
                              setState(() {
                                _locked = !_locked;
                                if (_locked) _controlsVisible = false;
                              });
                            },
                          ),
                        ),
                      ),

                    // 8. Top & Bottom control bars (hidden when locked)
                    if (_controlsVisible && !_locked && cur != null) ...[
                      // Top bar
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.black.withValues(alpha: 0.82),
                                Colors.transparent,
                              ],
                            ),
                          ),
                          child: SafeArea(
                            bottom: false,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 4,
                              ),
                              child: Row(
                                children: [
                                  IconButton(
                                    icon: const Icon(
                                      Icons.arrow_back_rounded,
                                      color: Colors.white,
                                    ),
                                    onPressed: () =>
                                        unawaited(_leavePlayer()),
                                  ),
                                  Expanded(
                                    child: Text(
                                      cur.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  if (resLabel.isNotEmpty)
                                    Container(
                                      margin: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.accent.withValues(
                                          alpha: 0.3,
                                        ),
                                        borderRadius: BorderRadius.circular(5),
                                        border: Border.all(
                                          color: AppColors.accent.withValues(
                                            alpha: 0.6,
                                          ),
                                        ),
                                      ),
                                      child: Text(
                                        resLabel,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ),
                                  if (!state.readOnlyMode)
                                    IconButton(
                                      tooltip: '删除当前视频',
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        color: Color(0xFFFCA5A5),
                                      ),
                                      onPressed: _deleteCurrentVideo,
                                    ),
                                  IconButton(
                                    tooltip: '选集 (${_queue.length})',
                                    icon: const Icon(
                                      Icons.playlist_play_rounded,
                                      color: Colors.white,
                                    ),
                                    onPressed: () => _scaffoldKey.currentState
                                        ?.openEndDrawer(),
                                  ),
                                  PopupMenuButton<String>(
                                    icon: const Icon(
                                      Icons.more_vert_rounded,
                                      color: Colors.white,
                                    ),
                                    onSelected: (v) {
                                      switch (v) {
                                        case 'tracks':
                                          _pickTracks();
                                          break;
                                        case 'info':
                                          _showStreamInfo();
                                          break;
                                        case 'shortcuts':
                                          _showShortcutsDialog();
                                          break;
                                        case 'ext':
                                          _openExternalPlayer();
                                          break;
                                        case 'fav':
                                          state.toggleFavorite(
                                            'files',
                                            cur.viewKey,
                                          );
                                          break;
                                        case 'later':
                                          state.toggleFavorite(
                                            'watch_later',
                                            cur.viewKey,
                                          );
                                          break;
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      const PopupMenuItem(
                                        value: 'tracks',
                                        child: Text('音轨与字幕'),
                                      ),
                                      const PopupMenuItem(
                                        value: 'info',
                                        child: Text('查看实时流信息'),
                                      ),
                                      if (Platform.isWindows)
                                        const PopupMenuItem(
                                          value: 'shortcuts',
                                          child: Text('快捷键说明 (?)'),
                                        ),
                                      const PopupMenuItem(
                                        value: 'ext',
                                        child: Text('用外部播放器打开'),
                                      ),
                                      PopupMenuItem(
                                        value: 'fav',
                                        child: Text(
                                          state.isFavoriteFile(cur.viewKey)
                                              ? '取消收藏'
                                              : '收藏此视频',
                                        ),
                                      ),
                                      PopupMenuItem(
                                        value: 'later',
                                        child: Text(
                                          state.isWatchLater(cur.viewKey)
                                              ? '移出稍后再看'
                                              : '加入稍后再看',
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Bottom bar
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        child: Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [
                                Colors.black.withValues(alpha: 0.85),
                                Colors.transparent,
                              ],
                            ),
                          ),
                          child: SafeArea(
                            top: false,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // Progress slider row
                                  Row(
                                    children: [
                                      Text(
                                        fmtDuration(_sliderValueSec),
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                      Expanded(
                                        child: SliderTheme(
                                          data: SliderTheme.of(context).copyWith(
                                            trackHeight: 3,
                                            thumbShape:
                                                const RoundSliderThumbShape(
                                                  enabledThumbRadius: 6,
                                                ),
                                            overlayShape:
                                                const RoundSliderOverlayShape(
                                                  overlayRadius: 12,
                                                ),
                                          ),
                                          child: Slider(
                                            value: _sliderValueSec.clamp(
                                              0.0,
                                              durSec,
                                            ),
                                            max: durSec,
                                            activeColor: AppColors.accent,
                                            inactiveColor: Colors.white30,
                                            onChangeStart: (_) {
                                              _seekingBySlider = true;
                                              _hideControlsTimer?.cancel();
                                            },
                                            onChanged: (v) {
                                              setState(
                                                () => _sliderValueSec = v,
                                              );
                                            },
                                            onChangeEnd: (v) {
                                              _seekingBySlider = false;
                                              _player.seek(
                                                Duration(
                                                  milliseconds: (v * 1000)
                                                      .round(),
                                                ),
                                              );
                                              _scheduleHideControls();
                                            },
                                          ),
                                        ),
                                      ),
                                      Text(
                                        fmtDurationFromDuration(_duration),
                                        style: const TextStyle(
                                          color: Colors.white70,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ],
                                  ),
                                  // Controls row
                                  Row(
                                    children: [
                                      IconButton(
                                        tooltip: '上一集',
                                        icon: Icon(
                                          Icons.skip_previous_rounded,
                                          color: _index > 0
                                              ? Colors.white
                                              : Colors.white30,
                                        ),
                                        onPressed: _index > 0
                                            ? () => _playIndex(_index - 1)
                                            : null,
                                      ),
                                      IconButton(
                                        tooltip: _playing ? '暂停' : '播放',
                                        iconSize: 32,
                                        icon: Icon(
                                          _playing
                                              ? Icons.pause_rounded
                                              : Icons.play_arrow_rounded,
                                          color: Colors.white,
                                        ),
                                        onPressed: () {
                                          _player.playOrPause();
                                          _scheduleHideControls();
                                        },
                                      ),
                                      IconButton(
                                        tooltip: '下一集',
                                        icon: Icon(
                                          Icons.skip_next_rounded,
                                          color: _index + 1 < _queue.length
                                              ? Colors.white
                                              : Colors.white30,
                                        ),
                                        onPressed: _index + 1 < _queue.length
                                            ? () => _playIndex(_index + 1)
                                            : null,
                                      ),
                                      const Spacer(),
                                      TextButton(
                                        onPressed: _pickSpeed,
                                        child: Text(
                                          '${_playbackRate}x',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: _cycleFitMode,
                                        child: Text(
                                          switch (_fitMode) {
                                            _FitMode.contain => '适应',
                                            _FitMode.cover => '铺满',
                                            _FitMode.fill => '拉伸',
                                          },
                                          style: const TextStyle(
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        tooltip: Platform.isWindows
                                            ? '全屏 (F)'
                                            : '旋转屏幕',
                                        icon: Icon(
                                          Platform.isWindows
                                              ? (_desktopFullscreen
                                                    ? Icons
                                                          .fullscreen_exit_rounded
                                                    : Icons.fullscreen_rounded)
                                              : (isLandscape
                                                    ? Icons
                                                          .screen_lock_landscape_rounded
                                                    : Icons
                                                          .screen_rotation_rounded),
                                          color: Colors.white,
                                        ),
                                        onPressed: _toggleOrientation,
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        ),
        ),
      ),
    );
  }

  Widget _buildEpisodeDrawer(AppState state) {
    return Drawer(
      width: 300,
      backgroundColor: AppColors.panel,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
              child: Row(
                children: [
                  Text(
                    '选集 (${_index + 1}/${_queue.length})',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: _queue.length,
                itemBuilder: (ctx, i) {
                  final f = _queue[i];
                  final active = i == _index;
                  final v = state.viewFor(f.viewKey);
                  return InkWell(
                    onTap: () {
                      Navigator.of(context).pop();
                      _playIndex(i);
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      color: active
                          ? AppColors.accent.withValues(alpha: 0.16)
                          : Colors.transparent,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 82,
                            height: 48,
                            child: BlurCoverImage(
                              relPath: f.viewKey,
                              thumbWidth: 240,
                              allowBlur: state.blurCovers,
                              allowPeekOnLongPress: false,
                              fallbackIcon: Icons.movie_outlined,
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  f.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: active
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                    color: active
                                        ? AppColors.accent
                                        : AppColors.text,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Row(
                                  children: [
                                    Text(
                                      '${f.ext} · ${fmtSize(f.size)}',
                                      style: const TextStyle(
                                        color: AppColors.muted,
                                        fontSize: 11,
                                      ),
                                    ),
                                    if (v != null && v.hasViewed) ...[
                                      const SizedBox(width: 6),
                                      const Text(
                                        '✓ 已看',
                                        style: TextStyle(
                                          color: AppColors.viewedText,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
