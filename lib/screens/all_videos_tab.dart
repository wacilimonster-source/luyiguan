import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../services/system_channel.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../utils/media_sort.dart';
import '../widgets/blur_cover_image.dart';
import '../widgets/confirm_dialogs.dart';
import 'collection_detail_screen.dart';
import 'video_player_screen.dart';

enum _VideoStatusFilter { all, unviewed, viewed, resuming }

/// Builds a bounded playback queue centered around [tappedIndex] so tapping
/// item #250 in a large library plays item #250 instead of truncating to 0..199.
({List<FileEntry> queue, int initialIndex}) slicePlaybackQueue(
  List<FileEntry> items,
  int tappedIndex, {
  int windowSize = 200,
}) {
  if (items.isEmpty) {
    return (queue: const [], initialIndex: 0);
  }
  final idx = tappedIndex.clamp(0, items.length - 1);
  if (items.length <= windowSize) {
    return (queue: items, initialIndex: idx);
  }
  final halfBefore = windowSize ~/ 4;
  var start = math.max(0, idx - halfBefore);
  var end = start + windowSize;
  if (end > items.length) {
    end = items.length;
    start = math.max(0, end - windowSize);
  }
  return (
    queue: items.sublist(start, end),
    initialIndex: idx - start,
  );
}

class AllVideosTab extends StatefulWidget {
  final String externalQuery;
  final bool desktopMode;
  final ValueChanged<String>? onOpenCollection;
  const AllVideosTab({
    super.key,
    this.externalQuery = '',
    this.desktopMode = false,
    this.onOpenCollection,
  });

  @override
  State<AllVideosTab> createState() => _AllVideosTabState();
}

class _AllVideosTabState extends State<AllVideosTab> {
  String _fmtFilter = 'ALL';
  _VideoStatusFilter _statusFilter = _VideoStatusFilter.all;
  String _sortMode = 'size_desc';
  String _query = '';
  bool _multiSelect = false;
  final Set<String> _selected = {};

  String get _effectiveQuery =>
      widget.externalQuery.trim().isNotEmpty ? widget.externalQuery.trim() : _query.trim();

  List<FileEntry> _filterAndSort(AppState state) {
    final q = _effectiveQuery.toLowerCase();
    final all = state.getAllVideos();
    final filtered = all.where((f) {
      if (q.isNotEmpty &&
          !f.name.toLowerCase().contains(q) &&
          !f.nodeRel.toLowerCase().contains(q)) {
        return false;
      }
      if (_fmtFilter != 'ALL') {
        final e = f.ext.toUpperCase();
        if (_fmtFilter == 'OTHER') {
          if (e == 'MP4' || e == 'AVI' || e == 'MOV' || e == 'MKV') return false;
        } else if (e != _fmtFilter) {
          return false;
        }
      }
      final rec = state.viewFor(f.viewKey);
      switch (_statusFilter) {
        case _VideoStatusFilter.all:
          return true;
        case _VideoStatusFilter.unviewed:
          return rec?.hasViewed != true;
        case _VideoStatusFilter.viewed:
          return rec?.hasViewed == true;
        case _VideoStatusFilter.resuming:
          return rec?.hasResumeProgress == true;
      }
    }).toList();

    switch (_sortMode) {
      case 'size_asc':
        filtered.sort((a, b) => a.size.compareTo(b.size));
        break;
      case 'name':
        filtered.sort((a, b) => naturalCompare(a.name, b.name));
        break;
      case 'recent':
        filtered.sort((a, b) {
          final ta = state.viewFor(a.viewKey)?.lastViewedAt ?? 0;
          final tb = state.viewFor(b.viewKey)?.lastViewedAt ?? 0;
          return tb.compareTo(ta);
        });
        break;
      case 'size_desc':
      default:
        filtered.sort((a, b) => b.size.compareTo(a.size));
        break;
    }
    return filtered;
  }

  Future<void> _batchWatchLater(AppState state) async {
    final keys = List<String>.from(_selected);
    await state.batchToggleFavorite('watch_later', keys, action: 'add');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已加入稍后再看：${keys.length} 个视频')),
    );
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
  }

  Future<void> _batchFavorite(AppState state) async {
    final keys = List<String>.from(_selected);
    await state.batchToggleFavorite('files', keys, action: 'add');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已收藏：${keys.length} 个视频')),
    );
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
  }

  Future<void> _batchMarkViewed(AppState state) async {
    final keys = List<String>.from(_selected);
    await state.batchMarkViewed(keys);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已标记为已看：${keys.length} 个视频')),
    );
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
  }

  Future<void> _batchDelete(AppState state) async {
    if (_selected.isEmpty) return;
    final keys = List<String>.from(_selected);
    final res = await showDeleteConfirmDialog(
      context,
      title: '批量删除视频',
      targetName: '已选中 ${keys.length} 个视频',
      pathText: keys.take(5).join('\n') + (keys.length > 5 ? '\n…' : ''),
    );
    if (!res.confirmed || !mounted) return;
    try {
      final ok = await state.batchDeleteMedia(keys, permanent: res.permanent);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已完成删除：$ok / ${keys.length}')),
      );
      setState(() {
        _selected.clear();
        _multiSelect = false;
      });
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('批量删除失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = _filterAndSort(state);
    final isWide = widget.desktopMode || MediaQuery.of(context).size.width >= 760;

    return Scaffold(
      appBar: isWide
          ? null
          : AppBar(
              title: Text('全部视频 (${items.length})'),
              actions: [
                IconButton(
                  tooltip: _multiSelect ? '退出批量管理' : '批量管理',
                  icon: Icon(_multiSelect ? Icons.close_rounded : Icons.checklist_rounded),
                  onPressed: () => setState(() {
                    _multiSelect = !_multiSelect;
                    if (!_multiSelect) _selected.clear();
                  }),
                ),
              ],
            ),
      body: Column(
        children: [
          // Streamlined filter toolbar (no duplicate full search bar on desktop)
          Container(
            padding: EdgeInsets.fromLTRB(isWide ? 16 : 12, 8, isWide ? 16 : 12, 8),
            decoration: const BoxDecoration(
              color: AppColors.panel,
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (!isWide) ...[
                      Expanded(
                        child: TextField(
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search_rounded, size: 18),
                            hintText: '筛选视频名或路径…',
                            isDense: true,
                          ),
                          onChanged: (v) => setState(() => _query = v),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ] else ...[
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final st in _VideoStatusFilter.values) ...[
                                ChoiceChip(
                                  showCheckmark: false,
                                  label: Text(
                                    switch (st) {
                                      _VideoStatusFilter.all => '全部 (${items.length})',
                                      _VideoStatusFilter.unviewed => '未看',
                                      _VideoStatusFilter.viewed => '已看',
                                      _VideoStatusFilter.resuming => '有断点',
                                    },
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: _statusFilter == st
                                          ? Colors.white
                                          : AppColors.muted,
                                    ),
                                  ),
                                  selected: _statusFilter == st,
                                  selectedColor: AppColors.accent,
                                  side: BorderSide(
                                    color: _statusFilter == st
                                        ? AppColors.accent
                                        : AppColors.border,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (_) => setState(() => _statusFilter = st),
                                ),
                                const SizedBox(width: 6),
                              ],
                              const SizedBox(width: 4),
                              Container(width: 1, height: 18, color: AppColors.border),
                              const SizedBox(width: 10),
                              for (final fmt in const ['ALL', 'MP4', 'AVI', 'MOV', 'MKV', 'OTHER']) ...[
                                ChoiceChip(
                                  showCheckmark: false,
                                  label: Text(
                                    fmt == 'ALL'
                                        ? '不限格式'
                                        : (fmt == 'OTHER' ? '其他' : fmt),
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: _fmtFilter == fmt
                                          ? AppColors.text
                                          : AppColors.muted,
                                    ),
                                  ),
                                  selected: _fmtFilter == fmt,
                                  visualDensity: VisualDensity.compact,
                                  onSelected: (_) => setState(() => _fmtFilter = fmt),
                                ),
                                const SizedBox(width: 6),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                    ],
                    DropdownButton<String>(
                      value: _sortMode,
                      underline: const SizedBox.shrink(),
                      isDense: true,
                      style: const TextStyle(fontSize: 12.5, color: AppColors.text),
                      items: const [
                        DropdownMenuItem(value: 'size_desc', child: Text('体积 大→小')),
                        DropdownMenuItem(value: 'size_asc', child: Text('体积 小→大')),
                        DropdownMenuItem(value: 'name', child: Text('按名称')),
                        DropdownMenuItem(value: 'recent', child: Text('最近观看')),
                      ],
                      onChanged: (v) {
                        if (v != null) setState(() => _sortMode = v);
                      },
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                      ),
                      onPressed: () => setState(() {
                        _multiSelect = !_multiSelect;
                        if (!_multiSelect) _selected.clear();
                      }),
                      icon: Icon(
                        _multiSelect ? Icons.close_rounded : Icons.checklist_rounded,
                        size: 15,
                      ),
                      label: Text(
                        _multiSelect ? '退出多选' : '批量',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                ),
                if (!isWide) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final st in _VideoStatusFilter.values)
                        ChoiceChip(
                          showCheckmark: false,
                          label: Text(
                            switch (st) {
                              _VideoStatusFilter.all => '全部状态',
                              _VideoStatusFilter.unviewed => '未看',
                              _VideoStatusFilter.viewed => '已看',
                              _VideoStatusFilter.resuming => '有断点',
                            },
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          selected: _statusFilter == st,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(() => _statusFilter = st),
                        ),
                      for (final fmt in const ['ALL', 'MP4', 'AVI', 'MOV', 'MKV', 'OTHER'])
                        ChoiceChip(
                          showCheckmark: false,
                          label: Text(
                            fmt == 'ALL' ? '全部格式' : (fmt == 'OTHER' ? '其他' : fmt),
                            style: const TextStyle(fontSize: 11.5),
                          ),
                          selected: _fmtFilter == fmt,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(() => _fmtFilter = fmt),
                        ),
                    ],
                  ),
                ],
                if (_multiSelect) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '已选 ${_selected.length} 项',
                        style: const TextStyle(
                          color: AppColors.accent,
                          fontWeight: FontWeight.w600,
                          fontSize: 12.5,
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() {
                          _selected
                            ..clear()
                            ..addAll(items.take(200).map((e) => e.viewKey));
                        }),
                        child: const Text('全选前200'),
                      ),
                      TextButton(
                        onPressed: () => setState(_selected.clear),
                        child: const Text('清空'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _selected.isEmpty ? null : () => _batchWatchLater(state),
                        icon: const Icon(Icons.watch_later_outlined, size: 15),
                        label: const Text('稍后再看'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _selected.isEmpty ? null : () => _batchFavorite(state),
                        icon: const Icon(Icons.star_border_rounded, size: 15),
                        label: const Text('收藏'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _selected.isEmpty ? null : () => _batchMarkViewed(state),
                        icon: const Icon(Icons.check_rounded, size: 15),
                        label: const Text('标已看'),
                      ),
                      if (!state.readOnlyMode)
                        FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
                          onPressed: _selected.isEmpty ? null : () => _batchDelete(state),
                          icon: const Icon(Icons.delete_outline_rounded, size: 15),
                          label: const Text('移入回收站'),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),

          Expanded(
            child: items.isEmpty
                ? const Center(
                    child: Text('当前筛选下没有视频', style: TextStyle(color: AppColors.muted)),
                  )
                : GridView.builder(
                    padding: EdgeInsets.all(isWide ? 16 : 12),
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: isWide ? state.desktopCardExtent + 70 : 240,
                      crossAxisSpacing: isWide ? 14 : 10,
                      mainAxisSpacing: isWide ? 14 : 10,
                      // 16:9 widescreen thumbnail + crisp 2-line footer
                      childAspectRatio: 1.32,
                    ),
                    itemCount: items.length,
                    itemBuilder: (ctx, i) {
                      final f = items[i];
                      final rec = state.viewFor(f.viewKey);
                      final sel = _selected.contains(f.viewKey);
                      return _VideoWallCard(
                        file: f,
                        record: rec,
                        multiSelect: _multiSelect,
                        selected: sel,
                        onTap: () {
                          if (_multiSelect) {
                            setState(() {
                              if (sel) {
                                _selected.remove(f.viewKey);
                              } else {
                                _selected.add(f.viewKey);
                              }
                            });
                          } else {
                            final slice = slicePlaybackQueue(items, i);
                            Navigator.of(context).push(
                              VideoPlayerScreen.route(
                                queue: slice.queue,
                                initialIndex: slice.initialIndex,
                              ),
                            );
                          }
                        },
                        onSecondaryTap: (pos) =>
                            _showDesktopContextMenu(context, pos, f, state),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _showDesktopContextMenu(
    BuildContext context,
    Offset globalPos,
    FileEntry f,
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
        const PopupMenuItem(value: 'play', child: Text('播放视频')),
        const PopupMenuItem(value: 'dir', child: Text('打开所属合集')),
        const PopupMenuItem(value: 'reveal', child: Text('在资源管理器中定位')),
        PopupMenuItem(
          value: 'later',
          child: Text(state.isWatchLater(f.viewKey) ? '移出稍后再看' : '加入稍后再看'),
        ),
        PopupMenuItem(
          value: 'fav',
          child: Text(state.isFavoriteFile(f.viewKey) ? '取消收藏' : '收藏视频'),
        ),
        if (!state.readOnlyMode)
          const PopupMenuItem(
            value: 'del',
            child: Text('移入回收站', style: TextStyle(color: AppColors.danger)),
          ),
      ],
    );
    if (chosen == null || !context.mounted) return;
    if (chosen == 'play') {
      Navigator.of(context).push(
        VideoPlayerScreen.route(queue: [f], initialIndex: 0),
      );
    } else if (chosen == 'dir') {
      final cb = widget.onOpenCollection;
      if (cb != null) {
        cb(f.nodeRel);
      } else {
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => CollectionDetailScreen(relPath: f.nodeRel),
          ),
        );
      }
    } else if (chosen == 'reveal') {
      SystemChannel.revealInExplorer(state.resolveLocalPath(f.viewKey));
    } else if (chosen == 'later') {
      state.toggleFavorite('watch_later', f.viewKey);
    } else if (chosen == 'fav') {
      state.toggleFavorite('files', f.viewKey);
    } else if (chosen == 'del') {
      final res = await showDeleteConfirmDialog(
        context,
        title: '删除视频',
        targetName: f.name,
        pathText: f.viewKey,
        sizeBytes: f.size,
      );
      if (res.confirmed) {
        await state.deleteMediaOrDir(f.viewKey, permanent: res.permanent);
      }
    }
  }
}

class _VideoWallCard extends StatefulWidget {
  final FileEntry file;
  final ViewRecord? record;
  final bool multiSelect;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<Offset> onSecondaryTap;

  const _VideoWallCard({
    required this.file,
    required this.record,
    required this.multiSelect,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTap,
  });

  @override
  State<_VideoWallCard> createState() => _VideoWallCardState();
}

class _VideoWallCardState extends State<_VideoWallCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final f = widget.file;
    final rec = widget.record;
    final viewed = rec?.hasViewed == true;
    final sel = widget.selected;
    final showExt = f.ext.toUpperCase() != 'MP4';

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onSecondaryTapDown: (d) {
          if (!Platform.isWindows) return;
          widget.onSecondaryTap(d.globalPosition);
        },
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: _hovered ? AppColors.cardHover : AppColors.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: sel
                    ? AppColors.accent
                    : (_hovered
                        ? AppColors.accent.withValues(alpha: 0.55)
                        : (viewed ? AppColors.viewedBorder : AppColors.border)),
                width: sel ? 2 : 1,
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
                        relPath: f.viewKey,
                        thumbWidth: 480,
                        fallbackIcon: Icons.movie_outlined,
                      ),
                      // Subtle bottom scrim
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: 40,
                        child: IgnorePointer(
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.bottomCenter,
                                end: Alignment.topCenter,
                                colors: [
                                  Colors.black.withValues(alpha: 0.7),
                                  Colors.transparent,
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (Platform.isWindows && !widget.multiSelect)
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
                              f.ext,
                              style: const TextStyle(
                                color: Color(0xFFBFDBFE),
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      if (widget.multiSelect)
                        Positioned(
                          right: 7,
                          top: 7,
                          child: Icon(
                            sel
                                ? Icons.check_circle_rounded
                                : Icons.radio_button_unchecked_rounded,
                            color: sel ? AppColors.accent : Colors.white70,
                            size: 20,
                          ),
                        )
                      else if (viewed)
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
                                color: AppColors.viewedText,
                                fontSize: 9.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        right: 8,
                        bottom: rec?.hasResumeProgress == true ? 7 : 5,
                        child: Text(
                          fmtSize(f.size),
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
                      if (rec?.hasResumeProgress == true)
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
                  padding: const EdgeInsets.fromLTRB(9, 6, 9, 7),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        f.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        baseName(f.nodeRel),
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
