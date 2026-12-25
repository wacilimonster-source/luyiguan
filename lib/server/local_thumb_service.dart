import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;

/// Generates and caches video thumbnails (via ffmpeg/ffprobe) and image thumbnails
/// (via pure-Dart `package:image` in an Isolate, with ffmpeg fallback for HEIC/HEIF).
class LocalThumbService {
  static const int _videoThumbWidth = 640;
  static const String _videoThumbVer = 'w640-q3';
  static const String _imgThumbVer = 'imgv1';
  static const List<int> _buckets = [240, 480, 720, 1200, 1600];

  final String cacheRoot;
  final String _imgCacheDir;

  int _activeVideoJobs = 0;
  int _activeImgJobs = 0;
  final List<Completer<void>> _videoWaiters = [];
  final List<Completer<void>> _imgWaiters = [];
  final Map<String, Future<File?>> _inFlight = {};
  bool? _ffmpegAvailable;

  LocalThumbService._(this.cacheRoot, this._imgCacheDir);

  bool? get ffmpegAvailable => _ffmpegAvailable;

  Future<bool> checkFfmpegAvailable() async {
    if (_ffmpegAvailable != null) return _ffmpegAvailable!;
    try {
      final res = await Process.run(
        'ffmpeg',
        ['-version'],
        runInShell: false,
      ).timeout(const Duration(seconds: 4));
      _ffmpegAvailable = res.exitCode == 0;
    } catch (_) {
      _ffmpegAvailable = false;
    }
    return _ffmpegAvailable!;
  }

  Future<File?> _dedupe(String key, Future<File?> Function() task) {
    final existing = _inFlight[key];
    if (existing != null) return existing;
    final future = task();
    _inFlight[key] = future;
    future.whenComplete(() => _inFlight.remove(key));
    return future;
  }

  /// Calculates total bytes used by the PC thumbnail cache.
  Future<int> getCacheSizeBytes() async {
    var total = 0;
    try {
      final root = Directory(cacheRoot);
      if (!await root.exists()) return 0;
      await for (final ent in root.list(recursive: true, followLinks: false)) {
        if (ent is File) {
          try {
            total += await ent.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  /// Clears all cached thumbnails (videos & images) on PC.
  Future<void> clearCache() async {
    try {
      final root = Directory(cacheRoot);
      if (!await root.exists()) return;
      await for (final ent in root.list(recursive: true, followLinks: false)) {
        if (ent is File) {
          try {
            await ent.delete();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// Prunes expired or oversized thumbnail cache files in the background.
  Future<int> pruneCache({
    int maxBytes = 1024 * 1024 * 1024,
    int maxAgeDays = 60,
  }) async {
    var removed = 0;
    try {
      final root = Directory(cacheRoot);
      if (!await root.exists()) return 0;
      final cutoff = DateTime.now().subtract(Duration(days: maxAgeDays));
      final entries = <({File file, int size, DateTime modified})>[];
      var total = 0;

      await for (final ent in root.list(recursive: true, followLinks: false)) {
        if (ent is! File) continue;
        try {
          final st = await ent.stat();
          if (st.modified.isBefore(cutoff)) {
            await ent.delete();
            removed++;
          } else {
            entries.add((file: ent, size: st.size, modified: st.modified));
            total += st.size;
          }
        } catch (_) {}
      }

      if (total > maxBytes) {
        entries.sort((a, b) => a.modified.compareTo(b.modified));
        for (final e in entries) {
          if (total <= maxBytes) break;
          try {
            await e.file.delete();
            total -= e.size;
            removed++;
          } catch (_) {}
        }
      }
    } catch (_) {}
    return removed;
  }

  static Future<LocalThumbService> create({String? customCacheDir}) async {
    final localAppData = Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path;
    final root = customCacheDir ?? '$localAppData${Platform.pathSeparator}AVThumbCache';
    final imgDir = '$root${Platform.pathSeparator}img';
    await Directory(root).create(recursive: true);
    await Directory(imgDir).create(recursive: true);
    return LocalThumbService._(root, imgDir);
  }

  Future<T> _withVideoSlot<T>(Future<T> Function() fn) async {
    while (_activeVideoJobs >= 3) {
      final c = Completer<void>();
      _videoWaiters.add(c);
      await c.future;
    }
    _activeVideoJobs++;
    try {
      return await fn();
    } finally {
      _activeVideoJobs--;
      if (_videoWaiters.isNotEmpty) {
        _videoWaiters.removeAt(0).complete();
      }
    }
  }

  Future<T> _withImgSlot<T>(Future<T> Function() fn) async {
    while (_activeImgJobs >= 4) {
      final c = Completer<void>();
      _imgWaiters.add(c);
      await c.future;
    }
    _activeImgJobs++;
    try {
      return await fn();
    } finally {
      _activeImgJobs--;
      if (_imgWaiters.isNotEmpty) {
        _imgWaiters.removeAt(0).complete();
      }
    }
  }

  int _bucketWidth(int raw) {
    final w = raw.clamp(120, 1600);
    for (final b in _buckets) {
      if (w <= b) return b;
    }
    return _buckets.last;
  }

  String _videoCachePath(String absPath, FileStat st) {
    final mtimeSec = st.modified.millisecondsSinceEpoch ~/ 1000;
    final key = '$_videoThumbVer|${absPath.toLowerCase()}|$mtimeSec|${st.size}';
    final hash = sha1.convert(utf8.encode(key)).toString();
    return '$cacheRoot${Platform.pathSeparator}$hash.jpg';
  }

  String _imgCachePath(String absPath, FileStat st, int bucketW) {
    final mtimeSec = st.modified.millisecondsSinceEpoch ~/ 1000;
    final key = '$_imgThumbVer|${absPath.toLowerCase()}|$mtimeSec|${st.size}|$bucketW';
    final hash = sha1.convert(utf8.encode(key)).toString();
    return '$_imgCacheDir${Platform.pathSeparator}$hash.jpg';
  }

  /// Returns the cached video thumbnail [File], generating it on demand with
  /// singleflight deduplication so concurrent requests share one ffmpeg run.
  Future<File?> getVideoThumbFile(String absPath) async {
    final f = File(absPath);
    if (!await f.exists()) return null;
    final st = await f.stat();
    final dest = File(_videoCachePath(absPath, st));
    if (await dest.exists() && await dest.length() > 0) {
      return dest;
    }

    return _dedupe(dest.path, () {
      return _withVideoSlot(() async {
        if (await dest.exists() && await dest.length() > 0) {
          return dest;
        }
        final tmpPath =
            '${dest.path}.part_${DateTime.now().microsecondsSinceEpoch}.jpg';
        try {
          final dur = await _probeDuration(absPath);
          var ok = false;
          if (dur != null && dur > 0) {
            ok = await _extractFrame(
              absPath,
              tmpPath,
              ss: (dur * 0.12).clamp(0.2, dur),
            );
          }
          if (!ok) {
            ok = await _extractFrame(absPath, tmpPath);
          }
          if (!ok) return null;
          final tmpFile = File(tmpPath);
          if (await dest.exists()) {
            try {
              await dest.delete();
            } catch (_) {}
          }
          await tmpFile.rename(dest.path);
          return dest;
        } catch (_) {
          try {
            final t = File(tmpPath);
            if (await t.exists()) await t.delete();
          } catch (_) {}
          return null;
        }
      });
    });
  }

  Future<Uint8List?> getVideoThumb(String absPath) async {
    final dest = await getVideoThumbFile(absPath);
    if (dest == null) return null;
    try {
      return await dest.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<double?> _probeDuration(String absPath) async {
    try {
      final res = await Process.run(
        'ffprobe',
        [
          '-v', 'error',
          '-show_entries', 'format=duration',
          '-of', 'default=noprint_wrappers=1:nokey=1',
          absPath,
        ],
        runInShell: false,
      ).timeout(const Duration(seconds: 20));
      if (res.exitCode != 0) return null;
      return double.tryParse(res.stdout.toString().trim());
    } catch (_) {
      return null;
    }
  }

  Future<bool> _extractFrame(String absPath, String destPath, {double? ss}) async {
    try {
      final args = <String>['-hide_banner', '-loglevel', 'error', '-y'];
      if (ss != null && ss > 0) {
        args.addAll([
          '-ss', ss.toStringAsFixed(3),
          '-i', absPath,
          '-frames:v', '1',
          '-update', '1',
          '-vf', 'scale=$_videoThumbWidth:-2',
          '-q:v', '3',
          destPath,
        ]);
      } else {
        args.addAll([
          '-i', absPath,
          '-frames:v', '1',
          '-update', '1',
          '-vf', 'thumbnail=100,scale=$_videoThumbWidth:-2',
          '-q:v', '3',
          destPath,
        ]);
      }
      final res = await Process.run('ffmpeg', args, runInShell: false)
          .timeout(const Duration(seconds: 60));
      final out = File(destPath);
      return res.exitCode == 0 && await out.exists() && await out.length() > 0;
    } catch (_) {
      return false;
    }
  }

  /// Returns the cached image thumbnail [File], generating it on demand with
  /// singleflight deduplication.
  Future<File?> getImageThumbFile(String absPath, {int width = 480}) async {
    final f = File(absPath);
    if (!await f.exists()) return null;
    final st = await f.stat();
    final bw = _bucketWidth(width);
    final dest = File(_imgCachePath(absPath, st, bw));
    if (await dest.exists() && await dest.length() > 0) {
      return dest;
    }

    final lower = absPath.toLowerCase();
    final isHeic = lower.endsWith('.heic') || lower.endsWith('.heif');

    return _dedupe(dest.path, () {
      return _withImgSlot(() async {
        if (await dest.exists() && await dest.length() > 0) {
          return dest;
        }
        final tmpPath =
            '${dest.path}.part_${DateTime.now().microsecondsSinceEpoch}.jpg';
        try {
          var ok = false;
          if (isHeic) {
            ok = await _resizeHeicViaFfmpeg(absPath, tmpPath, bw);
          } else {
            ok = await _resizeWithDartImage(absPath, tmpPath, bw);
            if (!ok) {
              ok = await _resizeGenericViaFfmpeg(absPath, tmpPath, bw);
            }
          }
          if (!ok) return null;
          final tmpFile = File(tmpPath);
          if (await dest.exists()) {
            try {
              await dest.delete();
            } catch (_) {}
          }
          await tmpFile.rename(dest.path);
          return dest;
        } catch (_) {
          try {
            final t = File(tmpPath);
            if (await t.exists()) await t.delete();
          } catch (_) {}
          return null;
        }
      });
    });
  }

  Future<Uint8List?> getImageThumb(String absPath, {int width = 480}) async {
    final dest = await getImageThumbFile(absPath, width: width);
    if (dest == null) return null;
    try {
      return await dest.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future<bool> _resizeWithDartImage(String srcPath, String destPath, int width) async {
    try {
      return await Isolate.run(() {
        final bytes = File(srcPath).readAsBytesSync();
        var decoded = img.decodeImage(bytes);
        if (decoded == null) return false;
        decoded = img.bakeOrientation(decoded);
        if (decoded.width > width) {
          decoded = img.copyResize(decoded, width: width, interpolation: img.Interpolation.linear);
        }
        final jpg = img.encodeJpg(decoded, quality: 82);
        File(destPath).writeAsBytesSync(jpg, flush: true);
        return jpg.isNotEmpty;
      });
    } catch (_) {
      return false;
    }
  }

  Future<bool> _resizeHeicViaFfmpeg(String srcPath, String destPath, int width) async {
    final rawTmp = '$destPath.raw.jpg';
    try {
      // Decode full HEIC frame first (modern ffmpeg rejects -vf scale on tiled HEIC complex filtergraphs)
      final res = await Process.run(
        'ffmpeg',
        ['-hide_banner', '-loglevel', 'error', '-y', '-i', srcPath, '-frames:v', '1', '-update', '1', '-q:v', '2', rawTmp],
        runInShell: false,
      ).timeout(const Duration(seconds: 45));
      final rf = File(rawTmp);
      if (res.exitCode != 0 || !await rf.exists() || await rf.length() == 0) {
        return false;
      }
      final ok = await _resizeWithDartImage(rawTmp, destPath, width);
      if (ok) {
        try {
          await rf.delete();
        } catch (_) {}
        return true;
      }
      await rf.rename(destPath);
      return true;
    } catch (_) {
      try {
        final rf = File(rawTmp);
        if (await rf.exists()) await rf.delete();
      } catch (_) {}
      return false;
    }
  }

  Future<bool> _resizeGenericViaFfmpeg(String srcPath, String destPath, int width) async {
    try {
      final res = await Process.run(
        'ffmpeg',
        [
          '-hide_banner', '-loglevel', 'error', '-y',
          '-i', srcPath,
          '-frames:v', '1',
          '-update', '1',
          '-vf', "scale='min(iw,$width)':-2",
          '-q:v', '3',
          destPath,
        ],
        runInShell: false,
      ).timeout(const Duration(seconds: 45));
      final out = File(destPath);
      return res.exitCode == 0 && await out.exists() && await out.length() > 0;
    } catch (_) {
      return false;
    }
  }
}
