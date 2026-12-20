import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../services/system_channel.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/blur_cover_image.dart';
import '../widgets/confirm_dialogs.dart';
import 'collection_detail_screen.dart';
import 'connect_screen.dart';
import 'search_screen.dart';

class LibraryTab extends StatelessWidget {
  final VoidCallback onOpenDrawer;
  final bool desktopMode;
  final ValueChanged<String>? onOpenCollection;
  const LibraryTab({
    super.key,
    required this.onOpenDrawer,
    this.desktopMode = false,
    this.onOpenCollection,
  });

  void _openCollection(BuildContext context, String relPath) {
    final cb = onOpenCollection;
    if (cb != null) {
      cb(relPath);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => CollectionDetailScreen(relPath: relPath),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final catalog = state.catalog;
    final groups = catalog?.groups ?? CatalogData.defaultGroups;
    final items = state.getFilteredHomeCollections();

    return Scaffold(
      appBar: desktopMode
          ? null
          : AppBar(
        leading: IconButton(
          tooltip: '目录树',
          icon: const Icon(Icons.menu_rounded),
          onPressed: onOpenDrawer,
        ),
        titleSpacing: 0,
        title: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const SearchScreen()),
          ),
          child: Container(
            height: 38,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: AppColors.panel,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border),
            ),
            child: const Row(
              children: [
                Icon(Icons.search_rounded, size: 18, color: AppColors.muted),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '搜索合集、番号、文件…',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.muted, fontSize: 13.5, fontWeight: FontWeight.w400),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            tooltip: state.blurCovers ? '隐私模糊已开启（点击关闭）' : '隐私模糊已关闭（点击开启）',
            icon: Icon(
              state.blurCovers ? Icons.visibility_off_rounded : Icons.visibility_rounded,
              color: state.blurCovers ? AppColors.green : AppColors.muted,
            ),
            onPressed: state.toggleBlurCovers,
          ),
          IconButton(
            tooltip: state.homeTwoColumns ? '切换单列' : '切换双列',
            icon: Icon(state.homeTwoColumns ? Icons.view_agenda_outlined : Icons.grid_view_rounded),
            onPressed: () => state.setHomeTwoColumns(!state.homeTwoColumns),
          ),
          PopupMenuButton<String>(
            tooltip: '排序',
            icon: const Icon(Icons.sort_rounded),
            onSelected: state.setSortMode,
            itemBuilder: (_) => [
              _sortItem('size', '按体积（大→小）', state.sortMode),
              _sortItem('vids', '按视频数（多→少）', state.sortMode),
              _sortItem('imgs', '按图片数（多→少）', state.sortMode),
              _sortItem('kids', '按子合集数（多→少）', state.sortMode),
              _sortItem('name', '按名称（A→Z）', state.sortMode),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // Connection / error banner
          if (state.authExpired || state.lastError != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              color: state.authExpired
                  ? AppColors.danger.withValues(alpha: 0.2)
                  : AppColors.amber.withValues(alpha: 0.16),
              child: Row(
                children: [
                  Icon(
                    state.authExpired ? Icons.lock_outline : Icons.wifi_off_rounded,
                    size: 16,
                    color: state.authExpired ? const Color(0xFFFCA5A5) : AppColors.amber,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      state.lastError ?? '离线查看本地缓存索引',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      if (state.authExpired) {
                        Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const ConnectScreen(asModal: true)),
                        );
                      } else {
                        state.refreshAll();
                      }
                    },
                    child: Text(state.authExpired ? '重新配对' : '重试'),
                  ),
                ],
              ),
            ),

          // 9-group horizontal capsule bar
          SizedBox(
            height: 44,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              itemCount: groups.length,
              itemBuilder: (ctx, i) {
                final g = groups[i];
                final active = state.activeBranchFilter.isEmpty && state.activeGroup == g.key;
                final cnt = state.groupCount(g.key);
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(
                      '${g.label} ($cnt)',
                      style: TextStyle(
                        fontSize: 12,
                        color: active ? Colors.white : AppColors.muted,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                    selected: active,
                    selectedColor: AppColors.accent,
                    backgroundColor: AppColors.panel,
                    side: BorderSide(color: active ? AppColors.accent : AppColors.border),
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => state.setActiveGroup(g.key),
                  ),
                );
              },
            ),
          ),

          // Active branch filter bar (when picked from directory drawer)
          if (state.activeBranchFilter.isNotEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              color: AppColors.panel,
              child: Row(
                children: [
                  const Icon(Icons.folder_rounded, size: 15, color: AppColors.accent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '筛选目录：${state.activeBranchFilter}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: AppColors.accent),
                    ),
                  ),
                  TextButton(
                    onPressed: () => state.setBranchFilter(''),
                    child: const Text('清除', style: TextStyle(fontSize: 12)),
                  ),
                ],
              ),
            ),

          Expanded(
            child: RefreshIndicator(
              onRefresh: () => state.refreshAll(),
              child: catalog == null && state.isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : items.isEmpty
                      ? ListView(
                          children: const [
                            SizedBox(height: 120),
                            Center(
                              child: Text('暂无合集数据，下拉刷新试试', style: TextStyle(color: AppColors.muted)),
                            ),
                          ],
                        )
                      : state.homeTwoColumns
                          ? GridView.builder(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                              gridDelegate: desktopMode
                                  ? SliverGridDelegateWithMaxCrossAxisExtent(
                                      maxCrossAxisExtent: state.desktopCardExtent,
                                      crossAxisSpacing: 12,
                                      mainAxisSpacing: 12,
                                      childAspectRatio: 0.72,
                                    )
                                  : const SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount: 2,
                                      crossAxisSpacing: 10,
                                      mainAxisSpacing: 10,
                                      childAspectRatio: 0.72,
                                    ),
                              itemCount: items.length,
                              itemBuilder: (ctx, i) => _buildGridCard(context, items[i], state),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.fromLTRB(10, 8, 10, 20),
                              itemCount: items.length,
                              itemBuilder: (ctx, i) => _buildListCard(context, items[i], state),
                            ),
            ),
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _sortItem(String val, String label, String current) {
    return PopupMenuItem(
      value: val,
      child: Row(
        children: [
          Icon(
            val == current ? Icons.check_rounded : Icons.circle_outlined,
            size: 16,
            color: val == current ? AppColors.accent : Colors.transparent,
          ),
          const SizedBox(width: 8),
          Text(label),
        ],
      ),
    );
  }

  Widget _buildGridCard(BuildContext context, CollectionNode item, AppState state) {
    final isFav = state.isFavoriteCollection(item.relPath);
    return GestureDetector(
      onSecondaryTapDown: (d) {
        if (!Platform.isWindows) return;
        _showDesktopCollectionMenu(context, d.globalPosition, item, state);
      },
      child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openCollection(context, item.relPath),
      onLongPress: () => _showCollectionMenu(context, item, state),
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
                    relPath: item.coverRelPath,
                    thumbWidth: 480,
                    allowBlur: state.blurCovers,
                    allowPeekOnLongPress: true,
                    fallbackIcon: Icons.folder_outlined,
                  ),
                  Positioned(
                    left: 6,
                    top: 6,
                    child: _badge(item.groupLabel, maxWidth: 110),
                  ),
                  if (isFav)
                    const Positioned(
                      right: 6,
                      top: 6,
                      child: Icon(Icons.star_rounded, color: AppColors.amber, size: 18),
                    ),
                  Positioned(
                    right: 6,
                    bottom: 6,
                    child: _badge(item.sizeStr, fg: Colors.white),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 8, 9, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _summaryLine(item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppColors.muted, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
    );
  }

  Future<void> _showDesktopCollectionMenu(
    BuildContext context,
    Offset globalPos,
    CollectionNode item,
    AppState state,
  ) async {
    final chosen = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(globalPos.dx, globalPos.dy, globalPos.dx, globalPos.dy),
      items: [
        const PopupMenuItem(value: 'open', child: Text('打开合集')),
        const PopupMenuItem(value: 'explorer', child: Text('在资源管理器中打开')),
        PopupMenuItem(
          value: 'fav',
          child: Text(state.isFavoriteCollection(item.relPath) ? '取消收藏' : '收藏合集'),
        ),
        if (!state.readOnlyMode) ...[
          const PopupMenuItem(value: 'rename', child: Text('重命名合集')),
          const PopupMenuItem(
            value: 'delete',
            child: Text('删除整个合集', style: TextStyle(color: AppColors.danger)),
          ),
        ],
      ],
    );
    if (chosen == null || !context.mounted) return;
    if (chosen == 'open') {
      _openCollection(context, item.relPath);
    } else if (chosen == 'explorer') {
      SystemChannel.openInExplorer(state.resolveLocalPath(item.relPath));
    } else if (chosen == 'fav') {
      state.toggleFavorite('collections', item.relPath);
    } else if (chosen == 'rename') {
      final next = await showRenameFolderDialog(
        context,
        currentName: item.name,
        currentPath: item.relPath,
      );
      if (next != null && context.mounted) {
        await state.renameFolder(item.relPath, next);
      }
    } else if (chosen == 'delete') {
      final res = await showDeleteConfirmDialog(
        context,
        title: '删除整个合集文件夹',
        targetName: item.name,
        pathText: item.relPath,
        sizeBytes: item.size,
        isDir: true,
      );
      if (res.confirmed && context.mounted) {
        await state.deleteMediaOrDir(item.relPath, permanent: res.permanent);
      }
    }
  }

  Widget _buildListCard(BuildContext context, CollectionNode item, AppState state) {
    final isFav = state.isFavoriteCollection(item.relPath);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openCollection(context, item.relPath),
        onLongPress: () => _showCollectionMenu(context, item, state),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              SizedBox(
                width: 82,
                height: 102,
                child: BlurCoverImage(
                  relPath: item.coverRelPath,
                  thumbWidth: 360,
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                          ),
                        ),
                        if (isFav) const Icon(Icons.star_rounded, color: AppColors.amber, size: 17),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${item.groupLabel} · ${item.sizeStr}',
                      style: const TextStyle(color: AppColors.accent, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _summaryLine(item),
                      style: const TextStyle(color: AppColors.muted, fontSize: 12),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.relPath,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: AppColors.muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _summaryLine(CollectionNode item) {
    final parts = <String>[];
    if (item.vids > 0) parts.add('视${item.vids}');
    if (item.imgs > 0) parts.add('图${item.imgs}');
    if (item.children.isNotEmpty) parts.add('子${item.children.length}');
    if (item.hasAnyGallery) parts.add('★画廊');
    if (item.galleryImages.isNotEmpty) parts.add('预览${item.galleryImages.length}');
    return parts.isEmpty ? '空合集' : parts.join(' · ');
  }

  void _showCollectionMenu(BuildContext context, CollectionNode item, AppState state) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
              child: Text(item.name, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
            ),
            const Divider(),
            ListTile(
              leading: Icon(
                state.isFavoriteCollection(item.relPath)
                    ? Icons.star_rounded
                    : Icons.star_border_rounded,
                color: AppColors.amber,
              ),
              title: Text(state.isFavoriteCollection(item.relPath) ? '取消收藏合集' : '收藏此合集'),
              onTap: () {
                Navigator.of(ctx).pop();
                state.toggleFavorite('collections', item.relPath);
              },
            ),
            if (!state.readOnlyMode) ...[
              ListTile(
                leading: const Icon(Icons.drive_file_rename_outline_rounded, color: AppColors.accent),
                title: const Text('重命名合集'),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final next = await showRenameFolderDialog(
                    context,
                    currentName: item.name,
                    currentPath: item.relPath,
                  );
                  if (next == null || !context.mounted) return;
                  try {
                    await state.renameFolder(item.relPath, next);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('已重命名为：$next')),
                      );
                    }
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('重命名失败：$e')),
                      );
                    }
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                title: const Text('删除整个合集文件夹', style: TextStyle(color: AppColors.danger)),
                onTap: () async {
                  Navigator.of(ctx).pop();
                  final res = await showDeleteConfirmDialog(
                    context,
                    title: '删除整个合集文件夹',
                    targetName: item.name,
                    pathText: item.relPath,
                    sizeBytes: item.size,
                    isDir: true,
                  );
                  if (!res.confirmed || !context.mounted) return;
                  try {
                    await state.deleteMediaOrDir(item.relPath, permanent: res.permanent);
                  } catch (e) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('删除失败：$e')),
                      );
                    }
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _badge(String text, {Color fg = const Color(0xFFDBEAFE), double? maxWidth}) {
    return Container(
      constraints: maxWidth != null ? BoxConstraints(maxWidth: maxWidth) : null,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: fg, fontSize: 10, fontWeight: FontWeight.w600),
      ),
    );
  }
}
