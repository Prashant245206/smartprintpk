import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/print_job.dart';
import '../theme/app_theme.dart';
import 'status_badge.dart';

class JobCard extends StatelessWidget {
  final PrintJob job;
  final VoidCallback? onCancel;
  final VoidCallback? onRetry;

  const JobCard({
    super.key,
    required this.job,
    this.onCancel,
    this.onRetry,
  });

  Color _statusColor() {
    if (job.isCompleted) return AppTheme.success;
    if (job.isFailed) return AppTheme.danger;
    if (job.isCancelled) return Colors.blueGrey;
    return AppTheme.warning;
  }

  @override
  Widget build(BuildContext context) {
    final timeStr = DateFormat('MMM d, HH:mm').format(job.createdAt);
    final color = _statusColor();
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  job.fileType == 'pdf' ? Icons.picture_as_pdf : Icons.image,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        job.filename,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        '${job.printerName} • $timeStr',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                StatusBadge(label: job.displayStatus, color: color),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                if (job.mediaType != null && job.mediaType!.isNotEmpty)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text(job.mediaType!, style: const TextStyle(fontSize: 10)),
                  ),
                if (job.renderDpi != null)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('${job.renderDpi} DPI', style: const TextStyle(fontSize: 10)),
                  ),
                if (job.borderless)
                  const Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('Borderless', style: TextStyle(fontSize: 10)),
                  ),
                _stepChip('Uploaded', job.uploadCompleted),
                _stepChip('Accepted', job.acceptedByWindows),
                _stepChip('Spooler', job.submittedToSpooler),
                _stepChip('Verified', job.physicalCompletionVerified),
              ],
            ),
            if (job.statusMessage.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                job.statusMessage,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if ((onCancel != null && job.isActive) ||
                (onRetry != null && (job.isFailed || job.isCancelled || job.isQueuedOffline))) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (onCancel != null && job.isActive)
                    TextButton.icon(
                      onPressed: onCancel,
                      icon: const Icon(Icons.cancel_outlined, size: 18),
                      label: const Text('Cancel'),
                    ),
                  if (onRetry != null && (job.isFailed || job.isCancelled || job.isQueuedOffline))
                    FilledButton.tonalIcon(
                      onPressed: onRetry,
                      icon: Icon(job.isQueuedOffline ? Icons.send : Icons.refresh, size: 18),
                      label: Text(job.isQueuedOffline ? 'Send Now' : 'Retry'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _stepChip(String label, bool done) {
    final c = done ? AppTheme.success : Colors.grey;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          done ? Icons.check_circle : Icons.radio_button_unchecked,
          size: 13,
          color: c,
        ),
        const SizedBox(width: 3),
        Text(label, style: TextStyle(fontSize: 11, color: c)),
      ],
    );
  }
}
