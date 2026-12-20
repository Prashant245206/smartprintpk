import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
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
  final Duration timeout;

  const SmartPrintApiClient({this.timeout = const Duration(seconds: 12)});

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
        (isHttps ? const Duration(milliseconds: 3500) : const Duration(milliseconds: 1600));
    try {
      final resp = await http.get(Uri.parse('$baseUrl/api/ping')).timeout(dur);
      if (resp.statusCode == 200) return true;
      // Fallback for legacy v1.0 servers without /api/ping
      final st = await http.get(Uri.parse('$baseUrl/api/status')).timeout(dur);
      return st.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// Probes routes in priority order: Local LAN -> smartprintpk.local -> Tailscale -> Remote HTTPS.
  Future<String?> resolveBestBaseUrl(ReceiverDevice device) async {
    for (final candidate in device.candidateBaseUrls()) {
      if (await pingBaseUrl(candidate)) {
        return candidate;
      }
    }
    return null;
  }

  Future<Map<String, dynamic>> getStatusByUrl(String baseUrl) async {
    final resp = await http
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
    final resp = await http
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
      final resp = await http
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
    final resp = await http.get(uri, headers: _headers(device.token)).timeout(timeout);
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
    final resp = await http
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

    final streamed = await req.send().timeout(const Duration(seconds: 90));
    final resp = await http.Response.fromStream(streamed);
    if (resp.statusCode != 202 && resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    final data = Map<String, dynamic>.from(jsonDecode(resp.body) as Map);
    return PrintJob.fromJson(data);
  }

  Future<List<PrintJob>> getJobs(ReceiverDevice device) async {
    final uri = Uri.parse('${device.baseUrl}/api/jobs');
    final resp = await http.get(uri, headers: _headers(device.token)).timeout(timeout);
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
    final resp = await http.get(uri, headers: _headers(device.token)).timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    return PrintJob.fromJson(Map<String, dynamic>.from(jsonDecode(resp.body) as Map));
  }

  Future<PrintJob> cancelJob(ReceiverDevice device, String jobId) async {
    final uri = Uri.parse('${device.baseUrl}/api/jobs/$jobId');
    final resp = await http.delete(uri, headers: _headers(device.token)).timeout(timeout);
    if (resp.statusCode != 200) {
      throw ApiException(resp.statusCode, _extractError(resp));
    }
    return getJob(device, jobId);
  }
}
