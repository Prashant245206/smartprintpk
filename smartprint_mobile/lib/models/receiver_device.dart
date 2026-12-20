class ReceiverDevice {
  final String serverId;
  final String serverName;
  final String host;
  final int port;
  final String scheme; // http | https
  final List<String> localIps;
  final String? mdnsHost; // e.g. smartprintpk.local
  final String? tailscaleIp; // e.g. 100.x.y.z
  final String? remoteUrl; // e.g. https://xxxx.trycloudflare.com
  final String tunnelMode; // none | tailscale | cloudflared_quick | cloudflared_named | custom
  final String? activeBaseUrl; // last reachable route
  final String? selectedPrinter;
  final bool printerConnected;
  final String? deviceId;
  final String? token; // stored in FlutterSecureStorage

  const ReceiverDevice({
    required this.serverId,
    required this.serverName,
    required this.host,
    required this.port,
    this.scheme = 'http',
    this.localIps = const [],
    this.mdnsHost,
    this.tailscaleIp,
    this.remoteUrl,
    this.tunnelMode = 'none',
    this.activeBaseUrl,
    this.selectedPrinter,
    this.printerConnected = false,
    this.deviceId,
    this.token,
  });

  String get primaryLocalUrl {
    if (host.startsWith('http://') || host.startsWith('https://')) {
      return host.replaceAll(RegExp(r'/+$'), '');
    }
    if ((scheme == 'https' && port == 443) || (scheme == 'http' && port == 80)) {
      return '$scheme://$host';
    }
    return '$scheme://$host:$port';
  }

  String get baseUrl => activeBaseUrl ?? primaryLocalUrl;
  bool get isPaired => token != null && token!.isNotEmpty;

  /// Ordered hybrid failover routes:
  /// 1. Direct LAN / Hotspot IP (works offline, zero latency)
  /// 2. Other known LAN IPs
  /// 3. Friendly mDNS hostname (smartprintpk.local)
  /// 4. Tailscale private mesh IP (works on 4G/5G/other Wi-Fi)
  /// 5. Remote HTTPS tunnel URL (Cloudflare Tunnel / custom URL)
  List<String> candidateBaseUrls() {
    final ordered = <String>[];
    void add(String? url) {
      if (url == null) return;
      final clean = url.trim().replaceAll(RegExp(r'/+$'), '');
      if (clean.isNotEmpty && !ordered.contains(clean)) {
        ordered.add(clean);
      }
    }

    if (scheme == 'http') {
      add(primaryLocalUrl);
      for (final ip in localIps) {
        add('http://$ip:$port');
      }
    }
    if (mdnsHost != null && mdnsHost!.isNotEmpty) {
      add('http://$mdnsHost:$port');
    }
    if (tailscaleIp != null && tailscaleIp!.isNotEmpty) {
      add('http://$tailscaleIp:$port');
    }
    if (remoteUrl != null && remoteUrl!.isNotEmpty) {
      add(remoteUrl);
    }
    add(primaryLocalUrl);
    return ordered;
  }

  String routeLabelFor(String? url) {
    if (url == null || url.isEmpty) return 'Offline';
    if (remoteUrl != null && url.startsWith(remoteUrl!)) {
      return url.startsWith('https://') ? 'Remote HTTPS' : 'Remote';
    }
    if (tailscaleIp != null && url.contains(tailscaleIp!)) return 'Tailscale';
    if (mdnsHost != null && url.contains(mdnsHost!)) return 'smartprintpk.local';
    return 'Local Wi-Fi';
  }

  String get activeRouteLabel => routeLabelFor(activeBaseUrl ?? baseUrl);

  ReceiverDevice copyWith({
    String? serverName,
    String? host,
    int? port,
    String? scheme,
    List<String>? localIps,
    String? mdnsHost,
    String? tailscaleIp,
    String? remoteUrl,
    String? tunnelMode,
    String? activeBaseUrl,
    String? selectedPrinter,
    bool? printerConnected,
    String? deviceId,
    String? token,
  }) =>
      ReceiverDevice(
        serverId: serverId,
        serverName: serverName ?? this.serverName,
        host: host ?? this.host,
        port: port ?? this.port,
        scheme: scheme ?? this.scheme,
        localIps: localIps ?? this.localIps,
        mdnsHost: mdnsHost ?? this.mdnsHost,
        tailscaleIp: tailscaleIp ?? this.tailscaleIp,
        remoteUrl: remoteUrl ?? this.remoteUrl,
        tunnelMode: tunnelMode ?? this.tunnelMode,
        activeBaseUrl: activeBaseUrl ?? this.activeBaseUrl,
        selectedPrinter: selectedPrinter ?? this.selectedPrinter,
        printerConnected: printerConnected ?? this.printerConnected,
        deviceId: deviceId ?? this.deviceId,
        token: token ?? this.token,
      );

  factory ReceiverDevice.fromJson(Map<String, dynamic> json) => ReceiverDevice(
        serverId: (json['server_id'] ?? '').toString(),
        serverName: (json['server_name'] ?? 'smartprintpk PC').toString(),
        host: (json['host'] ?? '').toString(),
        port: (json['port'] as num?)?.toInt() ?? 8765,
        scheme: (json['scheme'] ?? 'http').toString(),
        localIps: ((json['local_ips'] as List?) ?? []).map((e) => e.toString()).toList(),
        mdnsHost: json['mdns_host']?.toString(),
        tailscaleIp: json['tailscale_ip']?.toString(),
        remoteUrl: json['remote_url']?.toString(),
        tunnelMode: (json['tunnel_mode'] ?? 'none').toString(),
        activeBaseUrl: json['active_base_url']?.toString(),
        selectedPrinter: json['selected_printer']?.toString(),
        printerConnected: json['printer_connected'] == true,
        deviceId: json['device_id']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'server_id': serverId,
        'server_name': serverName,
        'host': host,
        'port': port,
        'scheme': scheme,
        'local_ips': localIps,
        'mdns_host': mdnsHost,
        'tailscale_ip': tailscaleIp,
        'remote_url': remoteUrl,
        'tunnel_mode': tunnelMode,
        'active_base_url': activeBaseUrl,
        'selected_printer': selectedPrinter,
        'printer_connected': printerConnected,
        'device_id': deviceId,
      };
}
