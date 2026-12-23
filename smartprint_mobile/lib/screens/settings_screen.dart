import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/ai_photo_service.dart';
import '../services/app_update_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import '../widgets/app_update_dialog.dart';
import '../widgets/status_badge.dart';
import 'connectivity_screen.dart';
import 'qr_scanner_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _storage = StorageService();
  final _updateService = const AppUpdateService();
  final _removeBgCtrl = TextEditingController();
  final _geminiCtrl = TextEditingController();
  final _openaiCtrl = TextEditingController();
  AiProvider _defaultAiProvider = AiProvider.removebg;
  bool _hideRemoveBg = true;
  bool _hideGemini = true;
  bool _hideOpenAi = true;
  bool _hasRemoveBgKey = false;
  bool _hasGeminiKey = false;
  bool _hasOpenAiKey = false;
  bool _autoCheckUpdates = true;
  bool _checkingUpdates = false;

  @override
  void initState() {
    super.initState();
    _loadAiSettings();
  }

  Future<void> _loadAiSettings() async {
    final prov = await _storage.loadAiProvider();
    final rk = await _storage.loadAiApiKey(AiProvider.removebg.id) ?? '';
    final gk = await _storage.loadAiApiKey(AiProvider.gemini.id) ?? '';
    final ok = await _storage.loadAiApiKey(AiProvider.openai.id) ?? '';
    final autoUpdates = await _updateService.isAutoCheckEnabled();
    if (!mounted) return;
    setState(() {
      _defaultAiProvider = rk.trim().isNotEmpty && prov == 'gemini' && gk.trim().isEmpty
          ? AiProvider.removebg
          : AiProviderMeta.fromId(prov);
      _removeBgCtrl.text = rk;
      _geminiCtrl.text = gk;
      _openaiCtrl.text = ok;
      _hasRemoveBgKey = rk.trim().isNotEmpty;
      _hasGeminiKey = gk.trim().isNotEmpty;
      _hasOpenAiKey = ok.trim().isNotEmpty;
      _autoCheckUpdates = autoUpdates;
    });
  }

  Future<void> _checkForUpdatesManually() async {
    if (_checkingUpdates) return;
    setState(() => _checkingUpdates = true);
    try {
      final info = await _updateService.checkForReleaseUpdate(
        ignoreSkipped: true,
        throwOnNetworkError: true,
      );
      if (!mounted) return;
      if (info != null) {
        await _updateService.clearSkippedVersion();
        if (!mounted) return;
        await AppUpdateDialog.show(context, info, service: _updateService);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('smartprintpk v${AppVersion.version} is already up to date.'),
          ),
        );
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not check releases (offline?): $e')),
      );
    } finally {
      if (mounted) setState(() => _checkingUpdates = false);
    }
  }

  Future<void> _saveAiKeys() async {
    await _storage.saveAiProvider(_defaultAiProvider.id);
    await _storage.saveAiApiKey(AiProvider.removebg.id, _removeBgCtrl.text);
    await _storage.saveAiApiKey(AiProvider.gemini.id, _geminiCtrl.text);
    await _storage.saveAiApiKey(AiProvider.openai.id, _openaiCtrl.text);
    if (!mounted) return;
    setState(() {
      _hasRemoveBgKey = _removeBgCtrl.text.trim().isNotEmpty;
      _hasGeminiKey = _geminiCtrl.text.trim().isNotEmpty;
      _hasOpenAiKey = _openaiCtrl.text.trim().isNotEmpty;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Photo Studio API keys saved securely on-device.')),
    );
  }

  @override
  void dispose() {
    _removeBgCtrl.dispose();
    _geminiCtrl.dispose();
    _openaiCtrl.dispose();
    super.dispose();
  }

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

          // One-Time AI & Background Removal API Keys Card
          _sectionLabel(context, 'Photo Studio BG & AI Keys (One-Time Setup)'),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Default BG Provider', style: TextStyle(fontWeight: FontWeight.w600)),
                      if (_hasRemoveBgKey || _hasGeminiKey || _hasOpenAiKey)
                        StatusBadge(
                          label: '${_defaultAiProvider.label} Ready',
                          color: AppTheme.success,
                        ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<AiProvider>(
                      segments: const [
                        ButtonSegment(value: AiProvider.removebg, label: Text('remove.bg')),
                        ButtonSegment(value: AiProvider.gemini, label: Text('Gemini')),
                        ButtonSegment(value: AiProvider.openai, label: Text('OpenAI')),
                      ],
                      selected: {_defaultAiProvider},
                      onSelectionChanged: (s) => setState(() => _defaultAiProvider = s.first),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _removeBgCtrl,
                    obscureText: _hideRemoveBg,
                    decoration: InputDecoration(
                      labelText: 'remove.bg API Key (Recommended)',
                      hintText: 'Get free key at remove.bg/api',
                      prefixIcon: const Icon(Icons.auto_fix_high_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(_hideRemoveBg ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => setState(() => _hideRemoveBg = !_hideRemoveBg),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _geminiCtrl,
                    obscureText: _hideGemini,
                    decoration: InputDecoration(
                      labelText: 'Gemini API Key (Optional)',
                      hintText: 'AIza...',
                      prefixIcon: const Icon(Icons.key_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(_hideGemini ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => setState(() => _hideGemini = !_hideGemini),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _openaiCtrl,
                    obscureText: _hideOpenAi,
                    decoration: InputDecoration(
                      labelText: 'OpenAI GPT API Key (Optional)',
                      hintText: 'sk-...',
                      prefixIcon: const Icon(Icons.key_rounded),
                      suffixIcon: IconButton(
                        icon: Icon(_hideOpenAi ? Icons.visibility : Icons.visibility_off),
                        onPressed: () => setState(() => _hideOpenAi = !_hideOpenAi),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: _saveAiKeys,
                      icon: const Icon(Icons.save_rounded, size: 18),
                      label: const Text('Save API Keys'),
                    ),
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
                    'Aadhaar cards, document scans, and offline Photo Studio edits run locally on your phone with zero cloud uploads.',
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

          // About & App Updates
          _sectionLabel(context, 'About & App Updates'),
          Card(
            child: Column(
              children: [
                const ListTile(
                  leading: Icon(Icons.info_outline_rounded),
                  title: Text('smartprintpk Mobile'),
                  subtitle: Text(
                    'Version ${AppVersion.version} (build ${AppVersion.buildNumber}) • Windows Receiver API v2.0',
                  ),
                ),
                const Divider(height: 1),
                SwitchListTile(
                  secondary: const Icon(Icons.system_update_alt_rounded),
                  title: const Text('Auto-Check Release Updates'),
                  subtitle: const Text(
                    'Checks GitHub Releases on app launch (only notifies when an update is released)',
                  ),
                  value: _autoCheckUpdates,
                  onChanged: (val) async {
                    setState(() => _autoCheckUpdates = val);
                    await _updateService.setAutoCheckEnabled(val);
                  },
                ),
                const Divider(height: 1),
                ListTile(
                  leading: _checkingUpdates
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        )
                      : const Icon(Icons.cloud_download_outlined, color: AppTheme.primary),
                  title: const Text('Check for Updates Now'),
                  subtitle: const Text('Downloads & installs new official releases directly'),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: _checkingUpdates ? null : _checkForUpdatesManually,
                ),
              ],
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
