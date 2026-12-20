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

enum _SearchFilter { all, collections, videos, images }

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _ctrl = TextEditingController();
  _SearchFilter _filter = _SearchFilter.all;
  String _query = '';

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final cat = state.catalog;
    final q = _query.trim().toLowerCase();

    final colHits = <CollectionNode>[];
    final vidHits = <FileEntry>[];
    final imgHits = <FileEntry>[];

    if (q.isNotEmpty && cat != null) {
      for (final col in cat.data) {
        final colMatch = col.name.toLowerCase().contains(q) ||
            col.relPath.toLowerCase().contains(q) ||
            col.subdirNames.any((s) => s.toLowerCase().contains(q));
        if (colMatch) colHits.add(col);
        for (final kid in col.children) {
          if (kid.name.toLowerCase().contains(q) ||
              kid.relPath.toLowerCase().contains(q)) {
            colHits.add(kid);
          }
          for (final f in kid.files) {
            if (vidHits.length >= 120 && imgHits.length >= 120) break;
            if (f.name.toLowerCase().contains(q) ||
                f.fileRel.toLowerCase().contains(q)) {
              if (f.isVideo && vidHits.length < 120) vidHits.add(f);
              if (f.isImage && imgHits.length < 120) imgHits.add(f);
            }
          }
        }
        for (final f in col.files) {
          if (vidHits.length >= 120 && imgHits.length >= 120) break;
          if (f.name.toLowerCase().contains(q) ||
              f.fileRel.toLowerCase().contains(q)) {
            if (f.isVideo && vidHits.length < 120) vidHits.add(f);
            if (f.isImage && imgHits.length < 120) imgHits.add(f);
          }
        }
      }
    }

    final showCols = _filter == _SearchFilter.all || _filter == _SearchFilter.collections;
    final showVids = _filter == _SearchFilter.all || _filter == _SearchFilter.videos;
    final showImgs = _filter == _SearchFilter.all || _filter == _SearchFilter.images;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            controller: _ctrl,
            autofocus: true,
            decoration: InputDecoration(
              hintText: '秒搜合集、番号、博主、文件名…',
              suffixIcon: _query.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () {
                        _ctrl.clear();
                        setState(() => _query = '');
                      },
                    )
                  : null,
            ),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _chip(_SearchFilter.all, '全部 (${colHits.length + vidHits.length + imgHits.length})'),
                  const SizedBox(width: 6),
                  _chip(_SearchFilter.collections, '合集 (${colHits.length})'),
                  const SizedBox(width: 6),
                  _chip(_SearchFilter.videos, '视频 (${vidHits.length})'),
                  const SizedBox(width: 6),
                  _chip(_SearchFilter.images, '图片 (${imgHits.length})'),
                ],
              ),
            ),
          ),
          const Divider(),
          Expanded(
            child: q.isEmpty
                ? const Center(
                    child: Text(
                      '输入关键词，全库毫秒级本地索引检索',
                      style: TextStyle(color: AppColors.muted),
                    ),
                  )
                : (colHits.isEmpty && vidHits.isEmpty && imgHits.isEmpty)
                    ? const Center(
                        child: Text('没有匹配的结果', style: TextStyle(color: AppColors.muted)),
                      )
                    : ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          if (showCols && colHits.isNotEmpty) ...[
                            const _SectionHeader(title: '合集 / 子合集'),
                            ...colHits.take(40).map((c) => Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  child: ListTile(
                                    leading: SizedBox(
                                      width: 48,
                                      height: 48,
                                      child: BlurCoverImage(
                                        relPath: c.coverRelPath,
                                        thumbWidth: 240,
                                        allowPeekOnLongPress: false,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                    title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                    subtitle: Text(
                                      '${c.relPath} · ${c.sizeStr}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: AppColors.muted, fontSize: 11.5),
                                    ),
                                    trailing: const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
                                    onTap: () => Navigator.of(context).push(
                                      MaterialPageRoute(
                                        builder: (_) => CollectionDetailScreen(relPath: c.relPath),
                                      ),
                                    ),
                                  ),
                                )),
                            const SizedBox(height: 10),
                          ],
                          if (showVids && vidHits.isNotEmpty) ...[
                            const _SectionHeader(title: '视频（点击直接播放）'),
                            ...vidHits.map((f) => Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  child: ListTile(
                                    leading: SizedBox(
                                      width: 68,
                                      height: 46,
                                      child: BlurCoverImage(
                                        relPath: f.viewKey,
                                        thumbWidth: 240,
                                        allowPeekOnLongPress: false,
                                        fallbackIcon: Icons.movie_outlined,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                    title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                                    subtitle: Text(
                                      '${f.nodeRel} · ${f.ext} · ${fmtSize(f.size)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: AppColors.muted, fontSize: 11),
                                    ),
                                    trailing: IconButton(
                                      icon: const Icon(Icons.folder_open_rounded, size: 19, color: AppColors.muted),
                                      onPressed: () => Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => CollectionDetailScreen(relPath: f.nodeRel),
                                        ),
                                      ),
                                    ),
                                    onTap: () {
                                      final node = cat?.nodeIndex[f.nodeRel];
                                      final siblings = node?.files.where((x) => x.isVideo).toList() ?? [f];
                                      final idx = siblings.indexWhere((x) => x.viewKey == f.viewKey);
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => VideoPlayerScreen(
                                            queue: siblings,
                                            initialIndex: idx >= 0 ? idx : 0,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                )),
                            const SizedBox(height: 10),
                          ],
                          if (showImgs && imgHits.isNotEmpty) ...[
                            const _SectionHeader(title: '图片 / GIF'),
                            ...imgHits.map((f) => Card(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  child: ListTile(
                                    leading: SizedBox(
                                      width: 52,
                                      height: 52,
                                      child: BlurCoverImage(
                                        relPath: f.viewKey,
                                        thumbWidth: 240,
                                        allowPeekOnLongPress: false,
                                        fallbackIcon: Icons.image_outlined,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                    ),
                                    title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                                    subtitle: Text(
                                      '${f.nodeRel} · ${f.ext} · ${fmtSize(f.size)}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(color: AppColors.muted, fontSize: 11),
                                    ),
                                    onTap: () {
                                      final paths = imgHits.map((x) => x.viewKey).toList();
                                      final idx = paths.indexOf(f.viewKey);
                                      Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => ImageViewerScreen(
                                            relPaths: paths,
                                            initialIndex: idx >= 0 ? idx : 0,
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                )),
                          ],
                        ],
                      ),
          ),
        ],
      ),
    );
  }

  Widget _chip(_SearchFilter f, String label) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: _filter == f,
      visualDensity: VisualDensity.compact,
      onSelected: (_) => setState(() => _filter = f),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 2),
      child: Text(
        title,
        style: const TextStyle(
          color: AppColors.muted,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
