import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/job_card.dart';
import '../widgets/status_badge.dart';
import 'print_settings_screen.dart';

class DashboardScreen extends StatelessWidget {
  final ValueChanged<int> onNavigate;

  const DashboardScreen({super.key, required this.onNavigate});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final pending = state.pendingJobs;
    final recentDocs = state.documents.take(4).toList();
    final recentHistory = state.printHistory.take(3).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('smartprintpk', style: TextStyle(fontWeight: FontWeight.bold)),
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
          padding: const EdgeInsets.all(16),
          children: [
            // Connection & Printer Status Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Windows Print Server',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
                        ),
                        StatusBadge(
                          label: state.serverOnline ? state.activeRouteLabel : 'Offline',
                          color: state.serverOnline ? AppTheme.success : AppTheme.danger,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      state.activeReceiver != null
                          ? '${state.activeReceiver!.serverName} (${state.activeReceiver!.baseUrl})'
                          : 'Tap Manage to scan the QR code on Windows',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    if (state.offlineOutboxCount > 0) ...[
                      const SizedBox(height: 8),
                      StatusBadge(
                        label: '${state.offlineOutboxCount} job(s) waiting for PC',
                        color: AppTheme.warning,
                        icon: Icons.schedule,
                      ),
                    ],
                    const Divider(height: 22),
                    Row(
                      children: [
                        const Icon(Icons.print, size: 22),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                state.selectedPrinter?.name ?? 'No printer selected',
                                style: const TextStyle(fontWeight: FontWeight.w600),
                              ),
                              Text(
                                state.printerConnected
                                    ? 'Connected & Ready'
                                    : (state.selectedPrinter?.statusText ?? 'Disconnected'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: state.printerConnected
                                      ? AppTheme.success
                                      : AppTheme.warning,
                                ),
                              ),
                            ],
                          ),
                        ),
                        TextButton(
                          onPressed: () => onNavigate(4),
                          child: const Text('Manage'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Quick Print Primary Button
            FilledButton.icon(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: state.isSubmitting
                  ? null
                  : () async {
                      final added = await state.pickAndImportDocuments();
                      if (added.isNotEmpty && context.mounted) {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => PrintSettingsScreen(document: added.first),
                          ),
                        );
                      }
                    },
              icon: const Icon(Icons.flash_on),
              label: Text(
                state.isSubmitting ? 'Submitting...' : 'Quick Print Document',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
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
              const SizedBox(height: 18),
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
              const SizedBox(height: 12),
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
                    'No documents yet. Tap "Quick Print Document" or share a file into SmartPrint.',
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

            const SizedBox(height: 14),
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
