import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../services/system_channel.dart';
import '../services/tray_service.dart';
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

enum _LibraryViewMode { collections, videos, albums }

class DesktopShell extends StatefulWidget {
  const DesktopShell({super.key});

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  // Primary nav: 0=媒体库, 1=历史, 2=收藏; Utility dock: 3=手机互联, 4=设置
  int _navIndex = 0;
  _LibraryViewMode _libraryView = _LibraryViewMode.collections;
  bool _sidebarExpanded = true;
  bool _autoUpdateChecked = false;
  bool _hasPendingUpdate = false;
  bool _treeDefaultExpanded = false;
  final Set<String> _treeExpanded = {};
  final List<String> _detailStack = [];
  final FocusNode _shellFocus = FocusNode();
  StreamSubscription<String>? _traySub;

  @override
  void initState() {
    super.initState();
    _traySub = TrayService.instance?.actions.listen(_handleTrayAction);
    HardwareKeyboard.instance.addHandler(_handleGlobalKey);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _maybeAutoCheckUpdate(),
    );
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleGlobalKey);
    _traySub?.cancel();
    _shellFocus.dispose();
    super.dispose();
  }

  void _ensureDefaultTreeExpanded(CatalogData? catalog) {
    if (_treeDefaultExpanded ||
        catalog == null ||
        catalog.tree.children.isEmpty) {
      return;
    }
    _treeDefaultExpanded = true;
    for (final root in catalog.tree.children) {
      _treeExpanded.add(root.path);
    }
  }

  void _handleTrayAction(String action) {
    if (!mounted) return;
    switch (action) {
      case 'open_lan_host':
        _openTrayTab(3);
        break;
      case 'open_settings':
        _openTrayTab(4);
        break;
      case 'check_update':
        _openTrayTab(4);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          unawaited(checkForUpdateAndPresent(context));
        });
        break;
      case 'show_update':
        final info = TrayService.instance?.pendingUpdate;
        if (info == null) return;
        TrayService.instance?.clearPendingUpdate();
        setState(() => _hasPendingUpdate = false);
        unawaited(showUpdateDialog(context, info));
        break;
    }
  }

  void _openTrayTab(int index) {
    Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() {
      _detailStack.clear();
      _navIndex = index;
    });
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
    setState(() => _hasPendingUpdate = true);
    if (TrayService.isHidden) {
      TrayService.instance?.notifyUpdateAvailable(info);
      return;
    }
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
      _navIndex = 0;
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
      _libraryView = _LibraryViewMode.collections;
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

  bool _isTypingInTextField() {
    final focus = FocusManager.instance.primaryFocus;
    final ctx = focus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText ||
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  bool _handleGlobalKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;

    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final alt = HardwareKeyboard.instance.isAltPressed;

    // App-wide Boss Key: Ctrl+Shift+H works on EVERY route (including active
    // fullscreen video playback, image viewer, and search).
    if (ctrl && shift && event.logicalKey == LogicalKeyboardKey.keyH) {
      final state = context.read<AppState>();
      if (state.hasActivePlayback && state.playbackPlaying) {
        state.toggleActivePlayback();
      }
      state.setBlurCovers(true);
      unawaited(SystemChannel.setFullscreen(false).then((_) {
        return SystemChannel.hideToTray();
      }));
      return true;
    }

    final route = ModalRoute.of(context);
    if (route == null || !route.isCurrent) return false;

    if (ctrl && event.logicalKey == LogicalKeyboardKey.keyF) {
      _openSearch();
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.f5) {
      context.read<AppState>().rescanLibrary();
      return true;
    }
    // Single-key privacy blur toggle when not typing
    if (!ctrl &&
        !alt &&
        !shift &&
        event.logicalKey == LogicalKeyboardKey.keyB &&
        !_isTypingInTextField()) {
      context.read<AppState>().toggleBlurCovers();
      return true;
    }
    if (_detailStack.isNotEmpty &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            (alt && event.logicalKey == LogicalKeyboardKey.arrowLeft))) {
      _popDetail();
      return true;
    }
    return false;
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
    _ensureDefaultTreeExpanded(state.catalog);
    final stats = state.catalog?.stats;
    final showLibraryBar = _navIndex == 0 && _detailStack.isEmpty;
    final showSortButton =
        showLibraryBar && _libraryView == _LibraryViewMode.collections;
    final showDensityButton = showLibraryBar || _detailStack.isNotEmpty;

    return Focus(
      focusNode: _shellFocus,
      autofocus: true,
      child: Scaffold(
        body: Row(
          children: [
            // Persistent Left Sidebar (3 primary + directory tree + 2 utility dock)
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              width: _sidebarExpanded ? 244 : 68,
              clipBehavior: Clip.hardEdge,
              decoration: const BoxDecoration(
                color: AppColors.panel,
                border: Border(right: BorderSide(color: AppColors.border)),
              ),
              child: OverflowBox(
                alignment: Alignment.topLeft,
                minWidth: _sidebarExpanded ? 244 : 68,
                maxWidth: _sidebarExpanded ? 244 : 68,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Minimal Brand Header
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 14, 12, 12),
                      child: Row(
                        children: [
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  AppColors.accent.withValues(alpha: 0.25),
                                  AppColors.green.withValues(alpha: 0.16),
                                ],
                              ),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: AppColors.accent.withValues(alpha: 0.45),
                              ),
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: AppColors.green,
                              size: 21,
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
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                      letterSpacing: 0.1,
                                    ),
                                  ),
                                  Text(
                                    stats != null
                                        ? '${stats.cols} 合集 · ${stats.sizeStr}'
                                        : '私有影音库',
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
                        ],
                      ),
                    ),

                    // Primary 3 destinations
                    _navItem(0, Icons.video_library_rounded, '媒体库'),
                    _navItem(1, Icons.history_rounded, '历史'),
                    _navItem(2, Icons.star_rounded, '收藏'),

                    if (_sidebarExpanded && state.catalog != null) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Divider(),
                      ),
                      Builder(
                        builder: (_) {
                          final activeTreePath = _detailStack.isNotEmpty
                              ? _detailStack.last
                              : state.activeBranchFilter;
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(14, 0, 12, 4),
                            child: Row(
                              children: [
                                const Text(
                                  '目录导航',
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 0.3,
                                  ),
                                ),
                                const Spacer(),
                                if (activeTreePath.isNotEmpty)
                                  InkWell(
                                    borderRadius: BorderRadius.circular(4),
                                    onTap: () => _openBranch(''),
                                    child: const Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 1,
                                      ),
                                      child: Text(
                                        '全部',
                                        style: TextStyle(
                                          color: AppColors.accent,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.symmetric(vertical: 2),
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

                    // Bottom utility dock: LAN Host + Settings + Collapse
                    const Divider(),
                    const SizedBox(height: 4),
                    _navItem(
                      3,
                      Icons.devices_rounded,
                      '手机互联',
                      statusDot: state.isLanServerRunning
                          ? AppColors.green
                          : AppColors.muted,
                      trailingBadge: state.pairedDevices.isNotEmpty
                          ? '${state.pairedDevices.length}'
                          : null,
                    ),
                    _navItem(
                      4,
                      Icons.tune_rounded,
                      '设置',
                      statusDot: _hasPendingUpdate ? AppColors.green : null,
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 6),
                      child: Row(
                        mainAxisAlignment: _sidebarExpanded
                            ? MainAxisAlignment.end
                            : MainAxisAlignment.center,
                        children: [
                          IconButton(
                            tooltip: _sidebarExpanded ? '收起侧边栏' : '展开侧边栏',
                            iconSize: 19,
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
                        ],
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
                  // Unified Minimal Top Bar (52px)
                  Container(
                    height: 52,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    decoration: const BoxDecoration(
                      color: AppColors.bg,
                      border: Border(
                        bottom: BorderSide(color: AppColors.border),
                      ),
                    ),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final compact = constraints.maxWidth < 860;
                        final narrow = constraints.maxWidth < 640;
                        final searchWidth = compact ? 164.0 : 220.0;
                        final title = switch (_navIndex) {
                          0 => '媒体库',
                          1 => '历史与发现',
                          2 => '收藏与片单',
                          3 => '手机互联',
                          _ => '设置',
                        };

                        return Row(
                          children: [
                            if (showLibraryBar)
                              _buildLibrarySegmentedSwitch()
                            else
                              Expanded(
                                child: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: -0.1,
                                  ),
                                ),
                              ),
                            if (showLibraryBar) const Spacer(),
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
                              InkWell(
                                borderRadius: BorderRadius.circular(8),
                                onTap: _openSearch,
                                child: Container(
                                  width: searchWidth,
                                  height: 32,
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
                                        size: 15,
                                        color: AppColors.muted,
                                      ),
                                      SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '搜索…',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: AppColors.muted,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        'Ctrl+F',
                                        style: TextStyle(
                                          color: AppColors.muted,
                                          fontSize: 10.5,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                            if (showSortButton)
                              PopupMenuButton<String>(
                                tooltip: '合集排序',
                                icon: const Icon(
                                  Icons.sort_rounded,
                                  size: 19,
                                  color: AppColors.muted,
                                ),
                                onSelected: state.setSortMode,
                                itemBuilder: (_) => [
                                  _sortItem('size', '按体积（大→小）', state.sortMode),
                                  _sortItem('vids', '按视频数（多→少）', state.sortMode),
                                  _sortItem('imgs', '按图片数（多→少）', state.sortMode),
                                  _sortItem('kids', '按子合集数（多→少）', state.sortMode),
                                  _sortItem('name', '按名称（A→Z）', state.sortMode),
                                ],
                              ),
                            if (showDensityButton)
                              PopupMenuButton<double>(
                                tooltip: '卡片密度',
                                icon: const Icon(
                                  Icons.grid_view_rounded,
                                  size: 19,
                                  color: AppColors.muted,
                                ),
                                onSelected: state.setDesktopCardExtent,
                                itemBuilder: (_) => [
                                  _densityItem(185, '紧凑网格', state.desktopCardExtent),
                                  _densityItem(235, '标准网格', state.desktopCardExtent),
                                  _densityItem(300, '大图网格', state.desktopCardExtent),
                                ],
                              ),
                            IconButton(
                              tooltip: state.blurCovers
                                  ? '封面模糊已开启 (B)'
                                  : '封面模糊已关闭 (B)',
                              icon: Icon(
                                state.blurCovers
                                    ? Icons.visibility_off_rounded
                                    : Icons.visibility_rounded,
                                color: state.blurCovers
                                    ? AppColors.green
                                    : AppColors.muted,
                                size: 19,
                              ),
                              onPressed: state.toggleBlurCovers,
                            ),
                            IconButton(
                              tooltip: '重新扫描媒体库 (F5)',
                              icon: state.isScanning
                                  ? const SizedBox(
                                      width: 15,
                                      height: 15,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(
                                      Icons.sync_rounded,
                                      size: 19,
                                      color: AppColors.muted,
                                    ),
                              onPressed: state.isScanning
                                  ? null
                                  : () => state.rescanLibrary(),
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
                              _buildLibrarySurface(state),
                              HistoryTab(
                                desktopMode: true,
                                onOpenCollection: (p) => _openCollection(p),
                              ),
                              FavoritesTab(
                                desktopMode: true,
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

  Widget _buildLibrarySegmentedSwitch() {
    return Container(
      height: 32,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: AppColors.panel,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _segmentBtn(_LibraryViewMode.collections, '合集'),
          _segmentBtn(_LibraryViewMode.videos, '全部视频'),
          _segmentBtn(_LibraryViewMode.albums, '图集'),
        ],
      ),
    );
  }

  Widget _segmentBtn(_LibraryViewMode mode, String label) {
    final active = _libraryView == mode;
    return InkWell(
      borderRadius: BorderRadius.circular(7),
      onTap: () => setState(() => _libraryView = mode),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active ? AppColors.cardHover : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          border: active
              ? Border.all(color: AppColors.borderBright, width: 0.8)
              : null,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? AppColors.text : AppColors.muted,
          ),
        ),
      ),
    );
  }

  Widget _buildLibrarySurface(AppState state) {
    return IndexedStack(
      index: _libraryView.index,
      children: [
        LibraryTab(
          onOpenDrawer: () =>
              setState(() => _sidebarExpanded = !_sidebarExpanded),
          desktopMode: true,
          onOpenCollection: (p) => _openCollection(p),
        ),
        AllVideosTab(
          desktopMode: true,
          onOpenCollection: (p) => _openCollection(p),
        ),
        _buildAlbumsView(state),
      ],
    );
  }

  PopupMenuItem<String> _sortItem(String val, String label, String current) {
    final selected = val == current;
    return PopupMenuItem(
      value: val,
      child: Row(
        children: [
          Icon(
            selected ? Icons.check_rounded : Icons.circle_outlined,
            size: 16,
            color: selected ? AppColors.accent : Colors.transparent,
          ),
          const SizedBox(width: 8),
          Text(label),
        ],
      ),
    );
  }

  PopupMenuItem<double> _densityItem(
    double val,
    String label,
    double current,
  ) {
    final selected = (val - current).abs() < 20;
    return PopupMenuItem(
      value: val,
      child: Row(
        children: [
          Icon(
            selected ? Icons.check_rounded : Icons.circle_outlined,
            size: 16,
            color: selected ? AppColors.accent : Colors.transparent,
          ),
          const SizedBox(width: 8),
          Text(label),
        ],
      ),
    );
  }

  Widget _navItem(
    int idx,
    IconData icon,
    String label, {
    Color? statusDot,
    String? trailingBadge,
  }) {
    final active = _detailStack.isEmpty && _navIndex == idx;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1.5),
      decoration: BoxDecoration(
        color: active
            ? AppColors.accent.withValues(alpha: 0.14)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(9),
        onTap: () => setState(() {
          _detailStack.clear();
          _navIndex = idx;
        }),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: _sidebarExpanded ? 11 : 0,
            vertical: 7.5,
          ),
          child: Row(
            mainAxisAlignment: _sidebarExpanded
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    icon,
                    size: 19,
                    color: active ? AppColors.accent : AppColors.muted,
                  ),
                  if (statusDot != null && !_sidebarExpanded)
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: statusDot,
                          border: Border.all(
                            color: AppColors.panel,
                            width: 1.2,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (_sidebarExpanded) ...[
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      color: active ? AppColors.text : AppColors.muted,
                    ),
                  ),
                ),
                if (statusDot != null)
                  Container(
                    width: 7,
                    height: 7,
                    margin: const EdgeInsets.only(right: 4),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: statusDot,
                    ),
                  ),
                if (trailingBadge != null)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.card,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: Text(
                      trailingBadge,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 10.5,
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
                  ? AppColors.accent.withValues(alpha: 0.14)
                  : Colors.transparent,
              border: Border(
                left: BorderSide(
                  color: active ? AppColors.accent : Colors.transparent,
                  width: 2.5,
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
                      padding: const EdgeInsets.all(3),
                      child: Icon(
                        open
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.keyboard_arrow_right_rounded,
                        size: 15,
                        color: AppColors.muted,
                      ),
                    ),
                  )
                else
                  const SizedBox(width: 21),
                const SizedBox(width: 2),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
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
                      fontSize: 11,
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
      padding: const EdgeInsets.all(16),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: state.desktopCardExtent,
        crossAxisSpacing: 14,
        mainAxisSpacing: 14,
        childAspectRatio: 0.74,
      ),
      itemCount: albums.length,
      itemBuilder: (ctx, i) {
        final col = albums[i];
        return _HoverAlbumCard(
          col: col,
          onTap: () => _openCollection(col.relPath),
        );
      },
    );
  }
}

class _HoverAlbumCard extends StatefulWidget {
  final CollectionNode col;
  final VoidCallback onTap;

  const _HoverAlbumCard({required this.col, required this.onTap});

  @override
  State<_HoverAlbumCard> createState() => _HoverAlbumCardState();
}

class _HoverAlbumCardState extends State<_HoverAlbumCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final col = widget.col;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: widget.onTap,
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
                      relPath: col.coverRelPath,
                      thumbWidth: 480,
                      fallbackIcon: Icons.photo_library_outlined,
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 44,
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
                    Positioned(
                      right: 8,
                      bottom: 6,
                      child: Text(
                        '${col.imgs} 张',
                        style: const TextStyle(
                          color: AppColors.green,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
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
                      col.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${col.groupLabel} · ${col.sizeStr}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.muted,
                        fontSize: 11.5,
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
}
