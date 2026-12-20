import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/system_channel.dart';
import '../services/update_service.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/update_dialog.dart';
import 'connect_screen.dart';

class SettingsTab extends StatefulWidget {
  const SettingsTab({super.key});

  @override
  State<SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<SettingsTab> {
  String _versionLabel = 'v1.0.0';
  bool _checkingUpdate = false;
  UpdateInfo? _pendingUpdate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<AppState>().refreshCacheSize();
        _loadVersion();
      }
    });
  }

  Future<void> _loadVersion() async {
    final info = await SystemChannel.getAppVersion();
    if (!mounted) return;
    setState(() => _versionLabel = 'v${info.versionName} (${info.versionCode})');
  }

  Future<void> _manualCheckUpdate() async {
    if (_checkingUpdate) return;
    setState(() => _checkingUpdate = true);
    try {
      final state = context.read<AppState>();
      final res = await UpdateService.checkForUpdate(
        api: state.isDesktopHost ? null : state.api,
      );
      if (!mounted) return;
      if (res == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('检查更新失败：GitHub 与局域网 PC 均不可达')),
        );
      } else if (res.hasUpdate) {
        setState(() => _pendingUpdate = res);
        await showUpdateDialog(context, res);
      } else {
        setState(() => _pendingUpdate = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已是最新版本 (v${res.currentVersion}) · 来源：${res.sourceLabel}')),
        );
      }
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final profile = state.activeProfile;
    final stats = state.catalog?.stats;

    return Scaffold(
      appBar: state.isDesktopHost ? null : AppBar(title: const Text('连接与设置')),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          if (state.isDesktopHost)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.folder_special_rounded, color: AppColors.green),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '本地媒体库目录（PC 宿主模式）',
                                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                              ),
                              Text(
                                state.mediaRoot,
                                style: const TextStyle(color: AppColors.muted, fontSize: 12.5),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (stats != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        '已索引：${stats.cols} 合集 · ${stats.vids} 视频 · ${stats.imgs} 图片 · ${stats.sizeStr}',
                        style: const TextStyle(color: AppColors.muted, fontSize: 12),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: AppColors.accent),
                          onPressed: () async {
                            final picked = await SystemChannel.pickFolderWindows(
                              initialPath: state.mediaRoot,
                            );
                            if (picked != null && picked.isNotEmpty) {
                              await state.setMediaRoot(picked);
                            }
                          },
                          icon: const Icon(Icons.folder_open_rounded, size: 17),
                          label: const Text('选择媒体库目录'),
                        ),
                        OutlinedButton.icon(
                          onPressed: state.isScanning ? null : () => state.rescanLibrary(),
                          icon: const Icon(Icons.sync_rounded, size: 17),
                          label: Text(state.isScanning ? '扫描中…' : '立即重新扫描'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => SystemChannel.openInExplorer(state.mediaRoot),
                          icon: const Icon(Icons.launch_rounded, size: 17),
                          label: const Text('打开目录'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            )
          else
          // Active Server card (Android)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        state.isOnline ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                        color: state.isOnline ? AppColors.green : AppColors.amber,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              profile?.name ?? '未连接服务器',
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                            ),
                            Text(
                              profile != null
                                  ? '${profile.host}:${profile.port} · ${state.isOnline ? "已连接" : "离线/缓存"}'
                                  : '请先添加或扫描电脑服务',
                              style: const TextStyle(color: AppColors.muted, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (stats != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      '媒体库：${stats.cols} 合集 · ${stats.vids} 视频 · ${stats.imgs} 图片 · ${stats.sizeStr}',
                      style: const TextStyle(color: AppColors.muted, fontSize: 12),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: state.isLoading ? null : () => state.refreshAll(forceCatalog: true),
                          icon: const Icon(Icons.sync_rounded, size: 17),
                          label: const Text('强制刷新索引'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: AppColors.accent,
                            foregroundColor: Colors.white,
                          ),
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const ConnectScreen(asModal: true)),
                          ),
                          icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                          label: const Text('切换 / 添加电脑'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),
          const _GroupTitle('浏览与保护'),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  secondary: const Icon(Icons.blur_on_rounded, color: AppColors.green),
                  title: const Text('封面隐私模糊'),
                  subtitle: const Text('默认高斯模糊，长按单张封面可临时清晰预览'),
                  value: state.blurCovers,
                  onChanged: state.setBlurCovers,
                ),
                const Divider(),
                SwitchListTile(
                  secondary: const Icon(Icons.shield_outlined, color: AppColors.amber),
                  title: const Text('只读保护模式'),
                  subtitle: const Text('开启后隐藏所有删除和重命名入口，防止躺看误操作'),
                  value: state.readOnlyMode,
                  onChanged: state.setReadOnlyMode,
                ),
                const Divider(),
                SwitchListTile(
                  secondary: const Icon(Icons.grid_view_rounded, color: AppColors.accent),
                  title: const Text('首页双列卡片'),
                  value: state.homeTwoColumns,
                  onChanged: state.setHomeTwoColumns,
                ),
                const Divider(),
                SwitchListTile(
                  secondary: const Icon(Icons.view_module_rounded, color: AppColors.accent),
                  title: const Text('合集详情默认大图网格'),
                  value: state.detailGridMode,
                  onChanged: state.setDetailGridMode,
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),
          const _GroupTitle('内置播放器 (libmpv)'),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.fast_forward_rounded, color: AppColors.accent),
                  title: const Text('双击快进 / 快退秒数'),
                  trailing: DropdownButton<int>(
                    value: state.seekStepSeconds,
                    underline: const SizedBox.shrink(),
                    items: const [5, 10, 15, 30]
                        .map((s) => DropdownMenuItem(value: s, child: Text('$s 秒')))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) state.setSeekStepSeconds(v);
                    },
                  ),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.speed_rounded, color: AppColors.accent),
                  title: const Text('长按临时倍速'),
                  trailing: DropdownButton<double>(
                    value: state.longPressSpeed,
                    underline: const SizedBox.shrink(),
                    items: const [2.0, 3.0]
                        .map((s) => DropdownMenuItem(value: s, child: Text('${s.toStringAsFixed(1)}x')))
                        .toList(),
                    onChanged: (v) {
                      if (v != null) state.setLongPressSpeed(v);
                    },
                  ),
                ),
                const Divider(),
                SwitchListTile(
                  secondary: const Icon(Icons.playlist_play_rounded, color: AppColors.accent),
                  title: const Text('播放完成自动连播下一集'),
                  value: state.autoPlayNext,
                  onChanged: state.setAutoPlayNext,
                ),
                if (!state.isDesktopHost) ...[
                  const Divider(),
                  SwitchListTile(
                    secondary: const Icon(
                      Icons.screen_rotation_alt_rounded,
                      color: AppColors.accent,
                    ),
                    title: const Text('播放时默认横屏'),
                    subtitle: const Text(
                      '开启后横屏视频自动切换为横屏；关闭时保持当前方向，可随时手动旋转',
                      style: TextStyle(color: AppColors.muted, fontSize: 12),
                    ),
                    value: state.autoLandscapePlayback,
                    onChanged: state.setAutoLandscapePlayback,
                  ),
                ],
              ],
            ),
          ),

          if (!state.isDesktopHost) ...[
            const SizedBox(height: 16),
            const _GroupTitle('私有缓存（不污染系统相册）'),
            Card(
              child: ListTile(
                leading: const Icon(Icons.cleaning_services_outlined, color: AppColors.muted),
                title: const Text('缩略图与图片私有缓存'),
                subtitle: Text(
                  '当前占用：${fmtSize(state.cacheSizeBytes)} · 已写入 .nomedia 防止相册扫描',
                  style: const TextStyle(color: AppColors.muted, fontSize: 12),
                ),
                trailing: TextButton(
                  onPressed: () async {
                    await state.clearPrivateCache();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('已清空本地私有缓存')),
                    );
                  },
                  child: const Text('清空'),
                ),
              ),
            ),
          ],

          const SizedBox(height: 16),
          const _GroupTitle('关于与更新'),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: Icon(
                    Icons.system_update_rounded,
                    color: _pendingUpdate != null ? AppColors.green : AppColors.accent,
                  ),
                  title: const Text('检查更新'),
                  subtitle: Text(
                    _pendingUpdate != null
                        ? '发现新版本 v${_pendingUpdate!.latestVersion}（点击更新）'
                        : '当前版本：$_versionLabel · 双通道检测 GitHub 与局域网 PC',
                    style: TextStyle(
                      color: _pendingUpdate != null ? AppColors.green : AppColors.muted,
                      fontSize: 12,
                    ),
                  ),
                  trailing: _checkingUpdate
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : (_pendingUpdate != null
                          ? Container(
                              width: 9,
                              height: 9,
                              decoration: const BoxDecoration(
                                color: AppColors.green,
                                shape: BoxShape.circle,
                              ),
                            )
                          : const Icon(Icons.chevron_right_rounded, color: AppColors.muted)),
                  onTap: _checkingUpdate ? null : _manualCheckUpdate,
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.code_rounded, color: AppColors.muted),
                  title: const Text('GitHub 开源仓库'),
                  subtitle: const Text(
                    'wacilimonster-source/luyiguan',
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                  trailing: const Icon(Icons.open_in_new_rounded, size: 17, color: AppColors.muted),
                  onTap: () => SystemChannel.openUrl(
                    'https://github.com/wacilimonster-source/luyiguan',
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 18),
          Center(
            child: Text(
              'AV Pocket $_versionLabel · libmpv 全格式解码内核',
              style: const TextStyle(color: AppColors.muted, fontSize: 11.5),
            ),
          ),
          const SizedBox(height: 18),
        ],
      ),
    );
  }
}

class _GroupTitle extends StatelessWidget {
  final String text;
  const _GroupTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text,
        style: const TextStyle(color: AppColors.muted, fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
    );
  }
}
