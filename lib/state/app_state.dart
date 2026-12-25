import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/catalog_models.dart';
import '../models/server_profile.dart';
import '../server/embedded_lan_server.dart';
import '../server/local_library_scanner.dart';
import '../server/local_media_store.dart';
import '../server/local_thumb_service.dart';
import '../services/api_client.dart';
import '../services/private_cache_manager.dart';
import '../services/system_channel.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';

/// Resolves the desktop media root in priority order:
/// explicit CLI override, saved UI preference, then launcher default.
///
/// Missing or blank paths are skipped so deleting/moving a previously selected
/// library cannot strand the app on a nonexistent directory.
String? pickExistingMediaRoot({
  String? overrideRoot,
  String? savedRoot,
  String? envRoot,
  required bool Function(String path) exists,
}) {
  for (final candidate in [overrideRoot, savedRoot, envRoot]) {
    if (candidate != null &&
        candidate.trim().isNotEmpty &&
        exists(candidate)) {
      return candidate;
    }
  }
  return null;
}

/// Returns true if a filesystem watch event inside [mediaRoot] should be
/// ignored (internal tool/metadata folders or temporary partial files).
///
/// Only segments *relative* to [mediaRoot] are inspected so a parent folder
/// outside the library (for example `F:\AV\av_pocket_e2e_test\fixture_media`)
/// never suppresses events inside the library itself.
bool shouldIgnoreWatchedPath(String mediaRoot, String eventPath) {
  final normRoot =
      mediaRoot.replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();
  final normEvent = eventPath.replaceAll('\\', '/').toLowerCase();

  String rel;
  if (normRoot.isNotEmpty && normEvent == normRoot) {
    return true;
  } else if (normRoot.isNotEmpty && normEvent.startsWith('$normRoot/')) {
    rel = normEvent.substring(normRoot.length + 1);
  } else {
    rel = normEvent;
  }

  if (rel.endsWith('.tmp') || rel.endsWith('.part')) return true;

  const ignoredSegments = {
    '_工具',
    '.git',
    'av_pocket',
    '\$recycle.bin',
    'system volume information',
    'node_modules',
    '__pycache__',
  };
  for (final seg in rel.split('/')) {
    if (seg.isEmpty) continue;
    if (seg.startsWith('.') || ignoredSegments.contains(seg)) {
      return true;
    }
  }
  return false;
}

class AppState extends ChangeNotifier {
  static const _kProfiles = 'avp.profiles';
  static const _kActiveProfileId = 'avp.active_profile_id';
  static const _kBlurCovers = 'avp.blur_covers';
  static const _kReadOnly = 'avp.read_only';
  static const _kHomeTwoCols = 'avp.home_two_cols';
  static const _kDetailGrid = 'avp.detail_grid';
  static const _kDesktopCardExtent = 'avp.desktop_card_extent';
  static const _kSeekStep = 'avp.seek_step';
  static const _kLongPressSpeed = 'avp.long_press_speed';
  static const _kAutoPlayNext = 'avp.auto_play_next';
  static const _kAutoLandscapePlayback = 'avp.auto_landscape_playback';
  static const _kActiveGroup = 'avp.active_group';
  static const _kSortMode = 'avp.sort_mode';
  static const _kEtagPrefix = 'avp.etag.';
  static const _kMediaRoot = 'avp.desktop.media_root';
  static const _kLanPort = 'avp.desktop.lan_port';
  static const _kLanEnabled = 'avp.desktop.lan_enabled';
  static const _kSelectedLanIp = 'avp.desktop.selected_lan_ip';
  static const _kCloseToTray = 'avp.desktop.close_to_tray';
  static const _kTrayHintShown = 'avp.desktop.tray_hint_shown';
  static const _kPrivacyScreenProtect = 'avp.privacy_screen_protect';
  static const _kDesktopVolume = 'avp.desktop.volume';
  static const _kPlayerFitMode = 'avp.player.fit_mode';

  SharedPreferences? _prefs;
  bool initialized = false;

  bool get isDesktopHost => Platform.isWindows;

  // Windows embedded host state
  String mediaRoot = '';
  int lanPort = EmbeddedLanServer.defaultHttpPort;
  int lanUdpPort = EmbeddedLanServer.defaultUdpPort;
  bool lanServerEnabled = true;
  bool isScanning = false;
  List<String> lanIps = [];
  String _selectedLanIp = '';
  LocalMediaStore? _localStore;
  LocalThumbService? _thumbService;
  EmbeddedLanServer? _lanServer;
  StreamSubscription<FileSystemEvent>? _dirWatchSub;
  Timer? _dirWatchDebounce;
  DateTime _suppressWatchUntil = DateTime.fromMillisecondsSinceEpoch(0);

  // Android live SSE sync
  HttpClient? _sseClient;
  StreamSubscription<String>? _sseSub;
  Timer? _sseReconnectTimer;
  int _sseRetrySec = 3;
  bool _sseRunning = false;

  bool get isLanServerRunning => _lanServer?.isRunning == true;
  bool? get ffmpegAvailable => _thumbService?.ffmpegAvailable;
  String get primaryLanIp {
    if (_selectedLanIp.isNotEmpty && lanIps.contains(_selectedLanIp)) {
      return _selectedLanIp;
    }
    return lanIps.isNotEmpty ? lanIps.first : '127.0.0.1';
  }

  String get pairingPin => _localStore?.pin ?? '';
  String get serverId => _localStore?.serverId ?? '';
  bool get hasLocalApk =>
      _localStore != null && File(_localStore!.apkPath).existsSync();
  String get localApkPath => _localStore?.apkPath ?? '';
  List<PairedDeviceInfo> get pairedDevices =>
      _localStore?.listDevices() ?? const [];

  // Connection & profiles (Android client + internal localhost client on Windows)
  List<ServerProfile> profiles = [];
  ServerProfile? activeProfile;
  ApiClient? _api;
  ApiClient? get api => _api;

  // Catalog & sync state
  CatalogData? catalog;
  Map<String, ViewRecord> views = {};
  FavoritesState favorites = const FavoritesState();
  bool isLoading = false;
  bool isOnline = false;
  bool authExpired = false;
  String? lastError;

  // UI preferences
  bool blurCovers = true;
  bool readOnlyMode = false;
  bool homeTwoColumns = true;
  bool detailGridMode = true;
  double desktopCardExtent = 240; // 180 compact, 240 standard, 320 large
  int seekStepSeconds = 10;
  double longPressSpeed = 2.0;
  bool autoPlayNext = true;
  /// Phone only: automatically switch to landscape for landscape-shaped
  /// videos. Off by default so playback keeps the device's current direction.
  bool autoLandscapePlayback = false;
  bool privacyScreenProtect = false;
  double desktopVolume = 100.0;
  int playerFitModeIndex = 0;
  String activeGroup = 'all';
  String sortMode = 'size';
  String activeBranchFilter = '';

  // Private cache stats
  int cacheSizeBytes = 0;

  // Desktop tray integration
  bool closeToTray = true;
  bool trayHintShown = false;
  String? playbackTitle;
  bool playbackPlaying = false;
  void Function()? _playbackToggleHandler;
  void Function()? _playbackStopHandler;
  bool _shuttingDown = false;

  bool get hasActivePlayback => playbackTitle != null;

  // ---------- Init & Persistence ----------
  Future<void> init({String? initialMediaRoot, int? initialLanPort}) async {
    _prefs = await SharedPreferences.getInstance();
    blurCovers = _prefs?.getBool(_kBlurCovers) ?? true;
    readOnlyMode = _prefs?.getBool(_kReadOnly) ?? false;
    homeTwoColumns = _prefs?.getBool(_kHomeTwoCols) ?? true;
    detailGridMode = _prefs?.getBool(_kDetailGrid) ?? true;
    desktopCardExtent = _prefs?.getDouble(_kDesktopCardExtent) ?? 240;
    seekStepSeconds = _prefs?.getInt(_kSeekStep) ?? 10;
    longPressSpeed = _prefs?.getDouble(_kLongPressSpeed) ?? 2.0;
    autoPlayNext = _prefs?.getBool(_kAutoPlayNext) ?? true;
    autoLandscapePlayback =
        _prefs?.getBool(_kAutoLandscapePlayback) ?? false;
    privacyScreenProtect = _prefs?.getBool(_kPrivacyScreenProtect) ?? false;
    desktopVolume = (_prefs?.getDouble(_kDesktopVolume) ?? 100.0).clamp(0, 100);
    playerFitModeIndex = (_prefs?.getInt(_kPlayerFitMode) ?? 0).clamp(0, 2);
    activeGroup = _prefs?.getString(_kActiveGroup) ?? 'all';
    sortMode = _prefs?.getString(_kSortMode) ?? 'size';
    lanPort = _prefs?.getInt(_kLanPort) ?? EmbeddedLanServer.defaultHttpPort;
    if (initialLanPort != null) {
      lanPort = initialLanPort;
      lanUdpPort = initialLanPort + 1;
    } else if (lanPort != EmbeddedLanServer.defaultHttpPort) {
      lanUdpPort = lanPort + 1;
    }
    lanServerEnabled = _prefs?.getBool(_kLanEnabled) ?? true;
    _selectedLanIp = _prefs?.getString(_kSelectedLanIp) ?? '';
    closeToTray = _prefs?.getBool(_kCloseToTray) ?? true;
    trayHintShown = _prefs?.getBool(_kTrayHintShown) ?? false;

    if (isDesktopHost) {
      await _initDesktopHost(initialMediaRoot: initialMediaRoot);
      initialized = true;
      notifyListeners();
      return;
    }

    if (Platform.isAndroid && privacyScreenProtect) {
      unawaited(SystemChannel.setPrivacyScreen(true));
    }

    // Android remote client init
    final rawProfiles = _prefs?.getString(_kProfiles);
    if (rawProfiles != null && rawProfiles.isNotEmpty) {
      try {
        final list = jsonDecode(rawProfiles) as List;
        profiles = list
            .whereType<Map>()
            .map((e) => ServerProfile.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      } catch (_) {}
    }

    final activeId = _prefs?.getString(_kActiveProfileId);
    if (profiles.isNotEmpty) {
      activeProfile = profiles.firstWhere(
        (p) => p.id == activeId,
        orElse: () => profiles.first,
      );
      _api = ApiClient(activeProfile!);
    }

    initialized = true;
    notifyListeners();

    await PrivateCacheManager.ensureCacheDir();
    refreshCacheSize();

    if (_api != null) {
      final cached = await _api!.loadCachedCatalog();
      if (cached != null) {
        catalog = cached;
        notifyListeners();
      }
      await refreshAll();
    }
  }

  String _detectDefaultMediaRoot({String? overrideRoot}) {
    final selected = pickExistingMediaRoot(
      overrideRoot: overrideRoot,
      savedRoot: _prefs?.getString(_kMediaRoot),
      envRoot: Platform.environment['AV_MEDIA_ROOT'],
      exists: (path) => Directory(path).existsSync(),
    );
    if (selected != null) return selected;
    // Auto-detect exe parent/grandparent if placed inside <root>\_工具\ or <root>\_工具\AV_Pocket_PC\
    try {
      final exeDir = File(Platform.resolvedExecutable).parent;
      final p1 = exeDir.parent;
      final p2 = p1.parent;
      if (Directory('${p2.path}${Platform.pathSeparator}_工具').existsSync()) {
        return p2.path;
      }
      if (Directory('${p1.path}${Platform.pathSeparator}_工具').existsSync()) {
        return p1.path;
      }
    } catch (_) {}
    if (Directory(r'F:\AV').existsSync()) return r'F:\AV';
    return Directory.current.path;
  }

  Future<void> _initDesktopHost({String? initialMediaRoot}) async {
    mediaRoot = _detectDefaultMediaRoot(overrideRoot: initialMediaRoot);
    _prefs?.setString(_kMediaRoot, mediaRoot);
    lanIps = await EmbeddedLanServer.getLanIps();

    _localStore = await LocalMediaStore.open(mediaRoot);
    _thumbService = await LocalThumbService.create();

    _loadLocalStoreIntoState();

    // Point internal ApiClient to localhost embedded server (auth exempt)
    activeProfile = ServerProfile(
      id: 'local_host',
      name: Platform.localHostname,
      host: '127.0.0.1',
      port: lanPort,
      token: '',
      serverId: _localStore!.serverId,
    );
    _api?.dispose();
    _api = ApiClient(activeProfile!);

    _lanServer = EmbeddedLanServer(
      mediaRoot: mediaRoot,
      store: _localStore!,
      thumbs: _thumbService!,
      httpPort: lanPort,
      udpPort: lanUdpPort,
      onDataChanged: _onServerDataMutated,
    );

    // Load cached catalog instantly for snappy startup
    final cached = await LocalLibraryScanner.loadCached(
      _localStore!.catalogCachePath,
    );
    if (cached != null) {
      catalog = cached;
    }

    if (lanServerEnabled) {
      try {
        await _lanServer!.start();
        isOnline = true;
      } catch (e) {
        lastError = '局域网服务启动失败（端口 $lanPort 可能被占用）：$e';
      }
    }

    // Trigger live filesystem scan in background Isolate (replaces 目录总览.html)
    Future.microtask(() => rescanLibrary(silent: cached != null));
    _startDirWatcher();
    // Background health & cache maintenance
    unawaited(_thumbService!.checkFfmpegAvailable().then((_) => notifyListeners()));
    unawaited(_thumbService!.pruneCache().then((_) => refreshCacheSize()));
  }

  void _startDirWatcher() {
    _stopDirWatcher();
    if (!isDesktopHost || mediaRoot.isEmpty) return;
    try {
      final dir = Directory(mediaRoot);
      if (!dir.existsSync()) return;
      _dirWatchSub = dir.watch(recursive: true).listen(
        (event) {
          if (DateTime.now().isBefore(_suppressWatchUntil)) return;
          if (shouldIgnoreWatchedPath(mediaRoot, event.path)) {
            return;
          }
          _dirWatchDebounce?.cancel();
          _dirWatchDebounce = Timer(const Duration(milliseconds: 2500), () {
            if (!_shuttingDown) {
              unawaited(rescanLibrary(silent: true));
            }
          });
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  void _stopDirWatcher() {
    _dirWatchDebounce?.cancel();
    _dirWatchDebounce = null;
    _dirWatchSub?.cancel();
    _dirWatchSub = null;
  }

  void _startSse() {
    if (isDesktopHost || _api == null || _sseRunning) return;
    _sseRunning = true;
    _sseRetrySec = 3;
    unawaited(_connectSseLoop());
  }

  void _stopSse() {
    _sseRunning = false;
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = null;
    _sseSub?.cancel();
    _sseSub = null;
    try {
      _sseClient?.close(force: true);
    } catch (_) {}
    _sseClient = null;
  }

  Future<void> _connectSseLoop() async {
    if (!_sseRunning || _api == null || isDesktopHost) return;
    final api = _api!;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    _sseClient = client;
    try {
      final req = await client.getUrl(api.eventsUri());
      api.authHeaders.forEach((k, v) => req.headers.set(k, v));
      req.headers.set('Accept', 'text/event-stream');
      final resp = await req.close();
      if (resp.statusCode != 200) {
        client.close(force: true);
        _scheduleSseReconnect();
        return;
      }
      _sseRetrySec = 3;
      final stream = resp
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      _sseSub = stream.listen(
        (line) {
          if (!line.startsWith('data:')) return;
          final raw = line.substring(5).trim();
          if (raw.isEmpty) return;
          try {
            final obj = jsonDecode(raw);
            if (obj is! Map) return;
            final type = (obj['type'] ?? '').toString();
            if (type == 'catalog_updated') {
              unawaited(refreshAll());
            } else if (type == 'views_updated' || type == 'favorites_updated') {
              unawaited(refreshViewsAndFavorites());
            }
          } catch (_) {}
        },
        onError: (_) => _scheduleSseReconnect(),
        onDone: () => _scheduleSseReconnect(),
        cancelOnError: true,
      );
    } catch (_) {
      try {
        client.close(force: true);
      } catch (_) {}
      _scheduleSseReconnect();
    }
  }

  void _scheduleSseReconnect() {
    _sseSub?.cancel();
    _sseSub = null;
    if (!_sseRunning || _api == null) return;
    final wait = _sseRetrySec;
    _sseRetrySec = min(30, _sseRetrySec * 2);
    _sseReconnectTimer?.cancel();
    _sseReconnectTimer = Timer(Duration(seconds: wait), () {
      if (_sseRunning) unawaited(_connectSseLoop());
    });
  }

  /// Directly resolves a cached local thumbnail file on Windows PC without
  /// going through localhost HTTP — works even when the LAN server is stopped.
  Future<File?> resolveThumbFile(String relPath, {int width = 480}) async {
    if (!isDesktopHost || _thumbService == null || relPath.isEmpty) return null;
    final abs = resolveLocalPath(relPath);
    if (isVideoName(abs)) {
      return _thumbService!.getVideoThumbFile(abs);
    }
    if (isImageName(abs)) {
      return _thumbService!.getImageThumbFile(abs, width: width);
    }
    return null;
  }

  void setSelectedLanIp(String ip) {
    if (_selectedLanIp == ip) return;
    _selectedLanIp = ip;
    _prefs?.setString(_kSelectedLanIp, ip);
    notifyListeners();
  }

  void _onServerDataMutated() {
    if (!isDesktopHost) return;
    _loadLocalStoreIntoState();
    final srvRaw = _lanServer?.catalogRaw;
    if (srvRaw != null) {
      catalog = CatalogData.fromJson(srvRaw);
    }
    notifyListeners();
  }

  void _loadLocalStoreIntoState() {
    final st = _localStore;
    if (st == null) return;
    final rawViews = st.getAllViews();
    final parsedViews = <String, ViewRecord>{};
    rawViews.forEach((k, v) {
      if (v is Map) {
        parsedViews[k] = ViewRecord.fromJson(Map<String, dynamic>.from(v));
      }
    });
    views = parsedViews;
    favorites = FavoritesState.fromJson(st.getAllFavorites());
  }

  // ---------- Desktop Host Actions ----------
  String resolveLocalPath(String relPath) {
    final normRoot = mediaRoot.replaceAll(RegExp(r'[\\/]+$'), '');
    final rel = relPath
        .replaceAll('/', Platform.pathSeparator)
        .replaceFirst(RegExp(r'^[\\/]+'), '');
    return '$normRoot${Platform.pathSeparator}$rel';
  }

  Future<void> rescanLibrary({bool silent = false}) async {
    if (!isDesktopHost || _localStore == null) return;
    if (isScanning) return;
    isScanning = true;
    if (!silent) notifyListeners();
    try {
      final raw = await LocalLibraryScanner.scanToRawJson(mediaRoot);
      await LocalLibraryScanner.saveCache(_localStore!.catalogCachePath, raw);
      _lanServer?.updateCatalog(raw, broadcast: true);
      catalog = CatalogData.fromJson(raw);
      _loadLocalStoreIntoState();
      lanIps = await EmbeddedLanServer.getLanIps();
      lastError = null;
      isOnline = true;
    } catch (e) {
      lastError = '扫描媒体库失败：$e';
    } finally {
      isScanning = false;
      notifyListeners();
    }
  }

  Future<void> setMediaRoot(String newRoot) async {
    if (!isDesktopHost) return;
    if (!Directory(newRoot).existsSync()) return;
    _stopDirWatcher();
    _localStore?.flushSync();
    mediaRoot = newRoot;
    await _prefs?.setString(_kMediaRoot, newRoot);
    await _lanServer?.stop();
    catalog = null;
    await _initDesktopHost();
    notifyListeners();
  }

  Future<void> toggleLanServer(bool enable) async {
    if (!isDesktopHost || _lanServer == null) return;
    lanServerEnabled = enable;
    await _prefs?.setBool(_kLanEnabled, enable);
    if (enable) {
      try {
        await _lanServer!.start();
        lanIps = await EmbeddedLanServer.getLanIps();
        lastError = null;
      } catch (e) {
        lastError = '启动局域网服务失败：$e';
      }
    } else {
      await _lanServer!.stop();
    }
    notifyListeners();
  }

  String resetPairingPin() {
    if (_localStore == null) return '';
    final next = _localStore!.resetPin();
    notifyListeners();
    return next;
  }

  void revokeDevice(String id) {
    _localStore?.revokeDevice(id);
    notifyListeners();
  }

  // ---------- Android Profile Management ----------
  Future<void> _saveProfiles() async {
    await _prefs?.setString(
      _kProfiles,
      jsonEncode(profiles.map((e) => e.toJson()).toList()),
    );
    if (activeProfile != null) {
      await _prefs?.setString(_kActiveProfileId, activeProfile!.id);
    }
  }

  Future<void> addOrUpdateProfile(
    ServerProfile profile, {
    bool activate = true,
  }) async {
    final idx = profiles.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      profiles[idx] = profile;
    } else {
      profiles.insert(0, profile);
    }
    if (activate) {
      _stopSse();
      activeProfile = profile;
      _api?.dispose();
      _api = ApiClient(profile);
      authExpired = false;
      lastError = null;
      activeBranchFilter = '';
    }
    await _saveProfiles();
    notifyListeners();
    if (activate) {
      final cached = await _api!.loadCachedCatalog();
      if (cached != null) {
        catalog = cached;
        notifyListeners();
      }
      await refreshAll(forceCatalog: true);
    }
  }

  Future<void> switchProfile(ServerProfile profile) async {
    _stopSse();
    activeProfile = profile;
    _api?.dispose();
    _api = ApiClient(profile);
    catalog = null;
    views = {};
    favorites = const FavoritesState();
    authExpired = false;
    lastError = null;
    activeBranchFilter = '';
    await _saveProfiles();
    notifyListeners();
    final cached = await _api!.loadCachedCatalog();
    if (cached != null) {
      catalog = cached;
      notifyListeners();
    }
    await refreshAll();
  }

  Future<void> removeProfile(String id) async {
    profiles.removeWhere((p) => p.id == id);
    if (activeProfile?.id == id) {
      _stopSse();
      _api?.dispose();
      if (profiles.isNotEmpty) {
        activeProfile = profiles.first;
        _api = ApiClient(activeProfile!);
        await _saveProfiles();
        catalog = await _api!.loadCachedCatalog();
        notifyListeners();
        await refreshAll();
        return;
      } else {
        activeProfile = null;
        _api = null;
        catalog = null;
        views = {};
        favorites = const FavoritesState();
        isOnline = false;
        await _prefs?.remove(_kActiveProfileId);
      }
    }
    await _saveProfiles();
    notifyListeners();
  }

  // ---------- Refreshing data ----------
  Future<void> refreshAll({bool forceCatalog = false}) async {
    if (isDesktopHost) {
      await rescanLibrary();
      return;
    }
    final client = _api;
    final profile = activeProfile;
    if (client == null || profile == null) return;
    isLoading = true;
    lastError = null;
    notifyListeners();

    try {
      // Fast reachability probe (4s) so offline cold starts surface status quickly
      // instead of waiting for the 25s catalog transfer timeout.
      await ApiClient.pingHost(profile.host, profile.port);

      final etagKey = '$_kEtagPrefix${profile.id}';
      final prevEtag = (!forceCatalog && catalog != null)
          ? _prefs?.getString(etagKey)
          : null;
      final catRes = await client.fetchCatalog(ifNoneMatch: prevEtag);
      if (!catRes.notModified && catRes.catalog != null) {
        catalog = catRes.catalog;
        if (catRes.etag.isNotEmpty) {
          await _prefs?.setString(etagKey, catRes.etag);
        }
      }
      isOnline = true;
      authExpired = false;

      final results = await Future.wait([
        client.fetchViews().catchError((_) => views),
        client.fetchFavorites().catchError((_) => favorites),
      ]);
      views = results[0] as Map<String, ViewRecord>;
      favorites = results[1] as FavoritesState;
      _startSse();
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        authExpired = true;
        isOnline = false;
        lastError = '配对令牌已失效，请重新扫码或输入 PIN 配对';
      } else {
        isOnline = false;
        lastError = e.message;
      }
    } catch (_) {
      isOnline = false;
      lastError = '无法连接电脑服务，请确认 PC 端 AV Pocket 已启动且在同一局域网';
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> refreshViewsAndFavorites() async {
    if (isDesktopHost) {
      _loadLocalStoreIntoState();
      notifyListeners();
      return;
    }
    final client = _api;
    if (client == null) return;
    try {
      final results = await Future.wait([
        client.fetchViews(),
        client.fetchFavorites(),
      ]);
      views = results[0] as Map<String, ViewRecord>;
      favorites = results[1] as FavoritesState;
      isOnline = true;
      notifyListeners();
    } catch (_) {}
  }

  // ---------- Preferences setters ----------
  void toggleBlurCovers() {
    blurCovers = !blurCovers;
    _prefs?.setBool(_kBlurCovers, blurCovers);
    notifyListeners();
  }

  void setBlurCovers(bool v) {
    if (blurCovers == v) return;
    blurCovers = v;
    _prefs?.setBool(_kBlurCovers, v);
    notifyListeners();
  }

  void setReadOnlyMode(bool v) {
    readOnlyMode = v;
    _prefs?.setBool(_kReadOnly, v);
    notifyListeners();
  }

  void setHomeTwoColumns(bool v) {
    homeTwoColumns = v;
    _prefs?.setBool(_kHomeTwoCols, v);
    notifyListeners();
  }

  void setDetailGridMode(bool v) {
    detailGridMode = v;
    _prefs?.setBool(_kDetailGrid, v);
    notifyListeners();
  }

  void setDesktopCardExtent(double v) {
    desktopCardExtent = v;
    _prefs?.setDouble(_kDesktopCardExtent, v);
    notifyListeners();
  }

  void setSeekStepSeconds(int s) {
    seekStepSeconds = s;
    _prefs?.setInt(_kSeekStep, s);
    notifyListeners();
  }

  void setLongPressSpeed(double s) {
    longPressSpeed = s;
    _prefs?.setDouble(_kLongPressSpeed, s);
    notifyListeners();
  }

  void setAutoPlayNext(bool v) {
    autoPlayNext = v;
    _prefs?.setBool(_kAutoPlayNext, v);
    notifyListeners();
  }

  void setAutoLandscapePlayback(bool v) {
    if (autoLandscapePlayback == v) return;
    autoLandscapePlayback = v;
    _prefs?.setBool(_kAutoLandscapePlayback, v);
    notifyListeners();
  }

  void setPrivacyScreenProtect(bool v) {
    if (privacyScreenProtect == v) return;
    privacyScreenProtect = v;
    _prefs?.setBool(_kPrivacyScreenProtect, v);
    if (Platform.isAndroid) {
      unawaited(SystemChannel.setPrivacyScreen(v));
    }
    notifyListeners();
  }

  void setDesktopVolume(double v) {
    final clamped = v.clamp(0.0, 100.0);
    if ((desktopVolume - clamped).abs() < 0.01) return;
    desktopVolume = clamped;
    _prefs?.setDouble(_kDesktopVolume, clamped);
  }

  void setPlayerFitModeIndex(int idx) {
    final clamped = idx.clamp(0, 2);
    if (playerFitModeIndex == clamped) return;
    playerFitModeIndex = clamped;
    _prefs?.setInt(_kPlayerFitMode, clamped);
  }

  void setCloseToTray(bool v) {
    if (closeToTray == v) return;
    closeToTray = v;
    _prefs?.setBool(_kCloseToTray, v);
    notifyListeners();
  }

  /// Called by the tray bridge after the first hide-to-tray balloon is shown.
  void markTrayHintShown() {
    if (trayHintShown) return;
    trayHintShown = true;
    _prefs?.setBool(_kTrayHintShown, true);
  }

  // ---------- Active playback bridge (desktop tray controls) ----------
  void registerPlaybackControls({
    required void Function() onToggle,
    required void Function() onStop,
  }) {
    _playbackToggleHandler = onToggle;
    _playbackStopHandler = onStop;
  }

  void unregisterPlaybackControls() {
    _playbackToggleHandler = null;
    _playbackStopHandler = null;
  }

  void setPlaybackStatus({String? title, required bool playing}) {
    if (playbackTitle == title && playbackPlaying == playing) return;
    playbackTitle = title;
    playbackPlaying = playing;
    notifyListeners();
  }

  void toggleActivePlayback() {
    _playbackToggleHandler?.call();
  }

  /// Best-effort cleanup before the process exits from the tray menu.
  Future<void> shutdown() async {
    if (_shuttingDown) return;
    _shuttingDown = true;
    _stopDirWatcher();
    _stopSse();
    try {
      _playbackStopHandler?.call();
    } catch (_) {}
    _playbackToggleHandler = null;
    _playbackStopHandler = null;
    try {
      _localStore?.flushSync();
    } catch (_) {}
    try {
      await _lanServer?.stop();
    } catch (_) {}
    _api?.dispose();
    _api = null;
  }

  void setActiveGroup(String g) {
    activeGroup = g;
    activeBranchFilter = '';
    _prefs?.setString(_kActiveGroup, g);
    notifyListeners();
  }

  void setBranchFilter(String path) {
    activeBranchFilter = path;
    notifyListeners();
  }

  void setSortMode(String s) {
    sortMode = s;
    _prefs?.setString(_kSortMode, s);
    notifyListeners();
  }

  Future<void> refreshCacheSize() async {
    if (isDesktopHost) {
      cacheSizeBytes = await (_thumbService?.getCacheSizeBytes() ?? Future.value(0));
      notifyListeners();
      return;
    }
    cacheSizeBytes = await PrivateCacheManager.getCacheSizeBytes();
    notifyListeners();
  }

  Future<void> clearPrivateCache() async {
    if (isDesktopHost) {
      await _thumbService?.clearCache();
      await refreshCacheSize();
      return;
    }
    await PrivateCacheManager.clearAllCache();
    await refreshCacheSize();
  }

  // ---------- Views & progress ----------
  ViewRecord? viewFor(String viewKey) => views[viewKey];

  Future<void> markViewed(String viewKey) async {
    if (isDesktopHost && _localStore != null) {
      final rec = _localStore!.recordView(viewKey);
      views[viewKey] = ViewRecord.fromJson(rec);
      _lanServer?.broadcastEvent('views_updated');
      notifyListeners();
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final prev = views[viewKey];
    views[viewKey] = (prev ?? const ViewRecord()).copyWith(
      firstViewedAt: (prev?.firstViewedAt ?? 0) > 0 ? prev!.firstViewedAt : now,
      lastViewedAt: now,
      viewCount: (prev?.viewCount ?? 0) + 1,
    );
    notifyListeners();
    try {
      final serverRec = await _api?.recordView(viewKey);
      if (serverRec != null) {
        views[viewKey] = serverRec;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> reportProgress({
    required String viewKey,
    required double positionSec,
    required double durationSec,
    bool markViewed = false,
  }) async {
    if (isDesktopHost && _localStore != null) {
      final rec = _localStore!.recordProgress(
        viewKey,
        positionSec: positionSec,
        durationSec: durationSec,
        markViewed: markViewed,
      );
      views[viewKey] = ViewRecord.fromJson(rec);
      _lanServer?.broadcastEvent('views_updated');
      notifyListeners();
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final effectivePos = (durationSec > 0 && positionSec / durationSec >= 0.95)
        ? 0.0
        : positionSec;
    final shouldView = markViewed || positionSec >= 3.0;
    final prev = views[viewKey];
    views[viewKey] = (prev ?? const ViewRecord()).copyWith(
      firstViewedAt: shouldView
          ? ((prev?.firstViewedAt ?? 0) > 0 ? prev!.firstViewedAt : now)
          : prev?.firstViewedAt,
      lastViewedAt: shouldView ? now : prev?.lastViewedAt,
      viewCount: shouldView ? max(1, prev?.viewCount ?? 1) : prev?.viewCount,
      positionSec: effectivePos,
      durationSec: durationSec > 0 ? durationSec : prev?.durationSec,
      progressUpdatedAt: now,
    );
    notifyListeners();
    try {
      final serverRec = await _api?.reportProgress(
        relPath: viewKey,
        positionSec: positionSec,
        durationSec: durationSec,
        markViewed: markViewed,
      );
      if (serverRec != null) {
        views[viewKey] = serverRec;
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> deleteViewHistory(
    String key, {
    bool clearProgressOnly = false,
  }) async {
    if (isDesktopHost && _localStore != null) {
      _localStore!.deleteViewEntry(key, clearProgressOnly: clearProgressOnly);
      _loadLocalStoreIntoState();
      _lanServer?.broadcastEvent('views_updated');
      notifyListeners();
      return;
    }
    if (clearProgressOnly) {
      final prev = views[key];
      if (prev != null) {
        if (prev.hasViewed) {
          views[key] = prev.copyWith(positionSec: 0, progressUpdatedAt: 0);
        } else {
          views.remove(key);
        }
      }
    } else {
      views.remove(key);
    }
    notifyListeners();
    await _api?.deleteViewEntry(key, clearProgressOnly: clearProgressOnly);
  }

  // ---------- Favorites & Watch Later ----------
  bool isFavoriteCollection(String relPath) =>
      favorites.collections.contains(relPath);
  bool isFavoriteFile(String viewKey) => favorites.files.contains(viewKey);
  bool isWatchLater(String viewKey) => favorites.watchLater.contains(viewKey);

  Future<bool> toggleFavorite(
    String bucket,
    String key, {
    String action = 'toggle',
  }) async {
    if (isDesktopHost && _localStore != null) {
      final res = _localStore!.updateFavorite(action, bucket, key);
      favorites = FavoritesState.fromJson(res.favorites);
      _lanServer?.broadcastEvent('favorites_updated');
      notifyListeners();
      return res.active;
    }
    final res = await _api?.updateFavorite(
      action: action,
      bucket: bucket,
      key: key,
    );
    if (res != null) {
      favorites = res;
      notifyListeners();
      if (bucket == 'collections') return favorites.collections.contains(key);
      if (bucket == 'watch_later') return favorites.watchLater.contains(key);
      return favorites.files.contains(key);
    }
    return false;
  }

  Future<void> batchToggleFavorite(
    String bucket,
    List<String> keys, {
    String action = 'add',
  }) async {
    if (keys.isEmpty) return;
    if (isDesktopHost && _localStore != null) {
      final favs = _localStore!.batchUpdateFavorite(action, bucket, keys);
      favorites = FavoritesState.fromJson(favs);
      _lanServer?.broadcastEvent('favorites_updated');
      notifyListeners();
      return;
    }
    final res = await _api?.batchUpdateFavorite(
      action: action,
      bucket: bucket,
      keys: keys,
    );
    if (res != null) {
      favorites = res;
      notifyListeners();
    }
  }

  Future<void> batchMarkViewed(List<String> keys) async {
    if (keys.isEmpty) return;
    if (isDesktopHost && _localStore != null) {
      _localStore!.batchRecordViews(keys);
      _loadLocalStoreIntoState();
      _lanServer?.broadcastEvent('views_updated');
      notifyListeners();
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final k in keys) {
      final prev = views[k];
      views[k] = (prev ?? const ViewRecord()).copyWith(
        firstViewedAt: (prev?.firstViewedAt ?? 0) > 0 ? prev!.firstViewedAt : now,
        lastViewedAt: now,
        viewCount: (prev?.viewCount ?? 0) + 1,
      );
    }
    notifyListeners();
    try {
      await _api?.batchRecordViews(keys);
    } catch (_) {}
  }

  // ---------- Write operations: delete, rename, sync ----------
  Future<void> deleteMediaOrDir(
    String pathOrRel, {
    bool permanent = false,
  }) async {
    await batchDeleteMedia([pathOrRel], permanent: permanent);
  }

  Future<int> batchDeleteMedia(
    List<String> paths, {
    bool permanent = false,
  }) async {
    if (paths.isEmpty) return 0;
    if (isDesktopHost && _lanServer != null) {
      _suppressWatchUntil = DateTime.now().add(const Duration(seconds: 4));
      final deleted = await _lanServer!.deletePathsLocal(
        paths,
        permanent: permanent,
      );
      return deleted;
    }
    final client = _api;
    if (client == null) throw const ApiException(0, '未连接服务器');
    final res = paths.length == 1
        ? await client.deletePath(paths.first, permanent: permanent)
        : await client.deletePaths(paths, permanent: permanent);
    await refreshAll(forceCatalog: true);
    return (res['deleted'] as num?)?.toInt() ?? paths.length;
  }

  Future<String> renameFolder(String pathOrRel, String newName) async {
    if (isDesktopHost && _lanServer != null) {
      _suppressWatchUntil = DateTime.now().add(const Duration(seconds: 4));
      final res = await _lanServer!.renameFolderLocal(pathOrRel, newName);
      return (res['new_rel'] ?? '').toString();
    }
    final client = _api;
    if (client == null) throw const ApiException(0, '未连接服务器');
    final res = await client.renameFolder(pathOrRel, newName);
    final newRel = (res['new_rel'] ?? '').toString();
    await refreshAll(forceCatalog: true);
    return newRel;
  }

  Future<(String title, List<Gallery3x3Item> items)> fetchGallery3x3(
    String galleryHrefOrRel,
  ) async {
    if (isDesktopHost && _lanServer != null) {
      final j = _lanServer!.parseGalleryLocal(galleryHrefOrRel);
      final title = (j['title'] ?? '3×3 预览画廊').toString();
      final items = (j['items'] as List?)
              ?.whereType<Map>()
              .map((e) => Gallery3x3Item.fromJson(Map<String, dynamic>.from(e)))
              .toList() ??
          const <Gallery3x3Item>[];
      return (title, items);
    }
    final client = _api;
    if (client == null) throw const ApiException(0, '未连接服务器');
    return client.fetchGallery3x3(galleryHrefOrRel);
  }

  Future<int> syncCollectionDetails(CollectionNode node) async {
    final excludes = node.children.map((c) => c.name).toList();
    final List<FileEntry> updated;
    if (isDesktopHost && _lanServer != null) {
      final j = _lanServer!.scanDirLocal(node.relPath, excludes: excludes);
      final rawFiles = (j['files'] as List?) ?? const [];
      updated = rawFiles
          .whereType<List>()
          .map((e) => FileEntry.fromTuple(node.relPath, e))
          .toList();
    } else {
      final client = _api;
      if (client == null) throw const ApiException(0, '未连接服务器');
      updated = await client.syncDirList(node.relPath, excludes: excludes);
    }
    node.files = updated;
    var vids = 0;
    var imgs = 0;
    var other = 0;
    var size = 0;
    for (final f in updated) {
      size += f.size;
      if (f.isVideo) {
        vids++;
      } else if (f.isImage) {
        imgs++;
      } else {
        other++;
      }
    }
    var totalFiles = updated.length;
    for (final k in node.children) {
      vids += k.vids;
      imgs += k.imgs;
      other += k.other;
      size += k.size;
      totalFiles += k.totalFiles;
    }
    node.vids = vids;
    node.imgs = imgs;
    node.other = other;
    node.size = size;
    node.sizeStr = fmtSize(size);
    node.totalFiles = totalFiles;
    notifyListeners();
    return updated.length;
  }

  // ---------- Derived lists ----------
  List<CollectionNode> getFilteredHomeCollections() {
    final cat = catalog;
    if (cat == null) return const [];
    Iterable<CollectionNode> items = cat.data;
    if (activeBranchFilter.isNotEmpty) {
      final prefix = '$activeBranchFilter/';
      items = items.where(
        (c) => c.relPath == activeBranchFilter || c.relPath.startsWith(prefix),
      );
    } else if (activeGroup == 'gal') {
      items = items.where((c) => c.hasAnyGallery);
    } else if (activeGroup != 'all') {
      items = items.where((c) => c.group == activeGroup);
    }
    final list = items.toList();
    list.sort(_collectionComparator);
    return list;
  }

  List<FileEntry> getAllVideos() {
    final cat = catalog;
    if (cat == null) return const [];
    final out = <FileEntry>[];
    for (final col in cat.data) {
      for (final f in col.files) {
        if (f.isVideo) out.add(f);
      }
      for (final kid in col.children) {
        for (final f in kid.files) {
          if (f.isVideo) out.add(f);
        }
      }
    }
    return out;
  }

  List<CollectionNode> getAllImageCollections() {
    final cat = catalog;
    if (cat == null) return const [];
    return cat.data
        .where((c) => c.imgs > 0 || c.galleryImages.isNotEmpty)
        .toList()
      ..sort((a, b) => b.imgs.compareTo(a.imgs));
  }

  int _collectionComparator(CollectionNode a, CollectionNode b) {
    switch (sortMode) {
      case 'vids':
        final c = b.vids.compareTo(a.vids);
        return c != 0 ? c : b.size.compareTo(a.size);
      case 'imgs':
        final c = b.imgs.compareTo(a.imgs);
        return c != 0 ? c : b.size.compareTo(a.size);
      case 'kids':
        final c = b.children.length.compareTo(a.children.length);
        return c != 0 ? c : b.size.compareTo(a.size);
      case 'name':
        return naturalCompare(a.name, b.name);
      case 'size':
      default:
        return b.size.compareTo(a.size);
    }
  }

  int groupCount(String key) {
    final cat = catalog;
    if (cat == null) return 0;
    if (key == 'all') return cat.data.length;
    if (key == 'gal') return cat.data.where((c) => c.hasAnyGallery).length;
    return cat.data.where((c) => c.group == key).length;
  }

  List<FileEntry> getRandomUnviewedVideos({
    String group = 'all',
    int count = 8,
  }) {
    final cat = catalog;
    if (cat == null) return const [];
    final pool = <FileEntry>[];
    for (final col in cat.data) {
      if (group != 'all' && col.group != group) continue;
      for (final f in col.files) {
        if (f.isVideo && (views[f.viewKey]?.hasViewed != true)) pool.add(f);
      }
      for (final kid in col.children) {
        for (final f in kid.files) {
          if (f.isVideo && (views[f.viewKey]?.hasViewed != true)) pool.add(f);
        }
      }
    }
    if (pool.isEmpty) return const [];
    pool.shuffle(Random());
    return pool.take(count).toList();
  }

  /// Returns recently-paused videos with resume progress, newest first.
  List<({FileEntry entry, ViewRecord record})> getContinueWatching({int limit = 12}) {
    final out = <({FileEntry entry, ViewRecord record})>[];
    final cat = catalog;
    for (final kv in views.entries) {
      if (!kv.value.hasResumeProgress || !isVideoName(kv.key)) continue;
      final existing = cat?.fileIndex[kv.key];
      // Skip deleted videos once catalog is loaded
      if (cat != null && existing == null) continue;
      final entry = existing ??
          FileEntry(
            nodeRel: parentRelPath(kv.key),
            fileRel: baseName(kv.key),
            name: baseName(kv.key),
            size: 0,
          );
      out.add((entry: entry, record: kv.value));
    }
    out.sort((a, b) => b.record.progressUpdatedAt.compareTo(a.record.progressUpdatedAt));
    return limit > 0 && out.length > limit ? out.sublist(0, limit) : out;
  }

  @override
  void dispose() {
    _stopDirWatcher();
    _stopSse();
    _localStore?.flushSync();
    _lanServer?.stop();
    _api?.dispose();
    super.dispose();
  }
}
