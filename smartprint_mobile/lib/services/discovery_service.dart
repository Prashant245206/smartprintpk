import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:nsd/nsd.dart' as nsd;

import '../models/receiver_device.dart';

/// Discovers SmartPrint Windows Receivers on routerless or local networks using:
/// 1. UDP broadcast ('SMARTPRINT_DISCOVER_V1' -> port 8766) — works on Wi-Fi,
///    Windows 10 Mobile Hotspot (192.168.137.1), and USB tethering!
/// 2. mDNS / Bonjour ('_smartprint._tcp') via nsd package.
/// 3. Well-known Windows Mobile Hotspot IP fallback (192.168.137.1:8765).
class DiscoveryService {
  static const int discoveryPort = 8766;
  static const int defaultHttpPort = 8765;
  static const String _magic = 'SMARTPRINT_DISCOVER_V1';

  Future<List<ReceiverDevice>> discover({
    Duration timeout = const Duration(milliseconds: 1600),
  }) async {
    final found = <String, ReceiverDevice>{};

    await Future.wait([
      _discoverUdp(found, timeout),
      _discoverMdns(found, timeout),
      _probeKnownHotspotHost(found),
    ]);

    return found.values.toList();
  }

  Future<void> _discoverUdp(
    Map<String, ReceiverDevice> found,
    Duration timeout,
  ) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      final done = Completer<void>();
      Timer? earlyTimer;

      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        try {
          final text = utf8.decode(dg.data);
          final data = jsonDecode(text) as Map<String, dynamic>;
          if (data['type'] == 'SMARTPRINT_OFFER_V1') {
            final serverId = (data['server_id'] ?? dg.address.address).toString();
            final ips = (data['local_ips'] as List?)?.map((e) => e.toString()).toList() ?? [];
            final host = dg.address.address.isNotEmpty
                ? dg.address.address
                : (ips.isNotEmpty ? ips.first : '');
            if (host.isEmpty) return;
            found[serverId] = ReceiverDevice(
              serverId: serverId,
              serverName: (data['server_name'] ?? 'SmartPrint PC').toString(),
              host: host,
              port: (data['port'] as num?)?.toInt() ?? defaultHttpPort,
              selectedPrinter: data['selected_printer']?.toString(),
              printerConnected: data['printer_connected'] == true,
            );
            // Return quickly once first responder answers instead of waiting full timeout
            earlyTimer ??= Timer(const Duration(milliseconds: 300), () {
              if (!done.isCompleted) done.complete();
            });
          }
        } catch (_) {}
      });

      final payload = utf8.encode(_magic);
      final targets = <String>{'255.255.255.255', '192.168.137.1'};
      try {
        final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
        for (final iface in ifaces) {
          for (final addr in iface.addresses) {
            final parts = addr.address.split('.');
            if (parts.length == 4) {
              targets.add('${parts[0]}.${parts[1]}.${parts[2]}.255');
            }
          }
        }
      } catch (_) {}

      for (final target in targets) {
        try {
          socket.send(payload, InternetAddress(target), discoveryPort);
        } catch (_) {}
      }

      await Future.any([done.future, Future.delayed(timeout)]);
      earlyTimer?.cancel();
      await sub.cancel();
    } catch (_) {
    } finally {
      socket?.close();
    }
  }

  Future<void> _discoverMdns(
    Map<String, ReceiverDevice> found,
    Duration timeout,
  ) async {
    nsd.Discovery? discovery;
    try {
      discovery = await nsd.startDiscovery('_smartprint._tcp', autoResolve: true);
      discovery.addServiceListener((service, status) {
        if (status != nsd.ServiceStatus.found) return;
        final host = service.addresses?.isNotEmpty == true
            ? service.addresses!.first.address
            : service.host;
        if (host == null || host.isEmpty) return;
        final txt = service.txt ?? {};
        String readTxt(String k) {
          final bytes = txt[k];
          return bytes == null ? '' : utf8.decode(bytes);
        }

        final serverId = readTxt('server_id').isNotEmpty
            ? readTxt('server_id')
            : '$host:${service.port ?? defaultHttpPort}';
        found.putIfAbsent(
          serverId,
          () => ReceiverDevice(
            serverId: serverId,
            serverName: readTxt('name').isNotEmpty
                ? readTxt('name')
                : (service.name ?? 'SmartPrint PC'),
            host: host,
            port: service.port ?? defaultHttpPort,
            selectedPrinter: readTxt('printer').isEmpty ? null : readTxt('printer'),
            printerConnected: true,
          ),
        );
      });
      await Future.delayed(timeout);
    } catch (_) {
    } finally {
      if (discovery != null) {
        try {
          await nsd.stopDiscovery(discovery);
        } catch (_) {}
      }
    }
  }

  Future<void> _probeKnownHotspotHost(Map<String, ReceiverDevice> found) async {
    // Windows 10 Mobile Hotspot gateway is almost always 192.168.137.1
    final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 900);
    try {
      final req = await client.getUrl(
        Uri.parse('http://192.168.137.1:$defaultHttpPort/api/status'),
      );
      final resp = await req.close();
      if (resp.statusCode == 200) {
        final body = await resp.transform(utf8.decoder).join();
        final data = jsonDecode(body) as Map<String, dynamic>;
        final serverId = (data['server_id'] ?? '192.168.137.1').toString();
        found.putIfAbsent(
          serverId,
          () => ReceiverDevice(
            serverId: serverId,
            serverName: (data['server_name'] ?? 'SmartPrint Hotspot PC').toString(),
            host: '192.168.137.1',
            port: (data['port'] as num?)?.toInt() ?? defaultHttpPort,
            selectedPrinter: data['selected_printer']?.toString(),
            printerConnected: data['printer_connected'] == true,
          ),
        );
      }
    } catch (_) {
    } finally {
      client.close(force: true);
    }
  }
}
