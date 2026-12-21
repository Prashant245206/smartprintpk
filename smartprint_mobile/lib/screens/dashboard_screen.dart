import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/job_card.dart';
import '../widgets/status_badge.dart';
import 'aadhaar_card_screen.dart';
import 'document_scanner_screen.dart';
import 'print_settings_screen.dart';
import 'qr_scanner_screen.dart';

class DashboardScreen extends StatelessWidget {
  final ValueChanged<int> onNavigate;

  const DashboardScreen({super.key, required this.onNavigate});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final pending = state.pendingJobs;
    final recentDocs = state.documents.take(4).toList();
    final recentHistory = state.printHistory.take(3).toList();
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                gradient: AppTheme.heroGradient,
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(Icons.print, size: 17, color: Colors.white),
            ),
            const SizedBox(width: 10),
            const Text('smartprintpk', style: TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh status',
            icon: const Icon(Icons.refresh),
            onPressed: () => state.refreshConnectionAndJobs(),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => state.refreshConnectionAndJobs(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
          children: [
            // Gradient Hero Status Card
            Container(
              decoration: BoxDecoration(
                gradient: isDark ? AppTheme.darkHeroGradient : AppTheme.heroGradient,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: isDark ? const Color(0xFF1E3A8A) : Colors.transparent,
                ),
                boxShadow: [
                  BoxShadow(
                    color: AppTheme.primary.withOpacity(0.22),
                    blurRadius: 18,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        state.activeReceiver?.serverName ?? 'Windows Print Server',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: (state.serverOnline ? AppTheme.success : AppTheme.danger)
                              .withOpacity(0.22),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: state.serverOnline ? AppTheme.success : AppTheme.danger,
                          ),
                        ),
                        child: Text(
                          state.serverOnline ? state.activeRouteLabel : 'Offline',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    state.activeReceiver?.baseUrl ?? 'Scan QR on smartprintpk Windows to connect',
                    style: TextStyle(color: Colors.white.withOpacity(0.78), fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Colors.white.withOpacity(0.14),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.print_rounded, color: Colors.white),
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
                                  ? 'Connected & Ready'
                                  : (state.selectedPrinter?.statusText ?? 'Disconnected'),
                              style: TextStyle(
                                color: state.printerConnected
                                    ? const Color(0xFF6EE7B7)
                                    : const Color(0xFFFCD34D),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: Colors.white.withOpacity(0.14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        onPressed: () => onNavigate(4),
                        child: const Text('Manage'),
                      ),
                    ],
                  ),
                  if (state.offlineOutboxCount > 0) ...[
                    const SizedBox(height: 10),
                    StatusBadge(
                      label: '${state.offlineOutboxCount} job(s) waiting for PC',
                      color: AppTheme.warning,
                      icon: Icons.schedule,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),

            // 4-Tile Quick Actions Grid (with Hero Aadhaar / ID Card Print!)
            GridView.count(
              crossAxisCount: 2,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
              childAspectRatio: 1.92,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                _QuickTile(
                  icon: Icons.badge_rounded,
                  label: 'Aadhaar / ID Print',
                  subtitle: 'Front & Back • 1 page',
                  color: const Color(0xFF0EA5E9),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const AadhaarCardScreen()),
                  ),
                ),
                _QuickTile(
                  icon: Icons.flash_on_rounded,
                  label: 'Quick Print',
                  subtitle: 'PDF / Image / DOCX',
                  color: const Color(0xFF2563EB),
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
                _QuickTile(
                  icon: Icons.document_scanner_rounded,
                  label: 'Scan to PDF',
                  subtitle: 'ClearScanner filters',
                  color: const Color(0xFF7C3AED),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const DocumentScannerScreen()),
                  ),
                ),
                _QuickTile(
                  icon: Icons.qr_code_scanner_rounded,
                  label: 'Scan QR',
                  subtitle: 'Pair laptop in 1 tap',
                  color: const Color(0xFF10B981),
                  onTap: () async {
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
              ],
            ),
            const SizedBox(height: 18),

            // Favorite Print Presets
            if (state.presets.isNotEmpty) ...[
              const Text(
                'Favourite Print Settings',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 44,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: state.presets.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    final preset = state.presets[idx];
                    return ActionChip(
                      avatar: const Icon(Icons.tune, size: 16),
                      label: Text(preset.name),
                      onPressed: () {
                        state.updateSettings(preset.settings);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Applied preset: ${preset.name}')),
                        );
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Pending Jobs
            if (pending.isNotEmpty) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Pending Jobs (${pending.length})',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                  TextButton(
                    onPressed: () => onNavigate(3),
                    child: const Text('View Queue'),
                  ),
                ],
              ),
              ...pending.take(2).map(
                    (j) => JobCard(
                      job: j,
                      onCancel: () => state.cancelJob(j),
                    ),
                  ),
              const SizedBox(height: 10),
            ],

            // Recent Documents
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Recent Documents',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
                TextButton(
                  onPressed: () => onNavigate(1),
                  child: const Text('See All'),
                ),
              ],
            ),
            if (recentDocs.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'No documents yet. Tap "Quick Print", "Photo Collage", or share a file into smartprintpk.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              )
            else
              ...recentDocs.map(
                (doc) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Icon(
                      doc.isPdf
                          ? Icons.picture_as_pdf
                          : doc.isImage
                              ? Icons.image
                              : Icons.description,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    title: Text(doc.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text('${doc.extension.toUpperCase()} • ${doc.formattedSize}'),
                    trailing: FilledButton.tonal(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => PrintSettingsScreen(document: doc),
                        ),
                      ),
                      child: const Text('Print'),
                    ),
                  ),
                ),
              ),

            const SizedBox(height: 12),
            if (recentHistory.isNotEmpty) ...[
              const Text(
                'Recent Print History',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
              ),
              const SizedBox(height: 8),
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

class _QuickTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  const _QuickTile({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                    ),
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
