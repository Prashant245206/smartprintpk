import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/print_job.dart';
import '../providers/app_state.dart';
import '../widgets/job_card.dart';

class QueueScreen extends StatelessWidget {
  const QueueScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Print Jobs'),
          actions: [
            IconButton(
              tooltip: 'Refresh job status',
              icon: const Icon(Icons.refresh_rounded),
              onPressed: () => state.refreshConnectionAndJobs(),
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(text: 'Active (${state.pendingJobs.length})'),
              Tab(text: 'Completed (${state.completedJobs.length})'),
              Tab(text: 'Failed (${state.failedJobs.length})'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildList(
              context,
              state,
              state.pendingJobs,
              icon: Icons.hourglass_empty_rounded,
              title: 'All clear',
              emptyMsg: 'No sending, queued, or printing jobs right now.',
            ),
            _buildList(
              context,
              state,
              state.completedJobs,
              icon: Icons.check_circle_outline_rounded,
              title: 'No completed jobs yet',
              emptyMsg: 'Finished print jobs and timestamps will appear here.',
            ),
            _buildList(
              context,
              state,
              state.failedJobs,
              icon: Icons.error_outline_rounded,
              title: 'No failed jobs',
              emptyMsg: 'Cancelled or failed print jobs with retry options appear here.',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(
    BuildContext context,
    AppState state,
    List<PrintJob> jobs, {
    required IconData icon,
    required String title,
    required String emptyMsg,
  }) {
    if (jobs.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
              const SizedBox(height: 10),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
              const SizedBox(height: 4),
              Text(
                emptyMsg,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: () => state.refreshConnectionAndJobs(),
      child: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: jobs.length,
        itemBuilder: (_, idx) {
          final j = jobs[idx];
          return JobCard(
            job: j,
            onCancel: j.isActive ? () => state.cancelJob(j) : null,
            onRetry: (j.isFailed || j.isCancelled || j.isQueuedOffline)
                ? () => state.retryJob(j)
                : null,
          );
        },
      ),
    );
  }
}
