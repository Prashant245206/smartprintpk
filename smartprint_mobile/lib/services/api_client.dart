import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:path/path.dart' as p;

import '../models/print_job.dart';
import '../models/print_settings.dart';
import '../models/printer_info.dart';
import '../models/receiver_device.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;

  const ApiException(this.statusCode, this.message);

  @override
  String toString() => message;
}

class SmartPrintApiClient {
  static http.Client _createClient() => IOClient(
        HttpClient()
          ..connectionTimeout = const Duration(seconds: 4)
          ..idleTimeout = const Duration(seconds: 10),
      );

  static http.Client _http = _createClient();
  final Duration timeout;

  const SmartPrintApiClient({this.timeout = const Duration(seconds: 8)});

  /// Purges stale keep-alive sockets after Wi-Fi / Hotspot / 4G network switches.
  static void resetConnections() {
    try {
      _http.close();
    } catch (_) {}
    _http = _createClient();
  }

  Map<String, String> _headers(String? token) => {
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  String _extractError(http.Response resp) {
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is Map && decoded['detail'] != null) {
        return decoded['detail'].toString();
      }
    } catch (_) {}
    return 'Request failed (HTTP ${resp.statusCode})';
  }

  /// Fast ultra-tiny probe (`GET /api/ping`) used for hybrid LAN-vs-Remote failover.
  Future<bool> pingBaseUrl(String baseUrl, {Duration? probeTimeout}) async {
    final isHttps = baseUrl.startsWith('https://');
    final dur = probeTimeout ??
        (isHttps ? const Duration(milliseconds: 5000) : const Duration(milliseconds: 1800));
    try {
      final resp = await _http.get(Uri.parse('$baseUrl/api/ping')).timeout(dur);
      if (resp.statusCode == 200) return true;
      final st = await _http.get(Uri.parse('$baseUrl/api/status')).timeout(dur);
      return st.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _raceFirstReachable(List<String> urls, Duration dur) async {
    if (urls.isEmpty) return null;
    final completer = Completer<String?>();
    var remaining = urls.length;
    for (final url in urls) {
      pingBaseUrl(url, probeTimeout: dur).then((ok) {
        if (ok && !completer.isCompleted) {
          completer.complete(url);
        } else {
          remaining--;
          if (remaining == 0 && !completer.isCompleted) {
            completer.complete(null);
          }
        }
      });
    }
    return completer.future;
  }

  /// Parallel hybrid route resolution:
  /// Tier 1: Races all local LAN / Hotspot IPs simultaneously (< 750 ms).
  /// Tier 2: Races mDNS / Tailscale / Remote HTTPS simultaneously if offline locally.
  Future<String?> resolveBestBaseUrl(ReceiverDevice device) async {
    final all = device.candidateBaseUrls();
    final localUrls = <String>[];
    final remoteUrls = <String>[];

    final hotspotUrl = 'http://192.168.137.1:${device.port}';
    void addLocal(String u) {
      if (!localUrls.contains(u)) localUrls.add(u);
    }

    for (final u in all) {
      final isRemoteOrMdns = (device.remoteUrl != null && u.startsWith(device.remoteUrl!)) ||
          (device.mdnsHost != null && u.contains(device.mdnsHost!)) ||
          (device.tailscaleIp != null && u.contains(device.tailscaleIp!)) ||
          u.startsWith('https://');
      if (isRemoteOrMdns) {
        if (!remoteUrls.contains(u)) remoteUrls.add(u);
      } else {
        addLocal(u);
      }
    }
    addLocal(hotspotUrl);

    // Move last active local route to the front for immediate connection
    final active = device.activeBaseUrl;
    if (active != null && localUrls.remove(active)) {
      localUrls.insert(0, active);
    }

    final hitLocal = await _raceFirstReachable(
      localUrls,
      const Duration(milliseconds: 1800),
    );
    if (hitLocal != null) return hitLocal;

    final hitRemote = await _raceFirstReachable(
      remoteUrls,
      const Duration(milliseconds: 5000),
    );
    if (hitRemote == null) {
      resetConnections();
    }
    return hitRemote;
  }

  /// Races candidate pairing URLs (local LAN/Hotspot first, then mDNS/Remote HTTPS)
  /// so QR pairing succeeds right away without stalling 7s on a dead route.
  Future<String?> resolveBestPairingUrl(List<String> candidates) async {
    final local = <String>[];
    final remote = <String>[];
    for (final raw in candidates) {
      final u = raw.trim().replaceAll(RegExp(r'/+$'), '');
      if (u.isEmpty) continue;
      if (u.startsWith('https://') || u.contains('.local')) {
        if (!remote.contains(u)) remote.add(u);
      } else {
        if (!local.contains(u)) local.add(u);
      }
    }
    final hitLocal = await _raceFirstReachable(local, const Duration(milliseconds: 1800));
    if (hitLocal != null) return hitLocal;
    return _raceFirstReachable(remote, const Duration(milliseconds: 8000));
  }

  Future<Map<String, dynamic>> getStatusByUrl(String baseUrl) async {
    final resp = await _http
        .get(Uri.parse('$baseUrl/api/status'))
        .timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    return Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
  }

  Future<Map<String, dynamic>> getStatus(String host, int port) =>
      getStatusByUrl('http://$host:$port');

  Future<ReceiverDevice> pairByUrl({
    required String baseUrl,
    required String pin,
    required String deviceName,
    required String platform,
    String? fallbackRemoteUrl,
  }) async {
    final cleanBase = baseUrl.replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$cleanBase/api/pair');
    final resp = await _http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'pin': pin.trim(),
            'device_name': deviceName,
            'platform': platform,
          }),
        )
        .timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    final parsed = Uri.parse(cleanBase);
    final localIps = ((data['local_ips'] as List?) ?? [])
        .map((e) => e.toString())
        .toList();
    final port = (data['port'] as num?)?.toInt() ??
        (parsed.hasPort ? parsed.port : (parsed.scheme == 'https' ? 443 : 8765));

    final remoteFromServer = data['remote_url']?.toString();
    final effectiveRemote =
        (remoteFromServer != null && remoteFromServer.isNotEmpty)
            ? remoteFromServer
            : (fallbackRemoteUrl ?? (parsed.scheme == 'https' ? cleanBase : null));

    return ReceiverDevice(
      serverId: (data['server_id'] ?? cleanBase).toString(),
      serverName: (data['server_name'] ?? 'smartprintpk PC').toString(),
      host: parsed.host,
      port: port,
      scheme: parsed.scheme,
      localIps: localIps,
      mdnsHost: data['mdns_host']?.toString(),
      tailscaleIp: data['tailscale_ip']?.toString(),
      remoteUrl: effectiveRemote,
      tunnelMode: (data['tunnel_mode'] ?? 'none').toString(),
      activeBaseUrl: cleanBase,
      selectedPrinter: data['selected_printer']?.toString(),
      printerConnected: true,
      deviceId: data['device_id']?.toString(),
      token: data['token']?.toString(),
    );
  }

  Future<ReceiverDevice> pair({
    required String host,
    required int port,
    required String pin,
    required String deviceName,
    required String platform,
    String? remoteUrl,
  }) =>
      pairByUrl(
        baseUrl: 'http://$host:$port',
        pin: pin,
        deviceName: deviceName,
        platform: platform,
        fallbackRemoteUrl: remoteUrl,
      );

  /// Refreshes latest network routes (LAN IPs, mDNS, Tailscale, Remote HTTPS) from API v2.0.
  Future<Map<String, dynamic>?> getConnectInfo(ReceiverDevice device) async {
    try {
      final resp = await _http
          .get(
            Uri.parse('${device.baseUrl}/api/connect-info'),
            headers: _headers(device.token),
          )
          .timeout(timeout);
      if (resp.statusCode != 200) return null;
      return Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    } catch (_) {
      return null;
    }
  }

  Future<(String?, List<PrinterInfo>)> getPrinters(ReceiverDevice device) async {
    final uri = Uri.parse('${device.baseUrl}/api/printers');
    final resp = await _http.get(uri, headers: _headers(device.token)).timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    final selected = data['selected_printer']?.toString();
    final list = ((data['printers'] as List?) ?? [])
        .map((e) => PrinterInfo.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    return (selected, list);
  }

  Future<void> selectPrinter(ReceiverDevice device, String printerName) async {
    final uri = Uri.parse('${device.baseUrl}/api/printers/select');
    final resp = await _http
        .post(
          uri,
          headers: {
            ..._headers(device.token),
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'printer_name': printerName}),
        )
        .timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
  }

  Future<PrintJob> submitPrintJob({
    required ReceiverDevice device,
    required File file,
    required String displayFilename,
    required PrintSettings settings,
    String? printerName,
  }) async {
    final uri = Uri.parse('${device.baseUrl}/api/print');
    final req = http.MultipartRequest('POST', uri);
    req.headers.addAll(_headers(device.token));
    req.fields.addAll(settings.toFormFields());
    if (printerName != null && printerName.isNotEmpty) {
      req.fields['printer_name'] = printerName;
    }
    req.files.add(
      await http.MultipartFile.fromPath(
        'file',
        file.path,
        filename: displayFilename.isNotEmpty ? displayFilename : p.basename(file.path),
      ),
    );

    final streamed = await _http.send(req).timeout(const Duration(seconds: 45));
    final resp = await http.Response.fromStream(streamed);
    if (resp.statusCode != 202 && resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    return PrintJob.fromJson(data);
  }

  Future<List<PrintJob>> getJobs(ReceiverDevice device) async {
    final uri = Uri.parse('${device.baseUrl}/api/jobs');
    final resp = await _http.get(uri, headers: _headers(device.token)).timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    return ((data['jobs'] as List?) ?? [])
        .map((e) => PrintJob.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<PrintJob> getJob(ReceiverDevice device, String jobId) async {
    final uri = Uri.parse('${device.baseUrl}/api/jobs/$jobId');
    final resp = await _http.get(uri, headers: _headers(device.token)).timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    return PrintJob.fromJson(Map<String, dynamic>.from(jsonDecode(resp.body) as Map));
  }

  Future<PrintJob> cancelJob(ReceiverDevice device, String jobId) async {
    final uri = Uri.parse('${device.baseUrl}/api/jobs/$jobId');
    final resp = await _http.delete(uri, headers: _headers(device.token)).timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    return getJob(device, jobId);
  }
}
