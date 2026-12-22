import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/status_badge.dart';
import 'connectivity_screen.dart';
import 'qr_scanner_screen.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  Future<void> _scanQr(BuildContext context, AppState state) async {
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScannerScreen()),
    );
    if (raw == null || !context.mounted) return;
    final ok = await state.pairFromQr(raw);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ok
                ? 'Paired via QR! (${state.activeRouteLabel})'
                : (state.lastError ?? 'QR pairing failed'),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          // Connection Summary Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: (state.serverOnline ? AppTheme.success : AppTheme.warning)
                              .withOpacity(0.14),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: Icon(
                          state.serverOnline ? Icons.laptop_windows : Icons.cloud_off_rounded,
                          color: state.serverOnline ? AppTheme.success : AppTheme.warning,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              state.activeReceiver?.serverName ?? 'Not paired yet',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                            ),
                            Text(
                              state.activeReceiver?.baseUrl ??
                                  'Scan QR on smartprintpk Windows to connect',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      StatusBadge(
                        label: state.serverOnline ? state.activeRouteLabel : 'Offline',
                        color: state.serverOnline ? AppTheme.success : AppTheme.danger,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: () => _scanQr(context, state),
                          icon: const Icon(Icons.qr_code_scanner, size: 18),
                          label: const Text('Scan QR'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(builder: (_) => const ConnectivityScreen()),
                          ),
                          icon: const Icon(Icons.wifi_find_rounded, size: 18),
                          label: const Text('Manage'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // Printers Section
          if (state.printers.isNotEmpty) ...[
            _sectionLabel(context, 'Active Printer'),
            Card(
              child: Column(
                children: state.printers.map((pr) {
                  final isSelected = state.selectedPrinter?.name == pr.name;
                  return RadioListTile<String>(
                    value: pr.name,
                    groupValue: state.selectedPrinter?.name,
                    onChanged: (_) => state.selectPrinter(pr),
                    title: Text(
                      pr.name,
                      style: TextStyle(
                        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                    subtitle: Text(
                      '${pr.statusText} • ${pr.capabilities.supportsColor ? "Color & B&W" : "Monochrome"}'
                      '${pr.capabilities.maxDpi > 0 ? " • ${pr.capabilities.maxDpi} DPI" : ""}',
                      style: theme.textTheme.bodySmall,
                    ),
                  );
                }).toList(),
              ),
            ),
            const SizedBox(height: 20),
          ],

          // Appearance
          _sectionLabel(context, 'Appearance'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Theme Mode', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<ThemeMode>(
                      segments: const [
                        ButtonSegment(
                          value: ThemeMode.system,
                          icon: Icon(Icons.brightness_auto, size: 16),
                          label: Text('Auto'),
                        ),
                        ButtonSegment(
                          value: ThemeMode.light,
                          icon: Icon(Icons.light_mode, size: 16),
                          label: Text('Light'),
                        ),
                        ButtonSegment(
                          value: ThemeMode.dark,
                          icon: Icon(Icons.dark_mode, size: 16),
                          label: Text('Dark'),
                        ),
                      ],
                      selected: {state.themeMode},
                      onSelectionChanged: (s) => state.setThemeMode(s.first),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // Saved Print Presets
          _sectionLabel(context, 'Favourite Print Presets'),
          Card(
            child: state.presets.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: Text('No presets saved yet. Save one from Print Settings.'),
                  )
                : Column(
                    children: state.presets.map((preset) {
                      return ListTile(
                        leading: const Icon(Icons.tune_rounded),
                        title: Text(preset.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text(preset.settings.summary(), style: theme.textTheme.bodySmall),
                        trailing: IconButton(
                          tooltip: 'Delete preset',
                          icon: const Icon(Icons.delete_outline, size: 20),
                          onPressed: () => state.deletePreset(preset.id),
                        ),
                        onTap: () {
                          state.updateSettings(preset.settings);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Default preset set: ${preset.name}')),
                          );
                        },
                      );
                    }).toList(),
                  ),
          ),
          const SizedBox(height: 20),

          // Privacy & Storage
          _sectionLabel(context, 'Privacy & Local Storage'),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.verified_user_outlined, color: AppTheme.success),
                  title: Text('100% On-Device Processing'),
                  subtitle: Text(
                    'Aadhaar cards, document scans, and Photo Studio AI edits run locally on your phone with zero cloud uploads.',
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: const Text('Clear Temporary Files'),
                  subtitle: const Text('Deletes cached preview images & temp exports'),
                  onTap: () async {
                    final count = await state.clearTemporaryFiles();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Cleared $count temporary item(s).')),
                      );
                    }
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.history_toggle_off_rounded),
                  title: const Text('Clear Completed Job History'),
                  subtitle: const Text('Keeps active and failed jobs intact'),
                  onTap: () async {
                    await state.clearCompletedHistory();
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Completed job history cleared.')),
                      );
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),

          // About
          _sectionLabel(context, 'About'),
          const Card(
            child: ListTile(
              leading: Icon(Icons.info_outline_rounded),
              title: Text('smartprintpk Mobile'),
              subtitle: Text('Version 3.0.0 • Compatible with smartprintpk Windows Receiver API v2.0'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text.toUpperCase(),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 0.7,
              fontSize: 11,
            ),
      ),
    );
  }
}
