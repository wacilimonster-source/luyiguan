import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../services/update_service.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/blur_cover_image.dart';
import '../widgets/update_dialog.dart';
import 'all_videos_tab.dart';
import 'collection_detail_screen.dart';
import 'favorites_tab.dart';
import 'history_tab.dart';
import 'lan_host_tab.dart';
import 'library_tab.dart';
import 'search_screen.dart';
import 'settings_tab.dart';

class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  int _navIndex = 0; // 0:Library, 1:AllVideos, 2:Albums, 3:History, 4:Favorites, 5:LanHost, 6:Settings
  bool _sidebarExpanded = true;
  bool _autoUpdateChecked = false;
  final Set<String> _treeExpanded = {'01_JAV番号', '02_国产合集', '03_图片写真'};
  final List<String> _detailStack = [];
  final FocusNode _shellFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _maybeAutoCheckUpdate(),
    );
  }

  @override
  void dispose() {
    _shellFocus.dispose();
    super.dispose();
  }

  Future<void> _maybeAutoCheckUpdate() async {
    if (_autoUpdateChecked || !mounted) return;
    _autoUpdateChecked = true;
    final due = await UpdateService.shouldRunAutoCheck();
    if (!due || !mounted) return;
    final info = await UpdateService.checkForUpdate(api: null);
    if (!mounted || info == null || !info.hasUpdate) return;
    final ignored = await UpdateService.isVersionIgnored(info.latestVersion);
    if (ignored || !mounted) return;
    await showUpdateDialog(context, info);
  }

  void _expandAncestors(String path) {
    if (path.isEmpty) return;
    final parts = path.split('/').where((s) => s.isNotEmpty).toList();
    var acc = '';
    for (var i = 0; i < parts.length - 1; i++) {
      acc = acc.isEmpty ? parts[i] : '$acc/${parts[i]}';
      _treeExpanded.add(acc);
    }
  }

  void _openCollection(String relPath, {bool replaceStack = false}) {
    if (relPath.isEmpty) {
      _openBranch('');
      return;
    }
    setState(() {
      _expandAncestors(relPath);
      if (replaceStack) {
        _detailStack
          ..clear()
          ..add(relPath);
      } else if (_detailStack.isEmpty || _detailStack.last != relPath) {
        _detailStack.add(relPath);
      }
    });
  }

  void _openBranch(String branchPath) {
    context.read<AppState>().setBranchFilter(branchPath);
    setState(() {
      _detailStack.clear();
      _navIndex = 0;
      if (branchPath.isNotEmpty) {
        _expandAncestors(branchPath);
        _treeExpanded.add(branchPath);
      }
    });
  }

  void _popDetail() {
    if (_detailStack.isEmpty) return;
    setState(() => _detailStack.removeLast());
  }

  void _openSearch() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (searchCtx) => SearchScreen(
          onOpenCollection: (rel) {
            Navigator.of(searchCtx).pop();
            _openCollection(rel);
          },
        ),
      ),
    );
  }

  KeyEventResult _handleShortcut(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;
    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyF) {
      _openSearch();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.f5) {
      context.read<AppState>().rescanLibrary();
      return KeyEventResult.handled;
    }
    if (_detailStack.isNotEmpty &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            (alt && event.logicalKey == LogicalKeyboardKey.arrowLeft))) {
      _popDetail();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _onTreeNodeTap(TreeNode node) {
    final state = context.read<AppState>();
    if (state.catalog?.nodeIndex.containsKey(node.path) == true) {
      if (node.children.isNotEmpty) {
        _treeExpanded.add(node.path);
      }
      _openCollection(node.path, replaceStack: true);
    } else {
      _openBranch(node.path);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final stats = state.catalog?.stats;

    return Focus(
      focusNode: _shellFocus,
      onKeyEvent: _handleShortcut,
      child: Scaffold(
        body: Row(
          children: [
            // Persistent Left Sidebar
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: _sidebarExpanded ? 256 : 72,
              clipBehavior: Clip.hardEdge,
              decoration: const BoxDecoration(
                color: AppColors.panel,
                border: Border(right: BorderSide(color: AppColors.border)),
              ),
              // Keep the inner layout at its destination width while the
              // outer shell animates. Otherwise expanding from 72 to 256
              // briefly squeezes labels into 3-30px and triggers RenderFlex
              // overflows during the 180ms transition.
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: _sidebarExpanded ? 256 : 72,
                maxWidth: _sidebarExpanded ? 256 : 72,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Brand Header
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 14, 10, 12),
                      child: Row(
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: AppColors.card,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppColors.accent.withValues(alpha: 0.6),
                              ),
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: AppColors.green,
                              size: 22,
                            ),
                          ),
                          if (_sidebarExpanded) ...[
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    'AV Pocket',
                                    style: TextStyle(
                                      fontSize: 15.5,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.1,
                                    ),
                                  ),
                                  Row(
                                    children: [
                                      Container(
                                        width: 7,
                                        height: 7,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: state.isLanServerRunning
                                              ? AppColors.green
                                              : AppColors.muted,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        state.isLanServerRunning
                                            ? 'LAN :${state.lanPort}'
                                            : 'LAN 已停',
                                        style: const TextStyle(
                                          color: AppColors.muted,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const Divider(),

                    // Navigation items
                    _navItem(0, Icons.video_library_rounded, '媒体库合集'),
                    _navItem(1, Icons.movie_filter_rounded, '全部视频'),
                    _navItem(2, Icons.photo_library_rounded, '图集相册'),
                    _navItem(3, Icons.history_rounded, '历史与发现'),
                    _navItem(4, Icons.star_rounded, '收藏与片单'),
                    _navItem(5, Icons.qr_code_2_rounded, '手机互联'),
                    _navItem(6, Icons.settings_rounded, '设置与更新'),

                    if (_sidebarExpanded && state.catalog != null) ...[
                      const Divider(),
                      Builder(
                        builder: (_) {
                          final activeTreePath = _detailStack.isNotEmpty
                              ? _detailStack.last
                              : state.activeBranchFilter;
                          return Column(
                            children: [
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  8,
                                  10,
                                  4,
                                ),
                                child: Row(
                                  children: [
                                    const Text(
                                      '目录导航',
                                      style: TextStyle(
                                        color: AppColors.muted,
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    const Spacer(),
                                    if (activeTreePath.isNotEmpty)
                                      InkWell(
                                        onTap: () => _openBranch(''),
                                        child: const Text(
                                          '全部',
                                          style: TextStyle(
                                            color: AppColors.accent,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          children: state.catalog!.tree.children
                              .map(
                                (n) => _buildTreeRow(
                                  n,
                                  0,
                                  _detailStack.isNotEmpty
                                      ? _detailStack.last
                                      : state.activeBranchFilter,
                                ),
                              )
                              .toList(),
                        ),
                      ),
                    ] else
                      const Spacer(),

                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: IconButton(
                        tooltip: _sidebarExpanded ? '收起侧边栏' : '展开侧边栏',
                        icon: Icon(
                          _sidebarExpanded
                              ? Icons.chevron_left_rounded
                              : Icons.chevron_right_rounded,
                          color: AppColors.muted,
                        ),
                        onPressed: () => setState(
                          () => _sidebarExpanded = !_sidebarExpanded,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Main Content Area
            Expanded(
              child: Column(
                children: [
                  // Unified Desktop Top Bar
                  Container(
                    height: 54,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: const BoxDecoration(
                      color: AppColors.bg,
                      border: Border(
                        bottom: BorderSide(color: AppColors.border),
                      ),
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        // The default 1360x860 Windows window is only ~1088
                        // logical pixels wide at 125% DPI. Keep every toolbar
                        // action reachable there instead of letting the fixed
                        // 240px search field push the buttons off-screen.
                        final compact = constraints.maxWidth < 940;
                        final narrow = constraints.maxWidth < 720;
                        final searchWidth = compact ? 184.0 : 240.0;
                        final title = switch (_navIndex) {
                          0 => '媒体库合集',
                          1 => '全部视频',
                          2 => '图集相册',
                          3 => '历史与发现',
                          4 => '收藏与片单',
                          5 => '手机互联 & 局域网服务',
                          _ => '设置与更新',
                        };
                        return Row(
                          children: [
                            Expanded(
                              child: Row(
                                children: [
                                  if (narrow)
                                    Flexible(
                                      child: Text(
                                        title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 0.2,
                                        ),
                                      ),
                                    )
                                  else
                                    Text(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 0.2,
                                      ),
                                    ),
                                  if (stats != null && !narrow) ...[
                                    SizedBox(width: compact ? 10 : 14),
                                    Flexible(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: AppColors.panel,
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          border: Border.all(
                                            color: AppColors.border,
                                          ),
                                        ),
                                        child: Text(
                                          '${stats.cols} 合集 · ${stats.vids} 视频 · ${stats.imgs} 图片 · ${stats.sizeStr}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: AppColors.muted,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            SizedBox(width: compact ? 8 : 16),
                            if (narrow)
                              IconButton(
                                tooltip: '全局秒搜 (Ctrl+F)',
                                icon: const Icon(
                                  Icons.search_rounded,
                                  size: 20,
                                ),
                                onPressed: _openSearch,
                              )
                            else ...[
                              // Search button (Ctrl+F)
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: _openSearch,
                                child: Container(
                                  width: searchWidth,
                                  height: 34,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.panel,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: AppColors.border),
                                  ),
                                  child: const Row(
                                    children: [
                                      Icon(
                                        Icons.search_rounded,
                                        size: 16,
                                        color: AppColors.muted,
                                      ),
                                      SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '全局秒搜 (Ctrl+F)',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: AppColors.muted,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            IconButton(
                              tooltip: '重新扫描媒体库 (F5)',
                              icon: state.isScanning
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.sync_rounded, size: 20),
                              onPressed: state.isScanning
                                  ? null
                                  : () => state.rescanLibrary(),
                            ),
                            IconButton(
                              tooltip: state.blurCovers
                                  ? '封面模糊已开启（悬停可预览）'
                                  : '封面模糊已关闭',
                              icon: Icon(
                                state.blurCovers
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded,
                                color: state.blurCovers
                                    ? AppColors.green
                                    : AppColors.muted,
                                size: 20,
                              ),
                              onPressed: state.toggleBlurCovers,
                            ),
                            PopupMenuButton<double>(
                              tooltip: '卡片密度',
                              icon: const Icon(
                                Icons.grid_view_rounded,
                                size: 20,
                              ),
                              onSelected: state.setDesktopCardExtent,
                              itemBuilder: (_) => const [
                                PopupMenuItem(value: 185, child: Text('紧凑网格')),
                                PopupMenuItem(value: 235, child: Text('标准网格')),
                                PopupMenuItem(value: 300, child: Text('大图网格')),
                              ],
                            ),
                          ],
                        );
                      },
                    ),
                  ),

                  // Active View (collection detail stays embedded so left tree never hides)
                  Expanded(
                    child: _detailStack.isNotEmpty
                        ? CollectionDetailScreen(
                            relPath: _detailStack.last,
                            embeddedInDesktop: true,
                            onBack: _popDetail,
                            onOpenCollection: (p) => _openCollection(p),
                            onNavigateBranch: _openBranch,
                            onRenamed: (newRel) {
                              setState(() {
                                if (_detailStack.isNotEmpty) {
                                  _detailStack[_detailStack.length - 1] =
                                      newRel;
                                }
                                _expandAncestors(newRel);
                              });
                            },
                          )
                        : IndexedStack(
                            index: _navIndex,
                            children: [
                              LibraryTab(
                                onOpenDrawer: () => setState(
                                  () => _sidebarExpanded = !_sidebarExpanded,
                                ),
                                desktopMode: true,
                                onOpenCollection: (p) => _openCollection(p),
                              ),
                              AllVideosTab(
                                onOpenCollection: (p) => _openCollection(p),
                              ),
                              _buildAlbumsView(state),
                              HistoryTab(
                                onOpenCollection: (p) => _openCollection(p),
                              ),
                              FavoritesTab(
                                onOpenCollection: (p) => _openCollection(p),
                              ),
                              const LanHostTab(),
                              const SettingsTab(),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _navItem(int idx, IconData icon, String label) {
    final active = _detailStack.isEmpty && _navIndex == idx;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
      decoration: BoxDecoration(
        color: active
            ? AppColors.accent.withValues(alpha: 0.16)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        border: active
            ? Border.all(color: AppColors.accent.withValues(alpha: 0.4))
            : null,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => setState(() {
          _detailStack.clear();
          _navIndex = idx;
        }),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: _sidebarExpanded ? 12 : 0,
            vertical: 7,
          ),
          child: Row(
            mainAxisAlignment: _sidebarExpanded
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 20,
                color: active ? AppColors.accent : AppColors.muted,
              ),
              if (_sidebarExpanded) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? AppColors.text : AppColors.muted,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTreeRow(TreeNode node, int depth, String activePath) {
    final hasKids = node.children.isNotEmpty;
    final open = _treeExpanded.contains(node.path);
    final active = activePath == node.path;
    final count = node.ncol > 0 ? node.ncol : node.nchild;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: () => _onTreeNodeTap(node),
          child: Container(
            padding: EdgeInsets.fromLTRB(
              6.0 + depth.clamp(0, 4) * 12.0,
              4,
              10,
              4,
            ),
            decoration: BoxDecoration(
              color: active
                  ? AppColors.accent.withValues(alpha: 0.16)
                  : Colors.transparent,
              border: Border(
                left: BorderSide(
                  color: active ? AppColors.accent : Colors.transparent,
                  width: 3,
                ),
              ),
            ),
            child: Row(
              children: [
                if (hasKids)
                  InkWell(
                    borderRadius: BorderRadius.circular(4),
                    onTap: () {
                      setState(() {
                        if (open) {
                          _treeExpanded.remove(node.path);
                        } else {
                          _treeExpanded.add(node.path);
                        }
                      });
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        open
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_right_rounded,
                        size: 16,
                        color: AppColors.muted,
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 24),
                const SizedBox(width: 2),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: active || depth == 0
                          ? FontWeight.w500
                          : FontWeight.w400,
                      color: active ? AppColors.accent : AppColors.text,
                    ),
                  ),
                ),
                if (count > 0)
                  Text(
                    '$count',
                    style: const TextStyle(
                      color: AppColors.muted,
                      fontSize: 11.5,
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (hasKids && open)
          for (final k in node.children)
            _buildTreeRow(k, depth + 1, activePath),
      ],
    );
  }

  Widget _buildAlbumsView(AppState state) {
    final albums = state.getAllImageCollections();
    if (albums.isEmpty) {
      return const Center(
        child: Text('暂无包含图片或图集的合集', style: TextStyle(color: AppColors.muted)),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.all(14),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: state.desktopCardExtent,
        crossAxisSpacing: 12,
        mainAxisSpacing: 12,
        childAspectRatio: 0.74,
      ),
      itemCount: albums.length,
      itemBuilder: (ctx, i) {
        final col = albums[i];
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _openCollection(col.relPath),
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
                        relPath: col.coverRelPath,
                        thumbWidth: 480,
                        fallbackIcon: Icons.photo_library_outlined,
                      ),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.72),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            '图 ${col.imgs}${col.galleryImages.isNotEmpty ? " · 预览${col.galleryImages.length}" : ""}',
                            style: const TextStyle(
                              color: AppColors.green,
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(9),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        col.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${col.groupLabel} · ${col.sizeStr}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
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
        );
      },
    );
  }
}
