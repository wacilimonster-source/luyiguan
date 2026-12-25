class ServerProfile {
  final String id;
  final String name;
  final String host;
  final int port;
  final String token;
  final String serverId;
  final int addedAt;

  const ServerProfile({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.token,
    this.serverId = '',
    this.addedAt = 0,
  });

  String get baseUrl => 'http://$host:$port';

  ServerProfile copyWith({
    String? id,
    String? name,
    String? host,
    int? port,
    String? token,
    String? serverId,
    int? addedAt,
  }) {
    return ServerProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      host: host ?? this.host,
      port: port ?? this.port,
      token: token ?? this.token,
      serverId: serverId ?? this.serverId,
      addedAt: addedAt ?? this.addedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'port': port,
        'token': token,
        'server_id': serverId,
        'added_at': addedAt,
      };

  factory ServerProfile.fromJson(Map<String, dynamic> j) => ServerProfile(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? '我的电脑').toString(),
        host: (j['host'] ?? '').toString(),
        port: (j['port'] as num?)?.toInt() ?? 8765,
        token: (j['token'] ?? '').toString(),
        serverId: (j['server_id'] ?? '').toString(),
        addedAt: (j['added_at'] as num?)?.toInt() ?? 0,
      );
}

class DiscoveredServer {
  final String serverId;
  final String name;
  final String ip;
  final List<String> ips;
  final int port;
  final int version;
  final bool requiresPin;

  const DiscoveredServer({
    required this.serverId,
    required this.name,
    required this.ip,
    required this.ips,
    required this.port,
    required this.version,
    required this.requiresPin,
  });

  factory DiscoveredServer.fromJson(Map<String, dynamic> j, String fallbackIp) {
    final rawIps = (j['ips'] as List?)?.map((e) => e.toString()).toList() ?? [];
    final ip = (j['ip'] ?? fallbackIp).toString();
    if (!rawIps.contains(ip) && ip.isNotEmpty) {
      rawIps.insert(0, ip);
    }
    return DiscoveredServer(
      serverId: (j['server_id'] ?? '$ip:${j['port'] ?? 8765}').toString(),
      name: (j['name'] ?? '我的电脑').toString(),
      ip: ip,
      ips: rawIps,
      port: (j['port'] as num?)?.toInt() ?? 8765,
      version: (j['version'] as num?)?.toInt() ?? 0,
      requiresPin: j['requires_pin'] == true,
    );
  }
}

class PairUriPayload {
  final String host;
  final List<String> candidateHosts;
  final int port;
  final String pin;
  final String name;
  final String serverId;

  const PairUriPayload({
    required this.host,
    this.candidateHosts = const [],
    required this.port,
    required this.pin,
    required this.name,
    required this.serverId,
  });

  /// All candidate IPs to try when pairing, primary host first.
  List<String> get allHosts {
    final out = <String>[];
    void addIfValid(String ip) {
      final t = ip.trim();
      if (t.isNotEmpty && !out.contains(t)) out.add(t);
    }

    addIfValid(host);
    for (final h in candidateHosts) {
      addIfValid(h);
    }
    return out;
  }

  /// Parses `avpocket://pair?host=192.168.1.178&ips=192.168.1.178,10.0.0.5&port=8765&pin=123456&name=...&sid=...`.
  static PairUriPayload? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    if (uri.scheme.toLowerCase() == 'avpocket' && uri.host.toLowerCase() == 'pair') {
      final host = (uri.queryParameters['host'] ?? '').trim();
      final port = int.tryParse(uri.queryParameters['port'] ?? '8765') ?? 8765;
      final pin = (uri.queryParameters['pin'] ?? '').trim();
      final name = (uri.queryParameters['name'] ?? '我的电脑').trim();
      final sid = (uri.queryParameters['sid'] ?? '').trim();
      final rawIps = (uri.queryParameters['ips'] ?? '')
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (host.isEmpty || pin.isEmpty) return null;
      return PairUriPayload(
        host: host,
        candidateHosts: rawIps,
        port: port,
        pin: pin,
        name: name,
        serverId: sid,
      );
    }
    // Also support scanning the APK download URL `http://ip:port/apk?pin=123456`
    if ((uri.scheme == 'http' || uri.scheme == 'https') && uri.queryParameters.containsKey('pin')) {
      final host = uri.host.trim();
      final port = uri.hasPort ? uri.port : 8765;
      final pin = (uri.queryParameters['pin'] ?? '').trim();
      if (host.isEmpty || pin.isEmpty) return null;
      return PairUriPayload(host: host, port: port, pin: pin, name: '我的电脑', serverId: '');
    }
    return null;
  }
}
