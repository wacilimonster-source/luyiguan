import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';
import '../widgets/blur_cover_image.dart';
import 'collection_detail_screen.dart';
import 'image_viewer_screen.dart';
import 'video_player_screen.dart';

enum _HistoryFilter { all, videos, images, week, month }

class HistoryTab extends StatefulWidget {
  final bool desktopMode;
  final ValueChanged<String>? onOpenCollection;
  const HistoryTab({
    super.key,
    this.desktopMode = false,
    this.onOpenCollection,
  });

  @override
  State<HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<HistoryTab> {
  _HistoryFilter _filter = _HistoryFilter.all;
  String _roamGroup = 'all';
  List<FileEntry> _roamItems = [];
  int _roamCatalogGen = -1;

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

  void _ensureRoam(AppState state, {bool forceShuffle = false}) {
    final gen = state.catalog?.data.length ?? 0;
    if (forceShuffle || _roamItems.isEmpty || _roamCatalogGen != gen) {
      _roamCatalogGen = gen;
      _roamItems = state.getRandomUnviewedVideos(group: _roamGroup, count: 8);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    _ensureRoam(state);

    final cat = state.catalog;
    bool existsInLibrary(String key) =>
        cat == null || cat.fileIndex.containsKey(key);

    // Continue watching (videos with progress > 5s and < 95%, present in active library)
    final continueItems = state.views.entries
        .where((e) =>
            e.value.hasResumeProgress &&
            isVideoName(e.key) &&
            existsInLibrary(e.key))
        .toList()
      ..sort((a, b) => b.value.progressUpdatedAt.compareTo(a.value.progressUpdatedAt));

    // Watch history (filtered to active library so switching media roots stays clean)
    final now = DateTime.now().millisecondsSinceEpoch;
    final historyItems = state.views.entries.where((e) {
      final rec = e.value;
      if (!rec.hasViewed || !existsInLibrary(e.key)) return false;
      switch (_filter) {
        case _HistoryFilter.all:
          return true;
        case _HistoryFilter.videos:
          return isVideoName(e.key);
        case _HistoryFilter.images:
          return isImageName(e.key);
        case _HistoryFilter.week:
          return now - rec.lastViewedAt <= 7 * 86400000;
        case _HistoryFilter.month:
          return now - rec.lastViewedAt <= 30 * 86400000;
      }
    }).toList()
      ..sort((a, b) => b.value.lastViewedAt.compareTo(a.value.lastViewedAt));

    return Scaffold(
      appBar: widget.desktopMode
          ? null
          : AppBar(
              title: const Text('观看记录 & 发现'),
              actions: [
                IconButton(
                  tooltip: '刷新记录',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () => state.refreshViewsAndFavorites(),
                ),
              ],
            ),
      body: RefreshIndicator(
        onRefresh: () => state.refreshViewsAndFavorites(),
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            // 1. Continue Watching carousel
            if (continueItems.isNotEmpty) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(14, 10, 14, 8),
                child: Text(
                  '继续观看',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
              ),
              SizedBox(
                height: 158,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: continueItems.length,
                  itemBuilder: (ctx, i) {
                    final kv = continueItems[i];
                    final entry = _entryFromKey(state, kv.key);
                    final rec = kv.value;
                    return Container(
                      width: 196,
                      margin: const EdgeInsets.only(right: 10),
                      decoration: BoxDecoration(
                        color: AppColors.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: AppColors.border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => Navigator.of(context).push(
                          VideoPlayerScreen.route(
                            queue: [entry],
                            initialIndex: 0,
                          ),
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
                                    allowBlur: state.blurCovers,
                                    allowPeekOnLongPress: true,
                                    fallbackIcon: Icons.movie_outlined,
                                  ),
                                  Positioned(
                                    top: 4,
                                    right: 4,
                                    child: InkWell(
                                      onTap: () => state.deleteViewHistory(
                                        kv.key,
                                        clearProgressOnly: true,
                                      ),
                                      child: Container(
                                        padding: const EdgeInsets.all(4),
                                        decoration: const BoxDecoration(
                                          color: Colors.black54,
                                          shape: BoxShape.circle,
                                        ),
                                        child: const Icon(Icons.close_rounded, size: 14, color: Colors.white),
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
                                        minHeight: 3.5,
                                        color: AppColors.accent,
                                        backgroundColor: Colors.white24,
                                      ),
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
                                    entry.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    rec.durationSec > 0
                                        ? '剩 ${fmtDuration(rec.remainingSec)}'
                                        : '播至 ${fmtDuration(rec.positionSec)}',
                                    style: const TextStyle(color: AppColors.accent, fontSize: 11),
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
              const SizedBox(height: 14),
            ],

            // 2. Random Roam ("随便看看")
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
              child: Row(
                children: [
                  const Text(
                    '随便看看（未看随机推荐）',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () {
                      setState(() => _ensureRoam(state, forceShuffle: true));
                    },
                    icon: const Icon(Icons.shuffle_rounded, size: 17),
                    label: const Text('换一批'),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  ('all', '全部未看'),
                  ('jav', 'JAV 番号'),
                  ('cn_series', '国产博主'),
                  ('cn_event', '国产题材'),
                  ('cn_people', '国产人物'),
                  ('pic_mix', '写真混合'),
                ].map((pair) {
                  final sel = _roamGroup == pair.$1;
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(pair.$2, style: const TextStyle(fontSize: 11.5)),
                      selected: sel,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        setState(() {
                          _roamGroup = pair.$1;
                          _ensureRoam(state, forceShuffle: true);
                        });
                      },
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 8),
            if (_roamItems.isNotEmpty)
              SizedBox(
                height: 142,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: _roamItems.length,
                  itemBuilder: (ctx, i) {
                    final f = _roamItems[i];
                    return Container(
                      width: 170,
                      margin: const EdgeInsets.only(right: 10),
                      decoration: BoxDecoration(
                        color: AppColors.card,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        onTap: () => Navigator.of(context).push(
                          VideoPlayerScreen.route(
                            queue: _roamItems,
                            initialIndex: i,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              child: BlurCoverImage(
                                relPath: f.viewKey,
                                thumbWidth: 360,
                                allowBlur: state.blurCovers,
                                allowPeekOnLongPress: true,
                                fallbackIcon: Icons.movie_outlined,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.all(7),
                              child: Text(
                                f.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w500),
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              )
            else
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                child: Text('该分类下暂无未看视频', style: TextStyle(color: AppColors.muted, fontSize: 12.5)),
              ),

            const SizedBox(height: 16),
            const Divider(),

            // 3. Watch History
            const Padding(
              padding: EdgeInsets.fromLTRB(14, 14, 14, 6),
              child: Text(
                '观看历史',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  (_HistoryFilter.all, '全部'),
                  (_HistoryFilter.videos, '视频'),
                  (_HistoryFilter.images, '图片'),
                  (_HistoryFilter.week, '近一周'),
                  (_HistoryFilter.month, '近一月'),
                ].map((pair) {
                  final sel = _filter == pair.$1;
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(pair.$2, style: const TextStyle(fontSize: 12)),
                      selected: sel,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _filter = pair.$1),
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 6),
            if (historyItems.isEmpty)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(
                  child: Text('暂无观看记录', style: TextStyle(color: AppColors.muted)),
                ),
              )
            else
              ...historyItems.map((kv) {
                final entry = _entryFromKey(state, kv.key);
                final rec = kv.value;
                return Card(
                  margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: ListTile(
                    leading: SizedBox(
                      width: 68,
                      height: 48,
                      child: BlurCoverImage(
                        relPath: entry.viewKey,
                        thumbWidth: 240,
                        allowBlur: state.blurCovers,
                        allowPeekOnLongPress: false,
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    title: Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13),
                    ),
                    subtitle: Text(
                      '${fmtRelativeTime(rec.lastViewedAt)} · 观看 ${rec.viewCount} 次'
                      '${rec.hasResumeProgress ? " · 播至 ${fmtDuration(rec.positionSec)}" : ""}',
                      style: const TextStyle(color: AppColors.muted, fontSize: 11),
                    ),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) {
                        if (v == 'dir') {
                          final cb = widget.onOpenCollection;
                          if (cb != null) {
                            cb(entry.nodeRel);
                          } else {
                            Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => CollectionDetailScreen(relPath: entry.nodeRel),
                              ),
                            );
                          }
                        } else if (v == 'del') {
                          state.deleteViewHistory(kv.key);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 'dir', child: Text('打开所在合集')),
                        PopupMenuItem(value: 'del', child: Text('移除记录')),
                      ],
                    ),
                    onTap: () {
                      if (entry.isVideo) {
                        Navigator.of(context).push(
                          VideoPlayerScreen.route(
                            queue: [entry],
                            initialIndex: 0,
                          ),
                        );
                      } else if (entry.isImage) {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => ImageViewerScreen(relPaths: [entry.viewKey]),
                          ),
                        );
                      }
                    },
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
