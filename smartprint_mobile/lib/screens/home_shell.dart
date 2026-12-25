import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/app_update_service.dart';
import '../widgets/app_update_dialog.dart';
import 'dashboard_screen.dart';
import 'documents_screen.dart';
import 'queue_screen.dart';
import 'settings_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _index = 0;
  bool _updateCheckInFlight = false;
  bool _updateDialogShown = false;
  bool _lastCheckSucceeded = false;
  DateTime? _lastUpdateCheckAt;
  final _updateService = const AppUpdateService();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.delayed(const Duration(milliseconds: 1800), _checkForReleaseUpdate);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<AppState>().refreshConnectionAndJobs(silent: true);
      final stale = _lastUpdateCheckAt == null ||
          DateTime.now().difference(_lastUpdateCheckAt!).inMinutes >= 10;
      if (!_updateDialogShown && (!_lastCheckSucceeded || stale)) {
        _checkForReleaseUpdate();
      }
    }
  }

  Future<void> _checkForReleaseUpdate() async {
    if (_updateCheckInFlight || _updateDialogShown || !mounted) return;
    _updateCheckInFlight = true;
    _lastUpdateCheckAt = DateTime.now();
    try {
      final enabled = await _updateService.isAutoCheckEnabled();
      if (!enabled || !mounted) {
        _lastCheckSucceeded = true;
        return;
      }

      try {
        final info = await _updateService.checkForReleaseUpdate(throwOnNetworkError: true);
        _lastCheckSucceeded = true;
        if (info == null || !mounted) return;
        _updateDialogShown = true;
        await AppUpdateDialog.show(context, info, service: _updateService);
      } catch (_) {
        // Offline or network hiccup — allow retry on next app resume.
        _lastCheckSucceeded = false;
      }
    } finally {
      _updateCheckInFlight = false;
    }
  }

  void _jumpTo(int i) => setState(() => _index = i.clamp(0, 3));

  @override
  Widget build(BuildContext context) {
    final pendingCount = context.select<AppState, int>((s) => s.pendingJobs.length);

    final screens = [
      DashboardScreen(onNavigate: _jumpTo),
      const DocumentsScreen(),
      const QueueScreen(),
      const SettingsScreen(),
    ];

    return Scaffold(
      body: IndexedStack(index: _index, children: screens),
      bottomNavigationBar: SafeArea(
        top: false,
        child: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: _jumpTo,
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home_rounded),
            label: 'Home',
          ),
          const NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder_rounded),
            label: 'Documents',
          ),
          NavigationDestination(
            icon: pendingCount > 0
                ? Badge(
                    label: Text('$pendingCount'),
                    child: const Icon(Icons.print_outlined),
                  )
                : const Icon(Icons.print_outlined),
            selectedIcon: pendingCount > 0
                ? Badge(
                    label: Text('$pendingCount'),
                    child: const Icon(Icons.print_rounded),
                  )
                : const Icon(Icons.print_rounded),
            label: 'Print Jobs',
          ),
          const NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: 'Settings',
          ),
        ],
        ),
      ),
    );
  }
}
