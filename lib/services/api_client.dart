import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../models/catalog_models.dart';
import '../models/server_profile.dart';
import '../utils/media_sort.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;

  const ApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class CatalogFetchResult {
  final bool notModified;
  final String etag;
  final CatalogData? catalog;

  const CatalogFetchResult({
    required this.notModified,
    required this.etag,
    this.catalog,
  });
}

class ApiClient {
  final ServerProfile profile;
  final http.Client _client = http.Client();

  ApiClient(this.profile);

  void dispose() => _client.close();

  Map<String, String> get authHeaders => {
        if (profile.token.isNotEmpty) 'Authorization': 'Bearer ${profile.token}',
      };

  Uri _uri(String path, [Map<String, String>? query]) {
    return Uri.parse('${profile.baseUrl}$path').replace(queryParameters: query);
  }

  // ---------- URL builders for images, thumbnails & media streams ----------
  String videoThumbUrl(String relPath) =>
      _uri('/api/thumb', {'path': relPath}).toString();

  String imageThumbUrl(String relPath, {int width = 480}) =>
      _uri('/api/imgthumb', {'path': relPath, 'w': width.toString()}).toString();

  String fullMediaUrl(String relPath) =>
      _uri('/api/media', {'path': relPath}).toString();

  String apkDownloadUrl() => _uri('/apk').toString();

  Uri eventsUri() => _uri('/api/events');

  /// URL with query token for external players that cannot send custom headers.
  String externalMediaUrl(String relPath) => _uri('/api/media', {
        'path': relPath,
        if (profile.token.isNotEmpty) 'token': profile.token,
      }).toString();

  /// Chooses thumbnail endpoint for image/GIF/HEIC/BMP or video files.
  String smartThumbUrl(String relPath, {int width = 480}) {
    if (isVideoName(relPath)) return videoThumbUrl(relPath);
    return imageThumbUrl(relPath, width: width);
  }

  /// For full-screen viewing: converts HEIC/HEIF/BMP/AVIF via server, streams JPG/PNG/GIF/WebP directly.
  String viewerImageUrl(String relPath) {
    if (needsServerImageConvert(relPath)) {
      return imageThumbUrl(relPath, width: 1600);
    }
    return fullMediaUrl(relPath);
  }

  // ---------- Public pairing & ping ----------
  static Future<Map<String, dynamic>> pingHost(String host, int port) async {
    final uri = Uri.parse('http://$host:$port/api/ping');
    final resp = await http.get(uri).timeout(const Duration(seconds: 4));
    final body = jsonDecode(utf8.decode(resp.bodyBytes));
    if (resp.statusCode != 200 || body is! Map || body['ok'] != true) {
      throw ApiException(resp.statusCode, '无法连接到服务器');
    }
    return Map<String, dynamic>.from(body);
  }

  static Future<ServerProfile> pair({
    required String host,
    required int port,
    required String pin,
    String serverName = '我的电脑',
    String deviceName = 'Android 手机',
  }) async {
    final uri = Uri.parse('http://$host:$port/api/auth/pair');
    final resp = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'pin': pin.trim(), 'device_name': deviceName}),
        )
        .timeout(const Duration(seconds: 8));
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    if (resp.statusCode != 200 || j['ok'] != true) {
      throw ApiException(resp.statusCode, (j['error'] ?? '配对失败').toString());
    }
    final sid = (j['server_id'] ?? '$host:$port').toString();
    final hostname = (j['hostname'] ?? serverName).toString();
    return ServerProfile(
      id: sid.isNotEmpty ? sid : '$host:$port',
      name: hostname.isNotEmpty ? hostname : serverName,
      host: host,
      port: (j['port'] as num?)?.toInt() ?? port,
      token: (j['token'] ?? '').toString(),
      serverId: sid,
      addedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// Races candidate hosts (e.g. from a multi-NIC PC QR code) to find the
  /// first reachable LAN IP, then pairs against it.
  static Future<ServerProfile> pairWithCandidates({
    required List<String> hosts,
    required int port,
    required String pin,
    String serverName = '我的电脑',
    String deviceName = 'Android 手机',
  }) async {
    final clean = <String>[];
    for (final h in hosts) {
      final t = h.trim();
      if (t.isNotEmpty && !clean.contains(t)) clean.add(t);
    }
    if (clean.isEmpty) {
      throw const ApiException(0, '电脑 IP 地址不能为空');
    }
    if (clean.length == 1) {
      return pair(
        host: clean.first,
        port: port,
        pin: pin,
        serverName: serverName,
        deviceName: deviceName,
      );
    }
    final winner = Completer<String?>();
    var remaining = clean.length;
    for (final h in clean) {
      pingHost(h, port).then((_) {
        if (!winner.isCompleted) winner.complete(h);
      }).catchError((_) {
        remaining--;
        if (remaining == 0 && !winner.isCompleted) {
          winner.complete(null);
        }
      });
    }
    final chosen = await winner.future ?? clean.first;
    return pair(
      host: chosen,
      port: port,
      pin: pin,
      serverName: serverName,
      deviceName: deviceName,
    );
  }

  // ---------- Disk cache for catalog JSON ----------
  Future<File> _catalogCacheFile() async {
    final dir = await getApplicationSupportDirectory();
    final safeId = profile.id.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return File('${dir.path}${Platform.pathSeparator}catalog_$safeId.json');
  }

  Future<CatalogData?> loadCachedCatalog() async {
    try {
      final f = await _catalogCacheFile();
      if (!await f.exists()) return null;
      final text = await f.readAsString();
      final j = jsonDecode(text);
      if (j is Map && j['ok'] == true) {
        return CatalogData.fromJson(Map<String, dynamic>.from(j));
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveCachedCatalog(List<int> rawJsonBytes) async {
    try {
      final f = await _catalogCacheFile();
      final tmp = File('${f.path}.tmp');
      await tmp.writeAsBytes(rawJsonBytes, flush: true);
      await tmp.rename(f.path);
    } catch (_) {}
  }

  // ---------- Core API endpoints ----------
  Future<CatalogFetchResult> fetchCatalog({String? ifNoneMatch}) async {
    final headers = <String, String>{
      ...authHeaders,
      'Accept-Encoding': 'gzip',
      if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
        'If-None-Match': ifNoneMatch,
    };
    final resp = await _client
        .get(_uri('/api/catalog'), headers: headers)
        .timeout(const Duration(seconds: 25));

    if (resp.statusCode == 304) {
      return CatalogFetchResult(
        notModified: true,
        etag: resp.headers['etag'] ?? ifNoneMatch ?? '',
      );
    }
    if (resp.statusCode != 200) {
      throw _errorFromResponse(resp);
    }
    // `http` package transparently decompresses gzip when Content-Encoding: gzip is set
    final bytes = resp.bodyBytes;
    final j = jsonDecode(utf8.decode(bytes));
    if (j is! Map || j['ok'] != true) {
      throw const ApiException(500, '目录数据解析失败');
    }
    await _saveCachedCatalog(bytes);
    return CatalogFetchResult(
      notModified: false,
      etag: resp.headers['etag'] ?? '',
      catalog: CatalogData.fromJson(Map<String, dynamic>.from(j)),
    );
  }

  Future<Map<String, ViewRecord>> fetchViews() async {
    final resp = await _client
        .get(_uri('/api/views'), headers: authHeaders)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final files = (j['files'] as Map?) ?? const {};
    final out = <String, ViewRecord>{};
    files.forEach((k, v) {
      if (v is Map) {
        out[k.toString()] = ViewRecord.fromJson(Map<String, dynamic>.from(v));
      }
    });
    return out;
  }

  Future<ViewRecord> recordView(String relPath) async {
    final resp = await _client
        .post(
          _uri('/api/view'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'path': relPath}),
        )
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    return ViewRecord(
      firstViewedAt: (j['first_viewed_at'] as num?)?.toInt() ?? 0,
      lastViewedAt: (j['viewed_at'] as num?)?.toInt() ?? 0,
      viewCount: (j['view_count'] as num?)?.toInt() ?? 1,
      positionSec: (j['position_sec'] as num?)?.toDouble() ?? 0,
      durationSec: (j['duration_sec'] as num?)?.toDouble() ?? 0,
    );
  }

  Future<void> batchRecordViews(List<String> relPaths) async {
    if (relPaths.isEmpty) return;
    final resp = await _client
        .post(
          _uri('/api/view'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'paths': relPaths}),
        )
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
  }

  Future<ViewRecord?> reportProgress({
    required String relPath,
    required double positionSec,
    required double durationSec,
    bool markViewed = false,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/progress'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'path': relPath,
            'position_sec': positionSec,
            'duration_sec': durationSec,
            'mark_viewed': markViewed,
          }),
        )
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) return null;
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final rec = j['record'];
    if (rec is Map) {
      return ViewRecord.fromJson(Map<String, dynamic>.from(rec));
    }
    return null;
  }

  Future<void> deleteViewEntry(String key, {bool clearProgressOnly = false}) async {
    final resp = await _client
        .post(
          _uri('/api/views/delete'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'key': key,
            'clear_progress_only': clearProgressOnly,
          }),
        )
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
  }

  Future<FavoritesState> fetchFavorites() async {
    final resp = await _client
        .get(_uri('/api/favorites'), headers: authHeaders)
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final fav = j['favorites'];
    if (fav is Map) {
      return FavoritesState.fromJson(Map<String, dynamic>.from(fav));
    }
    return const FavoritesState();
  }

  Future<FavoritesState> updateFavorite({
    required String action,
    required String bucket,
    required String key,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/favorites'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'action': action, 'bucket': bucket, 'key': key}),
        )
        .timeout(const Duration(seconds: 8));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final fav = j['favorites'];
    if (fav is Map) {
      return FavoritesState.fromJson(Map<String, dynamic>.from(fav));
    }
    return const FavoritesState();
  }

  Future<FavoritesState> batchUpdateFavorite({
    required String action,
    required String bucket,
    required List<String> keys,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/favorites'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'action': action, 'bucket': bucket, 'keys': keys}),
        )
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final fav = j['favorites'];
    if (fav is Map) {
      return FavoritesState.fromJson(Map<String, dynamic>.from(fav));
    }
    return const FavoritesState();
  }

  Future<List<FileEntry>> syncDirList(
    String nodeRel, {
    List<String> excludes = const [],
  }) async {
    final qp = <String, dynamic>{'path': nodeRel};
    final uri = Uri.parse('${profile.baseUrl}/api/list').replace(
      queryParameters: {
        ...qp,
        if (excludes.isNotEmpty) 'exclude': excludes,
      },
    );
    final resp = await _client
        .get(uri, headers: authHeaders)
        .timeout(const Duration(seconds: 25));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final rawFiles = (j['files'] as List?) ?? const [];
    return rawFiles
        .whereType<List>()
        .map((e) => FileEntry.fromTuple(nodeRel, e))
        .toList();
  }

  Future<(String title, List<Gallery3x3Item> items)> fetchGallery3x3(
    String galleryHrefOrRel,
  ) async {
    final resp = await _client
        .get(
          _uri('/api/gallery', {'href': galleryHrefOrRel}),
          headers: authHeaders,
        )
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final title = (j['title'] ?? '3×3 预览画廊').toString();
    final items = (j['items'] as List?)
            ?.whereType<Map>()
            .map((e) => Gallery3x3Item.fromJson(Map<String, dynamic>.from(e)))
            .toList() ??
        const [];
    return (title, items);
  }

  Future<Map<String, dynamic>> deletePath(
    String pathOrRel, {
    bool permanent = false,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/delete'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'path': pathOrRel, 'permanent': permanent}),
        )
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> deletePaths(
    List<String> paths, {
    bool permanent = false,
  }) async {
    final resp = await _client
        .post(
          _uri('/api/delete'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'paths': paths, 'permanent': permanent}),
        )
        .timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>?> fetchLanAppVersion() async {
    try {
      final resp = await _client
          .get(_uri('/api/app/version'), headers: authHeaders)
          .timeout(const Duration(seconds: 4));
      if (resp.statusCode != 200) return null;
      final j = jsonDecode(utf8.decode(resp.bodyBytes));
      if (j is Map && j['ok'] == true) {
        return Map<String, dynamic>.from(j);
      }
    } catch (_) {}
    return null;
  }

  Future<Map<String, dynamic>> renameFolder(
    String pathOrRel,
    String newName,
  ) async {
    final resp = await _client
        .post(
          _uri('/api/rename'),
          headers: {...authHeaders, 'Content-Type': 'application/json'},
          body: jsonEncode({'path': pathOrRel, 'new_name': newName}),
        )
        .timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) throw _errorFromResponse(resp);
    return jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
  }

  ApiException _errorFromResponse(http.Response resp) {
    try {
      final j = jsonDecode(utf8.decode(resp.bodyBytes));
      if (j is Map && j['error'] != null) {
        return ApiException(resp.statusCode, j['error'].toString());
      }
    } catch (_) {}
    return ApiException(resp.statusCode, '请求失败 (${resp.statusCode})');
  }
}
