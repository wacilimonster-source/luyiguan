import '../models/catalog_models.dart';

final RegExp videoExtRe = RegExp(
  r'\.(mp4|avi|mov|mkv|wmv|flv|m4v|ts|webm|rmvb|mpeg|mpg|asf)$',
  caseSensitive: false,
);

final RegExp imageExtRe = RegExp(
  r'\.(jpg|jpeg|png|gif|webp|bmp|avif|svg|heic|heif)$',
  caseSensitive: false,
);

final RegExp heicBmpExtRe = RegExp(
  r'\.(heic|heif|bmp|avif)$',
  caseSensitive: false,
);

bool isVideoName(String name) => videoExtRe.hasMatch(name);
bool isImageName(String name) => imageExtRe.hasMatch(name);
bool isGifName(String name) => name.toLowerCase().endsWith('.gif');
bool needsServerImageConvert(String name) => heicBmpExtRe.hasMatch(name);

String fileExtLabel(String name) {
  final idx = name.lastIndexOf('.');
  if (idx < 0 || idx == name.length - 1) return 'FILE';
  return name.substring(idx + 1).toUpperCase();
}

int kindRank(String name) {
  if (isVideoName(name)) return 0;
  if (isImageName(name)) return 1;
  return 2;
}

final RegExp _chunkRe = RegExp(r'(\d+|\D+)');

/// Natural numeric comparator matching JS `localeCompare(..., {numeric: true})`.
int naturalCompare(String a, String b) {
  final al = a.toLowerCase();
  final bl = b.toLowerCase();
  if (al == bl) return a.compareTo(b);
  final am = _chunkRe.allMatches(al).map((m) => m.group(0)!).toList();
  final bm = _chunkRe.allMatches(bl).map((m) => m.group(0)!).toList();
  final n = am.length < bm.length ? am.length : bm.length;
  for (var i = 0; i < n; i++) {
    final ca = am[i];
    final cb = bm[i];
    if (ca == cb) continue;
    final na = BigInt.tryParse(ca);
    final nb = BigInt.tryParse(cb);
    if (na != null && nb != null) {
      final cmp = na.compareTo(nb);
      if (cmp != 0) return cmp;
      final lenCmp = ca.length.compareTo(cb.length);
      if (lenCmp != 0) return lenCmp;
    } else {
      return ca.compareTo(cb);
    }
  }
  return am.length.compareTo(bm.length);
}

int compareFileMedia(FileEntry a, FileEntry b) {
  final kr = kindRank(a.name).compareTo(kindRank(b.name));
  if (kr != 0) return kr;
  return naturalCompare(a.name, b.name);
}

class SubdirTreeNode {
  final String name;
  final String relPath; // relative inside collection node, using '/'
  final Map<String, SubdirTreeNode> dirs = {};
  final List<FileEntry> files = [];
  bool? _hasVideoCache;

  SubdirTreeNode({required this.name, required this.relPath});

  bool get hasVideo {
    if (_hasVideoCache != null) return _hasVideoCache!;
    var found = files.any((f) => isVideoName(f.name));
    if (!found) {
      for (final d in dirs.values) {
        if (d.hasVideo) {
          found = true;
          break;
        }
      }
    }
    _hasVideoCache = found;
    return found;
  }

  int get totalFiles {
    var n = files.length;
    for (final d in dirs.values) {
      n += d.totalFiles;
    }
    return n;
  }

  int get totalSize {
    var s = 0;
    for (final f in files) {
      s += f.size;
    }
    for (final d in dirs.values) {
      s += d.totalSize;
    }
    return s;
  }

  List<SubdirTreeNode> get sortedDirs {
    final list = dirs.values.toList();
    list.sort((a, b) {
      final hv = (b.hasVideo ? 1 : 0) - (a.hasVideo ? 1 : 0);
      if (hv != 0) return hv;
      return naturalCompare(a.name, b.name);
    });
    return list;
  }

  List<FileEntry> get sortedFiles {
    final list = List<FileEntry>.from(files);
    list.sort(compareFileMedia);
    return list;
  }

  List<FileEntry> collectAllFilesRecursive() {
    final out = <FileEntry>[];
    for (final d in sortedDirs) {
      out.addAll(d.collectAllFilesRecursive());
    }
    out.addAll(sortedFiles);
    return out;
  }
}

/// Builds a hierarchical subdir tree matching PC `buildFileTree` semantics.
SubdirTreeNode buildSubdirTree(List<FileEntry> entries) {
  final root = SubdirTreeNode(name: '', relPath: '');
  for (final e in entries) {
    final norm = e.fileRel.replaceAll('\\', '/');
    final parts = norm.split('/').where((s) => s.isNotEmpty).toList();
    if (parts.isEmpty) continue;
    var cur = root;
    var acc = '';
    for (var i = 0; i < parts.length - 1; i++) {
      final seg = parts[i];
      acc = acc.isEmpty ? seg : '$acc/$seg';
      cur = cur.dirs.putIfAbsent(
        seg,
        () => SubdirTreeNode(name: seg, relPath: acc),
      );
    }
    cur.files.add(e);
  }
  return root;
}

String guessVideoMimeType(String filename) {
  final ext = fileExtLabel(filename).toLowerCase();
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
    case 'webm':
      return 'video/webm';
    case 'wmv':
      return 'video/x-ms-wmv';
    case 'flv':
      return 'video/x-flv';
    case 'ts':
      return 'video/mp2t';
    default:
      return 'video/*';
  }
}
