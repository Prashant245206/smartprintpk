import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/job_card.dart';
import '../widgets/printer_picker_sheet.dart';
import '../widgets/status_badge.dart';
import 'aadhaar_card_screen.dart';
import 'connectivity_screen.dart';
import 'document_scanner_screen.dart';
import 'image_tools_screen.dart';
import 'pdf_tools_screen.dart';
import 'photo_studio_screen.dart';
import 'print_settings_screen.dart';
import 'qr_scanner_screen.dart';

class DashboardScreen extends StatefulWidget {
  final ValueChanged<int> onNavigate;

  const DashboardScreen({super.key, required this.onNavigate});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  bool _printerBannerMinimized = false;

  ValueChanged<int> get onNavigate => widget.onNavigate;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final pending = state.pendingJobs;
    final recentDocs = state.documents.take(4).toList();
    final recentHistory = state.printHistory.take(3).toList();
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                gradient: AppTheme.heroGradient,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(Icons.print_rounded, size: 18, color: Colors.white),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('smartprintpk', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                Text(
                  'Wireless Print & Studio',
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 10.5, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Pair via QR',
            icon: const Icon(Icons.qr_code_scanner_rounded),
            onPressed: () async {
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
            },
          ),
          IconButton(
            tooltip: 'Refresh status',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => state.refreshConnectionAndJobs(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => state.refreshConnectionAndJobs(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            // Hero Connection & Printer Status Card
            Container(
              decoration: BoxDecoration(
                gradient: isDark ? AppTheme.darkHeroGradient : AppTheme.heroGradient,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: isDark ? const Color(0xFF1E3A8A) : Colors.transparent,
                ),
                boxShadow: [
                  BoxShadow(
                    color: AppTheme.primary.withOpacity(isDark ? 0.18 : 0.25),
                    blurRadius: 20,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _printerBannerMinimized
                              ? (state.selectedPrinter?.name ?? 'No printer selected')
                              : (state.activeReceiver?.serverName ?? 'Windows Receiver'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      InkWell(
                        borderRadius: BorderRadius.circular(20),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const ConnectivityScreen()),
                        ),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: state.needsRePair
                                  ? const Color(0xFFFCD34D)
                                  : state.serverOnline
                                      ? const Color(0xFF34D399)
                                      : const Color(0xFFFCA5A5),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: state.needsRePair
                                      ? const Color(0xFFFCD34D)
                                      : state.serverOnline
                                          ? const Color(0xFF34D399)
                                          : const Color(0xFFFCA5A5),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                state.serverOnline ? state.activeRouteLabel : 'Offline',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_printerBannerMinimized) ...[
                        const SizedBox(width: 6),
                        InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => showPrinterPickerSheet(context, state),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.16),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: const Text(
                              'Switch',
                              style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => setState(() => _printerBannerMinimized = !_printerBannerMinimized),
                        child: Tooltip(
                          message: _printerBannerMinimized ? 'Expand active printer' : 'Minimize active printer',
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Icon(
                              _printerBannerMinimized
                                  ? Icons.keyboard_arrow_down_rounded
                                  : Icons.keyboard_arrow_up_rounded,
                              color: Colors.white70,
                              size: 20,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (!_printerBannerMinimized) ...[
                    const SizedBox(height: 4),
                    Text(
                      state.activeReceiver?.baseUrl ?? 'Tap QR icon to pair with smartprintpk Windows',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Colors.white.withOpacity(0.76), fontSize: 12),
                    ),
                    const SizedBox(height: 16),
                    InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => showPrinterPickerSheet(context, state),
                      child: Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.14),
                              borderRadius: BorderRadius.circular(13),
                            ),
                            child: const Icon(Icons.print_rounded, color: Colors.white, size: 22),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  state.selectedPrinter?.name ?? 'No printer selected',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                    fontSize: 15,
                                  ),
                                ),
                                Text(
                                  state.printerConnected
                                      ? 'Tap to switch printer • Ready'
                                      : (state.selectedPrinter?.statusText ?? 'Tap to select printer'),
                                  style: TextStyle(
                                    color: state.printerConnected
                                        ? const Color(0xFF6EE7B7)
                                        : const Color(0xFFFDE68A),
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TextButton.icon(
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.white,
                              backgroundColor: Colors.white.withOpacity(0.18),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                            ),
                            onPressed: () => showPrinterPickerSheet(context, state),
                            icon: const Icon(Icons.swap_horiz_rounded, size: 16),
                            label: const Text('Switch', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (state.offlineOutboxCount > 0) ...[
                    const SizedBox(height: 12),
                    StatusBadge(
                      label: '${state.offlineOutboxCount} job(s) waiting for PC',
                      color: const Color(0xFFFCD34D),
                      icon: Icons.schedule_rounded,
                    ),
                  ],
                  if (!state.serverOnline || state.needsRePair) ...[
                    const SizedBox(height: 10),
                    InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const ConnectivityScreen()),
                      ),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.22),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              state.needsRePair ? Icons.vpn_key_rounded : Icons.wifi_find_rounded,
                              color: const Color(0xFFFCD34D),
                              size: 16,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                state.needsRePair
                                    ? 'Tap to pair with smartprintpk Windows'
                                    : (state.discoveredReceivers.isNotEmpty
                                        ? 'Found ${state.discoveredReceivers.first.serverName} — tap to Pair'
                                        : (state.lastError ?? 'Not connected — tap to Scan QR or Discover PC')),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 11.5),
                              ),
                            ),
                            const SizedBox(width: 6),
                            const Icon(Icons.chevron_right_rounded, color: Colors.white70, size: 18),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),

            // 4 Core Action Cards
            const Text('Create & Print', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
            const SizedBox(height: 10),
            GridView.count(
              crossAxisCount: 2,
              crossAxisSpacing: 12,
              mainAxisSpacing: 12,
              childAspectRatio: 1.42,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _PrimaryActionCard(
                  icon: Icons.upload_file_rounded,
                  title: 'Print Document',
                  subtitle: 'PDF, image, DOCX, TXT',
                  color: AppTheme.primary,
                  onTap: () async {
                    final added = await state.pickAndImportDocuments();
                    if (added.isNotEmpty && context.mounted) {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => PrintSettingsScreen(document: added.first),
                        ),
                      );
                    }
                  },
                ),
                _PrimaryActionCard(
                  icon: Icons.document_scanner_rounded,
                  title: 'Scan Document',
                  subtitle: 'Auto-crop & Magic Color',
                  color: AppTheme.accentViolet,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const DocumentScannerScreen()),
                  ),
                ),
                _PrimaryActionCard(
                  icon: Icons.badge_rounded,
                  title: 'Aadhaar Print',
                  subtitle: 'Front & back on 1 page',
                  color: AppTheme.accentTeal,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const AadhaarCardScreen()),
                  ),
                ),
                _PrimaryActionCard(
                  icon: Icons.portrait_rounded,
                  title: 'Photo Studio',
                  subtitle: 'remove.bg, 1.2×1.5" & sheets',
                  color: const Color(0xFFDB2777),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const PhotoStudioScreen()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Secondary Quick Tools Strip
            Row(
              children: [
                Expanded(
                  child: _MiniToolPill(
                    icon: Icons.picture_as_pdf_rounded,
                    label: 'PDF Tools',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const PdfToolsScreen()),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _MiniToolPill(
                    icon: Icons.grid_view_rounded,
                    label: 'Photo Collage',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const ImageToolsScreen()),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),

            // Active Jobs Banner (only when jobs pending)
            if (pending.isNotEmpty) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Active Print Jobs (${pending.length})',
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5),
                  ),
                  TextButton(
                    onPressed: () => onNavigate(2),
                    child: const Text('View All'),
                  ),
                ],
              ),
              ...pending.take(2).map(
                    (j) => JobCard(
                      job: j,
                      onCancel: () => state.cancelJob(j),
                    ),
                  ),
              const SizedBox(height: 12),
            ],

            // Recent Documents
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Recent Documents', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
                TextButton(
                  onPressed: () => onNavigate(1),
                  child: const Text('See All'),
                ),
              ],
            ),
            if (recentDocs.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(22),
                  child: Column(
                    children: [
                      Icon(Icons.folder_open_rounded, size: 36, color: theme.colorScheme.outline),
                      const SizedBox(height: 8),
                      const Text('No documents yet', style: TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      Text(
                        'Import a PDF, scan a page, or create passport photos to get started.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              )
            else
              ...recentDocs.map(
                (doc) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                    leading: doc.isImage
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.file(
                              File(doc.path),
                              width: 42,
                              height: 42,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Icon(
                                Icons.image_rounded,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          )
                        : Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primary.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              doc.isPdf ? Icons.picture_as_pdf_rounded : Icons.description_rounded,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                    title: Text(doc.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    subtitle: Text(
                      '${doc.categoryLabel} • ${doc.formattedSize}',
                      style: theme.textTheme.bodySmall,
                    ),
                    trailing: FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => PrintSettingsScreen(document: doc),
                        ),
                      ),
                      child: const Text('Print', style: TextStyle(fontSize: 12.5)),
                    ),
                  ),
                ),
              ),

            if (recentHistory.isNotEmpty) ...[
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Recent Print Jobs', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
                  TextButton(
                    onPressed: () => onNavigate(2),
                    child: const Text('History'),
                  ),
                ],
              ),
              ...recentHistory.map(
                (j) => JobCard(
                  job: j,
                  onRetry: j.isFailed ? () => state.retryJob(j) : null,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PrimaryActionCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  const _PrimaryActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
                  ),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniToolPill extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _MiniToolPill({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 8),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
            ],
          ),
        ),
      ),
    );
  }
}
