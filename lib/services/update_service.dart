import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_client.dart';
import 'system_channel.dart';

class UpdateInfo {
  final String currentVersion;
  final int currentBuild;
  final String latestVersion;
  final int latestBuild;
  final bool hasUpdate;
  final String source; // 'github' | 'lan'
  final String releaseNotes;
  final String downloadUrl;
  final Map<String, String> downloadHeaders;
  final String htmlUrl;
  final int assetSize;
  final String publishedAt;

  const UpdateInfo({
    required this.currentVersion,
    required this.currentBuild,
    required this.latestVersion,
    required this.latestBuild,
    required this.hasUpdate,
    required this.source,
    required this.releaseNotes,
    required this.downloadUrl,
    this.downloadHeaders = const {},
    required this.htmlUrl,
    required this.assetSize,
    required this.publishedAt,
  });

  String get sourceLabel => source == 'lan' ? '局域网 PC' : 'GitHub Release';
}

class UpdateCancelToken {
  bool _cancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _cancelled;

  void _attach(void Function()? fn) {
    _onCancel = fn;
    if (_cancelled && fn != null) {
      fn();
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final fn = _onCancel;
    _onCancel = null;
    fn?.call();
  }
}

class UpdateService {
  static const String githubOwner = 'wacilimonster-source';
  static const String githubRepo = 'luyiguan';
  static const String githubReleasesUrl =
      'https://github.com/$githubOwner/$githubRepo/releases';
  static const String githubLatestApi =
      'https://api.github.com/repos/$githubOwner/$githubRepo/releases/latest';

  static const String _kLastCheckMs = 'avp.update.last_check_ms';
  static const String _kIgnoredVer = 'avp.update.ignored_ver';
  static const Duration autoCheckCooldown = Duration(hours: 12);

  /// Compares two semantic version strings (with optional leading `v`/`V`)
  /// and build numbers as a tie-breaker. Returns >0 if `a > b`, <0 if `a < b`, 0 if equal.
  static int compareSemVer(String a, int buildA, String b, int buildB) {
    List<int> parseParts(String raw) {
      var s = raw.trim();
      if (s.startsWith('v') || s.startsWith('V')) {
        s = s.substring(1);
      }
      final plusIdx = s.indexOf('+');
      if (plusIdx >= 0) s = s.substring(0, plusIdx);
      final dashIdx = s.indexOf('-');
      if (dashIdx >= 0) s = s.substring(0, dashIdx);
      return s
          .split('.')
          .map((e) => int.tryParse(e.trim()) ?? 0)
          .toList();
    }

    final pa = parseParts(a);
    final pb = parseParts(b);
    final len = pa.length > pb.length ? pa.length : pb.length;
    for (var i = 0; i < len; i++) {
      final va = i < pa.length ? pa[i] : 0;
      final vb = i < pb.length ? pb[i] : 0;
      if (va != vb) return va.compareTo(vb);
    }
    return buildA.compareTo(buildB);
  }

  /// Parses a GitHub Release JSON payload into an [UpdateInfo] instance.
  static UpdateInfo? parseGithubRelease(
    Map<String, dynamic> j, {
    required String currentVersion,
    required int currentBuild,
    bool preferWindowsAsset = false,
  }) {
    final tag = (j['tag_name'] ?? '').toString().trim();
    if (tag.isEmpty) return null;
    final cleanVer = tag.startsWith('v') || tag.startsWith('V')
        ? tag.substring(1)
        : tag;
    var assetUrl = '';
    var assetSize = 0;
    final assets = j['assets'];
    if (assets is List) {
      final preferredExts = preferWindowsAsset
          ? const ['.exe', '.zip', '.apk']
          : const ['.apk'];
      for (final ext in preferredExts) {
        for (final a in assets) {
          if (a is Map) {
            final name = (a['name'] ?? '').toString().toLowerCase();
            if (name.endsWith(ext)) {
              assetUrl = (a['browser_download_url'] ?? '').toString();
              assetSize = (a['size'] as num?)?.toInt() ?? 0;
              break;
            }
          }
        }
        if (assetUrl.isNotEmpty) break;
      }
    }
    final htmlUrl = (j['html_url'] ?? githubReleasesUrl).toString();
    final hasUpdate = compareSemVer(cleanVer, 0, currentVersion, 0) > 0;
    return UpdateInfo(
      currentVersion: currentVersion,
      currentBuild: currentBuild,
      latestVersion: cleanVer,
      latestBuild: 0,
      hasUpdate: hasUpdate,
      source: 'github',
      releaseNotes: (j['body'] ?? '').toString().trim(),
      downloadUrl: assetUrl,
      htmlUrl: htmlUrl,
      assetSize: assetSize,
      publishedAt: (j['published_at'] ?? '').toString(),
    );
  }

  static Future<bool> shouldRunAutoCheck() async {
    final prefs = await SharedPreferences.getInstance();
    final last = prefs.getInt(_kLastCheckMs) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    return now - last >= autoCheckCooldown.inMilliseconds;
  }

  static Future<void> markCheckedNow() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_kLastCheckMs, DateTime.now().millisecondsSinceEpoch);
  }

  static Future<bool> isVersionIgnored(String version) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kIgnoredVer) == version;
  }

  static Future<void> ignoreVersion(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kIgnoredVer, version);
  }

  static Future<UpdateInfo?> _checkGithub(String curVer, int curBuild) async {
    try {
      final resp = await http
          .get(
            Uri.parse(githubLatestApi),
            headers: const {
              'Accept': 'application/vnd.github+json',
              'User-Agent': 'AV-Pocket-Android',
            },
          )
          .timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200) return null;
      final j = jsonDecode(utf8.decode(resp.bodyBytes));
      if (j is! Map) return null;
      return parseGithubRelease(
        Map<String, dynamic>.from(j),
        currentVersion: curVer,
        currentBuild: curBuild,
        preferWindowsAsset: Platform.isWindows,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<UpdateInfo?> _checkLan(
    ApiClient? api,
    String curVer,
    int curBuild,
  ) async {
    if (api == null) return null;
    final j = await api.fetchLanAppVersion();
    if (j == null || j['apk_available'] != true) return null;
    final latestVer = (j['version'] ?? '').toString().trim();
    final latestBuild = (j['build'] as num?)?.toInt() ?? 0;
    if (latestVer.isEmpty) return null;
    final cmp = compareSemVer(latestVer, latestBuild, curVer, curBuild);
    final updatedMs = (j['updated_at'] as num?)?.toInt() ?? 0;
    final pubStr = updatedMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(updatedMs).toIso8601String()
        : '';
    return UpdateInfo(
      currentVersion: curVer,
      currentBuild: curBuild,
      latestVersion: latestVer,
      latestBuild: latestBuild,
      hasUpdate: cmp > 0,
      source: 'lan',
      releaseNotes: (j['notes'] ?? '').toString().trim(),
      downloadUrl: api.apkDownloadUrl(),
      downloadHeaders: api.authHeaders,
      htmlUrl: githubReleasesUrl,
      assetSize: (j['apk_size'] as num?)?.toInt() ?? 0,
      publishedAt: pubStr,
    );
  }

  /// Queries GitHub Releases and the connected PC LAN server concurrently.
  /// Returns the highest version found (preferring LAN when tied for speed),
  /// or `null` when both channels are unreachable.
  static Future<UpdateInfo?> checkForUpdate({ApiClient? api}) async {
    final installed = await SystemChannel.getAppVersion();
    final results = await Future.wait([
      _checkGithub(installed.versionName, installed.versionCode),
      _checkLan(api, installed.versionName, installed.versionCode),
    ]);
    await markCheckedNow();

    final gh = results[0];
    final lan = results[1];
    if (gh == null && lan == null) return null;
    if (gh == null) return lan;
    if (lan == null) return gh;

    final cmp = compareSemVer(
      lan.latestVersion,
      lan.latestBuild,
      gh.latestVersion,
      gh.latestBuild,
    );
    // Prefer LAN when same version or newer (faster, zero proxy needed)
    if (cmp >= 0) {
      return lan.hasUpdate ? lan : (gh.hasUpdate ? gh : lan);
    }
    return gh;
  }

  static Future<bool> downloadAndInstall(
    UpdateInfo info, {
    required void Function(int received, int total) onProgress,
    UpdateCancelToken? cancelToken,
    Directory? downloadDirOverride,
  }) async {
    if (cancelToken?.isCancelled == true) return false;
    if (downloadDirOverride == null) {
      if (Platform.isWindows || info.downloadUrl.isEmpty) {
        return SystemChannel.openUrl(
          info.downloadUrl.isNotEmpty ? info.downloadUrl : info.htmlUrl,
        );
      }
    } else if (info.downloadUrl.isEmpty) {
      return false;
    }

    final updDir = downloadDirOverride ??
        Directory(
          '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}updates',
        );
    if (cancelToken?.isCancelled == true) return false;
    if (!await updDir.exists()) {
      await updDir.create(recursive: true);
    } else {
      await for (final entity in updDir.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }

    final safeVer = info.latestVersion.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '_');
    final destFile = File('${updDir.path}${Platform.pathSeparator}av_pocket_$safeVer.apk');

    final client = http.Client();
    IOSink? sink;
    cancelToken?._attach(() {
      try {
        client.close();
      } catch (_) {}
    });
    try {
      final req = http.Request('GET', Uri.parse(info.downloadUrl));
      req.headers.addAll({
        'User-Agent': 'AV-Pocket-Android',
        ...info.downloadHeaders,
      });
      final resp = await client.send(req).timeout(const Duration(seconds: 30));
      if (cancelToken?.isCancelled == true) {
        return false;
      }
      if (resp.statusCode != 200) {
        throw HttpException('下载失败 (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? info.assetSize;
      var received = 0;
      final fileSink = destFile.openWrite();
      sink = fileSink;
      await for (final chunk in resp.stream) {
        if (cancelToken?.isCancelled == true) {
          await fileSink.close();
          sink = null;
          try {
            if (await destFile.exists()) await destFile.delete();
          } catch (_) {}
          return false;
        }
        fileSink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }
      await fileSink.flush();
      await fileSink.close();
      sink = null;
      if (cancelToken?.isCancelled == true) {
        try {
          if (await destFile.exists()) await destFile.delete();
        } catch (_) {}
        return false;
      }
      return await SystemChannel.installApk(destFile.path);
    } catch (_) {
      if (cancelToken?.isCancelled == true) {
        try {
          await sink?.close();
        } catch (_) {}
        sink = null;
        try {
          if (await destFile.exists()) await destFile.delete();
        } catch (_) {}
        return false;
      }
      rethrow;
    } finally {
      cancelToken?._attach(null);
      try {
        await sink?.close();
      } catch (_) {}
      client.close();
    }
  }
}
