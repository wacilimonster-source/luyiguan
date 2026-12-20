import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/catalog_models.dart';
import '../models/server_profile.dart';
import '../services/api_client.dart';
import '../services/private_cache_manager.dart';
import '../utils/media_sort.dart';

class AppState extends ChangeNotifier {
  static const _kProfiles = 'avp.profiles';
  static const _kActiveProfileId = 'avp.active_profile_id';
  static const _kBlurCovers = 'avp.blur_covers';
  static const _kReadOnly = 'avp.read_only';
  static const _kHomeTwoCols = 'avp.home_two_cols';
  static const _kDetailGrid = 'avp.detail_grid';
  static const _kSeekStep = 'avp.seek_step';
  static const _kLongPressSpeed = 'avp.long_press_speed';
  static const _kAutoPlayNext = 'avp.auto_play_next';
  static const _kActiveGroup = 'avp.active_group';
  static const _kSortMode = 'avp.sort_mode';
  static const _kEtagPrefix = 'avp.etag.';

  SharedPreferences? _prefs;
  bool initialized = false;

  // Connection & profiles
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
  int seekStepSeconds = 10;
  double longPressSpeed = 2.0;
  bool autoPlayNext = true;
  String activeGroup = 'all';
  String sortMode = 'size';
  String activeBranchFilter = ''; // intermediate dir from drawer

  // Private cache stats
  int cacheSizeBytes = 0;

  // ---------- Init & Persistence ----------
  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    blurCovers = _prefs?.getBool(_kBlurCovers) ?? true;
    readOnlyMode = _prefs?.getBool(_kReadOnly) ?? false;
    homeTwoColumns = _prefs?.getBool(_kHomeTwoCols) ?? true;
    detailGridMode = _prefs?.getBool(_kDetailGrid) ?? true;
    seekStepSeconds = _prefs?.getInt(_kSeekStep) ?? 10;
    longPressSpeed = _prefs?.getDouble(_kLongPressSpeed) ?? 2.0;
    autoPlayNext = _prefs?.getBool(_kAutoPlayNext) ?? true;
    activeGroup = _prefs?.getString(_kActiveGroup) ?? 'all';
    sortMode = _prefs?.getString(_kSortMode) ?? 'size';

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

    // Ensure .nomedia private cache directory exists immediately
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

  Future<void> _saveProfiles() async {
    await _prefs?.setString(
      _kProfiles,
      jsonEncode(profiles.map((e) => e.toJson()).toList()),
    );
    if (activeProfile != null) {
      await _prefs?.setString(_kActiveProfileId, activeProfile!.id);
    }
  }

  Future<void> addOrUpdateProfile(ServerProfile profile, {bool activate = true}) async {
    final idx = profiles.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      profiles[idx] = profile;
    } else {
      profiles.insert(0, profile);
    }
    if (activate) {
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

  // ---------- Refreshing data from server ----------
  Future<void> refreshAll({bool forceCatalog = false}) async {
    final client = _api;
    final profile = activeProfile;
    if (client == null || profile == null) return;
    isLoading = true;
    lastError = null;
    notifyListeners();

    try {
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
    } on ApiException catch (e) {
      if (e.statusCode == 401) {
        authExpired = true;
        isOnline = false;
        lastError = '配对令牌已失效，请重新扫码或输入 PIN 配对';
      } else {
        isOnline = false;
        lastError = e.message;
      }
    } catch (e) {
      isOnline = false;
      lastError = '无法连接电脑服务，请确认助手已启动且在同一局域网';
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  Future<void> refreshViewsAndFavorites() async {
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
    cacheSizeBytes = await PrivateCacheManager.getCacheSizeBytes();
    notifyListeners();
  }

  Future<void> clearPrivateCache() async {
    await PrivateCacheManager.clearAllCache();
    await refreshCacheSize();
  }

  // ---------- Views & progress ----------
  ViewRecord? viewFor(String viewKey) => views[viewKey];

  Future<void> markViewed(String viewKey) async {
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

  Future<void> deleteViewHistory(String key, {bool clearProgressOnly = false}) async {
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

  Future<bool> toggleFavorite(String bucket, String key) async {
    final res = await _api?.updateFavorite(
      action: 'toggle',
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

  // ---------- Write operations: delete, rename, sync ----------
  Future<void> deleteMediaOrDir(String pathOrRel, {bool permanent = false}) async {
    final client = _api;
    if (client == null) throw const ApiException(0, '未连接服务器');
    await client.deletePath(pathOrRel, permanent: permanent);
    await refreshAll(forceCatalog: true);
  }

  Future<String> renameFolder(String pathOrRel, String newName) async {
    final client = _api;
    if (client == null) throw const ApiException(0, '未连接服务器');
    final res = await client.renameFolder(pathOrRel, newName);
    final newRel = (res['new_rel'] ?? '').toString();
    await refreshAll(forceCatalog: true);
    return newRel;
  }

  Future<int> syncCollectionDetails(CollectionNode node) async {
    final client = _api;
    if (client == null) throw const ApiException(0, '未连接服务器');
    final excludes = node.children.map((c) => c.name).toList();
    final updated = await client.syncDirList(node.relPath, excludes: excludes);
    node.files = updated;
    node.totalFiles = updated.length;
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

  List<FileEntry> getRandomUnviewedVideos({String group = 'all', int count = 8}) {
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

  @override
  void dispose() {
    _api?.dispose();
    super.dispose();
  }
}
