import 'dart:io';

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

class AllVideosTab extends StatefulWidget {
  final String externalQuery;
  final ValueChanged<String>? onOpenCollection;
  const AllVideosTab({super.key, this.externalQuery = '', this.onOpenCollection});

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
    for (final k in _selected) {
      await state.toggleFavorite('watch_later', k, action: 'add');
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已加入稍后再看：${_selected.length} 个视频')),
    );
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
  }

  Future<void> _batchFavorite(AppState state) async {
    for (final k in _selected) {
      await state.toggleFavorite('files', k, action: 'add');
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已收藏：${_selected.length} 个视频')),
    );
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
  }

  Future<void> _batchMarkViewed(AppState state) async {
    for (final k in _selected) {
      await state.markViewed(k);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已标记为已看：${_selected.length} 个视频')),
    );
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
  }

  Future<void> _batchDelete(AppState state) async {
    if (_selected.isEmpty) return;
    final res = await showDeleteConfirmDialog(
      context,
      title: '批量删除视频',
      targetName: '已选中 ${_selected.length} 个视频',
      pathText: _selected.take(5).join('\n') + (_selected.length > 5 ? '\n…' : ''),
    );
    if (!res.confirmed || !mounted) return;
    var ok = 0;
    for (final k in List<String>.from(_selected)) {
      try {
        await state.api?.deletePath(k, permanent: res.permanent);
        ok++;
      } catch (_) {}
    }
    await state.refreshAll(forceCatalog: true);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已完成删除：$ok / ${_selected.length}')),
    );
    setState(() {
      _selected.clear();
      _multiSelect = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = _filterAndSort(state);
    final isWide = MediaQuery.of(context).size.width >= 760;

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
          // Filter toolbar
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 8),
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
                      Text(
                        '共 ${items.length} 个视频',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 240,
                        height: 36,
                        child: TextField(
                          decoration: const InputDecoration(
                            prefixIcon: Icon(Icons.search_rounded, size: 16),
                            hintText: '筛选视频…',
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          ),
                          onChanged: (v) => setState(() => _query = v),
                        ),
                      ),
                      const Spacer(),
                    ],
                    DropdownButton<String>(
                      value: _sortMode,
                      underline: const SizedBox.shrink(),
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
                      onPressed: () => setState(() {
                        _multiSelect = !_multiSelect;
                        if (!_multiSelect) _selected.clear();
                      }),
                      icon: Icon(
                        _multiSelect ? Icons.close_rounded : Icons.checklist_rounded,
                        size: 16,
                      ),
                      label: Text(_multiSelect ? '取消多选' : '批量管理'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    for (final fmt in const ['ALL', 'MP4', 'AVI', 'MOV', 'MKV', 'OTHER'])
                      ChoiceChip(
                        label: Text(
                          fmt == 'ALL' ? '全部格式' : (fmt == 'OTHER' ? '其他' : fmt),
                          style: const TextStyle(fontSize: 11.5),
                        ),
                        selected: _fmtFilter == fmt,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) => setState(() => _fmtFilter = fmt),
                      ),
                    const SizedBox(width: 10),
                    for (final st in _VideoStatusFilter.values)
                      ChoiceChip(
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
                  ],
                ),
                if (_multiSelect) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '已选 ${_selected.length} 项',
                        style: const TextStyle(color: AppColors.accent, fontWeight: FontWeight.w600),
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
                        icon: const Icon(Icons.watch_later_outlined, size: 16),
                        label: const Text('稍后再看'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _selected.isEmpty ? null : () => _batchFavorite(state),
                        icon: const Icon(Icons.star_border_rounded, size: 16),
                        label: const Text('收藏'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _selected.isEmpty ? null : () => _batchMarkViewed(state),
                        icon: const Icon(Icons.check_rounded, size: 16),
                        label: const Text('标已看'),
                      ),
                      if (!state.readOnlyMode)
                        FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
                          onPressed: _selected.isEmpty ? null : () => _batchDelete(state),
                          icon: const Icon(Icons.delete_outline_rounded, size: 16),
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
                    padding: const EdgeInsets.all(12),
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: isWide ? state.desktopCardExtent + 40 : 220,
                      crossAxisSpacing: 10,
                      mainAxisSpacing: 10,
                      childAspectRatio: 1.15,
                    ),
                    itemCount: items.length,
                    itemBuilder: (ctx, i) {
                      final f = items[i];
                      final rec = state.viewFor(f.viewKey);
                      final viewed = rec?.hasViewed == true;
                      final sel = _selected.contains(f.viewKey);
                      return GestureDetector(
                        onSecondaryTapDown: (d) {
                          if (!Platform.isWindows) return;
                          _showDesktopContextMenu(context, d.globalPosition, f, items, state);
                        },
                        child: InkWell(
                          borderRadius: BorderRadius.circular(10),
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
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => VideoPlayerScreen(
                                    queue: items.length > 200 ? items.sublist(0, 200) : items,
                                    initialIndex: i < 200 ? i : 0,
                                  ),
                                ),
                              );
                            }
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              color: AppColors.card,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: sel
                                    ? AppColors.accent
                                    : (viewed ? AppColors.viewedBorder : AppColors.border),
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
                                      Positioned(
                                        left: 6,
                                        top: 6,
                                        child: _badge(f.ext, color: const Color(0xFFBFDBFE)),
                                      ),
                                      Positioned(
                                        right: 6,
                                        top: 6,
                                        child: _multiSelect
                                            ? Icon(
                                                sel ? Icons.check_circle : Icons.radio_button_unchecked,
                                                color: sel ? AppColors.accent : Colors.white70,
                                                size: 20,
                                              )
                                            : _badge(
                                                viewed ? '✓ 已看' : '未看',
                                                color: viewed ? AppColors.viewedText : Colors.white70,
                                              ),
                                      ),
                                      Positioned(
                                        right: 6,
                                        bottom: 6,
                                        child: _badge(fmtSize(f.size)),
                                      ),
                                      if (rec?.hasResumeProgress == true)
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
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(8, 6, 8, 7),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        f.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        baseName(f.nodeRel),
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
    List<FileEntry> contextList,
    AppState state,
  ) async {
    final chosen = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(globalPos.dx, globalPos.dy, globalPos.dx, globalPos.dy),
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
      final idx = contextList.indexWhere((x) => x.viewKey == f.viewKey);
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => VideoPlayerScreen(queue: [f], initialIndex: idx >= 0 ? 0 : 0),
        ),
      );
    } else if (chosen == 'dir') {
      final cb = widget.onOpenCollection;
      if (cb != null) {
        cb(f.nodeRel);
      } else {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => CollectionDetailScreen(relPath: f.nodeRel)),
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

  Widget _badge(String text, {Color color = Colors.white}) {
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
