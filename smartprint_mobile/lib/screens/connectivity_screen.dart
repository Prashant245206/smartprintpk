import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/receiver_device.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/status_badge.dart';
import 'qr_scanner_screen.dart';

class ConnectivityScreen extends StatefulWidget {
  const ConnectivityScreen({super.key});

  @override
  State<ConnectivityScreen> createState() => _ConnectivityScreenState();
}

class _ConnectivityScreenState extends State<ConnectivityScreen> {
  final _ipCtrl = TextEditingController(text: '192.168.137.1');
  final _portCtrl = TextEditingController(text: '8765');
  final _pinCtrl = TextEditingController();
  final _remoteCtrl = TextEditingController();
  final _nameCtrl = TextEditingController(text: 'My Phone');

  @override
  void dispose() {
    _ipCtrl.dispose();
    _portCtrl.dispose();
    _pinCtrl.dispose();
    _remoteCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanQr() async {
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (raw == null || !mounted) return;
    final state = context.read<AppState>();
    final ok = await state.pairFromQr(
      raw,
      deviceName: _nameCtrl.text.trim().isEmpty ? 'smartprintpk Mobile' : _nameCtrl.text.trim(),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Paired via QR! Active route: ${state.activeRouteLabel}'
              : (state.lastError ?? 'QR pairing failed'),
        ),
      ),
    );
  }

  Future<void> _pair(String host, int port) async {
    final state = context.read<AppState>();
    final pin = _pinCtrl.text.trim();
    if (pin.length < 4) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter the Pairing PIN shown on smartprintpk Windows.')),
      );
      return;
    }
    final ok = await state.pairWithReceiver(
      host: host,
      port: port,
      pin: pin,
      deviceName: _nameCtrl.text.trim().isEmpty ? 'smartprintpk Mobile' : _nameCtrl.text.trim(),
      remoteUrl: _remoteCtrl.text.trim(),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? 'Paired successfully!' : (state.lastError ?? 'Pairing failed')),
      ),
    );
    if (ok) _pinCtrl.clear();
  }

  void _editRemoteUrl(ReceiverDevice d) {
    final ctrl = TextEditingController(text: d.remoteUrl ?? '');
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Remote URL (4G/5G / Other Wi-Fi)'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'https://xxxx.trycloudflare.com or http://100.x.y.z:8765',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              context.read<AppState>().updateReceiverRemoteUrl(d, ctrl.text);
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('Connectivity')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Hero QR Scan pairing button
          FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 15),
            ),
            onPressed: _scanQr,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text(
              'Scan QR Code on Windows Screen',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 10),

          // Auto Discovery
          FilledButton.tonalIcon(
            onPressed: state.isDiscovering ? null : () => state.discoverReceivers(),
            icon: state.isDiscovering
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.radar),
            label: Text(
              state.isDiscovering
                  ? 'Scanning Local Network & Hotspot...'
                  : 'Auto-Discover on Local Wi-Fi / Hotspot',
            ),
          ),
          const SizedBox(height: 12),

          if (state.discoveredReceivers.isNotEmpty) ...[
            const Text('Discovered Receivers', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            ...state.discoveredReceivers.map(
              (r) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: const Icon(Icons.laptop_windows),
                  title: Text(r.serverName),
                  subtitle: Text('${r.host}:${r.port} • ${r.selectedPrinter ?? "No printer"}'),
                  trailing: FilledButton.tonal(
                    onPressed: () {
                      _ipCtrl.text = r.host;
                      _portCtrl.text = r.port.toString();
                      if (r.remoteUrl != null) _remoteCtrl.text = r.remoteUrl!;
                    },
                    child: const Text('Use'),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Manual IP + Remote Fallback + PIN Pairing
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Manual Pairing', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: TextField(
                          controller: _ipCtrl,
                          decoration: const InputDecoration(labelText: 'Laptop IP or smartprintpk.local'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _portCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Port'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _remoteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Remote URL (optional — Tailscale / Cloudflare HTTPS)',
                      hintText: 'https://xxxx.trycloudflare.com',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _pinCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Pairing PIN'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _nameCtrl,
                          decoration: const InputDecoration(labelText: 'Device Name'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: () => _pair(
                        _ipCtrl.text.trim(),
                        int.tryParse(_portCtrl.text.trim()) ?? 8765,
                      ),
                      child: const Text('Pair & Save'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          // Saved Receivers (Hybrid Local + Remote)
          if (state.savedReceivers.isNotEmpty) ...[
            const Text('Saved Receivers', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            ...state.savedReceivers.map((ReceiverDevice d) {
              final active = state.activeReceiver?.serverId == d.serverId;
              return Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: Icon(Icons.devices, color: active ? AppTheme.primaryLight : null),
                  title: Text(d.serverName),
                  subtitle: Text(
                    '${d.host}:${d.port}'
                    '${d.remoteUrl != null ? "\nRemote: ${d.remoteUrl}" : ""}',
                  ),
                  isThreeLine: d.remoteUrl != null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Edit Remote URL',
                        icon: const Icon(Icons.cloud_outlined, size: 20),
                        onPressed: () => _editRemoteUrl(d),
                      ),
                      if (active)
                        StatusBadge(
                          label: state.serverOnline ? state.activeRouteLabel : 'Offline',
                          color: state.serverOnline ? AppTheme.success : AppTheme.warning,
                        )
                      else
                        TextButton(
                          onPressed: () => state.switchReceiver(d),
                          child: const Text('Select'),
                        ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => state.removeSavedReceiver(d),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],

          // Printer Selector
          if (state.printers.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text('Available Windows Printers', style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            ...state.printers.map(
              (pr) => Card(
                margin: const EdgeInsets.only(bottom: 6),
                child: RadioListTile<String>(
                  value: pr.name,
                  groupValue: state.selectedPrinter?.name,
                  onChanged: (_) => state.selectPrinter(pr),
                  title: Text(pr.name),
                  subtitle: Text(
                    '${pr.statusText} • ${pr.capabilities.supportsColor ? "Color" : "Monochrome"}'
                    '${pr.capabilities.maxDpi > 0 ? " • ${pr.capabilities.maxDpi} DPI" : ""}'
                    '${pr.isPreferredM1005 ? " • HP LaserJet M1005" : ""}',
                  ),
                ),
              ),
            ),
          ],

          const SizedBox(height: 14),
          const Card(
            child: ExpansionTile(
              title: Text('Connection Modes & Troubleshooting'),
              childrenPadding: EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                Text(
                  '• No Internet (Hotspot / Wi-Fi / USB): smartprintpk tries your local IP and smartprintpk.local first for zero-latency offline printing.\n'
                  '• Different Internet (4G/5G / Office Wi-Fi): Install Tailscale on both devices or click Tunnel in smartprintpk Windows, then tap the cloud icon on your saved receiver to save the Remote URL. The app fails over automatically!\n'
                  '• Windows Firewall: Click Allow inside smartprintpk Windows once.',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
