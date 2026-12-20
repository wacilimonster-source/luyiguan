import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../server/embedded_lan_server.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import '../utils/formatters.dart';
import '../widgets/qr_code_widget.dart';

class LanHostTab extends StatefulWidget {
  const LanHostTab({super.key});

  @override
  State<LanHostTab> createState() => _LanHostTabState();
}

class _LanHostTabState extends State<LanHostTab> {
  bool _configuringFw = false;

  Future<void> _configFirewall(AppState state) async {
    setState(() => _configuringFw = true);
    final ok = await EmbeddedLanServer.configureWindowsFirewall(
      httpPort: state.lanPort,
      udpPort: state.lanUdpPort,
    );
    if (!mounted) return;
    setState(() => _configuringFw = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? '已配置 Windows 防火墙（专用网络放通 TCP ${state.lanPort} / UDP ${state.lanUdpPort}）'
              : '防火墙配置未完成或已取消授权',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final primaryIp = state.lanIps.isNotEmpty
        ? state.lanIps.first
        : '127.0.0.1';
    final hostname = Platform.localHostname;
    final pin = state.pairingPin;
    final pairUri =
        'avpocket://pair?host=${Uri.encodeComponent(primaryIp)}&port=${state.lanPort}&pin=$pin&name=${Uri.encodeComponent(hostname)}&sid=${Uri.encodeComponent(state.serverId)}';
    final apkUrl = 'http://$primaryIp:${state.lanPort}/apk?pin=$pin';
    final devices = state.pairedDevices;
    final stats = state.catalog?.stats;

    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        // Live server status card
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: state.isLanServerRunning
                            ? AppColors.green
                            : AppColors.danger,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            state.isLanServerRunning
                                ? '内置局域网服务运行中（已替代 Python 脚本）'
                                : '局域网服务已停止',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '监听端口：HTTP ${state.lanPort} / UDP ${state.lanUdpPort} · 媒体库：${state.mediaRoot}',
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      value: state.lanServerEnabled,
                      onChanged: state.toggleLanServer,
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final ip in state.lanIps)
                      ActionChip(
                        avatar: const Icon(
                          Icons.wifi_rounded,
                          size: 15,
                          color: AppColors.green,
                        ),
                        label: Text('http://$ip:${state.lanPort}'),
                        onPressed: () {
                          Clipboard.setData(
                            ClipboardData(text: 'http://$ip:${state.lanPort}'),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('已复制局域网地址：$ip:${state.lanPort}'),
                            ),
                          );
                        },
                      ),
                    if (stats != null)
                      Chip(
                        label: Text(
                          '${stats.cols} 合集 · ${stats.vids} 视频 · ${stats.imgs} 图片 · ${stats.sizeStr}',
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.accent,
                      ),
                      onPressed: () {
                        state.resetPairingPin();
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已生成新的 6 位配对 PIN 码')),
                        );
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('重新生成 PIN'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _configuringFw
                          ? null
                          : () => _configFirewall(state),
                      icon: const Icon(Icons.security_rounded, size: 18),
                      label: Text(
                        _configuringFw ? '正在请求管理员授权…' : '配置 Windows 防火墙（专用网络）',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: state.isScanning
                          ? null
                          : () => state.rescanLibrary(),
                      icon: state.isScanning
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.sync_rounded, size: 18),
                      label: Text(state.isScanning ? '扫描中…' : '重新扫描媒体库'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        // QR codes row
        Wrap(
          spacing: 16,
          runSpacing: 16,
          children: [
            SizedBox(
              width: 340,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      const Text(
                        '扫码配对 Android App',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        '打开手机 AV Pocket → 扫码配对',
                        style: TextStyle(
                          color: AppColors.muted,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 14),
                      QrCodeWidget(data: pairUri, size: 210),
                      const SizedBox(height: 14),
                      const Text(
                        '6 位配对 PIN 码',
                        style: TextStyle(color: AppColors.muted, fontSize: 12),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        pin,
                        style: const TextStyle(
                          fontSize: 32,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 6,
                          color: AppColors.green,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(
              width: 340,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      const Text(
                        '手机扫码下载 APK 安装包',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        state.hasLocalApk
                            ? '局域网高速直下（${fmtSize(File(state.localApkPath).lengthSync())}）'
                            : '未检测到 _工具\\AV_Pocket.apk',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (state.hasLocalApk)
                        QrCodeWidget(data: apkUrl, size: 210)
                      else
                        Container(
                          width: 210,
                          height: 210,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AppColors.bg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: const Text(
                            '将 AV_Pocket.apk\n放入 _工具/ 目录即可扫码下载',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: AppColors.muted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      const SizedBox(height: 14),
                      SelectableText(
                        state.hasLocalApk ? apkUrl : 'GitHub Releases 也可直接下载更新',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        // Paired devices
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '已配对手机设备 (${devices.length})',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 10),
                if (devices.isEmpty)
                  const Text(
                    '暂无已配对设备，使用手机扫描上方二维码即可秒连。',
                    style: TextStyle(color: AppColors.muted, fontSize: 13),
                  )
                else
                  ...devices.map(
                    (d) => Column(
                      children: [
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.phone_android_rounded,
                            color: AppColors.accent,
                          ),
                          title: Text(
                            d.deviceName,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          subtitle: Text(
                            'ID: ${d.id} · 最近活跃: ${fmtViewTime(d.lastUsedAt)}',
                            style: const TextStyle(
                              color: AppColors.muted,
                              fontSize: 12,
                            ),
                          ),
                          trailing: OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFFFCA5A5),
                              side: BorderSide(
                                color: AppColors.danger.withValues(alpha: 0.45),
                              ),
                            ),
                            onPressed: () => state.revokeDevice(d.id),
                            child: const Text('吊销令牌'),
                          ),
                        ),
                        const Divider(),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
