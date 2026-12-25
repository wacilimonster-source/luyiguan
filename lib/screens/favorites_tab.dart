import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/blur_cover_image.dart';
import 'collection_detail_screen.dart';
import 'image_viewer_screen.dart';
import 'video_player_screen.dart';

class FavoritesTab extends StatelessWidget {
  final bool desktopMode;
  final ValueChanged<String>? onOpenCollection;
  const FavoritesTab({
    super.key,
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

  FileEntry _entryFromKey(AppState state, String key) {
    final existing = state.catalog?.fileIndex[key];
    if (existing != null) return existing;
    return FileEntry(
      nodeRel: parentRelPath(key),
      fileRel: baseName(key),
      name: baseName(key),
      size: 0,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final fav = state.favorites;

    final tabBar = TabBar(
      isScrollable: desktopMode,
      tabAlignment: desktopMode ? TabAlignment.start : TabAlignment.fill,
      indicatorColor: AppColors.accent,
      dividerColor: AppColors.border,
      labelColor: AppColors.text,
      unselectedLabelColor: AppColors.muted,
      tabs: [
        Tab(text: '稍后再看 (${fav.watchLater.length})'),
        Tab(text: '收藏媒体 (${fav.files.length})'),
        Tab(text: '收藏合集 (${fav.collections.length})'),
      ],
    );

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: desktopMode
            ? null
            : AppBar(
                title: const Text('收藏与稍后再看'),
                bottom: tabBar,
              ),
        body: Column(
          children: [
            if (desktopMode)
              Container(
                color: AppColors.panel,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                alignment: Alignment.centerLeft,
                child: tabBar,
              ),
            Expanded(
              child: TabBarView(
                children: [
                  _buildWatchLaterTab(context, state),
                  _buildFilesTab(context, state),
                  _buildCollectionsTab(context, state),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWatchLaterTab(BuildContext context, AppState state) {
    final keys = state.favorites.watchLater;
    if (keys.isEmpty) {
      return const Center(
        child: Text('「稍后再看」队列为空\n长按任意视频可加入队列', textAlign: TextAlign.center, style: TextStyle(color: AppColors.muted)),
      );
    }
    final queue = keys.map((k) => _entryFromKey(state, k)).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: () {
                final videos = queue.where((f) => f.isVideo).toList();
                if (videos.isEmpty) return;
                Navigator.of(context).push(
                  VideoPlayerScreen.route(queue: videos, initialIndex: 0),
                );
              },
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text('全部连播 (${queue.length})'),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(12),
            itemCount: queue.length,
            itemBuilder: (ctx, i) {
              final f = queue[i];
              return Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: SizedBox(
                    width: 68,
                    height: 46,
                    child: BlurCoverImage(
                      relPath: f.viewKey,
                      thumbWidth: 240,
                      allowBlur: state.blurCovers,
                      allowPeekOnLongPress: false,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                  subtitle: Text(
                    '${f.ext}${f.size > 0 ? " · ${fmtSize(f.size)}" : ""}',
                    style: const TextStyle(color: AppColors.muted, fontSize: 11),
                  ),
                  trailing: IconButton(
                    icon: const Icon(Icons.close_rounded, size: 19, color: AppColors.muted),
                    onPressed: () => state.toggleFavorite('watch_later', f.viewKey),
                  ),
                  onTap: () => Navigator.of(context).push(
                    VideoPlayerScreen.route(queue: queue, initialIndex: i),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFilesTab(BuildContext context, AppState state) {
    final keys = state.favorites.files;
    if (keys.isEmpty) {
      return const Center(
        child: Text('暂无收藏媒体', style: TextStyle(color: AppColors.muted)),
      );
    }
    final items = keys.map((k) => _entryFromKey(state, k)).toList();

    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: items.length,
      itemBuilder: (ctx, i) {
        final f = items[i];
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            leading: SizedBox(
              width: 68,
              height: 46,
              child: BlurCoverImage(
                relPath: f.viewKey,
                thumbWidth: 240,
                allowBlur: state.blurCovers,
                allowPeekOnLongPress: false,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
            subtitle: Text(
              '${f.nodeRel} · ${f.ext}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.muted, fontSize: 11),
            ),
            trailing: IconButton(
              icon: const Icon(Icons.star_rounded, color: AppColors.amber),
              onPressed: () => state.toggleFavorite('files', f.viewKey),
            ),
            onTap: () {
              if (f.isVideo) {
                Navigator.of(context).push(
                  VideoPlayerScreen.route(
                    queue: items.where((x) => x.isVideo).toList(),
                    initialIndex: items.where((x) => x.isVideo).toList().indexWhere((x) => x.viewKey == f.viewKey).clamp(0, items.length),
                  ),
                );
              } else if (f.isImage) {
                final imgs = items.where((x) => x.isImage).map((x) => x.viewKey).toList();
                final idx = imgs.indexOf(f.viewKey);
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => ImageViewerScreen(
                      relPaths: imgs,
                      initialIndex: idx >= 0 ? idx : 0,
                    ),
                  ),
                );
              }
            },
          ),
        );
      },
    );
  }

  Widget _buildCollectionsTab(BuildContext context, AppState state) {
    final keys = state.favorites.collections;
    if (keys.isEmpty) {
      return const Center(
        child: Text('暂无收藏合集', style: TextStyle(color: AppColors.muted)),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: keys.length,
      itemBuilder: (ctx, i) {
        final rel = keys[i];
        final node = state.catalog?.nodeIndex[rel];
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            leading: SizedBox(
              width: 52,
              height: 52,
              child: BlurCoverImage(
                relPath: node?.coverRelPath ?? '',
                thumbWidth: 240,
                allowBlur: state.blurCovers,
                allowPeekOnLongPress: false,
                borderRadius: BorderRadius.circular(6),
                fallbackIcon: Icons.folder_outlined,
              ),
            ),
            title: Text(node?.name ?? baseName(rel), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              node != null ? '${node.groupLabel} · ${node.sizeStr}' : rel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.muted, fontSize: 11.5),
            ),
            trailing: IconButton(
              icon: const Icon(Icons.star_rounded, color: AppColors.amber),
              onPressed: () => state.toggleFavorite('collections', rel),
            ),
            onTap: () => _openCollection(context, rel),
          ),
        );
      },
    );
  }
}
