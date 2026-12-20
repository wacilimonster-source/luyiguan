import '../utils/formatters.dart';
import '../utils/media_sort.dart';

class GroupDef {
  final String key;
  final String label;

  const GroupDef({required this.key, required this.label});

  factory GroupDef.fromJson(Map<String, dynamic> j) => GroupDef(
        key: (j['key'] ?? '').toString(),
        label: (j['label'] ?? '').toString(),
      );

  Map<String, dynamic> toJson() => {'key': key, 'label': label};
}

class CatalogStats {
  final int cols;
  final int subs;
  final int vids;
  final int imgs;
  final int other;
  final int size;
  final String sizeStr;

  const CatalogStats({
    required this.cols,
    required this.subs,
    required this.vids,
    required this.imgs,
    required this.other,
    required this.size,
    required this.sizeStr,
  });

  factory CatalogStats.fromJson(Map<String, dynamic> j) {
    final sz = (j['size'] as num?)?.toInt() ?? 0;
    return CatalogStats(
      cols: (j['cols'] as num?)?.toInt() ?? 0,
      subs: (j['subs'] as num?)?.toInt() ?? 0,
      vids: (j['vids'] as num?)?.toInt() ?? 0,
      imgs: (j['imgs'] as num?)?.toInt() ?? 0,
      other: (j['other'] as num?)?.toInt() ?? 0,
      size: sz,
      sizeStr: (j['size_str'] ?? fmtSize(sz)).toString(),
    );
  }
}

class TreeNode {
  final String name;
  final String path;
  final int ncol;
  final int nchild;
  final int size;
  final List<TreeNode> children;

  const TreeNode({
    required this.name,
    required this.path,
    required this.ncol,
    required this.nchild,
    required this.size,
    required this.children,
  });

  factory TreeNode.fromJson(Map<String, dynamic> j) => TreeNode(
        name: (j['name'] ?? '').toString(),
        path: (j['path'] ?? '').toString(),
        ncol: (j['ncol'] as num?)?.toInt() ?? 0,
        nchild: (j['nchild'] as num?)?.toInt() ?? 0,
        size: (j['size'] as num?)?.toInt() ?? 0,
        children: (j['children'] as List?)
                ?.map((e) => TreeNode.fromJson(Map<String, dynamic>.from(e as Map)))
                .toList() ??
            const [],
      );
}

class FileEntry {
  final String nodeRel;
  final String fileRel; // e.g. "subdir/a.mp4" or "a.mp4" (normalized with '/')
  final String name;
  final int size;

  const FileEntry({
    required this.nodeRel,
    required this.fileRel,
    required this.name,
    required this.size,
  });

  /// Canonical relative path from F:\AV matching `view_history.json` keys.
  String get viewKey => joinRelPath(nodeRel, fileRel);
  bool get isVideo => isVideoName(name);
  bool get isImage => isImageName(name);
  bool get isGif => isGifName(name);
  String get ext => fileExtLabel(name);

  factory FileEntry.fromTuple(String nodeRel, List<dynamic> tuple) {
    final rawRel = tuple.isNotEmpty ? tuple[0].toString() : '';
    final normRel = rawRel.replaceAll('\\', '/');
    final sz = tuple.length > 1 ? ((tuple[1] as num?)?.toInt() ?? 0) : 0;
    return FileEntry(
      nodeRel: nodeRel,
      fileRel: normRel,
      name: baseName(normRel),
      size: sz,
    );
  }
}

class CollectionNode {
  String name;
  String group;
  String groupLabel;
  String relPath;
  String winPath;
  String dirHref;
  String galleryHref;
  List<String> galleryImages;
  String coverHref;
  int vids;
  int imgs;
  int other;
  int size;
  String sizeStr;
  int totalFiles;
  List<FileEntry> files;
  int subs;
  List<String> subdirNames;
  List<CollectionNode> children;
  String parentName;
  String parentRel;

  CollectionNode({
    required this.name,
    required this.group,
    required this.groupLabel,
    required this.relPath,
    required this.winPath,
    required this.dirHref,
    required this.galleryHref,
    required this.galleryImages,
    required this.coverHref,
    required this.vids,
    required this.imgs,
    required this.other,
    required this.size,
    required this.sizeStr,
    required this.totalFiles,
    required this.files,
    required this.subs,
    required this.subdirNames,
    required this.children,
    this.parentName = '',
    this.parentRel = '',
  });

  bool get isSubCollection => parentRel.isNotEmpty;
  String get coverRelPath => decodeHrefToRelPath(coverHref);
  List<String> get galleryImageRelPaths =>
      galleryImages.map(decodeHrefToRelPath).where((s) => s.isNotEmpty).toList();
  String get galleryRelPath => decodeHrefToRelPath(galleryHref);

  bool get hasAnyGallery =>
      galleryHref.isNotEmpty || children.any((c) => c.galleryHref.isNotEmpty);

  factory CollectionNode.fromJson(
    Map<String, dynamic> j, {
    String parentGroup = '',
    String parentGroupLabel = '',
    String parentName = '',
    String parentRel = '',
  }) {
    final rel = (j['rel_path'] ?? '').toString().replaceAll('\\', '/');
    final nm = (j['name'] ?? '').toString();
    final grp = (j['group'] ?? parentGroup).toString();
    final grpLbl = (j['group_label'] ?? parentGroupLabel).toString();
    final sz = (j['size'] as num?)?.toInt() ?? 0;
    final rawFiles = (j['files'] as List?) ?? const [];
    final fileEntries = rawFiles
        .whereType<List>()
        .map((e) => FileEntry.fromTuple(rel, e))
        .toList();
    final rawChildren = (j['children'] as List?) ?? const [];
    final kids = rawChildren
        .whereType<Map>()
        .map(
          (e) => CollectionNode.fromJson(
            Map<String, dynamic>.from(e),
            parentGroup: grp,
            parentGroupLabel: grpLbl,
            parentName: nm,
            parentRel: rel,
          ),
        )
        .toList();
    return CollectionNode(
      name: nm,
      group: grp,
      groupLabel: grpLbl,
      relPath: rel,
      winPath: (j['win_path'] ?? '').toString(),
      dirHref: (j['dir_href'] ?? '').toString(),
      galleryHref: (j['gallery_href'] ?? '').toString(),
      galleryImages:
          (j['gallery_images'] as List?)?.map((e) => e.toString()).toList() ??
              [],
      coverHref: (j['cover_href'] ?? '').toString(),
      vids: (j['vids'] as num?)?.toInt() ?? 0,
      imgs: (j['imgs'] as num?)?.toInt() ?? 0,
      other: (j['other'] as num?)?.toInt() ?? 0,
      size: sz,
      sizeStr: (j['size_str'] ?? fmtSize(sz)).toString(),
      totalFiles: (j['total_files'] as num?)?.toInt() ?? fileEntries.length,
      files: fileEntries,
      subs: (j['subs'] as num?)?.toInt() ?? 0,
      subdirNames:
          (j['subdir_names'] as List?)?.map((e) => e.toString()).toList() ?? [],
      children: kids,
      parentName: parentName,
      parentRel: parentRel,
    );
  }
}

class CatalogData {
  final int version;
  final int generatedAt;
  final CatalogStats stats;
  final List<GroupDef> groups;
  final TreeNode tree;
  final List<CollectionNode> data;
  final Map<String, CollectionNode> nodeIndex;
  final Map<String, FileEntry> fileIndex;

  CatalogData({
    required this.version,
    required this.generatedAt,
    required this.stats,
    required this.groups,
    required this.tree,
    required this.data,
  })  : nodeIndex = {},
        fileIndex = {} {
    for (final col in data) {
      nodeIndex[col.relPath] = col;
      for (final f in col.files) {
        fileIndex[f.viewKey] = f;
      }
      for (final kid in col.children) {
        nodeIndex[kid.relPath] = kid;
        for (final f in kid.files) {
          fileIndex[f.viewKey] = f;
        }
      }
    }
  }

  static const List<GroupDef> defaultGroups = [
    GroupDef(key: 'all', label: '全部'),
    GroupDef(key: 'gal', label: '★ 有3×3预览画廊'),
    GroupDef(key: 'jav', label: '01_JAV番号'),
    GroupDef(key: 'cn_series', label: '国产 · 博主系列'),
    GroupDef(key: 'cn_event', label: '国产 · 题材事件'),
    GroupDef(key: 'cn_people', label: '国产 · 人物玩法'),
    GroupDef(key: 'cn_other', label: '国产 · 零散其他'),
    GroupDef(key: 'pic_pure', label: '写真 · 纯图集'),
    GroupDef(key: 'pic_mix', label: '写真 · 视图混合'),
  ];

  factory CatalogData.fromJson(Map<String, dynamic> j) {
    final rawGroups = (j['groups'] as List?) ?? const [];
    final groups = rawGroups.isNotEmpty
        ? rawGroups
            .whereType<Map>()
            .map((e) => GroupDef.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : defaultGroups;
    final rawTree = j['tree'] is Map
        ? Map<String, dynamic>.from(j['tree'] as Map)
        : <String, dynamic>{'name': 'F:\\AV', 'path': '', 'children': []};
    final rawData = (j['data'] as List?) ?? const [];
    final cols = rawData
        .whereType<Map>()
        .map((e) => CollectionNode.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final rawStats = j['stats'] is Map
        ? Map<String, dynamic>.from(j['stats'] as Map)
        : <String, dynamic>{};
    return CatalogData(
      version: (j['version'] as num?)?.toInt() ?? 0,
      generatedAt: (j['generated_at'] as num?)?.toInt() ?? 0,
      stats: CatalogStats.fromJson(rawStats),
      groups: groups,
      tree: TreeNode.fromJson(rawTree),
      data: cols,
    );
  }
}

class ViewRecord {
  final int firstViewedAt;
  final int lastViewedAt;
  final int viewCount;
  final double positionSec;
  final double durationSec;
  final int progressUpdatedAt;

  const ViewRecord({
    this.firstViewedAt = 0,
    this.lastViewedAt = 0,
    this.viewCount = 0,
    this.positionSec = 0,
    this.durationSec = 0,
    this.progressUpdatedAt = 0,
  });

  bool get hasViewed => lastViewedAt > 0;
  bool get hasResumeProgress =>
      positionSec > 5.0 && (durationSec <= 0 || positionSec / durationSec < 0.95);
  double get progressFraction {
    if (durationSec <= 0 || positionSec <= 0) return 0;
    return (positionSec / durationSec).clamp(0.0, 1.0);
  }

  double get remainingSec =>
      durationSec > positionSec ? (durationSec - positionSec) : 0;

  factory ViewRecord.fromJson(Map<String, dynamic> j) => ViewRecord(
        firstViewedAt: (j['first_viewed_at'] as num?)?.toInt() ?? 0,
        lastViewedAt: (j['last_viewed_at'] as num?)?.toInt() ?? 0,
        viewCount: (j['view_count'] as num?)?.toInt() ?? 0,
        positionSec: (j['position_sec'] as num?)?.toDouble() ?? 0,
        durationSec: (j['duration_sec'] as num?)?.toDouble() ?? 0,
        progressUpdatedAt: (j['progress_updated_at'] as num?)?.toInt() ?? 0,
      );

  ViewRecord copyWith({
    int? firstViewedAt,
    int? lastViewedAt,
    int? viewCount,
    double? positionSec,
    double? durationSec,
    int? progressUpdatedAt,
  }) =>
      ViewRecord(
        firstViewedAt: firstViewedAt ?? this.firstViewedAt,
        lastViewedAt: lastViewedAt ?? this.lastViewedAt,
        viewCount: viewCount ?? this.viewCount,
        positionSec: positionSec ?? this.positionSec,
        durationSec: durationSec ?? this.durationSec,
        progressUpdatedAt: progressUpdatedAt ?? this.progressUpdatedAt,
      );
}

enum ViewFilterMode { all, unviewed, week, month, year }

extension ViewFilterModeLabel on ViewFilterMode {
  String get label {
    switch (this) {
      case ViewFilterMode.all:
        return '全部';
      case ViewFilterMode.unviewed:
        return '未查看';
      case ViewFilterMode.week:
        return '近一周';
      case ViewFilterMode.month:
        return '近一月';
      case ViewFilterMode.year:
        return '近一年';
    }
  }

  bool matches(ViewRecord? record, {int? nowMs}) {
    final viewed = record != null && record.hasViewed;
    switch (this) {
      case ViewFilterMode.all:
        return true;
      case ViewFilterMode.unviewed:
        return !viewed;
      case ViewFilterMode.week:
        if (!viewed) return false;
        final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
        return now - record.lastViewedAt <= 7 * 86400000;
      case ViewFilterMode.month:
        if (!viewed) return false;
        final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
        return now - record.lastViewedAt <= 30 * 86400000;
      case ViewFilterMode.year:
        if (!viewed) return false;
        final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
        return now - record.lastViewedAt <= 365 * 86400000;
    }
  }
}

class FavoritesState {
  final List<String> collections;
  final List<String> files;
  final List<String> watchLater;

  const FavoritesState({
    this.collections = const [],
    this.files = const [],
    this.watchLater = const [],
  });

  factory FavoritesState.fromJson(Map<String, dynamic> j) => FavoritesState(
        collections:
            (j['collections'] as List?)?.map((e) => e.toString()).toList() ??
                const [],
        files:
            (j['files'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        watchLater:
            (j['watch_later'] as List?)?.map((e) => e.toString()).toList() ??
                const [],
      );
}

class Gallery3x3Item {
  final String name;
  final String thumbRel;
  final String videoRel;
  final bool videoExists;
  final double duration;
  final String durationStr;
  final int width;
  final int height;
  final String res;
  final int size;
  final String sizeStr;

  const Gallery3x3Item({
    required this.name,
    required this.thumbRel,
    required this.videoRel,
    required this.videoExists,
    required this.duration,
    required this.durationStr,
    required this.width,
    required this.height,
    required this.res,
    required this.size,
    required this.sizeStr,
  });

  factory Gallery3x3Item.fromJson(Map<String, dynamic> j) => Gallery3x3Item(
        name: (j['name'] ?? '').toString(),
        thumbRel: (j['thumb_rel'] ?? '').toString(),
        videoRel: (j['video_rel'] ?? '').toString(),
        videoExists: j['video_exists'] == true,
        duration: (j['duration'] as num?)?.toDouble() ?? 0,
        durationStr: (j['duration_str'] ?? '').toString(),
        width: (j['width'] as num?)?.toInt() ?? 0,
        height: (j['height'] as num?)?.toInt() ?? 0,
        res: (j['res'] ?? '').toString(),
        size: (j['size'] as num?)?.toInt() ?? 0,
        sizeStr: (j['size_str'] ?? '').toString(),
      );
}
