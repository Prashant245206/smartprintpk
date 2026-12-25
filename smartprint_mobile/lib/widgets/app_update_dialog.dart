import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';

import '../services/app_update_service.dart';
import '../theme/app_theme.dart';

/// Shows an in-app prompt when an official GitHub Release is newer than the
/// installed version, downloads the APK with live progress, and launches the
/// Android package installer.
class AppUpdateDialog extends StatefulWidget {
  final AppUpdateInfo update;
  final AppUpdateService service;

  const AppUpdateDialog({
    super.key,
    required this.update,
    this.service = const AppUpdateService(),
  });

  static Future<void> show(
    BuildContext context,
    AppUpdateInfo update, {
    AppUpdateService service = const AppUpdateService(),
  }) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AppUpdateDialog(update: update, service: service),
    );
  }

  @override
  State<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends State<AppUpdateDialog> {
  bool _downloading = false;
  double? _progress;
  int _receivedBytes = 0;
  int? _totalBytes;
  File? _downloadedApk;
  ApkInstallCheck? _installCheck;
  String? _savedDownloadLocation;
  String? _statusMessage;
  String? _error;

  String _formatBytes(int bytes) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _startDownloadAndInstall() async {
    setState(() {
      _downloading = true;
      _progress = 0;
      _receivedBytes = 0;
      _totalBytes = widget.update.apkSizeBytes;
      _error = null;
      _statusMessage = 'Downloading smartprintpk v${widget.update.version}...';
    });

    try {
      final file = await widget.service.downloadReleaseApk(
        widget.update,
        onProgress: (p, received, total) {
          if (!mounted) return;
          setState(() {
            _progress = p;
            _receivedBytes = received;
            _totalBytes = total;
          });
        },
      );

      if (!mounted) return;
      setState(() {
        _downloading = false;
        _downloadedApk = file;
        _statusMessage = 'Download complete. Opening Android installer...';
      });

      await _launchInstaller(file);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = 'Update download failed: $e';
        _statusMessage = null;
      });
    }
  }

  Future<void> _launchInstaller(File file, {bool bypassSignatureCheck = false}) async {
    final check = await widget.service.inspectApkCompatibility(file);
    if (!mounted) return;

    if (!check.canRequestInstalls) {
      setState(() {
        _installCheck = check;
        _statusMessage = null;
        _error = 'Allow "Install unknown apps" for smartprintpk, then tap Install Update again.';
      });
      return;
    }

    if (!bypassSignatureCheck && !check.signatureMatches) {
      final savedLoc = await widget.service.saveApkToDownloads(file, widget.update.version);
      if (!mounted) return;
      setState(() {
        _installCheck = check;
        _savedDownloadLocation = savedLoc;
        _statusMessage = savedLoc != null
            ? 'Saved update APK to $savedLoc'
            : null;
        _error =
            'Signing certificate mismatch: your installed app has a different signing key than this release. '
            'Android blocks overwriting across different keys with "App not installed".\n\n'
            '${savedLoc != null ? 'The new APK is already saved in $savedLoc. ' : ''}'
            'Uninstall old smartprintpk once, then install the saved APK from Files / Downloads.';
      });
      return;
    }

    final result = await widget.service.installDownloadedApk(file);
    if (!mounted) return;
    if (result.type == ResultType.done) {
      setState(() {
        _installCheck = check;
        _error = null;
        _statusMessage = 'Installer opened. Tap "Update / Install" to complete.';
      });
    } else {
      setState(() {
        _installCheck = check;
        _error = result.message.isNotEmpty
            ? result.message
            : 'Could not launch package installer. Allow "Install unknown apps" for smartprintpk and tap Install Update.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final info = widget.update;
    final sizeText = info.apkSizeLabel ??
        (_totalBytes != null ? _formatBytes(_totalBytes!) : null);

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(22, 20, 22, 8),
      contentPadding: const EdgeInsets.fromLTRB(22, 4, 22, 16),
      title: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              gradient: AppTheme.heroGradient,
              borderRadius: BorderRadius.circular(11),
            ),
            child: const Icon(Icons.system_update_rounded, color: Colors.white, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Update Available (v${info.version})',
                  style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                ),
                Text(
                  'Current: v${AppVersion.version}${sizeText != null ? ' • $sizeText' : ''}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (info.notes.isNotEmpty) ...[
                Text(
                  "What's New",
                  style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withOpacity(0.55),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    info.notes,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.35),
                  ),
                ),
                const SizedBox(height: 12),
              ] else ...[
                const Text(
                  'A new official release of smartprintpk is ready with improvements and bug fixes.',
                ),
                const SizedBox(height: 12),
              ],
              if (!Platform.isAndroid)
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primary.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'iOS does not allow in-app sideloaded updates. Download the new smartprintpk.ipa from the release link below.',
                    style: TextStyle(fontSize: 12.5),
                  ),
                ),
              if (_downloading) ...[
                LinearProgressIndicator(value: _progress),
                const SizedBox(height: 8),
                Text(
                  _totalBytes != null && _totalBytes! > 0
                      ? 'Downloading ${_formatBytes(_receivedBytes)} / ${_formatBytes(_totalBytes!)} (${((_progress ?? 0) * 100).round()}%)'
                      : 'Downloading ${_formatBytes(_receivedBytes)}...',
                  style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
              if (_statusMessage != null && !_downloading) ...[
                const SizedBox(height: 6),
                Text(
                  _statusMessage!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.success,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: AppTheme.danger,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              if (!Platform.isAndroid ? false : (_downloadedApk != null || _error != null)) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (_installCheck != null && !_installCheck!.canRequestInstalls)
                      FilledButton.tonalIcon(
                        onPressed: () => widget.service.openUnknownSourcesSettings(),
                        icon: const Icon(Icons.security_rounded, size: 16),
                        label: const Text('Allow Install Permission', style: TextStyle(fontSize: 12)),
                      ),
                    if (_downloadedApk != null && _savedDownloadLocation == null)
                      TextButton.icon(
                        onPressed: () async {
                          final loc = await widget.service.saveApkToDownloads(_downloadedApk!, info.version);
                          if (mounted && loc != null) {
                            setState(() => _savedDownloadLocation = loc);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Saved to $loc')),
                            );
                          }
                        },
                        icon: const Icon(Icons.save_alt_rounded, size: 16),
                        label: const Text('Save to Downloads', style: TextStyle(fontSize: 12)),
                      ),
                    TextButton.icon(
                      onPressed: () async {
                        final url = widget.update.apkDownloadUrl ?? widget.update.releaseUrl;
                        await Clipboard.setData(ClipboardData(text: url));
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('APK download link copied.')),
                          );
                        }
                      },
                      icon: const Icon(Icons.link_rounded, size: 16),
                      label: const Text('Copy APK Link', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: _downloading
          ? [
              TextButton(
                onPressed: null,
                child: const Text('Downloading...'),
              ),
            ]
          : [
              TextButton(
                onPressed: () async {
                  await widget.service.skipVersion(info.version);
                  if (context.mounted) Navigator.of(context).pop();
                },
                child: const Text('Skip'),
              ),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Later'),
              ),
              if (!Platform.isAndroid)
                FilledButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: info.releaseUrl));
                    if (context.mounted) {
                      Navigator.of(context).pop();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Release URL copied to clipboard.')),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('Copy Release Link'),
                )
              else if (_downloadedApk != null)
                FilledButton.icon(
                  onPressed: () => _launchInstaller(
                    _downloadedApk!,
                    bypassSignatureCheck: _installCheck != null && !_installCheck!.signatureMatches,
                  ),
                  icon: const Icon(Icons.install_mobile_rounded, size: 18),
                  label: Text(
                    _installCheck != null && !_installCheck!.signatureMatches
                        ? 'Try Install Anyway'
                        : 'Install Update',
                  ),
                )
              else
                FilledButton.icon(
                  onPressed: _startDownloadAndInstall,
                  icon: const Icon(Icons.download_rounded, size: 18),
                  label: const Text('Update Now'),
                ),
            ],
    );
  }
}
