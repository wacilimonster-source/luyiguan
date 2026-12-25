import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../services/system_channel.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/blur_cover_image.dart';
import '../widgets/confirm_dialogs.dart';
import 'collection_detail_screen.dart';
import 'connect_screen.dart';
import 'search_screen.dart';
import 'video_player_screen.dart';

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
    final continueWatching =
        (state.activeBranchFilter.isEmpty && state.activeGroup == 'all')
        ? state.getContinueWatching(limit: 10)
        : const <({FileEntry entry, ViewRecord record})>[];
    final showGroupOnCard =
        state.activeBranchFilter.isNotEmpty ||
        state.activeGroup == 'all' ||
        state.activeGroup == 'gal';
    final useGrid = desktopMode || state.homeTwoColumns;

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
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: AppColors.panel,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: const Row(
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 17,
                        color: AppColors.muted,
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '搜索合集、番号、文件…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: AppColors.muted,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                IconButton(
                  tooltip: state.blurCovers
                      ? '隐私模糊已开启（点击关闭）'
                      : '隐私模糊已关闭（点击开启）',
                  icon: Icon(
                    state.blurCovers
                        ? Icons.visibility_off_rounded
                        : Icons.visibility_rounded,
                    color: state.blurCovers ? AppColors.green : AppColors.muted,
                  ),
                  onPressed: state.toggleBlurCovers,
                ),
                IconButton(
                  tooltip: state.homeTwoColumns ? '切换单列' : '切换双列',
                  icon: Icon(
                    state.homeTwoColumns
                        ? Icons.view_agenda_outlined
                        : Icons.grid_view_rounded,
                  ),
                  onPressed: () =>
                      state.setHomeTwoColumns(!state.homeTwoColumns),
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
                  ? AppColors.danger.withValues(alpha: 0.18)
                  : AppColors.amber.withValues(alpha: 0.14),
              child: Row(
                children: [
                  Icon(
                    state.authExpired
                        ? Icons.lock_outline
                        : Icons.wifi_off_rounded,
                    size: 16,
                    color: state.authExpired
                        ? const Color(0xFFFCA5A5)
                        : AppColors.amber,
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
                          MaterialPageRoute(
                            builder: (_) => const ConnectScreen(asModal: true),
                          ),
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

          // Group horizontal capsule bar
          SizedBox(
            height: 44,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.symmetric(
                horizontal: desktopMode ? 16 : 10,
                vertical: 6,
              ),
              itemCount: groups.length,
              itemBuilder: (ctx, i) {
                final g = groups[i];
                final active =
                    state.activeBranchFilter.isEmpty &&
                    state.activeGroup == g.key;
                final cnt = state.groupCount(g.key);
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    showCheckmark: false,
                    label: Text(
                      '${g.label} $cnt',
                      style: TextStyle(
                        fontSize: 12,
                        color: active ? Colors.white : AppColors.muted,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                    selected: active,
                    selectedColor: AppColors.accent,
                    backgroundColor: AppColors.panel,
                    side: BorderSide(
                      color: active ? AppColors.accent : AppColors.border,
                    ),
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
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              color: AppColors.panel,
              child: Row(
                children: [
                  const Icon(
                    Icons.folder_rounded,
                    size: 15,
                    color: AppColors.accent,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      state.activeBranchFilter,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.accent,
                      ),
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
                          child: Text(
                            '暂无合集数据，下拉刷新试试',
                            style: TextStyle(color: AppColors.muted),
                          ),
                        ),
                      ],
                    )
                  : CustomScrollView(
                      slivers: [
                        // Conditional "Continue Watching" quick strip (auto-hides when empty)
                        if (continueWatching.isNotEmpty)
                          SliverToBoxAdapter(
                            child: _ContinueWatchingStrip(
                              items: continueWatching,
                              desktopMode: desktopMode,
                            ),
                          ),
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            desktopMode ? 16 : 12,
                            8,
                            desktopMode ? 16 : 12,
                            24,
                          ),
                          sliver: useGrid
                              ? SliverGrid(
                                  gridDelegate: desktopMode
                                      ? SliverGridDelegateWithMaxCrossAxisExtent(
                                          maxCrossAxisExtent:
                                              state.desktopCardExtent,
                                          crossAxisSpacing: 14,
                                          mainAxisSpacing: 14,
                                          childAspectRatio: 0.74,
                                        )
                                      : const SliverGridDelegateWithFixedCrossAxisCount(
                                          crossAxisCount: 2,
                                          crossAxisSpacing: 10,
                                          mainAxisSpacing: 10,
                                          childAspectRatio: 0.74,
                                        ),
                                  delegate: SliverChildBuilderDelegate(
                                    (ctx, i) => _CollectionGridCard(
                                      item: items[i],
                                      isFav: state.isFavoriteCollection(
                                        items[i].relPath,
                                      ),
                                      showGroupLabel: showGroupOnCard,
                                      onTap: () => _openCollection(
                                        context,
                                        items[i].relPath,
                                      ),
                                      onLongPress: () => _showCollectionMenu(
                                        context,
                                        items[i],
                                        state,
                                      ),
                                      onSecondaryTap: (pos) =>
                                          _showDesktopCollectionMenu(
                                            context,
                                            pos,
                                            items[i],
                                            state,
                                          ),
                                    ),
                                    childCount: items.length,
                                  ),
                                )
                              : SliverList(
                                  delegate: SliverChildBuilderDelegate(
                                    (ctx, i) =>
                                        _buildListCard(context, items[i], state),
                                    childCount: items.length,
                                  ),
                                ),
                        ),
                      ],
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

  Future<void> _showDesktopCollectionMenu(
    BuildContext context,
    Offset globalPos,
    CollectionNode item,
    AppState state,
  ) async {
    final chosen = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        globalPos.dx,
        globalPos.dy,
        globalPos.dx,
        globalPos.dy,
      ),
      items: [
        const PopupMenuItem(value: 'open', child: Text('打开合集')),
        const PopupMenuItem(value: 'explorer', child: Text('在资源管理器中打开')),
        PopupMenuItem(
          value: 'fav',
          child: Text(
            state.isFavoriteCollection(item.relPath) ? '取消收藏' : '收藏合集',
          ),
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

  Widget _buildListCard(
    BuildContext context,
    CollectionNode item,
    AppState state,
  ) {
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
                width: 78,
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
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (isFav)
                          const Icon(
                            Icons.star_rounded,
                            color: AppColors.amber,
                            size: 16,
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${item.groupLabel} · ${item.sizeStr}',
                      style: const TextStyle(
                        color: AppColors.accent,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      _summaryLine(item),
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 12,
                      ),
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

  void _showCollectionMenu(
    BuildContext context,
    CollectionNode item,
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
                item.name,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
            ),
            const Divider(),
            ListTile(
              leading: Icon(
                state.isFavoriteCollection(item.relPath)
                    ? Icons.star_rounded
                    : Icons.star_border_rounded,
                color: AppColors.amber,
              ),
              title: Text(
                state.isFavoriteCollection(item.relPath) ? '取消收藏合集' : '收藏此合集',
              ),
              onTap: () {
                Navigator.of(ctx).pop();
                state.toggleFavorite('collections', item.relPath);
              },
            ),
            if (!state.readOnlyMode) ...[
              ListTile(
                leading: const Icon(
                  Icons.drive_file_rename_outline_rounded,
                  color: AppColors.accent,
                ),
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
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: AppColors.danger,
                ),
                title: const Text(
                  '删除整个合集文件夹',
                  style: TextStyle(color: AppColors.danger),
                ),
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
                    await state.deleteMediaOrDir(
                      item.relPath,
                      permanent: res.permanent,
                    );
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
}

String _summaryLine(CollectionNode item) {
  final parts = <String>[];
  if (item.vids > 0) parts.add('${item.vids} 视频');
  if (item.imgs > 0) parts.add('${item.imgs} 图片');
  if (item.children.isNotEmpty) parts.add('${item.children.length} 子集');
  if (item.hasAnyGallery) parts.add('★画廊');
  return parts.isEmpty ? '空合集' : parts.join(' · ');
}

class _CollectionGridCard extends StatefulWidget {
  final CollectionNode item;
  final bool isFav;
  final bool showGroupLabel;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final ValueChanged<Offset> onSecondaryTap;

  const _CollectionGridCard({
    required this.item,
    required this.isFav,
    required this.showGroupLabel,
    required this.onTap,
    required this.onLongPress,
    required this.onSecondaryTap,
  });

  @override
  State<_CollectionGridCard> createState() => _CollectionGridCardState();
}

class _CollectionGridCardState extends State<_CollectionGridCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final subLine = widget.showGroupLabel
        ? '${item.groupLabel} · ${_summaryLine(item)}'
        : _summaryLine(item);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: (d) {
          if (!Platform.isWindows) return;
          widget.onSecondaryTap(d.globalPosition);
        },
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: _hovered ? AppColors.cardHover : AppColors.card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _hovered
                    ? AppColors.accent.withValues(alpha: 0.55)
                    : AppColors.border,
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
                        relPath: item.coverRelPath,
                        thumbWidth: 480,
                        allowPeekOnLongPress: true,
                        fallbackIcon: Icons.folder_outlined,
                      ),
                      // Subtle bottom scrim for clean legibility without boxed stickers
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 46,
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
                      if (widget.isFav)
                        const Positioned(
                          right: 8,
                          top: 8,
                          child: Icon(
                            Icons.star_rounded,
                            color: AppColors.amber,
                            size: 17,
                          ),
                        ),
                      Positioned(
                        right: 8,
                        bottom: 6,
                        child: Text(
                          item.sizeStr,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            shadows: [
                              Shadow(color: Colors.black54, blurRadius: 4),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subLine,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 11,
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

class _ContinueWatchingStrip extends StatelessWidget {
  final List<({FileEntry entry, ViewRecord record})> items;
  final bool desktopMode;

  const _ContinueWatchingStrip({
    required this.items,
    required this.desktopMode,
  });

  @override
  Widget build(BuildContext context) {
    final hPad = desktopMode ? 16.0 : 12.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 8),
          child: Row(
            children: [
              const Icon(
                Icons.play_circle_outline_rounded,
                size: 16,
                color: AppColors.accent,
              ),
              const SizedBox(width: 6),
              const Text(
                '继续观看',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 6),
              Text(
                '${items.length}',
                style: const TextStyle(color: AppColors.muted, fontSize: 12),
              ),
            ],
          ),
        ),
        SizedBox(
          height: desktopMode ? 150 : 138,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: hPad),
            itemCount: items.length,
            itemBuilder: (ctx, i) {
              final item = items[i];
              final entry = item.entry;
              final rec = item.record;
              return Container(
                width: desktopMode ? 228 : 194,
                margin: const EdgeInsets.only(right: 10),
                decoration: BoxDecoration(
                  color: AppColors.card,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.border),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => Navigator.of(context).push(
                    VideoPlayerScreen.route(queue: [entry], initialIndex: 0),
                  ),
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
                              fallbackIcon: Icons.movie_outlined,
                            ),
                            Positioned(
                              top: 6,
                              right: 6,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: () => context
                                    .read<AppState>()
                                    .deleteViewHistory(
                                      entry.viewKey,
                                      clearProgressOnly: true,
                                    ),
                                child: Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.6),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.close_rounded,
                                    size: 13,
                                    color: Colors.white70,
                                  ),
                                ),
                              ),
                            ),
                            if (rec.durationSec > 0)
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: LinearProgressIndicator(
                                  value: rec.progressFraction,
                                  minHeight: 3,
                                  color: AppColors.accent,
                                  backgroundColor: Colors.white24,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(9, 6, 9, 7),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                entry.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              rec.durationSec > 0
                                  ? '剩 ${fmtDuration(rec.remainingSec)}'
                                  : fmtDuration(rec.positionSec),
                              style: const TextStyle(
                                color: AppColors.accent,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 6),
      ],
    );
  }
}
