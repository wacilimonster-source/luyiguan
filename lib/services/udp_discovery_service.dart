import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/server_profile.dart';
import 'system_channel.dart';

class UdpDiscoveryService {
  static const int discoveryPort = 8766;
  static const String probePayload = 'AV_POCKET_DISCOVER';

  Future<List<DiscoveredServer>> discover({
    Duration timeout = const Duration(milliseconds: 2600),
  }) async {
    await SystemChannel.acquireMulticastLock();
    RawDatagramSocket? socket;
    final found = <String, DiscoveredServer>{};
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        try {
          final text = utf8.decode(dg.data, allowMalformed: true);
          final j = jsonDecode(text);
          if (j is Map && j['type'] == 'av_pocket_server') {
            final srv = DiscoveredServer.fromJson(
              Map<String, dynamic>.from(j),
              dg.address.address,
            );
            found[srv.serverId] = srv;
          }
        } catch (_) {}
      });

      final targets = await _buildBroadcastTargets();
      final bytes = utf8.encode(probePayload);
      void sendProbe() {
        for (final target in targets) {
          try {
            socket?.send(bytes, target, discoveryPort);
          } catch (_) {}
        }
      }

      sendProbe();
      await Future.delayed(const Duration(milliseconds: 650));
      sendProbe();
      await Future.delayed(timeout - const Duration(milliseconds: 650));
      await sub.cancel();
    } catch (_) {
      // Ignore bind/network errors cleanly; caller can fall back to QR or manual entry.
    } finally {
      try {
        socket?.close();
      } catch (_) {}
      await SystemChannel.releaseMulticastLock();
    }
    return found.values.toList();
  }

  Future<List<InternetAddress>> _buildBroadcastTargets() async {
    final seen = <String>{'255.255.255.255'};
    final out = <InternetAddress>[InternetAddress('255.255.255.255')];
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            final bcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
            if (seen.add(bcast)) {
              out.add(InternetAddress(bcast));
            }
          }
        }
      }
    } catch (_) {}
    return out;
  }
}
