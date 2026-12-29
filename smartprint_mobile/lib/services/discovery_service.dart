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
              localIps: ips,
              mdnsHost: data['mdns_host']?.toString(),
              tailscaleIp: data['tailscale_ip']?.toString(),
              remoteUrl: data['remote_url']?.toString(),
              tunnelMode: (data['tunnel_mode'] ?? 'none').toString(),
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
              // Also unicast directly to .1 gateway (handles Android hotspot & USB tethering)
              targets.add('${parts[0]}.${parts[1]}.${parts[2]}.1');
              // iPhone Personal Hotspot uses 172.20.10.0/28 (.15 broadcast, peers .2-.14)
              if (parts[0] == '172' && parts[1] == '20' && parts[2] == '10') {
                targets.add('172.20.10.15');
                for (var hostOctet = 2; hostOctet <= 14; hostOctet++) {
                  final candidate = '172.20.10.$hostOctet';
                  if (candidate != addr.address) {
                    targets.add(candidate);
                  }
                }
              }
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
        String? ipv4Host;
        final addrs = service.addresses ?? const [];
        for (final a in addrs) {
          if (a.type == InternetAddressType.IPv4 && !a.isLoopback) {
            ipv4Host = a.address;
            break;
          }
        }
        final host = ipv4Host ??
            ((service.host != null && !service.host!.contains(':')) ? service.host : null);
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
    final hostsToProbe = <String>{'192.168.137.1'};
    try {
      final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
      for (final iface in ifaces) {
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4 && !addr.isLoopback && !addr.address.startsWith('169.254.')) {
            hostsToProbe.add('${parts[0]}.${parts[1]}.${parts[2]}.1');
            if (parts[0] == '172' && parts[1] == '20' && parts[2] == '10') {
              // On iOS Personal Hotspot, scan the tiny /28 peer range (excluding iPhone .1 and self)
              for (var hostOctet = 2; hostOctet <= 14; hostOctet++) {
                final candidate = '172.20.10.$hostOctet';
                if (candidate != addr.address) {
                  hostsToProbe.add(candidate);
                }
              }
            } else if (hostsToProbe.length >= 6) {
              break;
            }
          }
        }
        if (hostsToProbe.length >= 4) break;
      }
    } catch (_) {}

    await Future.wait(hostsToProbe.map((host) async {
      final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 1200);
      try {
        final req = await client.getUrl(
          Uri.parse('http://$host:$defaultHttpPort/api/status'),
        );
        final resp = await req.close().timeout(const Duration(milliseconds: 1400));
        if (resp.statusCode == 200) {
          final body = await resp.transform(utf8.decoder).join();
          final data = jsonDecode(body) as Map<String, dynamic>;
          final serverId = (data['server_id'] ?? host).toString();
          final ips = (data['local_ips'] as List?)?.map((e) => e.toString()).toList() ?? [];
          found.putIfAbsent(
            serverId,
            () => ReceiverDevice(
              serverId: serverId,
              serverName: (data['server_name'] ?? 'SmartPrint Hotspot PC').toString(),
              host: host,
              port: (data['port'] as num?)?.toInt() ?? defaultHttpPort,
              localIps: ips,
              mdnsHost: data['mdns_host']?.toString(),
              tailscaleIp: data['tailscale_ip']?.toString(),
              remoteUrl: data['remote_url']?.toString(),
              tunnelMode: (data['tunnel_mode'] ?? 'none').toString(),
              selectedPrinter: data['selected_printer']?.toString(),
              printerConnected: data['printer_connected'] == true,
            ),
          );
        }
      } catch (_) {
      } finally {
        client.close(force: true);
      }
    }));
  }
}
