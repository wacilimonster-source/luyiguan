import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/server_profile.dart';
import '../services/api_client.dart';
import '../services/system_channel.dart';
import '../services/udp_discovery_service.dart';
import '../state/app_state.dart';
import '../theme/app_theme.dart';
import 'qr_scanner_screen.dart';

class ConnectScreen extends StatefulWidget {
  final bool asModal;
  const ConnectScreen({super.key, this.asModal = false});

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final _discovery = UdpDiscoveryService();
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController(text: '8765');
  final _pinCtrl = TextEditingController();

  List<DiscoveredServer> _discovered = [];
  bool _scanning = false;
  bool _pairing = false;
  String? _errorMsg;

  @override
  void initState() {
    super.initState();
    _scanLan();
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanLan() async {
    if (_scanning) return;
    setState(() {
      _scanning = true;
      _errorMsg = null;
    });
    final list = await _discovery.discover();
    if (!mounted) return;
    setState(() {
      _discovered = list;
      _scanning = false;
    });
  }

  Future<void> _pairWith({
    required String host,
    List<String> candidateHosts = const [],
    required int port,
    required String pin,
    String serverName = '我的电脑',
  }) async {
    if (_pairing) return;
    setState(() {
      _pairing = true;
      _errorMsg = null;
    });
    try {
      final deviceName = await SystemChannel.getDeviceName();
      final hosts = candidateHosts.isNotEmpty ? candidateHosts : [host];
      final profile = await ApiClient.pairWithCandidates(
        hosts: hosts,
        port: port,
        pin: pin.trim(),
        serverName: serverName,
        deviceName: deviceName,
      );
      if (!mounted) return;
      await context.read<AppState>().addOrUpdateProfile(profile, activate: true);
      if (!mounted) return;
      if (widget.asModal) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMsg = e.toString());
    } finally {
      if (mounted) setState(() => _pairing = false);
    }
  }

  Future<void> _openQrScanner() async {
    final payload = await Navigator.of(context).push<PairUriPayload>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (payload == null || !mounted) return;
    _hostCtrl.text = payload.host;
    _portCtrl.text = payload.port.toString();
    _pinCtrl.text = payload.pin;
    await _pairWith(
      host: payload.host,
      candidateHosts: payload.allHosts,
      port: payload.port,
      pin: payload.pin,
      serverName: payload.name,
    );
  }

  Future<void> _showPinSheet(DiscoveredServer srv) async {
    final ctrl = TextEditingController();
    final pin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('配对：${srv.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '地址：${srv.ip}:${srv.port}',
              style: const TextStyle(color: AppColors.muted, fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              keyboardType: TextInputType.number,
              maxLength: 6,
              decoration: const InputDecoration(
                labelText: '6 位配对 PIN 码',
                hintText: '在电脑端 AV Pocket「手机互联」查看',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('连接配对'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (pin != null && pin.isNotEmpty) {
      await _pairWith(
        host: srv.ip,
        candidateHosts: srv.ips,
        port: srv.port,
        pin: pin,
        serverName: srv.name,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.asModal ? '添加 / 切换电脑服务' : 'AV Pocket · 连接电脑'),
        automaticallyImplyLeading: widget.asModal,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Brand header
          if (!widget.asModal) ...[
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: AppColors.panel,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: const Row(
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: AppColors.card,
                    child: Icon(Icons.play_arrow_rounded, color: AppColors.green, size: 32),
                  ),
                  SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '局域网私有媒体库',
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                        ),
                        SizedBox(height: 4),
                        Text(
                          '连接电脑端 AV Pocket，内置 libmpv 全格式直连秒播，双端观看进度实时同步。',
                          style: TextStyle(color: AppColors.muted, fontSize: 12.5),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],

          if (_errorMsg != null) ...[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.danger.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: AppColors.danger.withValues(alpha: 0.45)),
              ),
              child: Text(_errorMsg!, style: const TextStyle(color: Color(0xFFFECACA), fontSize: 13)),
            ),
            const SizedBox(height: 14),
          ],

          // Quick QR Pair button
          FilledButton.icon(
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: _pairing ? null : _openQrScanner,
            icon: const Icon(Icons.qr_code_scanner_rounded),
            label: const Text('扫码配对（推荐 · 扫描电脑端「手机互联」二维码）'),
          ),
          const SizedBox(height: 18),

          // UDP Discovery section
          Row(
            children: [
              const Expanded(
                child: Text(
                  '局域网自动发现',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
              TextButton.icon(
                onPressed: _scanning ? null : _scanLan,
                icon: _scanning
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: Text(_scanning ? '扫描中…' : '重新扫描'),
              ),
            ],
          ),
          if (_discovered.isEmpty)
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.panel,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.border),
              ),
              child: Text(
                _scanning
                    ? '正在局域网广播探测 PC 服务（UDP 8766）…'
                    : '暂未发现电脑服务。\n请确保电脑已打开 AV Pocket 且与手机在同一 Wi-Fi；如仍未发现，可在电脑端「手机互联」点击「放通 Windows 防火墙」，或直接使用扫码/手动连接。',
                style: const TextStyle(color: AppColors.muted, fontSize: 12.5, height: 1.5),
              ),
            )
          else
            ..._discovered.map(
              (srv) => Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: const Icon(Icons.computer_rounded, color: AppColors.green),
                  title: Text(srv.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${srv.ip}:${srv.port}', style: const TextStyle(color: AppColors.muted)),
                  trailing: const Chip(
                    label: Text('点击配对', style: TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                  ),
                  onTap: _pairing ? null : () => _showPinSheet(srv),
                ),
              ),
            ),

          const SizedBox(height: 20),

          // Manual add section
          const Text(
            '手动添加服务器',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.panel,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _hostCtrl,
                        decoration: const InputDecoration(
                          labelText: '电脑 IP 地址',
                          hintText: '192.168.1.100',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 1,
                      child: TextField(
                        controller: _portCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(labelText: '端口'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _pinCtrl,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  decoration: const InputDecoration(
                    labelText: '6 位配对 PIN 码',
                    hintText: '在电脑端 AV Pocket「手机互联」查看',
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: _pairing
                        ? null
                        : () {
                            final host = _hostCtrl.text.trim();
                            final port = int.tryParse(_portCtrl.text.trim()) ?? 8765;
                            final pin = _pinCtrl.text.trim();
                            if (host.isEmpty || pin.isEmpty) {
                              setState(() => _errorMsg = '请填写电脑 IP 地址与 6 位 PIN 码');
                              return;
                            }
                            _pairWith(host: host, port: port, pin: pin);
                          },
                    icon: _pairing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_rounded),
                    label: Text(_pairing ? '正在配对…' : '手动连接配对'),
                  ),
                ),
              ],
            ),
          ),

          // Saved profiles
          if (state.profiles.isNotEmpty) ...[
            const SizedBox(height: 22),
            const Text(
              '已保存的服务器',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            ...state.profiles.map((p) {
              final active = state.activeProfile?.id == p.id;
              return Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: Icon(
                    Icons.dns_rounded,
                    color: active ? AppColors.green : AppColors.muted,
                  ),
                  title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${p.host}:${p.port}', style: const TextStyle(color: AppColors.muted)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (active)
                        const Padding(
                          padding: EdgeInsets.only(right: 8),
                          child: Text('当前', style: TextStyle(color: AppColors.green, fontSize: 12)),
                        ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 20, color: AppColors.muted),
                        onPressed: () => state.removeProfile(p.id),
                      ),
                    ],
                  ),
                  onTap: () async {
                    final nav = Navigator.of(context);
                    await state.switchProfile(p);
                    if (widget.asModal && mounted) nav.pop(true);
                  },
                ),
              );
            }),
          ],
        ],
      ),
    );
  }
}
