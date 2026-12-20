import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/update_service.dart';
import '../state/app_state.dart';
import '../widgets/directory_tree_drawer.dart';
import '../widgets/update_dialog.dart';
import 'collection_detail_screen.dart';
import 'favorites_tab.dart';
import 'history_tab.dart';
import 'library_tab.dart';
import 'settings_tab.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  int _tabIndex = 0;
  bool _autoUpdateChecked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeAutoCheckUpdate());
  }

  Future<void> _maybeAutoCheckUpdate() async {
    if (_autoUpdateChecked || !mounted) return;
    _autoUpdateChecked = true;
    final due = await UpdateService.shouldRunAutoCheck();
    if (!due || !mounted) return;
    final api = context.read<AppState>().api;
    final info = await UpdateService.checkForUpdate(api: api);
    if (!mounted || info == null || !info.hasUpdate) return;
    final ignored = await UpdateService.isVersionIgnored(info.latestVersion);
    if (ignored || !mounted) return;
    await showUpdateDialog(context, info);
  }

  void _onSelectDrawerPath(String path) {
    final state = context.read<AppState>();
    if (path.isEmpty) {
      state.setBranchFilter('');
      setState(() => _tabIndex = 0);
      return;
    }
    if (state.catalog?.nodeIndex.containsKey(path) == true) {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => CollectionDetailScreen(relPath: path),
        ),
      );
    } else {
      state.setBranchFilter(path);
      setState(() => _tabIndex = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();

    return Scaffold(
      key: _scaffoldKey,
      drawer: DirectoryTreeDrawer(
        currentPath: state.activeBranchFilter,
        onSelectPath: _onSelectDrawerPath,
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          LibraryTab(onOpenDrawer: () => _scaffoldKey.currentState?.openDrawer()),
          const HistoryTab(),
          const FavoritesTab(),
          const SettingsTab(),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _tabIndex,
        onTap: (i) => setState(() => _tabIndex = i),
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.video_library_outlined),
            activeIcon: Icon(Icons.video_library_rounded),
            label: '媒体库',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.history_rounded),
            label: '历史',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.star_border_rounded),
            activeIcon: Icon(Icons.star_rounded),
            label: '收藏',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.settings_outlined),
            activeIcon: Icon(Icons.settings_rounded),
            label: '设置',
          ),
        ],
      ),
    );
  }
}
