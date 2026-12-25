import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

class PairedDeviceInfo {
  final String id;
  final String deviceName;
  final int createdAt;
  final int lastUsedAt;

  const PairedDeviceInfo({
    required this.id,
    required this.deviceName,
    required this.createdAt,
    required this.lastUsedAt,
  });
}

/// Manages local JSON stores (`mobile_auth.json`, `view_history.json`, `favorites.json`)
/// in a schema 100% compatible with the legacy Python helper so existing watch history
/// and paired phones carry over seamlessly.
class LocalMediaStore {
  final String mediaRoot;
  final String dataDir;

  Map<String, dynamic> _auth = {};
  Map<String, dynamic> _views = {};
  final Map<String, List<String>> _favs = {
    'collections': [],
    'files': [],
    'watch_later': [],
  };
  final Map<String, List<double>> _pairFailures = {};
  final Random _rng = Random.secure();

  Timer? _viewsSaveTimer;
  Timer? _favsSaveTimer;
  bool _viewsDirty = false;
  bool _favsDirty = false;
  bool _viewsWriting = false;
  bool _favsWriting = false;

  LocalMediaStore._(this.mediaRoot, this.dataDir);

  String get authPath => '$dataDir${Platform.pathSeparator}mobile_auth.json';
  String get viewsPath => '$dataDir${Platform.pathSeparator}view_history.json';
  String get favsPath => '$dataDir${Platform.pathSeparator}favorites.json';
  String get catalogCachePath => '$dataDir${Platform.pathSeparator}catalog_cache.json';
  String get apkPath => '$dataDir${Platform.pathSeparator}AV_Pocket.apk';
  String get appVersionPath => '$dataDir${Platform.pathSeparator}app_version.json';

  static Future<LocalMediaStore> open(String mediaRoot, {String? overrideDataDir}) async {
    String dir;
    if (overrideDataDir != null && overrideDataDir.isNotEmpty) {
      dir = overrideDataDir;
    } else {
      final legacyTools = Directory('$mediaRoot${Platform.pathSeparator}_工具');
      if (await legacyTools.exists()) {
        dir = legacyTools.path;
      } else {
        final support = await getApplicationSupportDirectory();
        dir = '${support.path}${Platform.pathSeparator}server_data';
      }
    }
    await Directory(dir).create(recursive: true);
    final store = LocalMediaStore._(mediaRoot, dir);
    await store._loadAll();
    return store;
  }

  Future<void> _loadAll() async {
    _loadAuth();
    _loadViews();
    _loadFavs();
  }

  String _genPin() => _rng.nextInt(1000000).toString().padLeft(6, '0');

  String _genHex(int bytes) {
    final buf = List<int>.generate(bytes, (_) => _rng.nextInt(256));
    return buf.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String _stripBom(String s) => s.startsWith('\uFEFF') ? s.substring(1) : s;

  void _atomicWriteJson(String path, Map<String, dynamic> obj, {bool pretty = false}) {
    final f = File(path);
    f.parent.createSync(recursive: true);
    final tmp = File('$path.tmp');
    final text = pretty
        ? const JsonEncoder.withIndent('  ').convert(obj)
        : jsonEncode(obj);
    tmp.writeAsStringSync(text, flush: true);
    if (f.existsSync()) {
      try {
        tmp.renameSync(path);
        return;
      } catch (_) {
        f.writeAsStringSync(text, flush: true);
        try {
          tmp.deleteSync();
        } catch (_) {}
        return;
      }
    }
    tmp.renameSync(path);
  }

  Future<void> _atomicWriteJsonAsync(
    String path,
    Map<String, dynamic> obj, {
    bool pretty = false,
  }) async {
    final f = File(path);
    await f.parent.create(recursive: true);
    final tmp = File('$path.tmp');
    final text = pretty
        ? const JsonEncoder.withIndent('  ').convert(obj)
        : jsonEncode(obj);
    await tmp.writeAsString(text, flush: true);
    if (await f.exists()) {
      try {
        await tmp.rename(path);
        return;
      } catch (_) {
        await f.writeAsString(text, flush: true);
        try {
          await tmp.delete();
        } catch (_) {}
        return;
      }
    }
    await tmp.rename(path);
  }

  /// Flushes any pending debounced views/favorites writes synchronously.
  /// Called during clean app shutdown so no progress or favorites are lost.
  void flushSync() {
    _viewsSaveTimer?.cancel();
    _viewsSaveTimer = null;
    if (_viewsDirty) {
      _viewsDirty = false;
      try {
        _atomicWriteJson(viewsPath, {'version': 1, 'files': _views});
      } catch (_) {}
    }
    _favsSaveTimer?.cancel();
    _favsSaveTimer = null;
    if (_favsDirty) {
      _favsDirty = false;
      try {
        _atomicWriteJson(favsPath, {'version': 1, ..._favs});
      } catch (_) {}
    }
  }

  // ---------- Auth ----------
  void _loadAuth() {
    try {
      final f = File(authPath);
      if (f.existsSync()) {
        final obj = jsonDecode(_stripBom(f.readAsStringSync()));
        if (obj is Map) {
          _auth = Map<String, dynamic>.from(obj);
        }
      }
    } catch (_) {}
    var dirty = false;
    if ((_auth['server_id'] ?? '').toString().isEmpty) {
      _auth['server_id'] = _genHex(16);
      dirty = true;
    }
    final pin = (_auth['pin'] ?? '').toString().trim();
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      _auth['pin'] = _genPin();
      dirty = true;
    }
    if (_auth['tokens'] is! Map) {
      _auth['tokens'] = <String, dynamic>{};
      dirty = true;
    }
    _auth['version'] ??= 1;
    if (dirty) _saveAuth();
  }

  void _saveAuth() => _atomicWriteJson(authPath, _auth, pretty: true);

  String get serverId => _auth['server_id'].toString();
  String get pin => _auth['pin'].toString();

  String resetPin() {
    final next = _genPin();
    _auth['pin'] = next;
    _saveAuth();
    return next;
  }

  bool _constTimeEq(String a, String b) {
    final aa = utf8.encode(a);
    final bb = utf8.encode(b);
    if (aa.length != bb.length) return false;
    var diff = 0;
    for (var i = 0; i < aa.length; i++) {
      diff |= aa[i] ^ bb[i];
    }
    return diff == 0;
  }

  bool verifyPin(String cand) => _constTimeEq(pin, cand.trim());

  bool checkPairRateLimit(String ip) {
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    final list = (_pairFailures[ip] ?? const [])
        .where((t) => now - t < 60.0)
        .toList();
    _pairFailures[ip] = list;
    return list.length < 10;
  }

  void recordPairFailure(String ip) {
    final now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    final list = (_pairFailures[ip] ?? const [])
        .where((t) => now - t < 60.0)
        .toList();
    list.add(now);
    _pairFailures[ip] = list;
  }

  void clearPairFailures(String ip) => _pairFailures.remove(ip);

  String issueToken(String deviceName) {
    final tok = _genHex(32);
    final now = DateTime.now().millisecondsSinceEpoch;
    final tokens = Map<String, dynamic>.from(_auth['tokens'] as Map);
    tokens[tok] = {
      'device_name': deviceName.trim().isEmpty
          ? 'Android 设备'
          : deviceName.trim().substring(0, min(80, deviceName.trim().length)),
      'created_at': now,
      'last_used_at': now,
    };
    _auth['tokens'] = tokens;
    _saveAuth();
    return tok;
  }

  bool verifyToken(String cand) {
    final trimmed = cand.trim();
    if (trimmed.isEmpty) return false;
    final tokens = Map<String, dynamic>.from(_auth['tokens'] as Map);
    String? matched;
    for (final k in tokens.keys) {
      if (_constTimeEq(k, trimmed)) matched = k;
    }
    if (matched == null) return false;
    final meta = tokens[matched];
    if (meta is Map) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final prev = (meta['last_used_at'] as num?)?.toInt() ?? 0;
      if (now - prev > 60000) {
        meta['last_used_at'] = now;
        _saveAuth();
      }
    }
    return true;
  }

  String _tokenId(String tok) =>
      sha1.convert(utf8.encode(tok)).toString().substring(0, 12);

  List<PairedDeviceInfo> listDevices() {
    final tokens = (_auth['tokens'] as Map?) ?? const {};
    final out = <PairedDeviceInfo>[];
    tokens.forEach((k, v) {
      final meta = v is Map ? v : const {};
      out.add(PairedDeviceInfo(
        id: _tokenId(k.toString()),
        deviceName: (meta['device_name'] ?? 'Android 设备').toString(),
        createdAt: (meta['created_at'] as num?)?.toInt() ?? 0,
        lastUsedAt: (meta['last_used_at'] as num?)?.toInt() ?? 0,
      ));
    });
    out.sort((a, b) => b.lastUsedAt.compareTo(a.lastUsedAt));
    return out;
  }

  bool revokeDevice(String idOrToken) {
    final tokens = Map<String, dynamic>.from(_auth['tokens'] as Map);
    String? target;
    if (tokens.containsKey(idOrToken)) {
      target = idOrToken;
    } else {
      for (final k in tokens.keys) {
        if (k.startsWith(idOrToken) || _tokenId(k) == idOrToken) {
          target = k;
          break;
        }
      }
    }
    if (target == null) return false;
    tokens.remove(target);
    _auth['tokens'] = tokens;
    _saveAuth();
    return true;
  }

  // ---------- Views & Progress ----------
  void _loadViews() {
    try {
      final f = File(viewsPath);
      if (f.existsSync()) {
        final obj = jsonDecode(_stripBom(f.readAsStringSync()));
        if (obj is Map && obj['files'] is Map) {
          _views = Map<String, dynamic>.from(obj['files'] as Map);
        }
      }
    } catch (_) {}
  }

  void _saveViews() {
    _viewsDirty = true;
    _viewsSaveTimer?.cancel();
    _viewsSaveTimer = Timer(const Duration(milliseconds: 250), _pumpViewsWrite);
  }

  Future<void> _pumpViewsWrite() async {
    if (_viewsWriting || !_viewsDirty) return;
    _viewsWriting = true;
    try {
      while (_viewsDirty) {
        _viewsDirty = false;
        final snapshot = <String, dynamic>{
          'version': 1,
          'files': Map<String, dynamic>.from(_views),
        };
        try {
          await _atomicWriteJsonAsync(viewsPath, snapshot);
        } catch (_) {}
      }
    } finally {
      _viewsWriting = false;
    }
  }

  Map<String, dynamic> getAllViews() => Map<String, dynamic>.from(_views);

  Map<String, dynamic> recordView(String relKey) {
    final key = _normKey(relKey);
    final now = DateTime.now().millisecondsSinceEpoch;
    final prev = _views[key];
    final rec = prev is Map ? Map<String, dynamic>.from(prev) : <String, dynamic>{};
    rec['first_viewed_at'] = ((rec['first_viewed_at'] as num?)?.toInt() ?? 0) > 0
        ? (rec['first_viewed_at'] as num).toInt()
        : now;
    rec['last_viewed_at'] = now;
    rec['view_count'] = ((rec['view_count'] as num?)?.toInt() ?? 0) + 1;
    _views[key] = rec;
    _saveViews();
    return {...rec, 'key': key};
  }

  int batchRecordViews(List<String> relKeys) {
    if (relKeys.isEmpty) return 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    var count = 0;
    for (final raw in relKeys) {
      final key = _normKey(raw);
      if (key.isEmpty) continue;
      final prev = _views[key];
      final rec = prev is Map ? Map<String, dynamic>.from(prev) : <String, dynamic>{};
      rec['first_viewed_at'] = ((rec['first_viewed_at'] as num?)?.toInt() ?? 0) > 0
          ? (rec['first_viewed_at'] as num).toInt()
          : now;
      rec['last_viewed_at'] = now;
      rec['view_count'] = ((rec['view_count'] as num?)?.toInt() ?? 0) + 1;
      _views[key] = rec;
      count++;
    }
    if (count > 0) _saveViews();
    return count;
  }

  Map<String, dynamic> recordProgress(
    String relKey, {
    required double positionSec,
    required double durationSec,
    bool markViewed = false,
  }) {
    final key = _normKey(relKey);
    final now = DateTime.now().millisecondsSinceEpoch;
    var pos = max(0.0, positionSec);
    final dur = max(0.0, durationSec);
    if (dur > 0 && pos / dur >= 0.95) pos = 0.0;
    pos = double.parse(pos.toStringAsFixed(2));
    final durR = double.parse(dur.toStringAsFixed(2));
    final shouldView = markViewed || pos >= 3.0;

    final prev = _views[key];
    final rec = prev is Map ? Map<String, dynamic>.from(prev) : <String, dynamic>{};
    if (shouldView) {
      rec['first_viewed_at'] = ((rec['first_viewed_at'] as num?)?.toInt() ?? 0) > 0
          ? (rec['first_viewed_at'] as num).toInt()
          : now;
      final hadViewed = rec.containsKey('last_viewed_at');
      rec['last_viewed_at'] = now;
      if (!hadViewed || ((rec['view_count'] as num?)?.toInt() ?? 0) == 0) {
        rec['view_count'] = 1;
      }
    }
    rec['position_sec'] = pos;
    if (durR > 0) rec['duration_sec'] = durR;
    rec['progress_updated_at'] = now;
    _views[key] = rec;
    _saveViews();
    return {...rec, 'key': key};
  }

  bool deleteViewEntry(String keyOrRel, {bool clearProgressOnly = false}) {
    final kl = _normKey(keyOrRel).toLowerCase();
    String? matched;
    for (final k in _views.keys) {
      if (k.toLowerCase() == kl) {
        matched = k;
        break;
      }
    }
    if (matched == null) return false;
    if (clearProgressOnly) {
      final rec = Map<String, dynamic>.from(_views[matched] as Map);
      rec.remove('position_sec');
      rec.remove('progress_updated_at');
      if (!rec.containsKey('last_viewed_at')) {
        _views.remove(matched);
      } else {
        _views[matched] = rec;
      }
    } else {
      _views.remove(matched);
    }
    _saveViews();
    return true;
  }

  void removeForPath(String relPath) {
    final target = _normKey(relPath).toLowerCase();
    final prefix = '$target/';
    var vChanged = false;
    _views.removeWhere((k, _) {
      final kl = k.toLowerCase();
      final hit = kl == target || kl.startsWith(prefix);
      if (hit) vChanged = true;
      return hit;
    });
    if (vChanged) _saveViews();

    var fChanged = false;
    for (final b in _favs.keys) {
      final before = _favs[b]!.length;
      _favs[b] = _favs[b]!.where((k) {
        final kl = k.toLowerCase();
        return !(kl == target || kl.startsWith(prefix));
      }).toList();
      if (_favs[b]!.length != before) fChanged = true;
    }
    if (fChanged) _saveFavs();
  }

  void renameForPath(String oldRel, String newRel) {
    final o = _normKey(oldRel);
    final n = _normKey(newRel);
    final ol = o.toLowerCase();
    final prefix = '$ol/';

    var vChanged = false;
    final nextViews = <String, dynamic>{};
    _views.forEach((k, v) {
      final kl = k.toLowerCase();
      if (kl == ol) {
        nextViews[n] = v;
        vChanged = true;
      } else if (kl.startsWith(prefix)) {
        nextViews['$n${k.substring(o.length)}'] = v;
        vChanged = true;
      } else {
        nextViews[k] = v;
      }
    });
    if (vChanged) {
      _views = nextViews;
      _saveViews();
    }

    var fChanged = false;
    for (final b in _favs.keys) {
      _favs[b] = _favs[b]!.map((k) {
        final kl = k.toLowerCase();
        if (kl == ol) {
          fChanged = true;
          return n;
        } else if (kl.startsWith(prefix)) {
          fChanged = true;
          return '$n${k.substring(o.length)}';
        }
        return k;
      }).toList();
    }
    if (fChanged) _saveFavs();
  }

  // ---------- Favorites ----------
  void _loadFavs() {
    try {
      final f = File(favsPath);
      if (f.existsSync()) {
        final obj = jsonDecode(_stripBom(f.readAsStringSync()));
        if (obj is Map) {
          for (final b in const ['collections', 'files', 'watch_later']) {
            final arr = obj[b];
            _favs[b] = arr is List ? arr.map((e) => e.toString()).toList() : [];
          }
        }
      }
    } catch (_) {}
  }

  void _saveFavs() {
    _favsDirty = true;
    _favsSaveTimer?.cancel();
    _favsSaveTimer = Timer(const Duration(milliseconds: 250), _pumpFavsWrite);
  }

  Future<void> _pumpFavsWrite() async {
    if (_favsWriting || !_favsDirty) return;
    _favsWriting = true;
    try {
      while (_favsDirty) {
        _favsDirty = false;
        final snapshot = getAllFavorites();
        try {
          await _atomicWriteJsonAsync(favsPath, snapshot);
        } catch (_) {}
      }
    } finally {
      _favsWriting = false;
    }
  }

  Map<String, dynamic> getAllFavorites() => {
        'version': 1,
        'collections': List<String>.from(_favs['collections']!),
        'files': List<String>.from(_favs['files']!),
        'watch_later': List<String>.from(_favs['watch_later']!),
      };

  ({Map<String, dynamic> favorites, bool active}) updateFavorite(
    String action,
    String bucket,
    String key,
  ) {
    if (!_favs.containsKey(bucket)) {
      throw ArgumentError('无效收藏分类：$bucket');
    }
    final nk = _normKey(key);
    final list = _favs[bucket]!;
    final exists = list.contains(nk);
    bool active;
    if (action == 'add') {
      if (!exists) list.insert(0, nk);
      active = true;
    } else if (action == 'remove') {
      list.removeWhere((x) => x == nk);
      active = false;
    } else {
      if (exists) {
        list.removeWhere((x) => x == nk);
        active = false;
      } else {
        list.insert(0, nk);
        active = true;
      }
    }
    _saveFavs();
    return (favorites: getAllFavorites(), active: active);
  }

  Map<String, dynamic> batchUpdateFavorite(
    String action,
    String bucket,
    List<String> keys,
  ) {
    if (!_favs.containsKey(bucket)) {
      throw ArgumentError('无效收藏分类：$bucket');
    }
    final list = _favs[bucket]!;
    var changed = false;
    for (final raw in keys) {
      final nk = _normKey(raw);
      if (nk.isEmpty) continue;
      final exists = list.contains(nk);
      if (action == 'add') {
        if (!exists) {
          list.insert(0, nk);
          changed = true;
        }
      } else if (action == 'remove') {
        if (exists) {
          list.removeWhere((x) => x == nk);
          changed = true;
        }
      } else {
        if (exists) {
          list.removeWhere((x) => x == nk);
        } else {
          list.insert(0, nk);
        }
        changed = true;
      }
    }
    if (changed) _saveFavs();
    return getAllFavorites();
  }

  String _normKey(String p) =>
      p.trim().replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
}
