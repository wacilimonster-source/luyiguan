import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/system_channel.dart';
import '../services/update_service.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';

Future<void> showUpdateDialog(BuildContext context, UpdateInfo info) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => _UpdateDialog(info: info),
  );
}

/// Runs the dual-channel manual update check and surfaces the result: an
/// update dialog when a newer build exists, otherwise a SnackBar. Shared by
/// the settings page and the tray menu's "检查更新…" entry.
Future<UpdateInfo?> checkForUpdateAndPresent(
  BuildContext context, {
  void Function(UpdateInfo? result)? onChecked,
}) async {
  final state = context.read<AppState>();
  final res = await UpdateService.checkForUpdate(
    api: state.isDesktopHost ? null : state.api,
  );
  if (!context.mounted) return res;
  onChecked?.call(res);
  if (res == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('检查更新失败：GitHub 与局域网 PC 均不可达')),
    );
  } else if (res.hasUpdate) {
    await showUpdateDialog(context, res);
  } else {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已是最新版本 (v${res.currentVersion}) · 来源：${res.sourceLabel}',
        ),
      ),
    );
  }
  return res;
}

class _UpdateDialog extends StatefulWidget {
  final UpdateInfo info;
  const _UpdateDialog({required this.info});

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _downloading = false;
  int _received = 0;
  int _total = 0;
  String? _error;
  UpdateCancelToken? _cancelToken;

  @override
  void dispose() {
    if (_downloading) {
      _cancelToken?.cancel();
    }
    super.dispose();
  }

  void _cancelDownloadAndClose() {
    _cancelToken?.cancel();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _startDownload() async {
    final token = UpdateCancelToken();
    _cancelToken = token;
    setState(() {
      _downloading = true;
      _received = 0;
      _total = widget.info.assetSize;
      _error = null;
    });
    try {
      final ok = await UpdateService.downloadAndInstall(
        widget.info,
        cancelToken: token,
        onProgress: (r, t) {
          if (!mounted || token.isCancelled) return;
          setState(() {
            _received = r;
            _total = t;
          });
        },
      );
      if (!mounted || token.isCancelled) return;
      if (ok) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _downloading = false;
          _error = '启动自动安装失败，请重试或使用「浏览器打开」作为备用。';
        });
      }
    } catch (e) {
      if (!mounted || token.isCancelled) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;

    return PopScope(
      canPop: !_downloading,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _downloading) {
          _cancelDownloadAndClose();
        }
      },
      child: AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.system_update_rounded, color: AppColors.green),
          const SizedBox(width: 8),
          const Expanded(
            child: Text('发现新版本', style: TextStyle(fontSize: 17)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.accent.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: AppColors.accent.withValues(alpha: 0.5)),
            ),
            child: Text(
              info.sourceLabel,
              style: const TextStyle(color: AppColors.accent, fontSize: 10.5),
            ),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'v${info.currentVersion}  →  v${info.latestVersion}',
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppColors.green,
            ),
          ),
          if (info.assetSize > 0) ...[
            const SizedBox(height: 4),
            Text(
              '安装包大小：${fmtSize(info.assetSize)}',
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ],
          if (info.releaseNotes.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text(
              '更新说明',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 160),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: SingleChildScrollView(
                child: Text(
                  info.releaseNotes,
                  style: const TextStyle(
                    color: AppColors.text,
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
              ),
            ),
          ],
          if (_downloading) ...[
            const SizedBox(height: 14),
            LinearProgressIndicator(value: progress, minHeight: 5),
            const SizedBox(height: 6),
            Text(
              _total > 0 && _received >= _total
                  ? '下载完成，正在校验并安装，程序会自动重启…'
                  : _total > 0
                  ? '正在下载：${fmtSize(_received)} / ${fmtSize(_total)}'
                  : '正在下载：${fmtSize(_received)}',
              style: const TextStyle(color: AppColors.muted, fontSize: 12),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: const TextStyle(color: AppColors.danger, fontSize: 12),
            ),
          ],
        ],
      ),
      actions: _downloading
          ? [
              TextButton(
                onPressed: _cancelDownloadAndClose,
                child: const Text('取消下载'),
              ),
            ]
          : [
              TextButton(
                onPressed: () async {
                  await UpdateService.ignoreVersion(info.latestVersion);
                  if (context.mounted) Navigator.of(context).pop();
                },
                child: const Text('忽略此版本', style: TextStyle(color: AppColors.muted)),
              ),
              TextButton(
                onPressed: () => SystemChannel.openUrl(info.htmlUrl),
                child: const Text('浏览器打开'),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('稍后'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.accent,
                  foregroundColor: Colors.white,
                ),
                onPressed: _startDownload,
                child: const Text('立即下载并安装'),
              ),
            ],
      ),
    );
  }
}
