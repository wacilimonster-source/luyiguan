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
    final primaryIp = state.primaryLanIp;
    final hostname = Platform.localHostname;
    final pin = state.pairingPin;
    // Cap candidate IPs to top 3 (primary first) so the QR stays compact and
    // fast to scan even on PCs with many virtual/VPN adapters.
    final topIps = <String>[
      primaryIp,
      ...state.lanIps.where((ip) => ip != primaryIp),
    ].take(3).toList();
    final ipsParam = topIps.length > 1
        ? '&ips=${Uri.encodeComponent(topIps.join(','))}'
        : '';
    final pairUri =
        'avpocket://pair?host=${Uri.encodeComponent(primaryIp)}$ipsParam&port=${state.lanPort}&pin=$pin&name=${Uri.encodeComponent(hostname)}&sid=${Uri.encodeComponent(state.serverId)}';
    final apkUrl = 'http://$primaryIp:${state.lanPort}/apk?pin=$pin';
    final devices = state.pairedDevices;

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
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: state.isLanServerRunning
                            ? AppColors.green
                            : AppColors.muted,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            state.isLanServerRunning
                                ? '局域网服务运行中'
                                : '局域网服务已停止',
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'HTTP ${state.lanPort} · UDP ${state.lanUdpPort} · ${state.mediaRoot}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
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
                if (state.lanIps.length > 1)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 6),
                    child: Text(
                      '检测到多张网卡，已自动优选物理局域网地址（点击可切换二维码地址并复制）：',
                      style: TextStyle(color: AppColors.muted, fontSize: 11.5),
                    ),
                  ),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final ip in state.lanIps)
                      ChoiceChip(
                        showCheckmark: false,
                        avatar: Icon(
                          Icons.wifi_rounded,
                          size: 14,
                          color: ip == primaryIp
                              ? AppColors.green
                              : AppColors.muted,
                        ),
                        label: Text('http://$ip:${state.lanPort}'),
                        selected: ip == primaryIp,
                        selectedColor: AppColors.accent.withValues(alpha: 0.2),
                        side: BorderSide(
                          color: ip == primaryIp
                              ? AppColors.accent
                              : AppColors.border,
                        ),
                        onSelected: (_) {
                          state.setSelectedLanIp(ip);
                          Clipboard.setData(
                            ClipboardData(text: 'http://$ip:${state.lanPort}'),
                          );
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                '已切换并复制地址：http://$ip:${state.lanPort}',
                              ),
                            ),
                          );
                        },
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
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: const Text('重置 PIN'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _configuringFw
                          ? null
                          : () => _configFirewall(state),
                      icon: const Icon(Icons.security_rounded, size: 17),
                      label: Text(
                        _configuringFw ? '正在请求管理员授权…' : '放通 Windows 防火墙',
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
                          : const Icon(Icons.sync_rounded, size: 17),
                      label: Text(state.isScanning ? '扫描中…' : '重新扫描'),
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
                        '扫码配对手机端',
                        style: TextStyle(
                          fontSize: 15.5,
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
                      QrCodeWidget(data: pairUri, size: 204),
                      const SizedBox(height: 14),
                      const Text(
                        '6 位配对 PIN 码',
                        style: TextStyle(color: AppColors.muted, fontSize: 12),
                      ),
                      const SizedBox(height: 4),
                      SelectableText(
                        pin,
                        style: const TextStyle(
                          fontSize: 30,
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
                        '扫码下载 Android APK',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        state.hasLocalApk
                            ? '局域网直下（${fmtSize(File(state.localApkPath).lengthSync())}）'
                            : '未检测到 _工具\\AV_Pocket.apk',
                        style: const TextStyle(
                          color: AppColors.muted,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (state.hasLocalApk)
                        QrCodeWidget(data: apkUrl, size: 204)
                      else
                        Container(
                          width: 204,
                          height: 204,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AppColors.bg,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AppColors.border),
                          ),
                          child: const Text(
                            '将 AV_Pocket.apk\n放入 _工具/ 目录即可扫码直下',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: AppColors.muted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      const SizedBox(height: 14),
                      SelectableText(
                        state.hasLocalApk ? apkUrl : '亦可在 GitHub Releases 下载安装包',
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
                  '已配对设备 (${devices.length})',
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
