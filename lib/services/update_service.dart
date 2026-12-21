import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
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
  /// Expected lowercase SHA-256 of the selected installer, when published.
  final String downloadSha256;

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
    this.downloadSha256 = '',
  });

  String get sourceLabel => source == 'lan' ? '局域网 PC' : 'GitHub Release';
}

/// Builds the detached helper used to replace the packaged Windows EXE after
/// the running app has exited. The new package is staged beside the target,
/// hash-verified, atomically swapped with a backup, and then relaunched.
String buildWindowsUpdateHelperScript({
  required int oldPid,
  required String packagePath,
  required String targetPath,
  required String expectedSha256,
  required String logPath,
}) {
  String quote(String value) => "'${value.replaceAll("'", "''")}'";
  final lines = <String>[
    r"$ErrorActionPreference = 'Stop'",
    '\$oldPid = $oldPid',
    '\$package = ${quote(packagePath)}',
    '\$target = ${quote(targetPath)}',
    '\$expected = ${quote(expectedSha256.toLowerCase())}',
    '\$log = ${quote(logPath)}',
    r"$backup = $target + '.avp_backup'",
    r"$stage = $target + '.avp_new'",
    'function Write-UpdateLog([string]\$message) {',
    r"  try { Add-Content -LiteralPath $log -Value ((Get-Date).ToString('o') + ' ' + $message) -Encoding UTF8 } catch {}",
    '}',
    'try {',
    r'  Write-UpdateLog "helper started; waiting for pid $oldPid"',
    '  try { Wait-Process -Id \$oldPid -Timeout 30 -ErrorAction SilentlyContinue } catch {}',
    r'  if (Get-Process -Id $oldPid -ErrorAction SilentlyContinue) { throw "old process did not exit" }',
    r'  if (-not (Test-Path -LiteralPath $package -PathType Leaf)) { throw "downloaded package missing" }',
    r'  if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { throw "installed package missing" }',
    r'  Copy-Item -LiteralPath $package -Destination $stage -Force',
    r'  $actual = (Get-FileHash -LiteralPath $stage -Algorithm SHA256).Hash.ToLowerInvariant()',
    r'  if ($actual -ne $expected) { throw "staged package hash mismatch" }',
    r'  Write-UpdateLog "staged package verified"',
    r'  if (Test-Path -LiteralPath $backup) { Remove-Item -LiteralPath $backup -Force }',
    r'  $replaced = $false',
    r'  for ($i = 0; $i -lt 40 -and -not $replaced; $i++) {',
    r'    try { [System.IO.File]::Replace($stage, $target, $backup, $true); $replaced = $true }',
    r'    catch { if ($i -eq 39) { throw }; Start-Sleep -Milliseconds 250 }',
    r'  }',
    r'  Write-UpdateLog "installed new package"',
    r"  if ($env:AVP_UPDATE_HELPER_NO_RELAUNCH -ne '1') {",
    r'    $started = $false',
    r'    for ($i = 0; $i -lt 40 -and -not $started; $i++) {',
    r'      try { Start-Process -FilePath $target; $started = $true } catch { Start-Sleep -Milliseconds 250 }',
    r'    }',
    r'    if (-not $started) { throw "failed to relaunch updated app" }',
    r'    Write-UpdateLog "relaunched updated app"',
    r'  } else { Write-UpdateLog "relaunch skipped by test flag" }',
    '  exit 0',
    '} catch {',
    r'  $reason = $_.Exception.Message',
    r'  Write-UpdateLog "update failed: $reason"',
    r'  try { if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Force } } catch {}',
    r"  if ($env:AVP_UPDATE_HELPER_NO_RELAUNCH -ne '1') {",
    r'    try { Start-Process -FilePath $target } catch {}',
    r'  }',
    '  exit 1',
    '}',
  ];
  return '${lines.join('\n')}\n';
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
    var assetSha256 = '';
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
              final digest = (a['digest'] ?? '').toString().trim();
              if (digest.toLowerCase().startsWith('sha256:')) {
                assetSha256 = digest.substring('sha256:'.length).toLowerCase();
              }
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
      downloadSha256: assetSha256,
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
    Future<bool> Function(String packagePath)? installOverride,
  }) async {
    if (cancelToken?.isCancelled == true) return false;
    if (info.downloadUrl.isEmpty) {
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
    final urlPath = Uri.tryParse(info.downloadUrl)?.path.toLowerCase() ?? '';
    final isWindowsExe = urlPath.endsWith('.exe');
    final destFile = File(
      '${updDir.path}${Platform.pathSeparator}av_pocket_$safeVer'
      '${isWindowsExe ? '.exe' : '.apk'}',
    );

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
      if (info.downloadSha256.isNotEmpty) {
        final actual =
            (await crypto.sha256.bind(destFile.openRead()).first).toString();
        if (actual.toLowerCase() != info.downloadSha256.toLowerCase()) {
          try {
            if (await destFile.exists()) await destFile.delete();
          } catch (_) {}
          throw const FormatException('安装包 SHA-256 校验失败，已删除下载文件');
        }
      }
      if (installOverride != null) return await installOverride(destFile.path);
      if (isWindowsExe) {
        return await _installWindowsPackage(destFile.path, info.downloadSha256);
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

  /// Starts the detached Windows helper. The helper waits for this process to
  /// exit, swaps the managed single-file package, and launches the new app.
  static Future<bool> _installWindowsPackage(
    String packagePath,
    String expectedSha256,
  ) async {
    if (!Platform.isWindows) return false;
    final expected = expectedSha256.trim().toLowerCase();
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) return false;
    final target = (Platform.environment['AVP_PACKAGE_EXE'] ?? '').trim();
    if (target.isEmpty || !File(target).existsSync()) return false;
    final package = File(packagePath);
    if (!await package.exists()) return false;

    final updDir = package.parent;
    final script = buildWindowsUpdateHelperScript(
      oldPid: pid,
      packagePath: package.path,
      targetPath: target,
      expectedSha256: expected,
      logPath: '${updDir.path}${Platform.pathSeparator}av_pocket_install.log',
    );
    final scriptFile = File(
      '${updDir.path}${Platform.pathSeparator}av_pocket_install_helper.ps1',
    );
    // Windows PowerShell 5 reads BOM-less scripts using the legacy ANSI code
    // page, which would corrupt Chinese paths such as "\_工具\".
    await scriptFile.writeAsBytes(
      [0xef, 0xbb, 0xbf, ...utf8.encode(script)],
      flush: true,
    );
    final launched = await SystemChannel.launchWindowsUpdateHelper(
      scriptFile.path,
    );
    if (!launched) return false;
    // Let the helper observe this PID before exiting; it performs the atomic
    // replacement and starts the updated single-file package automatically.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    exit(0);
  }
}
