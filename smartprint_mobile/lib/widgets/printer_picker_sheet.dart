import 'package:flutter/material.dart';

import '../models/printer_info.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../screens/connectivity_screen.dart';

/// 1-tap modal bottom sheet allowing users to pick any Windows printer
/// directly from Dashboard, Print Settings, Photo Studio, or e-Aadhaar.
Future<PrinterInfo?> showPrinterPickerSheet(
  BuildContext context,
  AppState state,
) async {
  if (state.printers.isEmpty && state.activeReceiver != null) {
    await state.refreshConnectionAndJobs(silent: true);
  }
  if (!context.mounted) return null;

  return showModalBottomSheet<PrinterInfo>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) {
      final printers = state.printers;
      final selectedName = state.selectedPrinter?.name;
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Select Printer',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      await state.refreshConnectionAndJobs();
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        showPrinterPickerSheet(context, state);
                      }
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('Refresh'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (state.activeReceiver == null || !state.serverOnline)
                ListTile(
                  leading: const Icon(Icons.cloud_off_rounded, color: AppTheme.warning),
                  title: const Text('Windows server not connected'),
                  subtitle: const Text('Connect to your laptop first to load printers'),
                  trailing: FilledButton(
                    onPressed: () {
                      Navigator.pop(ctx);
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const ConnectivityScreen()),
                      );
                    },
                    child: const Text('Connect'),
                  ),
                )
              else if (printers.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Center(child: Text('No printers found on Windows PC.')),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 360),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: printers.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final pr = printers[i];
                      final isSelected = pr.name == selectedName;
                      final caps = pr.capabilities;
                      return Card(
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                          side: BorderSide(
                            color: isSelected
                                ? AppTheme.primary
                                : Theme.of(ctx).dividerColor,
                            width: isSelected ? 1.8 : 1.0,
                          ),
                        ),
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: (pr.isConnected ? AppTheme.success : AppTheme.warning)
                                .withOpacity(0.14),
                            child: Icon(
                              Icons.print_rounded,
                              color: pr.isConnected ? AppTheme.success : AppTheme.warning,
                            ),
                          ),
                          title: Text(
                            pr.name,
                            style: TextStyle(
                              fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                            ),
                          ),
                          subtitle: Text(
                            '${pr.isConnected ? "Ready" : pr.statusText} • ${caps.supportsColor ? "Color" : "B&W"} • ${caps.maxDpi} DPI',
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: isSelected
                              ? const Icon(Icons.check_circle_rounded, color: AppTheme.primary)
                              : const Icon(Icons.chevron_right_rounded),
                          onTap: () async {
                            await state.selectPrinter(pr);
                            if (ctx.mounted) Navigator.pop(ctx, pr);
                          },
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
