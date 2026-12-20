import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../models/catalog_models.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';

const Set<String> _ignoredDirs = {
  '_工具',
  '_预览图集',
  'av_pocket',
  '.git',
  '\$recycle.bin',
  'system volume information',
  '__pycache__',
  'node_modules',
};

const Set<String> _previewIgnoreFiles = {
  '_预览画廊.html',
  'thumbs.db',
  'desktop.ini',
};

/// Pure-Dart filesystem media library scanner that runs in an [Isolate] and
/// completely replaces the static `目录总览.html` file.
class LocalLibraryScanner {
  static Future<Map<String, dynamic>> scanToRawJson(String mediaRoot) async {
    return Isolate.run(() => _scanSync(mediaRoot));
  }

  static Future<CatalogData?> loadCached(String cachePath) async {
    try {
      final f = File(cachePath);
      if (!await f.exists()) return null;
      final text = await f.readAsString();
      final j = jsonDecode(text);
      if (j is Map && j['ok'] == true) {
        return CatalogData.fromJson(Map<String, dynamic>.from(j));
      }
    } catch (_) {}
    return null;
  }

  static Future<void> saveCache(String cachePath, Map<String, dynamic> raw) async {
    try {
      final f = File(cachePath);
      await f.parent.create(recursive: true);
      final tmp = File('$cachePath.tmp');
      await tmp.writeAsString(jsonEncode(raw), flush: true);
      if (await f.exists()) {
        try {
          await tmp.rename(cachePath);
          return;
        } catch (_) {
          await f.writeAsString(jsonEncode(raw), flush: true);
          try {
            await tmp.delete();
          } catch (_) {}
          return;
        }
      }
      await tmp.rename(cachePath);
    } catch (_) {}
  }

  static bool _isIgnoredDir(String name) {
    final l = name.toLowerCase();
    return _ignoredDirs.contains(l) || l.startsWith('.');
  }

  static bool _isIgnoredFile(String name) {
    final l = name.toLowerCase();
    return _previewIgnoreFiles.contains(l) || l.startsWith('.');
  }

  static String _encodeRelPath(String relSlash) {
    return relSlash
        .split('/')
        .map(Uri.encodeComponent)
        .join('/');
  }

  static Map<String, dynamic> _scanSync(String rawRoot) {
    final rootDir = Directory(rawRoot);
    if (!rootDir.existsSync()) {
      return {
        'ok': true,
        'version': 10,
        'generated_at': DateTime.now().millisecondsSinceEpoch,
        'stats': {
          'cols': 0,
          'subs': 0,
          'vids': 0,
          'imgs': 0,
          'other': 0,
          'size': 0,
          'size_str': '0 B',
        },
        'groups': [
          {'key': 'all', 'label': '全部'},
        ],
        'tree': {
          'name': rawRoot,
          'path': '',
          'ncol': 0,
          'nchild': 0,
          'size': 0,
          'children': [],
        },
        'data': [],
      };
    }

    final rootAbs = rootDir.absolute.path.replaceAll(RegExp(r'[\\/]+$'), '');
    final topDirs = _listChildDirs(rootDir);

    final collections = <Map<String, dynamic>>[];
    final groupLabels = <String, String>{};
    final treeChildren = <Map<String, dynamic>>[];

    for (final top in topDirs) {
      final topName = _base(top.path);
      final subDirs = _listChildDirs(top);

      // Determine whether this top folder holds 2-level categories (e.g. 国产/博主系列/合集)
      // or 1-level collections (e.g. 01_JAV番号/01_M系).
      final hasCategoryLevel = subDirs.any((sd) {
        final grandDirs = _listChildDirs(sd);
        final hasDirectMedia = _hasDirectMedia(sd);
        final hasPreviewDir = Directory('${sd.path}${Platform.pathSeparator}_预览图集').existsSync();
        return grandDirs.isNotEmpty && !hasDirectMedia && !hasPreviewDir;
      });

      final topTreeKids = <Map<String, dynamic>>[];
      var topCols = 0;
      var topChildCount = 0;
      var topSize = 0;

      if (hasCategoryLevel) {
        for (final catDir in subDirs) {
          final catName = _base(catDir.path);
          final catRel = '$topName/$catName';
          final groupKey = _groupKeyFor(topName, catName);
          final groupLabel = _groupLabelFor(topName, catName);
          groupLabels[groupKey] = groupLabel;

          final colDirs = _listChildDirs(catDir);
          final catTreeKids = <Map<String, dynamic>>[];
          var catSize = 0;
          var catChildCount = 0;

          if (colDirs.isEmpty && _hasAnyFiles(catDir)) {
            final col = _buildCollection(
              dir: catDir,
              rootAbs: rootAbs,
              relPath: catRel,
              group: groupKey,
              groupLabel: groupLabel,
              allowSubCollections: true,
            );
            collections.add(col);
            catSize += col['size'] as int;
            catChildCount += (col['children'] as List).length;
            catTreeKids.add(_treeNodeFromCollection(col));
          } else {
            for (final colDir in colDirs) {
              final colName = _base(colDir.path);
              final colRel = '$catRel/$colName';
              final col = _buildCollection(
                dir: colDir,
                rootAbs: rootAbs,
                relPath: colRel,
                group: groupKey,
                groupLabel: groupLabel,
                allowSubCollections: true,
              );
              collections.add(col);
              catSize += col['size'] as int;
              catChildCount += (col['children'] as List).length;
              catTreeKids.add(_treeNodeFromCollection(col));
            }
          }

          topCols += catTreeKids.length;
          topChildCount += catChildCount;
          topSize += catSize;
          topTreeKids.add({
            'name': catName,
            'path': catRel,
            'ncol': catTreeKids.length,
            'nchild': catChildCount,
            'size': catSize,
            'children': catTreeKids,
          });
        }
      } else {
        final groupKey = _groupKeyFor(topName, '');
        final groupLabel = _groupLabelFor(topName, '');
        groupLabels[groupKey] = groupLabel;

        for (final colDir in subDirs) {
          final colName = _base(colDir.path);
          final colRel = '$topName/$colName';
          final col = _buildCollection(
            dir: colDir,
            rootAbs: rootAbs,
            relPath: colRel,
            group: groupKey,
            groupLabel: groupLabel,
            allowSubCollections: true,
          );
          collections.add(col);
          topCols++;
          topChildCount += (col['children'] as List).length;
          topSize += col['size'] as int;
          topTreeKids.add(_treeNodeFromCollection(col));
        }
      }

      treeChildren.add({
        'name': topName,
        'path': topName,
        'ncol': topCols,
        'nchild': topChildCount,
        'size': topSize,
        'children': topTreeKids,
      });
    }

    // Build dynamic group list matching known ordering first, then any custom groups
    final hasAnyGallery = collections.any((c) {
      if ((c['gallery_href'] as String).isNotEmpty) return true;
      return (c['children'] as List)
          .any((k) => ((k as Map)['gallery_href'] as String).isNotEmpty);
    });

    final groups = <Map<String, String>>[
      {'key': 'all', 'label': '全部'},
      if (hasAnyGallery) {'key': 'gal', 'label': '★ 有3×3预览画廊'},
    ];
    final orderedKeys = groupLabels.keys.toList()..sort(naturalCompare);
    for (final k in orderedKeys) {
      groups.add({'key': k, 'label': groupLabels[k]!});
    }

    var totalSubs = 0;
    var totalVids = 0;
    var totalImgs = 0;
    var totalOther = 0;
    var totalSize = 0;
    for (final c in collections) {
      totalSubs += (c['children'] as List).length;
      totalVids += c['vids'] as int;
      totalImgs += c['imgs'] as int;
      totalOther += c['other'] as int;
      totalSize += c['size'] as int;
    }

    return {
      'ok': true,
      'version': 10,
      'generated_at': DateTime.now().millisecondsSinceEpoch,
      'stats': {
        'cols': collections.length,
        'subs': totalSubs,
        'vids': totalVids,
        'imgs': totalImgs,
        'other': totalOther,
        'size': totalSize,
        'size_str': fmtSize(totalSize),
      },
      'groups': groups,
      'tree': {
        'name': rootAbs,
        'path': '',
        'ncol': collections.length,
        'nchild': totalSubs,
        'size': totalSize,
        'children': treeChildren,
      },
      'data': collections,
    };
  }

  static String _groupKeyFor(String top, String cat) {
    final t = top.toLowerCase();
    final c = cat.toLowerCase();
    if (cat.isEmpty) {
      if (t.contains('jav')) return 'jav';
      return 'grp_${top.replaceAll(RegExp(r'[^0-9A-Za-z\u4e00-\u9fa5]'), '_')}';
    }
    if (t.contains('国产')) {
      if (c.contains('博主')) return 'cn_series';
      if (c.contains('题材') || c.contains('事件')) return 'cn_event';
      if (c.contains('人物') || c.contains('玩法')) return 'cn_people';
      if (c.contains('零散') || c.contains('其他')) return 'cn_other';
    }
    if (t.contains('写真') || t.contains('图片')) {
      if (c.contains('纯图')) return 'pic_pure';
      if (c.contains('混合')) return 'pic_mix';
    }
    return 'grp_${cat.replaceAll(RegExp(r'[^0-9A-Za-z\u4e00-\u9fa5]'), '_')}';
  }

  static String _groupLabelFor(String top, String cat) {
    final k = _groupKeyFor(top, cat);
    switch (k) {
      case 'jav':
        return top;
      case 'cn_series':
        return '国产 · 博主系列';
      case 'cn_event':
        return '国产 · 题材事件';
      case 'cn_people':
        return '国产 · 人物玩法';
      case 'cn_other':
        return '国产 · 零散其他';
      case 'pic_pure':
        return '写真 · 纯图集';
      case 'pic_mix':
        return '写真 · 视图混合';
    }
    return cat.isEmpty ? top : '$top · $cat';
  }

  static Map<String, dynamic> _treeNodeFromCollection(Map<String, dynamic> col) {
    final kids = (col['children'] as List)
        .cast<Map<String, dynamic>>()
        .map(
          (k) => {
            'name': k['name'],
            'path': k['rel_path'],
            'ncol': 0,
            'nchild': 0,
            'size': k['size'],
            'children': <Map<String, dynamic>>[],
          },
        )
        .toList();
    return {
      'name': col['name'],
      'path': col['rel_path'],
      'ncol': 1,
      'nchild': kids.length,
      'size': col['size'],
      'children': kids,
    };
  }

  static Map<String, dynamic> _buildCollection({
    required Directory dir,
    required String rootAbs,
    required String relPath,
    required String group,
    required String groupLabel,
    required bool allowSubCollections,
  }) {
    final name = _base(dir.path);
    final rawSubDirs = _listChildDirs(dir);
    final subdirNames = <String>[];
    try {
      for (final ent in dir.listSync(followLinks: false)) {
        if (ent is Directory) {
          final bn = _base(ent.path);
          if (!bn.startsWith('.') && bn.toLowerCase() != '\$recycle.bin') {
            subdirNames.add(bn);
          }
        }
      }
      subdirNames.sort(naturalCompare);
    } catch (_) {}

    // Detect preview folder (_预览图集)
    final previewDir = Directory('${dir.path}${Platform.pathSeparator}_预览图集');
    var galleryHref = '';
    final galleryImages = <String>[];
    var coverHref = '';

    if (previewDir.existsSync()) {
      final galFile = File('${previewDir.path}${Platform.pathSeparator}_预览画廊.html');
      if (galFile.existsSync()) {
        galleryHref = _encodeRelPath('$relPath/_预览图集/_预览画廊.html');
      }
      try {
        final ents = previewDir.listSync(followLinks: false).whereType<File>().toList();
        ents.sort((a, b) => naturalCompare(_base(a.path), _base(b.path)));
        for (final f in ents) {
          final bn = _base(f.path);
          if (isImageName(bn)) {
            final href = _encodeRelPath('$relPath/_预览图集/$bn');
            galleryImages.add(href);
            if (bn.toLowerCase().startsWith('_cover.')) {
              coverHref = href;
            }
          }
        }
        if (coverHref.isEmpty && galleryImages.isNotEmpty) {
          coverHref = galleryImages.first;
        }
      } catch (_) {}
    }

    // Decide whether direct subfolders become sub-collections
    final children = <Map<String, dynamic>>[];
    final excludedSubNames = <String>{};
    if (allowSubCollections && rawSubDirs.isNotEmpty) {
      final hasDirectPreview = rawSubDirs.any((d) =>
          Directory('${d.path}${Platform.pathSeparator}_预览图集').existsSync());
      final promoteChildren = hasDirectPreview || (rawSubDirs.length >= 2 && !_hasDirectMedia(dir));
      if (promoteChildren) {
        for (final sd in rawSubDirs) {
          final sName = _base(sd.path);
          final kid = _buildCollection(
            dir: sd,
            rootAbs: rootAbs,
            relPath: '$relPath/$sName',
            group: group,
            groupLabel: groupLabel,
            allowSubCollections: false,
          );
          children.add(kid);
          excludedSubNames.add(sName.toLowerCase());
        }
      }
    }

    // Collect own files recursively (skipping promoted sub-collections and _预览图集)
    final ownFiles = <List<dynamic>>[];
    var vids = 0;
    var imgs = 0;
    var other = 0;
    var size = 0;
    String firstImageRel = '';
    String firstVideoRel = '';

    void walk(Directory current, String relPrefix) {
      List<FileSystemEntity> entries;
      try {
        entries = current.listSync(followLinks: false);
      } catch (_) {
        return;
      }
      final files = <File>[];
      final dirs = <Directory>[];
      for (final e in entries) {
        if (e is File) {
          files.add(e);
        } else if (e is Directory) {
          dirs.add(e);
        }
      }
      files.sort((a, b) => naturalCompare(_base(a.path), _base(b.path)));
      dirs.sort((a, b) => naturalCompare(_base(a.path), _base(b.path)));

      for (final f in files) {
        final bn = _base(f.path);
        if (_isIgnoredFile(bn)) continue;
        int sz;
        try {
          sz = f.lengthSync();
        } catch (_) {
          continue;
        }
        final entryRel = relPrefix.isEmpty ? bn : '$relPrefix/$bn';
        ownFiles.add([entryRel, sz]);
        size += sz;
        if (isVideoName(bn)) {
          vids++;
          if (firstVideoRel.isEmpty) firstVideoRel = '$relPath/$entryRel';
        } else if (isImageName(bn)) {
          imgs++;
          if (firstImageRel.isEmpty) firstImageRel = '$relPath/$entryRel';
        } else {
          other++;
        }
      }

      for (final d in dirs) {
        final bn = _base(d.path);
        if (_isIgnoredDir(bn)) continue;
        if (relPrefix.isEmpty && excludedSubNames.contains(bn.toLowerCase())) continue;
        final nextPrefix = relPrefix.isEmpty ? bn : '$relPrefix/$bn';
        walk(d, nextPrefix);
      }
    }

    walk(dir, '');

    var totalVids = vids;
    var totalImgs = imgs;
    var totalOther = other;
    var totalSize = size;
    var totalFiles = ownFiles.length;
    for (final k in children) {
      totalVids += k['vids'] as int;
      totalImgs += k['imgs'] as int;
      totalOther += k['other'] as int;
      totalSize += k['size'] as int;
      totalFiles += k['total_files'] as int;
    }

    // Fallback cover picking: own image -> child cover -> own video (ffmpeg thumb)
    if (coverHref.isEmpty) {
      if (firstImageRel.isNotEmpty) {
        coverHref = _encodeRelPath(firstImageRel);
      } else {
        for (final k in children) {
          final kc = (k['cover_href'] ?? '').toString();
          if (kc.isNotEmpty) {
            coverHref = kc;
            break;
          }
        }
      }
      if (coverHref.isEmpty && firstVideoRel.isNotEmpty) {
        coverHref = _encodeRelPath(firstVideoRel);
      }
    }

    return {
      'name': name,
      'group': group,
      'group_label': groupLabel,
      'rel_path': relPath,
      'win_path': '$rootAbs${Platform.pathSeparator}${relPath.replaceAll('/', Platform.pathSeparator)}',
      'dir_href': '${_encodeRelPath(relPath)}/',
      'gallery_href': galleryHref,
      'gallery_images': galleryImages,
      'cover_href': coverHref,
      'vids': totalVids,
      'imgs': totalImgs,
      'other': totalOther,
      'size': totalSize,
      'size_str': fmtSize(totalSize),
      'total_files': totalFiles,
      'files': ownFiles,
      'subs': subdirNames.length,
      'subdir_names': subdirNames,
      'children': children,
    };
  }

  static List<Directory> _listChildDirs(Directory dir) {
    try {
      final list = dir
          .listSync(followLinks: false)
          .whereType<Directory>()
          .where((d) => !_isIgnoredDir(_base(d.path)))
          .toList();
      list.sort((a, b) => naturalCompare(_base(a.path), _base(b.path)));
      return list;
    } catch (_) {
      return const [];
    }
  }

  static bool _hasDirectMedia(Directory dir) {
    try {
      for (final e in dir.listSync(followLinks: false)) {
        if (e is File) {
          final bn = _base(e.path);
          if (isVideoName(bn) || isImageName(bn)) return true;
        }
      }
    } catch (_) {}
    return false;
  }

  static bool _hasAnyFiles(Directory dir) {
    try {
      return dir.listSync(followLinks: false).any((e) => e is File);
    } catch (_) {
      return false;
    }
  }

  static String _base(String path) {
    final norm = path.replaceAll('\\', '/');
    final i = norm.lastIndexOf('/');
    return i >= 0 ? norm.substring(i + 1) : norm;
  }
}
