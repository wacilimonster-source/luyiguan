import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../utils/formatters.dart';
import '../utils/media_sort.dart';
import 'local_library_scanner.dart';
import 'local_media_store.dart';
import 'local_thumb_service.dart';
import 'win_recycle_bin.dart';

/// Scores a network interface & IPv4 address for LAN pairing suitability.
/// Physical Wi-Fi / Ethernet RFC1918 addresses score highest; virtual adapters
/// (WSL, Hyper-V, VMware, VirtualBox, Clash/Mihomo TUN, Tailscale, ZeroTier)
/// and benchmark/CGNAT ranges are deprioritized so QR codes pick the real LAN.
int scoreLanInterface(String ifaceName, String ip) {
  var score = 0;
  final name = ifaceName.toLowerCase();

  // Virtual / VPN / tunnel adapter keywords
  const virtualKeywords = [
    'vethernet',
    'wsl',
    'vmware',
    'virtualbox',
    'vbox',
    'hyper-v',
    'docker',
    'clash',
    'mihomo',
    'meta',
    'wintun',
    'wireguard',
    'tailscale',
    'zerotier',
    'openvpn',
    'nordlynx',
    'hamachi',
    'radmin',
    'loopback',
    'teredo',
    'isatap',
    'utun',
    'tun',
    'tap',
    'virtual',
  ];
  for (final kw in virtualKeywords) {
    if (name.contains(kw)) {
      score -= 1000;
      break;
    }
  }

  // Physical adapter keywords
  const physicalKeywords = [
    'wi-fi',
    'wifi',
    'wlan',
    'wireless',
    'ethernet',
    '以太网',
    '无线',
    '本地连接',
  ];
  for (final kw in physicalKeywords) {
    if (name.contains(kw)) {
      score += 120;
      break;
    }
  }

  // IPv4 range preference
  if (ip.startsWith('192.168.')) {
    score += 300;
  } else if (ip.startsWith('10.')) {
    score += 200;
  } else if (ip.startsWith('198.18.') || ip.startsWith('198.19.')) {
    // Fake-IP benchmark range used by Clash / proxy TUNs
    score -= 900;
  } else {
    final parts = ip.split('.');
    if (parts.length == 4) {
      final a = int.tryParse(parts[0]) ?? 0;
      final b = int.tryParse(parts[1]) ?? 0;
      if (a == 172 && b >= 16 && b <= 31) {
        score += 150;
      } else if (a == 100 && b >= 64 && b <= 127) {
        // CGNAT range used by Tailscale / carrier NAT
        score -= 400;
      }
    }
  }
  return score;
}

/// Embedded pure-Dart HTTP (0.0.0.0:8765) + UDP auto-discovery (8766) server
/// inside the Windows Flutter desktop EXE. 100% protocol-compatible with AV Pocket Android APK.
class EmbeddedLanServer {
  static const int defaultHttpPort = 8765;
  static const int defaultUdpPort = 8766;
  static const List<String> features = [
    'delete', 'media', 'list', 'delete_dir', 'views', 'rename',
    'catalog', 'progress', 'favorites', 'imgthumb', 'gallery', 'pair',
    'app_version', 'events', 'batch',
  ];

  final String mediaRoot;
  final LocalMediaStore store;
  final LocalThumbService thumbs;
  final int httpPort;
  final int udpPort;
  final void Function()? onDataChanged;

  HttpServer? _http;
  RawDatagramSocket? _udp;
  bool _running = false;
  final Set<HttpResponse> _sseClients = {};
  Timer? _sseKeepAliveTimer;

  Map<String, dynamic>? _catalogRaw;
  List<int> _catalogBytes = const [];
  List<int> _catalogGz = const [];
  String _catalogEtag = '';

  EmbeddedLanServer({
    required this.mediaRoot,
    required this.store,
    required this.thumbs,
    this.httpPort = defaultHttpPort,
    this.udpPort = defaultUdpPort,
    this.onDataChanged,
  });

  bool get isRunning => _running;

  void updateCatalog(Map<String, dynamic> raw, {bool broadcast = false}) {
    final prevEtag = _catalogEtag;
    _catalogRaw = raw;
    _catalogBytes = utf8.encode(jsonEncode(raw));
    _catalogGz = gzip.encode(_catalogBytes);
    final hash = sha1.convert(_catalogBytes).toString().substring(0, 16);
    _catalogEtag = '"cat-$hash"';
    if (broadcast && _catalogEtag != prevEtag) {
      broadcastEvent('catalog_updated', {'etag': _catalogEtag});
    }
  }

  /// Pushes a lightweight Server-Sent Event to all connected LAN clients.
  void broadcastEvent(String type, [Map<String, dynamic>? data]) {
    if (_sseClients.isEmpty) return;
    final payload = jsonEncode({'type': type, ...?data});
    final chunk = utf8.encode('event: $type\ndata: $payload\n\n');
    final dead = <HttpResponse>[];
    for (final client in List<HttpResponse>.from(_sseClients)) {
      try {
        client.add(chunk);
      } catch (_) {
        dead.add(client);
      }
    }
    for (final d in dead) {
      _sseClients.remove(d);
      try {
        d.close();
      } catch (_) {}
    }
  }

  Map<String, dynamic>? get catalogRaw => _catalogRaw;

  Future<void> start() async {
    if (_running) return;
    _http = await HttpServer.bind(
      InternetAddress.anyIPv4,
      httpPort,
      shared: true,
    );
    _http!.listen(_handleRequest, onError: (_) {});

    try {
      _udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        udpPort,
        reuseAddress: true,
      );
      _udp!.broadcastEnabled = true;
      _udp!.listen(_handleUdp, onError: (_) {});
    } catch (_) {
      // UDP port busy should not prevent HTTP LAN server from running.
    }
    _sseKeepAliveTimer?.cancel();
    _sseKeepAliveTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (_sseClients.isEmpty) return;
      final ping = utf8.encode(': ping\n\n');
      final dead = <HttpResponse>[];
      for (final c in List<HttpResponse>.from(_sseClients)) {
        try {
          c.add(ping);
        } catch (_) {
          dead.add(c);
        }
      }
      for (final d in dead) {
        _sseClients.remove(d);
      }
    });
    _running = true;
  }

  Future<void> stop() async {
    _running = false;
    _sseKeepAliveTimer?.cancel();
    _sseKeepAliveTimer = null;
    for (final c in List<HttpResponse>.from(_sseClients)) {
      try {
        await c.close();
      } catch (_) {}
    }
    _sseClients.clear();
    try {
      await _http?.close(force: true);
    } catch (_) {}
    _http = null;
    try {
      _udp?.close();
    } catch (_) {}
    _udp = null;
  }

  static Future<List<String>> getLanIps() async {
    final candidates = <({String ip, int score})>[];
    final seen = <String>{};
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (!ip.startsWith('127.') && !ip.startsWith('169.254.') && ip != '0.0.0.0') {
            if (seen.add(ip)) {
              candidates.add((ip: ip, score: scoreLanInterface(iface.name, ip)));
            }
          }
        }
      }
    } catch (_) {}
    candidates.sort((a, b) => b.score.compareTo(a.score));
    final ips = candidates.map((e) => e.ip).toList();
    if (ips.isEmpty) ips.add('127.0.0.1');
    return ips;
  }

  static Future<bool> configureWindowsFirewall({
    int httpPort = defaultHttpPort,
    int udpPort = defaultUdpPort,
  }) async {
    if (!Platform.isWindows) return false;
    final inner =
        "Remove-NetFirewallRule -DisplayName 'AV Pocket HTTP $httpPort' -ErrorAction SilentlyContinue; "
        "Remove-NetFirewallRule -DisplayName 'AV Pocket Discovery UDP $udpPort' -ErrorAction SilentlyContinue; "
        "New-NetFirewallRule -DisplayName 'AV Pocket HTTP $httpPort' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $httpPort -Profile Private | Out-Null; "
        "New-NetFirewallRule -DisplayName 'AV Pocket Discovery UDP $udpPort' -Direction Inbound -Action Allow -Protocol UDP -LocalPort $udpPort -Profile Private | Out-Null;";
    try {
      final res = await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-Command',
          "Start-Process powershell -Verb RunAs -Wait -ArgumentList '-NoProfile -Command \"$inner\"'",
        ],
        runInShell: false,
      );
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  Future<void> _handleUdp(RawSocketEvent event) async {
    if (event != RawSocketEvent.read || _udp == null) return;
    Datagram? dg;
    try {
      dg = _udp!.receive();
    } catch (_) {
      return;
    }
    if (dg == null) return;
    final text = utf8.decode(dg.data, allowMalformed: true);
    if (!text.contains('AV_POCKET_DISCOVER')) return;

    final ips = await getLanIps();
    final reply = jsonEncode({
      'type': 'av_pocket_server',
      'server_id': store.serverId,
      'name': Platform.localHostname,
      'ip': ips.first,
      'ips': ips,
      'port': httpPort,
      'version': 10,
      'requires_pin': true,
    });
    try {
      _udp!.send(utf8.encode(reply), dg.address, dg.port);
    } catch (_) {}
  }

  bool _isLocal(HttpRequest req) {
    final ip = req.connectionInfo?.remoteAddress.address ?? '';
    return ip == '127.0.0.1' || ip == '::1' || ip == '::ffff:127.0.0.1';
  }

  String _extractToken(HttpRequest req) {
    final auth = req.headers.value('authorization') ?? '';
    if (auth.toLowerCase().startsWith('bearer ')) {
      final t = auth.substring(7).trim();
      if (t.isNotEmpty) return t;
    }
    return (req.uri.queryParameters['token'] ?? '').trim();
  }

  bool _isAuthed(HttpRequest req) {
    if (_isLocal(req)) return true;
    return store.verifyToken(_extractToken(req));
  }

  String _safeResolve(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) throw const FormatException('路径不能为空');
    final rootNorm = Directory(mediaRoot).absolute.path.replaceAll(RegExp(r'[\\/]+$'), '');
    final rootLower = rootNorm.toLowerCase();

    String candidate;
    final isAbs = RegExp(r'^[A-Za-z]:[\\/]').hasMatch(trimmed) || trimmed.startsWith(r'\\');
    if (isAbs) {
      candidate = File(trimmed).absolute.path;
    } else {
      final rel = trimmed.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
      candidate = File('$rootNorm${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}')
          .absolute
          .path;
    }
    // Canonicalize .. segments
    candidate = Uri.file(candidate).toFilePath(windows: Platform.isWindows);
    candidate = candidate.replaceAll(RegExp(r'[\\/]+$'), '');
    final candLower = candidate.toLowerCase();
    if (candLower != rootLower && !candLower.startsWith('$rootLower${Platform.pathSeparator}')) {
      throw const FormatException('路径超出允许范围');
    }
    return candidate;
  }

  bool _isProtected(String absPath) {
    final rootNorm = Directory(mediaRoot).absolute.path.replaceAll(RegExp(r'[\\/]+$'), '');
    final p = absPath.toLowerCase();
    final r = rootNorm.toLowerCase();
    if (p == r) return true;
    for (final sub in const ['_工具', 'av_pocket', '.git']) {
      final sp = '$r${Platform.pathSeparator}$sub'.toLowerCase();
      if (p == sp || p.startsWith('$sp${Platform.pathSeparator}')) return true;
    }
    return false;
  }

  String _relFromAbs(String absPath) {
    final rootNorm = Directory(mediaRoot).absolute.path.replaceAll(RegExp(r'[\\/]+$'), '');
    final stripped = absPath.substring(rootNorm.length).replaceFirst(RegExp(r'^[\\/]+'), '');
    return stripped.replaceAll('\\', '/');
  }

  void _cors(HttpResponse res) {
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Headers', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, POST, HEAD, OPTIONS');
  }

  Future<void> _sendJson(HttpRequest req, Map<String, dynamic> obj, {int status = 200}) async {
    final res = req.response;
    final body = utf8.encode(jsonEncode(obj));
    res.statusCode = status;
    res.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
    res.headers.set('Content-Length', body.length.toString());
    res.headers.set('Cache-Control', 'no-store');
    _cors(res);
    if (req.method != 'HEAD') res.add(body);
    await res.close();
  }

  Future<void> _sendBytes(
    HttpRequest req,
    List<int> bytes, {
    int status = 200,
    required String contentType,
    String cacheControl = 'no-store',
    Map<String, String>? extraHeaders,
  }) async {
    final res = req.response;
    res.statusCode = status;
    res.headers.set('Content-Type', contentType);
    res.headers.set('Content-Length', bytes.length.toString());
    res.headers.set('Cache-Control', cacheControl);
    extraHeaders?.forEach((k, v) => res.headers.set(k, v));
    _cors(res);
    if (req.method != 'HEAD') res.add(bytes);
    await res.close();
  }

  Future<Map<String, dynamic>> _readJsonBody(HttpRequest req) async {
    final raw = await utf8.decoder.bind(req).join();
    if (raw.trim().isEmpty) return {};
    final obj = jsonDecode(raw);
    return obj is Map ? Map<String, dynamic>.from(obj) : {};
  }

  String _guessMime(String path) {
    final ext = fileExtLabel(path).toLowerCase();
    switch (ext) {
      case 'mp4':
      case 'm4v':
        return 'video/mp4';
      case 'mov':
        return 'video/quicktime';
      case 'mkv':
        return 'video/x-matroska';
      case 'avi':
        return 'video/x-msvideo';
      case 'wmv':
        return 'video/x-ms-wmv';
      case 'flv':
        return 'video/x-flv';
      case 'ts':
        return 'video/mp2t';
      case 'webm':
        return 'video/webm';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'gif':
        return 'image/gif';
      case 'webp':
        return 'image/webp';
      case 'bmp':
        return 'image/bmp';
      case 'heic':
        return 'image/heic';
      case 'heif':
        return 'image/heif';
      case 'apk':
        return 'application/vnd.android.package-archive';
      default:
        return 'application/octet-stream';
    }
  }

  Future<void> _sendFileStream(
    HttpRequest req,
    File file, {
    String? contentType,
    Map<String, String>? extraHeaders,
  }) async {
    final res = req.response;
    final fileSize = await file.length();
    final rng = req.headers.value('range');
    var start = 0;
    var end = fileSize - 1;
    var code = 200;

    if (rng != null && fileSize > 0) {
      final m = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(rng.trim());
      if (m != null) {
        final sStr = m.group(1) ?? '';
        final eStr = m.group(2) ?? '';
        if (sStr.isNotEmpty) {
          start = int.parse(sStr);
          end = eStr.isNotEmpty ? int.parse(eStr) : fileSize - 1;
        } else if (eStr.isNotEmpty) {
          final len = int.parse(eStr);
          start = (fileSize - len).clamp(0, fileSize - 1);
          end = fileSize - 1;
        }
        if (start >= fileSize || end < start) {
          res.statusCode = 416;
          res.headers.set('Content-Range', 'bytes */$fileSize');
          _cors(res);
          await res.close();
          return;
        }
        if (end >= fileSize) end = fileSize - 1;
        code = 206;
      }
    }

    final length = fileSize > 0 ? (end - start + 1) : 0;
    res.statusCode = code;
    res.headers.set('Content-Type', contentType ?? _guessMime(file.path));
    res.headers.set('Accept-Ranges', 'bytes');
    res.headers.set('Content-Length', length.toString());
    res.headers.set('Cache-Control', 'no-store');
    if (code == 206) {
      res.headers.set('Content-Range', 'bytes $start-$end/$fileSize');
    }
    extraHeaders?.forEach((k, v) => res.headers.set(k, v));
    _cors(res);

    if (req.method == 'HEAD' || length == 0) {
      await res.close();
      return;
    }

    try {
      await res.addStream(file.openRead(start, end + 1));
    } catch (_) {}
    try {
      await res.close();
    } catch (_) {}
  }

  Map<String, dynamic> getAppVersionInfo() {
    var version = '1.1.0';
    var build = 2;
    var notes = '';
    var updatedAt = 0;

    final vf = File(store.appVersionPath);
    if (vf.existsSync()) {
      try {
        final obj = jsonDecode(vf.readAsStringSync().replaceFirst('\uFEFF', ''));
        if (obj is Map) {
          version = (obj['version'] ?? version).toString().trim();
          build = (obj['build'] as num?)?.toInt() ?? build;
          notes = (obj['notes'] ?? '').toString();
          updatedAt = (obj['updated_at'] as num?)?.toInt() ?? 0;
        }
      } catch (_) {}
    }

    final apkFile = File(store.apkPath);
    final apkAvail = apkFile.existsSync();
    final apkSize = apkAvail ? apkFile.lengthSync() : 0;
    if (apkAvail && updatedAt == 0) {
      updatedAt = apkFile.lastModifiedSync().millisecondsSinceEpoch;
    }
    return {
      'ok': true,
      'version': version,
      'build': build,
      'notes': notes,
      'updated_at': updatedAt,
      'apk_available': apkAvail,
      'apk_size': apkSize,
      'download_path': '/apk',
      'repo': 'wacilimonster-source/luyiguan',
    };
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      if (req.method == 'OPTIONS') {
        req.response.statusCode = 204;
        _cors(req.response);
        await req.response.close();
        return;
      }

      final path = req.uri.path;
      final q = req.uri.queryParameters;

      // Public ping
      if (path == '/api/ping') {
        return await _sendJson(req, {
          'ok': true,
          'version': 10,
          'server_id': store.serverId,
          'hostname': Platform.localHostname,
          'port': httpPort,
          'features': features,
          'auth_required': !_isLocal(req),
          'authenticated': _isAuthed(req),
        });
      }

      // Public LAN pairing endpoint
      if (path == '/api/auth/pair' && req.method == 'POST') {
        final ip = req.connectionInfo?.remoteAddress.address ?? 'unknown';
        if (!store.checkPairRateLimit(ip)) {
          return await _sendJson(req, {'ok': false, 'error': '尝试次数过多，请 1 分钟后再试'}, status: 429);
        }
        final body = await _readJsonBody(req);
        final pin = (body['pin'] ?? '').toString().trim();
        final deviceName = (body['device_name'] ?? 'Android 设备').toString();
        if (!store.verifyPin(pin)) {
          store.recordPairFailure(ip);
          return await _sendJson(req, {'ok': false, 'error': 'PIN 码不正确'}, status: 403);
        }
        store.clearPairFailures(ip);
        final tok = store.issueToken(deviceName);
        onDataChanged?.call();
        return await _sendJson(req, {
          'ok': true,
          'token': tok,
          'server_id': store.serverId,
          'hostname': Platform.localHostname,
          'port': httpPort,
        });
      }

      // APK download endpoint
      if (path == '/apk') {
        final pin = (q['pin'] ?? '').trim();
        final allowed = _isLocal(req) || _isAuthed(req) || (pin.isNotEmpty && store.verifyPin(pin));
        if (!allowed) {
          return await _sendJson(req, {'ok': false, 'error': '需要有效 PIN 或令牌才能下载 APK'}, status: 401);
        }
        final apk = File(store.apkPath);
        if (!await apk.exists()) {
          return await _sendJson(req, {'ok': false, 'error': '尚未找到 AV_Pocket.apk'}, status: 404);
        }
        return await _sendFileStream(
          req,
          apk,
          contentType: 'application/vnd.android.package-archive',
          extraHeaders: {'Content-Disposition': 'attachment; filename="AV_Pocket.apk"'},
        );
      }

      // Everything else requires localhost or valid token
      if (!_isAuthed(req)) {
        return await _sendJson(req, {'ok': false, 'error': '未授权，请先配对'}, status: 401);
      }

      if (path == '/api/app/version') {
        return await _sendJson(req, getAppVersionInfo());
      }

      if (path == '/api/events') {
        final res = req.response;
        res.statusCode = 200;
        res.bufferOutput = false;
        res.headers.set('Content-Type', 'text/event-stream; charset=utf-8');
        res.headers.set('Cache-Control', 'no-cache');
        res.headers.set('Connection', 'keep-alive');
        _cors(res);
        _sseClients.add(res);
        try {
          res.add(utf8.encode('event: connected\ndata: {"ok":true}\n\n'));
        } catch (_) {
          _sseClients.remove(res);
          return;
        }
        res.done.whenComplete(() => _sseClients.remove(res));
        return;
      }

      if (path == '/api/catalog') {
        if (_catalogBytes.isEmpty) {
          final raw = await LocalLibraryScanner.scanToRawJson(mediaRoot);
          updateCatalog(raw);
        }
        final inm = (req.headers.value('if-none-match') ?? '').trim();
        if (inm.isNotEmpty && inm == _catalogEtag) {
          req.response.statusCode = 304;
          req.response.headers.set('ETag', _catalogEtag);
          req.response.headers.set('Vary', 'Accept-Encoding');
          _cors(req.response);
          await req.response.close();
          return;
        }
        final ae = (req.headers.value('accept-encoding') ?? '').toLowerCase();
        if (ae.contains('gzip')) {
          return await _sendBytes(
            req,
            _catalogGz,
            contentType: 'application/json; charset=utf-8',
            cacheControl: 'no-cache',
            extraHeaders: {
              'ETag': _catalogEtag,
              'Content-Encoding': 'gzip',
              'Vary': 'Accept-Encoding',
            },
          );
        }
        return await _sendBytes(
          req,
          _catalogBytes,
          contentType: 'application/json; charset=utf-8',
          cacheControl: 'no-cache',
          extraHeaders: {'ETag': _catalogEtag, 'Vary': 'Accept-Encoding'},
        );
      }

      if (path == '/api/views' || (path == '/api/progress' && req.method != 'POST')) {
        return await _sendJson(req, {
          'ok': true,
          'files': store.getAllViews(),
          'server_time': DateTime.now().millisecondsSinceEpoch,
        });
      }

      if (path == '/api/view' && req.method == 'POST') {
        final body = await _readJsonBody(req);
        final rawPaths = body['paths'];
        if (rawPaths is List) {
          final rels = <String>[];
          for (final item in rawPaths) {
            final abs = _safeResolve(item.toString());
            if (!_isProtected(abs)) rels.add(_relFromAbs(abs));
          }
          final count = store.batchRecordViews(rels);
          onDataChanged?.call();
          broadcastEvent('views_updated');
          return await _sendJson(req, {'ok': true, 'count': count});
        }
        final abs = _safeResolve((body['path'] ?? '').toString());
        if (_isProtected(abs)) return await _sendJson(req, {'ok': false, 'error': '受保护路径'}, status: 403);
        final rec = store.recordView(_relFromAbs(abs));
        onDataChanged?.call();
        broadcastEvent('views_updated');
        return await _sendJson(req, {
          'ok': true,
          'view_key': rec['key'],
          'viewed_at': rec['last_viewed_at'],
          'first_viewed_at': rec['first_viewed_at'],
          'view_count': rec['view_count'],
          'position_sec': rec['position_sec'] ?? 0,
          'duration_sec': rec['duration_sec'] ?? 0,
        });
      }

      if (path == '/api/progress' && req.method == 'POST') {
        final body = await _readJsonBody(req);
        final abs = _safeResolve((body['path'] ?? '').toString());
        if (_isProtected(abs)) return await _sendJson(req, {'ok': false, 'error': '受保护路径'}, status: 403);
        final rec = store.recordProgress(
          _relFromAbs(abs),
          positionSec: (body['position_sec'] as num?)?.toDouble() ?? 0,
          durationSec: (body['duration_sec'] as num?)?.toDouble() ?? 0,
          markViewed: body['mark_viewed'] == true,
        );
        onDataChanged?.call();
        broadcastEvent('views_updated');
        return await _sendJson(req, {'ok': true, 'view_key': rec['key'], 'record': rec});
      }

      if (path == '/api/views/delete' && req.method == 'POST') {
        final body = await _readJsonBody(req);
        final key = (body['key'] ?? body['path'] ?? '').toString();
        final clearOnly = body['clear_progress_only'] == true;
        final removed = store.deleteViewEntry(key, clearProgressOnly: clearOnly);
        onDataChanged?.call();
        broadcastEvent('views_updated');
        return await _sendJson(req, {'ok': true, 'removed': removed});
      }

      if (path == '/api/favorites') {
        if (req.method == 'POST') {
          final body = await _readJsonBody(req);
          final action = (body['action'] ?? 'toggle').toString();
          final bucket = (body['bucket'] ?? 'files').toString();
          final rawKeys = body['keys'];
          if (rawKeys is List) {
            final favs = store.batchUpdateFavorite(
              action,
              bucket,
              rawKeys.map((e) => e.toString()).toList(),
            );
            onDataChanged?.call();
            broadcastEvent('favorites_updated');
            return await _sendJson(req, {'ok': true, 'favorites': favs});
          }
          final res = store.updateFavorite(
            action,
            bucket,
            (body['key'] ?? '').toString(),
          );
          onDataChanged?.call();
          broadcastEvent('favorites_updated');
          return await _sendJson(req, {'ok': true, 'active': res.active, 'favorites': res.favorites});
        }
        return await _sendJson(req, {'ok': true, 'favorites': store.getAllFavorites()});
      }

      if (path == '/api/thumb') {
        final abs = _safeResolve(q['path'] ?? '');
        if (_isProtected(abs)) return await _sendJson(req, {'ok': false, 'error': '受保护路径'}, status: 403);
        if (!isVideoName(abs)) return await _sendJson(req, {'ok': false, 'error': '非视频文件'}, status: 404);
        final bytes = await thumbs.getVideoThumb(abs);
        if (bytes == null) return await _sendJson(req, {'ok': false, 'error': '抽帧失败'}, status: 404);
        return await _sendBytes(
          req,
          bytes,
          contentType: 'image/jpeg',
          cacheControl: 'public, max-age=604800, immutable',
        );
      }

      if (path == '/api/imgthumb') {
        final abs = _safeResolve(q['path'] ?? '');
        if (_isProtected(abs)) return await _sendJson(req, {'ok': false, 'error': '受保护路径'}, status: 403);
        if (!isImageName(abs)) return await _sendJson(req, {'ok': false, 'error': '非图片文件'}, status: 404);
        final w = int.tryParse(q['w'] ?? '480') ?? 480;
        final bytes = await thumbs.getImageThumb(abs, width: w);
        if (bytes == null) return await _sendJson(req, {'ok': false, 'error': '缩略图生成失败'}, status: 404);
        return await _sendBytes(
          req,
          bytes,
          contentType: 'image/jpeg',
          cacheControl: 'public, max-age=604800, immutable',
        );
      }

      if (path == '/api/media') {
        final abs = _safeResolve(q['path'] ?? '');
        if (_isProtected(abs)) return await _sendJson(req, {'ok': false, 'error': '受保护路径'}, status: 403);
        final f = File(abs);
        if (!await f.exists()) return await _sendJson(req, {'ok': false, 'error': '文件不存在'}, status: 404);
        return await _sendFileStream(req, f);
      }

      if (path == '/api/gallery') {
        final href = q['href'] ?? q['path'] ?? '';
        final parsed = parseGalleryLocal(href);
        return await _sendJson(req, parsed);
      }

      if (path == '/api/list') {
        final excludes = req.uri.queryParametersAll['exclude'] ?? const [];
        return await _sendJson(req, scanDirLocal(q['path'] ?? '', excludes: excludes));
      }

      if (path == '/api/delete' && req.method == 'POST') {
        final body = await _readJsonBody(req);
        final permanent = body['permanent'] == true;
        final rawPaths = body['paths'];
        if (rawPaths is List) {
          final targets = rawPaths.map((e) => e.toString()).toList();
          final deleted = await deletePathsLocal(targets, permanent: permanent);
          return await _sendJson(req, {
            'ok': true,
            'deleted': deleted,
            'requested': targets.length,
            'permanent': permanent,
            'synced': true,
          });
        }
        final single = (body['path'] ?? '').toString();
        final abs = _safeResolve(single);
        if (_isProtected(abs)) {
          return await _sendJson(req, {'ok': false, 'error': '受保护路径禁止删除'}, status: 403);
        }
        if (!FileSystemEntity.isDirectorySync(abs) && !await File(abs).exists()) {
          return await _sendJson(req, {'ok': false, 'error': '文件不存在'}, status: 404);
        }
        await deletePathsLocal([single], permanent: permanent);
        return await _sendJson(req, {'ok': true, 'path': abs, 'permanent': permanent, 'synced': true});
      }

      if (path == '/api/rename' && req.method == 'POST') {
        final body = await _readJsonBody(req);
        final pathArg = (body['path'] ?? '').toString();
        final newName = (body['new_name'] ?? '').toString().trim();
        final abs = _safeResolve(pathArg);
        if (_isProtected(abs)) {
          return await _sendJson(req, {'ok': false, 'error': '受保护路径禁止重命名'}, status: 403);
        }
        if (newName.isEmpty || RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(newName)) {
          return await _sendJson(req, {'ok': false, 'error': '文件夹名称不合法'}, status: 400);
        }
        if (!await Directory(abs).exists()) {
          return await _sendJson(req, {'ok': false, 'error': '文件夹不存在'}, status: 404);
        }
        final res = await renameFolderLocal(pathArg, newName);
        return await _sendJson(req, {'ok': true, ...res});
      }

      return await _sendJson(req, {'ok': false, 'error': 'not found'}, status: 404);
    } catch (e) {
      return await _sendJson(req, {'ok': false, 'error': e.toString()}, status: 400);
    }
  }

  // ---------- Direct local host operations (work even when LAN server is stopped) ----------

  Future<int> deletePathsLocal(
    List<String> paths, {
    bool permanent = false,
  }) async {
    var deleted = 0;
    for (final rawPath in paths) {
      final abs = _safeResolve(rawPath);
      if (_isProtected(abs)) {
        throw const FormatException('受保护路径禁止删除');
      }
      final rel = _relFromAbs(abs);
      final isDir = FileSystemEntity.isDirectorySync(abs);
      if (isDir) {
        if (permanent) {
          await Directory(abs).delete(recursive: true);
        } else {
          await WinRecycleBin.moveToRecycleBin(abs);
        }
        store.removeForPath(rel);
        deleted++;
      } else {
        final f = File(abs);
        if (!await f.exists()) continue;
        if (permanent) {
          await f.delete();
        } else {
          await WinRecycleBin.moveToRecycleBin(abs);
        }
        store.removeForPath(rel);
        deleted++;
      }
    }
    if (deleted > 0) {
      final raw = await LocalLibraryScanner.scanToRawJson(mediaRoot);
      updateCatalog(raw, broadcast: true);
      await LocalLibraryScanner.saveCache(store.catalogCachePath, raw);
      onDataChanged?.call();
    }
    return deleted;
  }

  Future<Map<String, dynamic>> renameFolderLocal(
    String pathOrRel,
    String newName,
  ) async {
    final abs = _safeResolve(pathOrRel);
    final trimmed = newName.trim();
    if (_isProtected(abs)) {
      throw const FormatException('受保护路径禁止重命名');
    }
    if (trimmed.isEmpty || RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(trimmed)) {
      throw const FormatException('文件夹名称不合法');
    }
    final dir = Directory(abs);
    if (!await dir.exists()) {
      throw const FormatException('文件夹不存在');
    }
    final newAbs = '${dir.parent.path}${Platform.pathSeparator}$trimmed';
    final oldRel = _relFromAbs(abs);
    final newRel = _relFromAbs(newAbs);
    await dir.rename(newAbs);
    store.renameForPath(oldRel, newRel);
    final raw = await LocalLibraryScanner.scanToRawJson(mediaRoot);
    updateCatalog(raw, broadcast: true);
    await LocalLibraryScanner.saveCache(store.catalogCachePath, raw);
    onDataChanged?.call();
    return {
      'old_rel': oldRel,
      'new_rel': newRel,
      'new_path': newAbs,
      'name': trimmed,
    };
  }

  Map<String, dynamic> scanDirLocal(
    String relPath, {
    List<String> excludes = const [],
  }) {
    final abs = _safeResolve(relPath);
    if (_isProtected(abs)) throw const FormatException('受保护路径');
    final dir = Directory(abs);
    if (!dir.existsSync()) throw const FormatException('目录不存在');
    final exSet = excludes.map((e) => e.toLowerCase()).toSet()..add('_预览图集');
    return _scanSingleDir(dir, exSet);
  }

  Map<String, dynamic> parseGalleryLocal(String hrefOrRel) {
    final rel = decodeHrefToRelPath(hrefOrRel);
    final abs = _safeResolve(rel);
    if (_isProtected(abs)) throw const FormatException('受保护路径');
    final f = File(abs);
    if (!f.existsSync()) throw const FormatException('画廊文件不存在');
    return _parseGalleryHtml(f);
  }

  Map<String, dynamic> _parseGalleryHtml(File file) {
    final text = file.readAsStringSync();
    final mTitle = RegExp(r'<h1[^>]*>(.*?)</h1>', dotAll: true).firstMatch(text);
    final title = mTitle != null
        ? mTitle.group(1)!.replaceAll(RegExp(r'<[^>]+>'), '').trim()
        : baseName(file.parent.parent.path);
    final mItems = RegExp(r'const ITEMS = (\[.*?\]);', dotAll: true).firstMatch(text);
    if (mItems == null) throw const FormatException('画廊文件不包含 ITEMS 数据');
    final rawItems = jsonDecode(mItems.group(1)!) as List;
    final galDir = file.parent.path;
    final colDir = file.parent.parent.path;
    final items = <Map<String, dynamic>>[];

    for (final it in rawItems) {
      if (it is! Map) continue;
      final name = (it['name'] ?? '').toString();
      final thumb = (it['thumb'] ?? '').toString();
      final thumbAbs = '$galDir${Platform.pathSeparator}$thumb';
      final vidAbs = '$colDir${Platform.pathSeparator}$name';
      final thumbRel = thumb.isNotEmpty && File(thumbAbs).existsSync() ? _relFromAbs(thumbAbs) : '';
      final videoRel = name.isNotEmpty && File(vidAbs).existsSync() ? _relFromAbs(vidAbs) : '';
      items.add({
        'name': name,
        'thumb_rel': thumbRel,
        'video_rel': videoRel,
        'video_exists': videoRel.isNotEmpty,
        'duration': (it['duration'] as num?)?.toDouble() ?? 0,
        'duration_str': (it['duration_str'] ?? '').toString(),
        'width': (it['width'] as num?)?.toInt() ?? 0,
        'height': (it['height'] as num?)?.toInt() ?? 0,
        'res': (it['res'] ?? '').toString(),
        'size': (it['size'] as num?)?.toInt() ?? 0,
        'size_str': (it['size_str'] ?? '').toString(),
      });
    }
    return {
      'ok': true,
      'title': title,
      'gallery_rel': _relFromAbs(file.path),
      'collection_rel': _relFromAbs(colDir),
      'items': items,
    };
  }

  Map<String, dynamic> _scanSingleDir(Directory root, Set<String> excludes) {
    final filesOut = <List<dynamic>>[];
    var vids = 0;
    var imgs = 0;
    var other = 0;
    var totalSize = 0;

    final subdirs = root
        .listSync(followLinks: false)
        .whereType<Directory>()
        .where((d) => !LocalLibraryScanner.isIgnoredDir(baseName(d.path)))
        .map((d) => baseName(d.path))
        .toList()
      ..sort(naturalCompare);

    void walk(Directory cur, String prefix) {
      final ents = cur.listSync(followLinks: false);
      final files = <File>[];
      final dirs = <Directory>[];
      for (final e in ents) {
        if (e is File) {
          files.add(e);
        } else if (e is Directory) {
          dirs.add(e);
        }
      }
      files.sort((a, b) => naturalCompare(baseName(a.path), baseName(b.path)));
      dirs.sort((a, b) => naturalCompare(baseName(a.path), baseName(b.path)));

      for (final f in files) {
        final bn = baseName(f.path);
        if (LocalLibraryScanner.isIgnoredFile(bn)) continue;
        int sz;
        try {
          sz = f.lengthSync();
        } catch (_) {
          continue;
        }
        final rel = prefix.isEmpty ? bn : '$prefix/$bn';
        filesOut.add([rel, sz]);
        totalSize += sz;
        if (isVideoName(bn)) {
          vids++;
        } else if (isImageName(bn)) {
          imgs++;
        } else {
          other++;
        }
      }
      for (final d in dirs) {
        final bn = baseName(d.path);
        if (LocalLibraryScanner.isIgnoredDir(bn)) continue;
        if (prefix.isEmpty && excludes.contains(bn.toLowerCase())) continue;
        walk(d, prefix.isEmpty ? bn : '$prefix/$bn');
      }
    }

    walk(root, '');
    return {
      'ok': true,
      'path': root.path,
      'files': filesOut,
      'subdir_names': subdirs,
      'vids': vids,
      'imgs': imgs,
      'other': other,
      'size': totalSize,
      'size_str': fmtSize(totalSize),
      'total_files': filesOut.length,
    };
  }
}
