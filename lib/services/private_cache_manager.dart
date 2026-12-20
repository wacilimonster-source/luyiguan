import 'dart:io' as io;
import 'package:file/file.dart' as fpkg;
import 'package:file/local.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:path_provider/path_provider.dart';

/// Stores all cached thumbnails and images in app-private storage with a `.nomedia`
/// marker so Android system Gallery / MediaStore never scans them.
class PrivateCacheManager {
  static const String cacheKey = 'av_pocket_private_cache';
  static CacheManager? _instance;
  static io.Directory? _cacheDir;

  static CacheManager get instance {
    _instance ??= CacheManager(
      Config(
        cacheKey,
        stalePeriod: const Duration(days: 30),
        maxNrOfCacheObjects: 8000,
        fileSystem: _PrivateFileSystem(),
      ),
    );
    return _instance!;
  }

  static Future<io.Directory> ensureCacheDir() async {
    if (_cacheDir != null && await _cacheDir!.exists()) return _cacheDir!;
    final supportDir = await getApplicationSupportDirectory();
    final dir = io.Directory(
      '${supportDir.path}${io.Platform.pathSeparator}av_private_cache',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final nomedia = io.File('${dir.path}${io.Platform.pathSeparator}.nomedia');
    if (!await nomedia.exists()) {
      await nomedia.writeAsString('', flush: true);
    }
    _cacheDir = dir;
    return dir;
  }

  static Future<int> getCacheSizeBytes() async {
    try {
      final dir = await ensureCacheDir();
      var total = 0;
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is io.File) {
          final name = entity.uri.pathSegments.last;
          if (name == '.nomedia') continue;
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> clearAllCache() async {
    try {
      await instance.emptyCache();
    } catch (_) {}
    try {
      final dir = await ensureCacheDir();
      await for (final entity in dir.list(recursive: false, followLinks: false)) {
        final name = entity.uri.pathSegments.isNotEmpty
            ? entity.uri.pathSegments.last
            : '';
        if (name == '.nomedia') continue;
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
      final nomedia = io.File('${dir.path}${io.Platform.pathSeparator}.nomedia');
      if (!await nomedia.exists()) {
        await nomedia.writeAsString('', flush: true);
      }
    } catch (_) {}
  }
}

class _PrivateFileSystem implements FileSystem {
  final fpkg.FileSystem _localFs = const LocalFileSystem();

  @override
  Future<fpkg.File> createFile(String name) async {
    final ioDir = await PrivateCacheManager.ensureCacheDir();
    final dir = _localFs.directory(ioDir.path);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.childFile(name);
  }
}
