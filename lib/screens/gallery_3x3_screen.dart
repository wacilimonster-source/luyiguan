import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';
import '../widgets/blur_cover_image.dart';
import 'image_viewer_screen.dart';
import 'video_player_screen.dart';

class Gallery3x3Screen extends StatefulWidget {
  final String galleryHref;
  final String fallbackTitle;

  const Gallery3x3Screen({
    super.key,
    required this.galleryHref,
    required this.fallbackTitle,
  });

  @override
  State<Gallery3x3Screen> createState() => _Gallery3x3ScreenState();
}

class _Gallery3x3ScreenState extends State<Gallery3x3Screen> {
  String _title = '';
  List<Gallery3x3Item> _items = [];
  bool _loading = true;
  String? _error;
  String _query = '';
  String _sort = 'name';

  @override
  void initState() {
    super.initState();
    _title = widget.fallbackTitle;
    _load();
  }

  Future<void> _load() async {
    final state = context.read<AppState>();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (t, list) = await state.fetchGallery3x3(widget.galleryHref);
      if (!mounted) return;
      setState(() {
        _title = t;
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<Gallery3x3Item> get _filtered {
    final q = _query.trim().toLowerCase();
    final arr = _items
        .where((it) => q.isEmpty || it.name.toLowerCase().contains(q))
        .toList();
    if (_sort == 'size') {
      arr.sort((a, b) => b.size.compareTo(a.size));
    } else if (_sort == 'dur') {
      arr.sort((a, b) => b.duration.compareTo(a.duration));
    } else {
      arr.sort((a, b) => naturalCompare(a.name, b.name));
    }
    return arr;
  }

  void _playItem(Gallery3x3Item item, List<Gallery3x3Item> visible) {
    final playable = visible.where((x) => x.videoExists && x.videoRel.isNotEmpty).toList();
    final queue = playable
        .map(
          (x) => FileEntry(
            nodeRel: parentRelPath(x.videoRel),
            fileRel: baseName(x.videoRel),
            name: x.name,
            size: x.size,
          ),
        )
        .toList();
    final idx = playable.indexWhere((x) => x.videoRel == item.videoRel);
    if (idx < 0 || queue.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('对应视频文件在磁盘中不存在')),
      );
      return;
    }
    Navigator.of(context).push(
      VideoPlayerScreen.route(queue: queue, initialIndex: idx),
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;

    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.sort_rounded),
            onSelected: (v) => setState(() => _sort = v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'name', child: Text('按文件名')),
              PopupMenuItem(value: 'size', child: Text('按体积（大→小）')),
              PopupMenuItem(value: 'dur', child: Text('按时长（长→短）')),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded, size: 20),
                hintText: '筛选画廊文件名…',
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, style: const TextStyle(color: AppColors.muted)),
                            const SizedBox(height: 12),
                            OutlinedButton(onPressed: _load, child: const Text('重试')),
                          ],
                        ),
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) {
                          final wide = constraints.maxWidth >= 780;
                          Widget buildItemCard(Gallery3x3Item it) {
                            return Card(
                              margin: wide
                                  ? EdgeInsets.zero
                                  : const EdgeInsets.only(bottom: 12),
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  AspectRatio(
                                    aspectRatio: 16 / 9,
                                    child: InkWell(
                                      onTap: () {
                                        if (it.thumbRel.isEmpty) return;
                                        final thumbs = list
                                            .where((x) => x.thumbRel.isNotEmpty)
                                            .map((x) => x.thumbRel)
                                            .toList();
                                        final idx = thumbs.indexOf(it.thumbRel);
                                        Navigator.of(context).push(
                                          MaterialPageRoute(
                                            builder: (_) => ImageViewerScreen(
                                              relPaths: thumbs,
                                              initialIndex: idx < 0 ? 0 : idx,
                                              recordViews: false,
                                              allowDelete: false,
                                            ),
                                          ),
                                        );
                                      },
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          BlurCoverImage(
                                            relPath: it.thumbRel,
                                            thumbWidth: 720,
                                            allowBlur: true,
                                            allowPeekOnLongPress: true,
                                          ),
                                          if (it.res.isNotEmpty)
                                            Positioned(
                                              left: 8,
                                              bottom: 8,
                                              child: _badge(it.res, AppColors.accent),
                                            ),
                                          if (it.durationStr.isNotEmpty)
                                            Positioned(
                                              right: 8,
                                              bottom: 8,
                                              child: _badge(it.durationStr, Colors.black87),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                it.name,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                '${it.sizeStr}${it.res.isNotEmpty ? " · ${it.res}" : ""}',
                                                style: const TextStyle(
                                                  color: AppColors.muted,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        FilledButton.icon(
                                          style: FilledButton.styleFrom(
                                            backgroundColor: AppColors.accent,
                                            foregroundColor: Colors.white,
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 8,
                                            ),
                                          ),
                                          onPressed: it.videoExists
                                              ? () => _playItem(it, list)
                                              : null,
                                          icon: const Icon(Icons.play_arrow_rounded, size: 18),
                                          label: const Text('播放'),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }

                          if (wide) {
                            return GridView.builder(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 460,
                                crossAxisSpacing: 14,
                                mainAxisSpacing: 14,
                                childAspectRatio: 1.25,
                              ),
                              itemCount: list.length,
                              itemBuilder: (_, i) => buildItemCard(list[i]),
                            );
                          }
                          return ListView.builder(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                            itemCount: list.length,
                            itemBuilder: (_, i) => buildItemCard(list[i]),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _badge(String text, Color bg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Text(
        text,
        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );
  }
}
