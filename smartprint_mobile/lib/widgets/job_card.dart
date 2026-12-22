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

  String _explainStatus() {
    if (job.statusMessage.isNotEmpty) return job.statusMessage;
    if (job.isQueuedOffline) {
      return 'Waiting for Windows Receiver to come online. Will auto-send.';
    }
    if (job.isCompleted) {
      return job.physicalCompletionVerified
          ? 'Printer reported job completion.'
          : 'Cleared from Windows Print Spooler.';
    }
    if (job.isFailed) {
      return 'Print job failed on Windows. Check printer power, USB cable, or paper.';
    }
    if (job.isCancelled) {
      return 'Job cancelled before finishing.';
    }
    if (job.submittedToSpooler) {
      return 'Submitted to Windows Print Spooler.';
    }
    if (job.acceptedByWindows) {
      return 'Accepted by Windows Receiver and queued.';
    }
    return 'Uploading document to Windows Receiver...';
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
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Icon(
                    job.fileType == 'pdf' ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
                    color: color,
                    size: 20,
                  ),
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
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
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
                const SizedBox(width: 6),
                StatusBadge(label: job.displayStatus, color: color),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                _stepChip('Uploaded', job.uploadCompleted),
                _stepChip('Accepted', job.acceptedByWindows),
                _stepChip('Spooler', job.submittedToSpooler),
                if (job.physicalCompletionVerified)
                  _stepChip('Verified', true),
                if (job.mediaType != null && job.mediaType!.isNotEmpty)
                  _metaPill(job.mediaType!),
                if (job.renderDpi != null)
                  _metaPill('${job.renderDpi} DPI'),
                if (job.borderless)
                  _metaPill('Borderless'),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              _explainStatus(),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if ((onCancel != null && job.isActive) ||
                (onRetry != null && (job.isFailed || job.isCancelled || job.isQueuedOffline))) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (onCancel != null && job.isActive)
                    TextButton.icon(
                      onPressed: onCancel,
                      icon: const Icon(Icons.cancel_outlined, size: 17),
                      label: const Text('Cancel'),
                    ),
                  if (onRetry != null && (job.isFailed || job.isCancelled || job.isQueuedOffline))
                    FilledButton.tonalIcon(
                      onPressed: onRetry,
                      icon: Icon(job.isQueuedOffline ? Icons.send_rounded : Icons.refresh_rounded, size: 17),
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

  Widget _metaPill(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.blueGrey.withOpacity(0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(text, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600)),
    );
  }

  Widget _stepChip(String label, bool done) {
    final c = done ? AppTheme.success : Colors.grey;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          done ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
          size: 13,
          color: c,
        ),
        const SizedBox(width: 3),
        Text(label, style: TextStyle(fontSize: 11, color: c, fontWeight: FontWeight.w600)),
      ],
    );
  }
}
