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
          title: const Text('Print Queue & History'),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              onPressed: () => state.refreshConnectionAndJobs(),
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(text: 'Active (${state.pendingJobs.length})'),
              Tab(text: 'Done (${state.completedJobs.length})'),
              Tab(text: 'Failed (${state.failedJobs.length})'),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildList(context, state, state.pendingJobs, emptyMsg: 'No active or waiting jobs.'),
            _buildList(context, state, state.completedJobs, emptyMsg: 'No completed jobs yet.'),
            _buildList(context, state, state.failedJobs, emptyMsg: 'No failed or cancelled jobs.'),
          ],
        ),
      ),
    );
  }

  Widget _buildList(
    BuildContext context,
    AppState state,
    List<PrintJob> jobs, {
    required String emptyMsg,
  }) {
    if (jobs.isEmpty) {
      return Center(child: Text(emptyMsg, style: Theme.of(context).textTheme.bodyMedium));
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
            onRetry: (j.isFailed || j.isCancelled || j.isQueuedOffline) ? () => state.retryJob(j) : null,
          );
        },
      ),
    );
  }
}
