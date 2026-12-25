import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../services/system_channel.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';
import '../widgets/blur_cover_image.dart';
import '../widgets/confirm_dialogs.dart';
import '../widgets/directory_tree_drawer.dart';
import 'gallery_3x3_screen.dart';
import 'image_viewer_screen.dart';
import 'preview_gallery_screen.dart';
import 'video_player_screen.dart';

class CollectionDetailScreen extends StatefulWidget {
  final String relPath;
  final bool embeddedInDesktop;
  final VoidCallback? onBack;
  final ValueChanged<String>? onOpenCollection;
  final ValueChanged<String>? onNavigateBranch;
  final ValueChanged<String>? onRenamed;

  const CollectionDetailScreen({
    super.key,
    required this.relPath,
    this.embeddedInDesktop = false,
    this.onBack,
    this.onOpenCollection,
    this.onNavigateBranch,
    this.onRenamed,
  });

  @override
  State<CollectionDetailScreen> createState() => _CollectionDetailScreenState();
}

class _CollectionDetailScreenState extends State<CollectionDetailScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _scrollCtrl = ScrollController();
  final Map<String, GlobalKey> _dirKeys = {};
  final Set<String> _expandedDirs = {};
  ViewFilterMode _viewFilter = ViewFilterMode.all;
  bool _syncing = false;
  late String _relPath;

  @override
  void initState() {
    super.initState();
    _relPath = widget.relPath;
  }

  @override
  void didUpdateWidget(covariant CollectionDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.relPath != widget.relPath) {
      _relPath = widget.relPath;
      _dirKeys.clear();
      _expandedDirs.clear();
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _navigateToPath(String path) {
    final state = context.read<AppState>();
    if (widget.embeddedInDesktop) {
      if (path.isEmpty) {
        widget.onNavigateBranch?.call('');
      } else if (state.catalog?.nodeIndex.containsKey(path) == true) {
        widget.onOpenCollection?.call(path);
      } else {
        widget.onNavigateBranch?.call(path);
      }
      return;
    }
    if (path.isEmpty) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      return;
    }
    if (state.catalog?.nodeIndex.containsKey(path) == true) {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => CollectionDetailScreen(relPath: path)),
      );
    } else {
      state.setBranchFilter(path);
      Navigator.of(context).popUntil((r) => r.isFirst);
    }
  }

  Future<void> _syncDir(CollectionNode node) async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final count = await context.read<AppState>().syncCollectionDetails(node);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已同步目录明细：$count 个文件')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('同步失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _renameCollection(CollectionNode node) async {
    final nextName = await showRenameFolderDialog(
      context,
      currentName: node.name,
      currentPath: node.relPath,
    );
    if (nextName == null || !mounted) return;
    try {
      final newRel = await context.read<AppState>().renameFolder(node.relPath, nextName);
      if (!mounted) return;
      setState(() {
        if (newRel.isNotEmpty) _relPath = newRel;
      });
      if (newRel.isNotEmpty) {
        widget.onRenamed?.call(newRel);
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已重命名为：$nextName')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('重命名失败：$e')));
    }
  }

  Future<void> _deleteCollection(CollectionNode node) async {
    final res = await showDeleteConfirmDialog(
      context,
      title: '删除整个合集文件夹',
      targetName: node.name,
      pathText: node.relPath,
      sizeBytes: node.size,
      isDir: true,
    );
    if (!res.confirmed || !mounted) return;
    try {
      await context.read<AppState>().deleteMediaOrDir(node.relPath, permanent: res.permanent);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已删除合集：${node.name}')),
      );
      if (widget.embeddedInDesktop) {
        widget.onBack?.call();
      } else {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  Future<void> _deleteFile(FileEntry entry) async {
    final res = await showDeleteConfirmDialog(
      context,
      title: '删除文件',
      targetName: entry.name,
      pathText: entry.viewKey,
      sizeBytes: entry.size,
    );
    if (!res.confirmed || !mounted) return;
    try {
      await context.read<AppState>().deleteMediaOrDir(entry.viewKey, permanent: res.permanent);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(res.permanent ? '已彻底删除' : '已移入 PC 回收站')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('删除失败：$e')));
    }
  }

  void _openFile(FileEntry entry, List<FileEntry> contextFiles) {
    if (entry.isVideo) {
      final videos = contextFiles.where((f) => f.isVideo).toList();
      final idx = videos.indexWhere((f) => f.viewKey == entry.viewKey);
      Navigator.of(context).push(
        VideoPlayerScreen.route(
          queue: videos.isNotEmpty ? videos : [entry],
          initialIndex: idx >= 0 ? idx : 0,
        ),
      );
    } else if (entry.isImage) {
      final images = contextFiles.where((f) => f.isImage).toList();
      final paths = images.map((e) => e.viewKey).toList();
      final idx = paths.indexOf(entry.viewKey);
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ImageViewerScreen(
            relPaths: paths.isNotEmpty ? paths : [entry.viewKey],
            initialIndex: idx >= 0 ? idx : 0,
          ),
        ),
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('暂不支持内置打开 .${entry.ext} 文件')),
      );
    }
  }

  void _jumpToSubdir(String dirRel) {
    setState(() => _expandedDirs.add(dirRel));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final key = _dirKeys[dirRel];
      final ctx = key?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOut,
          alignment: 0.08,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final node = state.catalog?.nodeIndex[_relPath];

    if (node == null) {
      if (widget.embeddedInDesktop) {
        return Column(
          children: [
            Container(
              height: 46,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: const BoxDecoration(
                color: AppColors.panel,
                border: Border(bottom: BorderSide(color: AppColors.border)),
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: '返回',
                    icon: const Icon(Icons.arrow_back_rounded, size: 20),
                    onPressed: widget.onBack,
                  ),
                  const SizedBox(width: 4),
                  const Text('合集详情', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
            const Expanded(
              child: Center(
                child: Text('未找到该合集（可能已被删除或重命名）', style: TextStyle(color: AppColors.muted)),
              ),
            ),
          ],
        );
      }
      return Scaffold(
        appBar: AppBar(title: const Text('合集详情')),
        body: const Center(
          child: Text('未找到该合集（可能已被删除或重命名）', style: TextStyle(color: AppColors.muted)),
        ),
      );
    }

    final filteredFiles = node.files
        .where((f) => _viewFilter.matches(state.viewFor(f.viewKey)))
        .toList();
    final viewedCount = node.files
        .where((f) => state.viewFor(f.viewKey)?.hasViewed == true)
        .length;
    final tree = buildSubdirTree(filteredFiles);
    final orderedAllFiles = tree.collectAllFilesRecursive();
    final topDirs = tree.sortedDirs;
    final directFiles = tree.sortedFiles;
    final crumbs = node.relPath.split('/').where((s) => s.isNotEmpty).toList();
    final galImages = node.galleryImageRelPaths;

    final overflowMenu = PopupMenuButton<String>(
      onSelected: (v) {
        if (v == 'copy') {
          Clipboard.setData(ClipboardData(text: node.winPath));
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('已复制 PC 路径：${node.winPath}')),
          );
        } else if (v == 'explorer') {
          SystemChannel.openInExplorer(state.resolveLocalPath(node.relPath));
        } else if (v == 'sync') {
          _syncDir(node);
        } else if (v == 'rename') {
          _renameCollection(node);
        } else if (v == 'delete') {
          _deleteCollection(node);
        }
      },
      itemBuilder: (_) => [
        if (state.isDesktopHost)
          const PopupMenuItem(value: 'explorer', child: Text('在资源管理器中打开')),
        const PopupMenuItem(value: 'sync', child: Text('同步目录明细')),
        const PopupMenuItem(value: 'copy', child: Text('复制 PC 路径')),
        if (!state.readOnlyMode) ...[
          const PopupMenuDivider(),
          const PopupMenuItem(value: 'rename', child: Text('重命名合集')),
          const PopupMenuItem(
            value: 'delete',
            child: Text('删除合集文件夹', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ],
    );

    final scrollBody = RefreshIndicator(
      onRefresh: () => _syncDir(node),
      child: CustomScrollView(
        controller: _scrollCtrl,
        slivers: [
            // Breadcrumbs bar
            SliverToBoxAdapter(
              child: Container(
                height: 38,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: const BoxDecoration(
                  color: AppColors.panel,
                  border: Border(bottom: BorderSide(color: AppColors.border)),
                ),
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _crumbChip('根目录', false, () => _navigateToPath('')),
                    for (var i = 0; i < crumbs.length; i++) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4),
                        child: Center(
                          child: Icon(Icons.chevron_right_rounded, size: 16, color: AppColors.muted),
                        ),
                      ),
                      _crumbChip(
                        crumbs[i],
                        i == crumbs.length - 1,
                        i == crumbs.length - 1
                            ? null
                            : () => _navigateToPath(crumbs.sublist(0, i + 1).join('/')),
                      ),
                    ],
                  ],
                ),
              ),
            ),

            // Header card
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.card,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 96,
                            height: 122,
                            child: BlurCoverImage(
                              relPath: node.coverRelPath,
                              thumbWidth: 480,
                              borderRadius: BorderRadius.circular(10),
                              fallbackIcon: Icons.folder_outlined,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  node.name,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  node.groupLabel,
                                  style: const TextStyle(color: AppColors.accent, fontSize: 12),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    _pill(node.sizeStr, AppColors.text),
                                    if (node.vids > 0) _pill('视 ${node.vids}', const Color(0xFFBFDBFE)),
                                    if (node.imgs > 0) _pill('图 ${node.imgs}', AppColors.green),
                                    if (node.children.isNotEmpty)
                                      _pill('子合集 ${node.children.length}', AppColors.amber),
                                    if (galImages.isNotEmpty)
                                      _pill('预览 ${galImages.length}', const Color(0xFFC4B5FD)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: '收藏合集',
                            icon: Icon(
                              state.isFavoriteCollection(node.relPath)
                                  ? Icons.star_rounded
                                  : Icons.star_border_rounded,
                              color: state.isFavoriteCollection(node.relPath)
                                  ? AppColors.amber
                                  : AppColors.muted,
                            ),
                            onPressed: () => state.toggleFavorite('collections', node.relPath),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          if (galImages.isNotEmpty)
                            OutlinedButton.icon(
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => PreviewGalleryScreen(
                                    title: node.name,
                                    imageRelPaths: galImages,
                                  ),
                                ),
                              ),
                              icon: const Icon(Icons.photo_library_outlined, size: 17),
                              label: Text('预览图集 (${galImages.length})'),
                            ),
                          if (node.galleryHref.isNotEmpty)
                            FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.accent,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: () => Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => Gallery3x3Screen(
                                    galleryHref: node.galleryHref,
                                    fallbackTitle: node.name,
                                  ),
                                ),
                              ),
                              icon: const Icon(Icons.grid_on_rounded, size: 17),
                              label: const Text('3×3 画廊'),
                            ),
                          OutlinedButton.icon(
                            onPressed: _syncing ? null : () => _syncDir(node),
                            icon: _syncing
                                ? const SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(strokeWidth: 2),
                                  )
                                : const Icon(Icons.sync_rounded, size: 17),
                            label: Text(_syncing ? '同步中…' : '同步目录'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Sub-collections (if any)
            if (node.children.isNotEmpty) ...[
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(14, 4, 14, 8),
                  child: Text(
                    '子合集',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                sliver: SliverGrid(
                  gridDelegate: Platform.isWindows
                      ? SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: state.desktopCardExtent,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 12,
                          childAspectRatio: 0.78,
                        )
                      : const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                          childAspectRatio: 0.78,
                        ),
                  delegate: SliverChildBuilderDelegate(
                    (ctx, i) {
                      final kid = node.children[i];
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _navigateToPath(kid.relPath),
                        child: Container(
                          decoration: BoxDecoration(
                            color: AppColors.card,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    BlurCoverImage(
                                      relPath: kid.coverRelPath,
                                      thumbWidth: 480,
                                      fallbackIcon: Icons.folder_copy_outlined,
                                    ),
                                    Positioned(
                                      right: 6,
                                      bottom: 6,
                                      child: _overlayBadge(kid.sizeStr),
                                    ),
                                  ],
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.all(8),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      kid.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      '视${kid.vids} · 图${kid.imgs}${kid.galleryHref.isNotEmpty ? " · 画廊" : ""}',
                                      style: const TextStyle(color: AppColors.muted, fontSize: 11),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                    childCount: node.children.length,
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 14)),
            ],

            // View status filter bar & stats
            if (node.files.isNotEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            '文件明细（已看 $viewedCount / ${node.files.length}）',
                            style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                          ),
                          const Spacer(),
                          if (topDirs.isNotEmpty)
                            TextButton(
                              onPressed: () {
                                setState(() {
                                  if (_expandedDirs.length >= topDirs.length) {
                                    _expandedDirs.clear();
                                  } else {
                                    for (final d in topDirs) {
                                      _expandedDirs.add(d.relPath);
                                    }
                                  }
                                });
                              },
                              child: Text(
                                _expandedDirs.length >= topDirs.length ? '全部收起' : '全部展开',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                        ],
                      ),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: ViewFilterMode.values.map((m) {
                            final sel = _viewFilter == m;
                            return Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text(m.label, style: const TextStyle(fontSize: 12)),
                                selected: sel,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) => setState(() => _viewFilter = m),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Video-first subdirectory quick jump chips
              if (topDirs.isNotEmpty)
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 40,
                    child: ListView.builder(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      itemCount: topDirs.length,
                      itemBuilder: (ctx, i) {
                        final d = topDirs[i];
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ActionChip(
                            avatar: d.hasVideo
                                ? const Icon(Icons.movie_outlined, size: 15, color: AppColors.accent)
                                : const Icon(Icons.folder_outlined, size: 15, color: AppColors.muted),
                            label: Text(
                              '${d.name} (${d.totalFiles})',
                              style: const TextStyle(fontSize: 12),
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _jumpToSubdir(d.relPath),
                          ),
                        );
                      },
                    ),
                  ),
                ),

              // Subdirectories (collapsible sections)
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (ctx, i) => _buildSubdirSection(
                    node.relPath,
                    topDirs[i],
                    orderedAllFiles,
                    state,
                    depth: 0,
                  ),
                  childCount: topDirs.length,
                ),
              ),

              // Direct files in collection root
              if (directFiles.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                    child: _buildFilesLayout(directFiles, orderedAllFiles, state),
                  ),
                ),

              if (filteredFiles.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(36),
                    child: Center(
                      child: Text('当前筛选下没有文件', style: TextStyle(color: AppColors.muted)),
                    ),
                  ),
                ),
            ] else if (node.children.isEmpty) ...[
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(36),
                  child: Center(
                    child: Column(
                      children: [
                        const Text('暂无文件明细缓存', style: TextStyle(color: AppColors.muted)),
                        const SizedBox(height: 10),
                        OutlinedButton.icon(
                          onPressed: () => _syncDir(node),
                          icon: const Icon(Icons.sync_rounded),
                          label: const Text('立即从电脑同步'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],

            const SliverToBoxAdapter(child: SizedBox(height: 36)),
          ],
        ),
    );

    if (widget.embeddedInDesktop) {
      return Column(
        children: [
          Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: const BoxDecoration(
              color: AppColors.panel,
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                IconButton(
                  tooltip: '返回',
                  icon: const Icon(Icons.arrow_back_rounded, size: 20),
                  onPressed: widget.onBack,
                ),
                const SizedBox(width: 4),
                const Icon(Icons.folder_open_rounded, size: 18, color: AppColors.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  tooltip: state.detailGridMode ? '切换列表视图' : '切换网格视图',
                  icon: Icon(
                    state.detailGridMode ? Icons.view_list_rounded : Icons.grid_view_rounded,
                    size: 20,
                  ),
                  onPressed: () => state.setDetailGridMode(!state.detailGridMode),
                ),
                overflowMenu,
              ],
            ),
          ),
          Expanded(child: scrollBody),
        ],
      );
    }

    return Scaffold(
      key: _scaffoldKey,
      drawer: DirectoryTreeDrawer(
        currentPath: node.relPath,
        onSelectPath: _navigateToPath,
      ),
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          node.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: '目录树',
            icon: const Icon(Icons.account_tree_outlined),
            onPressed: () => _scaffoldKey.currentState?.openDrawer(),
          ),
          IconButton(
            tooltip: state.blurCovers ? '关闭封面模糊' : '开启封面模糊',
            icon: Icon(
              state.blurCovers ? Icons.visibility_off_outlined : Icons.visibility_outlined,
              color: state.blurCovers ? AppColors.green : AppColors.muted,
            ),
            onPressed: state.toggleBlurCovers,
          ),
          IconButton(
            tooltip: state.detailGridMode ? '切换列表视图' : '切换网格视图',
            icon: Icon(state.detailGridMode ? Icons.view_list_rounded : Icons.grid_view_rounded),
            onPressed: () => state.setDetailGridMode(!state.detailGridMode),
          ),
          overflowMenu,
        ],
      ),
      body: scrollBody,
    );
  }

  Widget _buildSubdirSection(
    String nodeRelPath,
    SubdirTreeNode dir,
    List<FileEntry> allFiles,
    AppState state, {
    required int depth,
  }) {
    final key = _dirKeys.putIfAbsent(dir.relPath, () => GlobalKey());
    final forceOpen = _viewFilter != ViewFilterMode.all;
    final isOpen = forceOpen || _expandedDirs.contains(dir.relPath);
    final dirFiles = dir.collectAllFilesRecursive();
    final viewedInDir = dirFiles
        .where((f) => state.viewFor(f.viewKey)?.hasViewed == true)
        .length;
    final fullDirRel = joinRelPath(nodeRelPath, dir.relPath);

    return Container(
      key: key,
      margin: EdgeInsets.fromLTRB(12 + depth * 6.0, 8, 12, 4),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              setState(() {
                if (_expandedDirs.contains(dir.relPath)) {
                  _expandedDirs.remove(dir.relPath);
                } else {
                  _expandedDirs.add(dir.relPath);
                }
              });
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(
                    isOpen ? Icons.keyboard_arrow_down_rounded : Icons.keyboard_arrow_right_rounded,
                    color: AppColors.muted,
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    dir.hasVideo ? Icons.video_library_outlined : Icons.folder_outlined,
                    size: 17,
                    color: dir.hasVideo ? AppColors.accent : AppColors.muted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      dir.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
                    ),
                  ),
                  Text(
                    '${dir.totalFiles} · ${fmtSize(dir.totalSize)}',
                    style: const TextStyle(color: AppColors.muted, fontSize: 11),
                  ),
                  if (viewedInDir > 0) ...[
                    const SizedBox(width: 6),
                    Text(
                      '✓$viewedInDir',
                      style: const TextStyle(color: AppColors.viewedText, fontSize: 11),
                    ),
                  ],
                  if (!state.readOnlyMode)
                    PopupMenuButton<String>(
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.more_vert_rounded, size: 18, color: AppColors.muted),
                      onSelected: (v) async {
                        if (v == 'rename') {
                          final nextName = await showRenameFolderDialog(
                            context,
                            currentName: dir.name,
                            currentPath: fullDirRel,
                          );
                          if (nextName == null || !mounted) return;
                          try {
                            await state.renameFolder(fullDirRel, nextName);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('已重命名为：$nextName')),
                              );
                            }
                          } catch (e) {
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('重命名失败：$e')),
                              );
                            }
                          }
                        } else if (v == 'delete') {
                          final res = await showDeleteConfirmDialog(
                            context,
                            title: '删除子文件夹',
                            targetName: dir.name,
                            pathText: fullDirRel,
                            sizeBytes: dir.totalSize,
                            isDir: true,
                          );
                          if (!res.confirmed || !mounted) return;
                          try {
                            await state.deleteMediaOrDir(fullDirRel, permanent: res.permanent);
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(res.permanent ? '已彻底删除文件夹' : '已移入 PC 回收站')),
                              );
                            }
                          } catch (e) {
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('删除失败：$e')),
                              );
                            }
                          }
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'rename', child: Text('重命名文件夹')),
                        PopupMenuItem(
                          value: 'delete',
                          child: Text('删除文件夹', style: TextStyle(color: AppColors.danger)),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          if (isOpen) ...[
            const Divider(),
            for (final sub in dir.sortedDirs)
              _buildSubdirSection(nodeRelPath, sub, allFiles, state, depth: depth + 1),
            if (dir.files.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(10),
                child: _buildFilesLayout(dir.sortedFiles, allFiles, state),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildFilesLayout(
    List<FileEntry> files,
    List<FileEntry> allContextFiles,
    AppState state,
  ) {
    if (!state.detailGridMode) {
      return Column(
        children: files
            .map((f) => _buildFileListTile(f, allContextFiles, state))
            .toList(),
      );
    }

    // Separate widescreen videos (16:9) and portrait images (3:4) so neither
    // gets awkwardly cropped inside a one-size-fits-all card ratio.
    final videos = <FileEntry>[];
    final nonVideos = <FileEntry>[];
    for (final f in files) {
      if (f.isVideo) {
        videos.add(f);
      } else {
        nonVideos.add(f);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (videos.isNotEmpty)
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: Platform.isWindows
                ? SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: state.desktopCardExtent + 65,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 1.32,
                  )
                : const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 1.24,
                  ),
            itemCount: videos.length,
            itemBuilder: (ctx, i) => _CollectionFileCard(
              entry: videos[i],
              record: state.viewFor(videos[i].viewKey),
              onTap: () => _openFile(videos[i], allContextFiles),
              onMore: () => _showFileActions(videos[i], allContextFiles, state),
            ),
          ),
        if (videos.isNotEmpty && nonVideos.isNotEmpty)
          const SizedBox(height: 14),
        if (nonVideos.isNotEmpty)
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: Platform.isWindows
                ? SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: state.desktopCardExtent,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 0.78,
                  )
                : const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                    childAspectRatio: 0.78,
                  ),
            itemCount: nonVideos.length,
            itemBuilder: (ctx, i) => _CollectionFileCard(
              entry: nonVideos[i],
              record: state.viewFor(nonVideos[i].viewKey),
              onTap: () => _openFile(nonVideos[i], allContextFiles),
              onMore: () => _showFileActions(nonVideos[i], allContextFiles, state),
            ),
          ),
      ],
    );
  }

  Widget _buildFileListTile(
    FileEntry entry,
    List<FileEntry> contextFiles,
    AppState state,
  ) {
    final rec = state.viewFor(entry.viewKey);
    final viewed = rec?.hasViewed == true;
    final hasProgress = rec?.hasResumeProgress == true;

    return Card(
      margin: const EdgeInsets.only(bottom: 7),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: viewed ? AppColors.viewedBorder : AppColors.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _openFile(entry, contextFiles),
        onLongPress: () => _showFileActions(entry, contextFiles, state),
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              SizedBox(
                width: 82,
                height: 54,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    BlurCoverImage(
                      relPath: entry.viewKey,
                      thumbWidth: 240,
                      allowBlur: state.blurCovers,
                      allowPeekOnLongPress: false,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    if (hasProgress)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(
                          value: rec!.progressFraction,
                          minHeight: 3,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Text(
                          '${entry.ext} · ${fmtSize(entry.size)}',
                          style: const TextStyle(color: AppColors.muted, fontSize: 11),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          viewed ? '✓ ${fmtViewDate(rec!.lastViewedAt)}' : '未看',
                          style: TextStyle(
                            color: viewed ? AppColors.viewedText : AppColors.muted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.more_vert_rounded, size: 19, color: AppColors.muted),
                onPressed: () => _showFileActions(entry, contextFiles, state),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showFileActions(
    FileEntry entry,
    List<FileEntry> contextFiles,
    AppState state,
  ) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Text(
                entry.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
              ),
            ),
            const Divider(),
            ListTile(
              leading: Icon(entry.isVideo ? Icons.play_arrow_rounded : Icons.open_in_full_rounded),
              title: Text(entry.isVideo ? '立即播放' : '查看大图'),
              onTap: () {
                Navigator.of(ctx).pop();
                _openFile(entry, contextFiles);
              },
            ),
            if (state.isDesktopHost)
              ListTile(
                leading: const Icon(Icons.folder_open_rounded, color: AppColors.accent),
                title: const Text('在资源管理器中定位'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  SystemChannel.revealInExplorer(state.resolveLocalPath(entry.viewKey));
                },
              ),
            ListTile(
              leading: Icon(
                state.isFavoriteFile(entry.viewKey) ? Icons.star_rounded : Icons.star_border_rounded,
                color: AppColors.amber,
              ),
              title: Text(state.isFavoriteFile(entry.viewKey) ? '取消收藏' : '加入收藏'),
              onTap: () {
                Navigator.of(ctx).pop();
                state.toggleFavorite('files', entry.viewKey);
              },
            ),
            if (entry.isVideo)
              ListTile(
                leading: Icon(
                  state.isWatchLater(entry.viewKey)
                      ? Icons.watch_later_rounded
                      : Icons.watch_later_outlined,
                  color: AppColors.accent,
                ),
                title: Text(state.isWatchLater(entry.viewKey) ? '移出稍后再看' : '加入稍后再看'),
                onTap: () {
                  Navigator.of(ctx).pop();
                  state.toggleFavorite('watch_later', entry.viewKey);
                },
              ),
            if (!state.readOnlyMode)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                title: const Text('删除文件（移入 PC 回收站）', style: TextStyle(color: AppColors.danger)),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _deleteFile(entry);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _crumbChip(String text, bool active, VoidCallback? onTap) {
    return Center(
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w400,
              color: active ? AppColors.text : AppColors.muted,
            ),
          ),
        ),
      ),
    );
  }

  Widget _pill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.border),
      ),
      child: Text(label, style: TextStyle(color: color, fontSize: 11)),
    );
  }

  Widget _overlayBadge(String text, {Color color = Colors.white}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _CollectionFileCard extends StatefulWidget {
  final FileEntry entry;
  final ViewRecord? record;
  final VoidCallback onTap;
  final VoidCallback onMore;

  const _CollectionFileCard({
    required this.entry,
    required this.record,
    required this.onTap,
    required this.onMore,
  });

  @override
  State<_CollectionFileCard> createState() => _CollectionFileCardState();
}

class _CollectionFileCardState extends State<_CollectionFileCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final rec = widget.record;
    final viewed = rec?.hasViewed == true;
    final hasProgress = rec?.hasResumeProgress == true;
    final extUpper = entry.ext.toUpperCase();
    final showExt = entry.isVideo
        ? extUpper != 'MP4'
        : (entry.isImage ? (extUpper == 'GIF' || extUpper == 'HEIC') : true);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: (_) {
          if (!Platform.isWindows) return;
          widget.onMore();
        },
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onTap,
          onLongPress: widget.onMore,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: _hovered ? AppColors.cardHover : AppColors.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: _hovered
                    ? AppColors.accent.withValues(alpha: 0.55)
                    : (viewed ? AppColors.viewedBorder : AppColors.border),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      BlurCoverImage(
                        relPath: entry.viewKey,
                        thumbWidth: 480,
                        allowPeekOnLongPress: true,
                        fallbackIcon: entry.isVideo
                            ? Icons.movie_outlined
                            : (entry.isImage
                                ? Icons.image_outlined
                                : Icons.insert_drive_file_outlined),
                      ),
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 38,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.72),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (entry.isVideo && Platform.isWindows)
                        Center(
                          child: IgnorePointer(
                            child: AnimatedOpacity(
                              opacity: _hovered ? 1.0 : 0.0,
                              duration: const Duration(milliseconds: 140),
                              child: Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.62),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white30),
                                ),
                                child: const Icon(
                                  Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 24,
                                ),
                              ),
                            ),
                          ),
                        ),
                      if (showExt)
                        Positioned(
                          left: 7,
                          top: 7,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.68),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              extUpper,
                              style: TextStyle(
                                color: entry.isVideo
                                    ? const Color(0xFFBFDBFE)
                                    : AppColors.green,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      if (viewed)
                        Positioned(
                          right: 7,
                          top: 7,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.viewedBg.withValues(alpha: 0.88),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              '✓ 已看',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                                color: AppColors.viewedText,
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        right: 8,
                        bottom: hasProgress ? 7 : 5,
                        child: Text(
                          fmtSize(entry.size),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            shadows: [
                              Shadow(color: Colors.black54, blurRadius: 4),
                            ],
                          ),
                        ),
                      ),
                      if (hasProgress)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: LinearProgressIndicator(
                            value: rec!.progressFraction,
                            minHeight: 3,
                            color: AppColors.accent,
                            backgroundColor: Colors.white24,
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(9, 6, 4, 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              entry.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (viewed) ...[
                              const SizedBox(height: 1),
                              Text(
                                fmtViewDate(rec!.lastViewedAt),
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: AppColors.viewedText,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      AnimatedOpacity(
                        opacity: (!Platform.isWindows || _hovered) ? 1.0 : 0.45,
                        duration: const Duration(milliseconds: 140),
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                            minWidth: 26,
                            minHeight: 26,
                          ),
                          icon: const Icon(
                            Icons.more_vert_rounded,
                            size: 16,
                            color: AppColors.muted,
                          ),
                          onPressed: widget.onMore,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
