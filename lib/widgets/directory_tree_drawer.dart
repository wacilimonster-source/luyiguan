import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/catalog_models.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';

class DirectoryTreeDrawer extends StatefulWidget {
  final String currentPath;
  final ValueChanged<String> onSelectPath;

  const DirectoryTreeDrawer({
    super.key,
    required this.currentPath,
    required this.onSelectPath,
  });

  @override
  State<DirectoryTreeDrawer> createState() => _DirectoryTreeDrawerState();
}

class _DirectoryTreeDrawerState extends State<DirectoryTreeDrawer> {
  final Set<String> _expanded = {};
  bool _defaultExpanded = false;

  @override
  void initState() {
    super.initState();
    _expandAncestors(widget.currentPath);
  }

  @override
  void didUpdateWidget(covariant DirectoryTreeDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentPath != widget.currentPath) {
      _expandAncestors(widget.currentPath);
    }
  }

  void _expandAncestors(String path) {
    if (path.isEmpty) return;
    final parts = path.split('/').where((s) => s.isNotEmpty).toList();
    var acc = '';
    for (var i = 0; i < parts.length - 1; i++) {
      acc = acc.isEmpty ? parts[i] : '$acc/${parts[i]}';
      _expanded.add(acc);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final catalog = state.catalog;
    final tree = catalog?.tree;
    final stats = catalog?.stats;
    if (!_defaultExpanded && tree != null && tree.children.isNotEmpty) {
      _defaultExpanded = true;
      for (final root in tree.children) {
        _expanded.add(root.path);
      }
    }

    return Drawer(
      width: MediaQuery.of(context).size.width * 0.82 > 340
          ? 340
          : MediaQuery.of(context).size.width * 0.82,
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
              child: Row(
                children: [
                  const Icon(Icons.account_tree_rounded, color: AppColors.accent, size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '目录树',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(),
            InkWell(
              onTap: () {
                Navigator.of(context).pop();
                widget.onSelectPath('');
              },
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                color: widget.currentPath.isEmpty
                    ? AppColors.accent.withValues(alpha: 0.16)
                    : Colors.transparent,
                child: Row(
                  children: [
                    Icon(
                      Icons.home_rounded,
                      size: 18,
                      color: widget.currentPath.isEmpty
                          ? AppColors.accent
                          : AppColors.muted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '全部合集（根目录）',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                          color: widget.currentPath.isEmpty
                              ? AppColors.accent
                              : AppColors.text,
                        ),
                      ),
                    ),
                    if (stats != null)
                      Text(
                        '${stats.cols}',
                        style: const TextStyle(color: AppColors.muted, fontSize: 12),
                      ),
                  ],
                ),
              ),
            ),
            const Divider(),
            Expanded(
              child: tree == null
                  ? const Center(
                      child: Text('暂无目录索引', style: TextStyle(color: AppColors.muted)),
                    )
                  : ListView(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      children: tree.children
                          .map((node) => _buildNode(node, 0))
                          .toList(),
                    ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.storage_rounded, size: 15, color: AppColors.muted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      stats != null
                          ? '共 ${stats.cols} 合集 · ${stats.sizeStr}'
                          : '未加载统计',
                      style: const TextStyle(color: AppColors.muted, fontSize: 12),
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

  Widget _buildNode(TreeNode node, int depth) {
    final hasKids = node.children.isNotEmpty;
    final isOpen = _expanded.contains(node.path);
    final isActive = widget.currentPath == node.path;
    final count = node.ncol > 0 ? node.ncol : node.nchild;
    final indent = 8.0 + (depth.clamp(0, 5) * 14.0);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: isActive
                ? AppColors.accent.withValues(alpha: 0.18)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: isActive
                ? Border.all(color: AppColors.accent.withValues(alpha: 0.45))
                : null,
          ),
          child: Row(
            children: [
              SizedBox(width: indent),
              if (hasKids)
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () {
                    setState(() {
                      if (isOpen) {
                        _expanded.remove(node.path);
                      } else {
                        _expanded.add(node.path);
                      }
                    });
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: Icon(
                      isOpen
                          ? Icons.keyboard_arrow_down_rounded
                          : Icons.keyboard_arrow_right_rounded,
                      size: 18,
                      color: AppColors.muted,
                    ),
                  ),
                )
              else
                const SizedBox(
                  width: 30,
                  height: 30,
                  child: Center(
                    child: Text('•', style: TextStyle(color: AppColors.muted)),
                  ),
                ),
              Expanded(
                child: InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onSelectPath(node.path);
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            node.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: depth == 0 ? 14 : 13,
                              fontWeight: isActive || depth == 0
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: isActive ? AppColors.accent : AppColors.text,
                            ),
                          ),
                        ),
                        if (count > 0)
                          Container(
                            margin: const EdgeInsets.only(right: 6),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: AppColors.bg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '$count',
                              style: const TextStyle(
                                color: AppColors.muted,
                                fontSize: 11,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (hasKids && isOpen)
          for (final ch in node.children) _buildNode(ch, depth + 1),
      ],
    );
  }
}
