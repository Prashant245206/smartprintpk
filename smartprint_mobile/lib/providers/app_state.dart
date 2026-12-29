import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:uuid/uuid.dart';

import '../models/document_item.dart';
import '../models/print_job.dart';
import '../models/print_preset.dart';
import '../models/print_settings.dart';
import '../models/printer_info.dart';
import '../models/receiver_device.dart';
import '../services/api_client.dart';
import '../services/discovery_service.dart';
import '../services/document_service.dart';
import '../services/notification_service.dart';
import '../services/pdf_tools_service.dart';
import '../services/qr_parser.dart';
import '../services/storage_service.dart';

class AppState extends ChangeNotifier {
  final StorageService storage = StorageService();
  final DiscoveryService discovery = DiscoveryService();
  final SmartPrintApiClient api = const SmartPrintApiClient();
  final DocumentService docService = DocumentService();
  final PdfToolsService pdfTools = PdfToolsService();
  final NotificationService notifications = NotificationService();
  final _uuid = const Uuid();

  List<ReceiverDevice> savedReceivers = [];
  List<ReceiverDevice> discoveredReceivers = [];
  ReceiverDevice? activeReceiver;
  List<PrinterInfo> printers = [];
  PrinterInfo? selectedPrinter;

  bool serverOnline = false;
  bool printerConnected = false;
  bool needsRePair = false;
  bool isDiscovering = false;
  bool isSubmitting = false;
  String activeRouteLabel = 'Offline';
  String? lastError;

  List<DocumentItem> documents = [];
  List<PrintJob> serverJobs = [];
  List<PrintJob> printHistory = [];
  List<PrintPreset> presets = [];
  PrintSettings currentSettings = const PrintSettings();
  ThemeMode themeMode = ThemeMode.system;

  Timer? _pollTimer;
  StreamSubscription? _shareSub;
  bool _flushingOutbox = false;
  final Map<String, String> _lastNotifiedState = {};

  Future<void> init() async {
    await notifications.init();
    savedReceivers = await storage.loadReceivers();
    final activeId = await storage.loadActiveServerId();
    if (activeId != null) {
      activeReceiver = savedReceivers.cast<ReceiverDevice?>().firstWhere(
            (r) => r?.serverId == activeId,
            orElse: () => savedReceivers.isNotEmpty ? savedReceivers.first : null,
          );
    } else if (savedReceivers.isNotEmpty) {
      activeReceiver = savedReceivers.first;
    }

    documents = await storage.loadDocuments();
    printHistory = await storage.loadHistory();
    presets = await storage.loadPresets();
    currentSettings = await storage.loadLastSettings();
    final savedTheme = await storage.loadThemeMode();
    themeMode = savedTheme == 'light'
        ? ThemeMode.light
        : savedTheme == 'dark'
            ? ThemeMode.dark
            : ThemeMode.system;
    notifyListeners();

    _listenForSharedFiles();

    if (activeReceiver != null) {
      await refreshConnectionAndJobs();
    } else {
      unawaited(discoverReceivers());
    }
    _startPolling();
  }

  void _listenForSharedFiles() {
    try {
      _shareSub = ReceiveSharingIntent.instance.getMediaStream().listen(
        (shared) => _handleSharedMedia(shared),
        onError: (_) {},
      );
      ReceiveSharingIntent.instance.getInitialMedia().then(
        (shared) {
          if (shared.isNotEmpty) _handleSharedMedia(shared);
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  Future<void> _handleSharedMedia(List<SharedMediaFile> files) async {
    for (final sf in files) {
      final f = File(sf.path);
      final doc = await docService.importLocalFile(f);
      if (doc != null) {
        documents.insert(0, doc);
      }
    }
    await storage.saveDocuments(documents);
    notifyListeners();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (activeReceiver == null) return;
      final hasActive = serverJobs.any((j) => j.isActive) ||
          printHistory.any((j) => j.isQueuedOffline);
      if (hasActive || !serverOnline) {
        refreshConnectionAndJobs(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _shareSub?.cancel();
    super.dispose();
  }

  // ---- Connectivity (Local + Hotspot + Tailscale + Remote HTTPS) ----

  Future<void> discoverReceivers() async {
    isDiscovering = true;
    lastError = null;
    notifyListeners();
    try {
      discoveredReceivers = await discovery.discover();
    } catch (e) {
      lastError = 'Discovery failed: $e';
    } finally {
      isDiscovering = false;
      notifyListeners();
    }
  }

  Future<bool> pairFromQr(
    String rawQrValue, {
    String deviceName = 'smartprintpk Mobile',
  }) async {
    final parsed = ParsedQrPairing.tryParse(rawQrValue);
    if (parsed == null) {
      lastError = 'Invalid smartprintpk QR code.';
      notifyListeners();
      return false;
    }
    if (parsed.pin == null || parsed.pin!.length < 4) {
      lastError = 'QR code does not include a Pairing PIN.';
      notifyListeners();
      return false;
    }
    final candidates = <String>[
      parsed.baseUrl,
      ...parsed.extraLocalUrls,
      if (parsed.scheme == 'http') 'http://smartprintpk.local:${parsed.port}',
      if (parsed.scheme == 'http') 'http://192.168.137.1:${parsed.port}',
      if (parsed.remoteUrl != null && parsed.remoteUrl!.isNotEmpty) parsed.remoteUrl!,
    ];
    final reachable = await api.resolveBestPairingUrl(candidates);
    return pairWithUrl(
      baseUrl: reachable ?? parsed.baseUrl,
      pin: parsed.pin!,
      deviceName: deviceName,
      remoteUrl: parsed.remoteUrl,
    );
  }

  Future<bool> pairWithUrl({
    required String baseUrl,
    required String pin,
    String deviceName = 'smartprintpk Mobile',
    String? remoteUrl,
  }) async {
    lastError = null;
    notifyListeners();
    try {
      final platform = Platform.isIOS
          ? 'ios'
          : Platform.isAndroid
              ? 'android'
              : 'mobile';
      // Try primary URL first; if unreachable and remoteUrl exists, fall back to remoteUrl
      ReceiverDevice paired;
      try {
        paired = await api.pairByUrl(
          baseUrl: baseUrl,
          pin: pin,
          deviceName: deviceName,
          platform: platform,
          fallbackRemoteUrl: remoteUrl,
        );
      } catch (primaryErr) {
        if (remoteUrl != null && remoteUrl.isNotEmpty && remoteUrl != baseUrl) {
          paired = await api.pairByUrl(
            baseUrl: remoteUrl,
            pin: pin,
            deviceName: deviceName,
            platform: platform,
            fallbackRemoteUrl: remoteUrl,
          );
        } else {
          rethrow;
        }
      }
      savedReceivers.removeWhere((r) => r.serverId == paired.serverId);
      savedReceivers.insert(0, paired);
      activeReceiver = paired;
      activeRouteLabel = paired.activeRouteLabel;
      await storage.saveReceivers(savedReceivers);
      await storage.saveActiveServerId(paired.serverId);
      await refreshConnectionAndJobs();
      return true;
    } catch (e) {
      lastError = e.toString();
      notifyListeners();
      return false;
    }
  }

  Future<bool> pairWithReceiver({
    required String host,
    required int port,
    required String pin,
    String deviceName = 'smartprintpk Mobile',
    String? remoteUrl,
  }) async {
    final cleanHost = host.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanRemote =
        (remoteUrl?.trim().isEmpty == true) ? null : remoteUrl?.trim().replaceAll(RegExp(r'/+$'), '');

    String primaryBase = '';
    if (cleanHost.isNotEmpty) {
      if (cleanHost.startsWith('http://') || cleanHost.startsWith('https://')) {
        primaryBase = cleanHost;
      } else if (cleanHost.contains(':') && !cleanHost.contains('[')) {
        primaryBase = 'http://$cleanHost';
      } else {
        primaryBase = 'http://$cleanHost:$port';
      }
    }

    final candidates = <String>[
      if (primaryBase.isNotEmpty) primaryBase,
      if (cleanRemote != null && cleanRemote.isNotEmpty) cleanRemote,
    ];
    final reachable = candidates.length > 1
        ? await api.resolveBestPairingUrl(candidates)
        : (candidates.isNotEmpty ? candidates.first : null);

    return pairWithUrl(
      baseUrl: reachable ?? (primaryBase.isNotEmpty ? primaryBase : (cleanRemote ?? 'http://192.168.137.1:$port')),
      pin: pin,
      deviceName: deviceName,
      remoteUrl: cleanRemote,
    );
  }

  Future<void> updateReceiverRemoteUrl(ReceiverDevice device, String remoteUrl) async {
    final cleaned = remoteUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final updated = device.copyWith(remoteUrl: cleaned.isEmpty ? null : cleaned);
    final idx = savedReceivers.indexWhere((r) => r.serverId == device.serverId);
    if (idx >= 0) savedReceivers[idx] = updated;
    if (activeReceiver?.serverId == device.serverId) activeReceiver = updated;
    await storage.saveReceivers(savedReceivers);
    notifyListeners();
    await refreshConnectionAndJobs();
  }

  Future<void> switchReceiver(ReceiverDevice device) async {
    activeReceiver = device;
    await storage.saveActiveServerId(device.serverId);
    await refreshConnectionAndJobs();
  }

  Future<void> removeSavedReceiver(ReceiverDevice device) async {
    savedReceivers.removeWhere((r) => r.serverId == device.serverId);
    await storage.removeReceiverToken(device.serverId);
    await storage.saveReceivers(savedReceivers);
    if (activeReceiver?.serverId == device.serverId) {
      activeReceiver = savedReceivers.isNotEmpty ? savedReceivers.first : null;
      await storage.saveActiveServerId(activeReceiver?.serverId);
      serverOnline = false;
      printerConnected = false;
      needsRePair = false;
      activeRouteLabel = 'Offline';
      printers = [];
      selectedPrinter = null;
    }
    notifyListeners();
  }

  Future<void> refreshConnectionAndJobs({bool silent = false}) async {
    final initialRec = activeReceiver;
    if (initialRec == null) return;
    ReceiverDevice rec = initialRec;
    try {
      // Hybrid failover: probes LAN -> smartprintpk.local -> Tailscale -> Remote HTTPS
      var reachableUrl = await api.resolveBestBaseUrl(rec);

      // Self-heal DHCP IP changes automatically via fast LAN/Hotspot discovery
      if (reachableUrl == null) {
        try {
          final found = await discovery.discover(timeout: const Duration(milliseconds: 1300));
          ReceiverDevice? match = found.cast<ReceiverDevice?>().firstWhere(
                (d) => d?.serverId == initialRec.serverId,
                orElse: () => null,
              );
          match ??= (found.length == 1) ? found.first : null;
          if (match != null) {
            final healedIps = <String>{
              match.host,
              ...match.localIps,
              ...rec.localIps,
            }.toList();
            rec = rec.copyWith(
              host: match.host,
              port: match.port,
              localIps: healedIps,
              mdnsHost: match.mdnsHost ?? rec.mdnsHost,
              tailscaleIp: match.tailscaleIp ?? rec.tailscaleIp,
              remoteUrl: match.remoteUrl ?? rec.remoteUrl,
              activeBaseUrl: 'http://${match.host}:${match.port}',
            );
            reachableUrl = await api.resolveBestBaseUrl(rec);
          }
        } catch (_) {}
      }

      if (reachableUrl == null) {
        serverOnline = false;
        printerConnected = false;
        needsRePair = false;
        activeRouteLabel = 'Offline';
        if (!silent) {
          lastError =
              'Cannot reach Windows receiver. Check Wi-Fi/Hotspot, Windows Firewall (Fix Firewall!), or Remote URL.';
        }
        notifyListeners();
        return;
      }

      if (rec.activeBaseUrl != reachableUrl) {
        rec = rec.copyWith(activeBaseUrl: reachableUrl);
      }
      final status = await api.getStatusByUrl(reachableUrl);
      serverOnline = status['online'] == true;
      printerConnected = status['printer_connected'] == true;
      activeRouteLabel = rec.routeLabelFor(reachableUrl);

      // Update saved route metadata from /api/status (API v2.0)
      final newIps = ((status['local_ips'] as List?) ?? []).map((e) => e.toString()).toList();
      rec = rec.copyWith(
        localIps: newIps.isNotEmpty ? newIps : rec.localIps,
        mdnsHost: status['mdns_host']?.toString() ?? rec.mdnsHost,
        tailscaleIp: status['tailscale_ip']?.toString() ?? rec.tailscaleIp,
        remoteUrl: status['remote_url']?.toString() ?? rec.remoteUrl,
        tunnelMode: status['tunnel_mode']?.toString() ?? rec.tunnelMode,
        activeBaseUrl: reachableUrl,
      );
      activeReceiver = rec;
      final idx = savedReceivers.indexWhere((r) => r.serverId == rec.serverId);
      if (idx >= 0) savedReceivers[idx] = rec;
      unawaited(storage.saveReceivers(savedReceivers));

      if (rec.isPaired) {
        final results = await Future.wait([
          api.getPrinters(rec),
          api.getJobs(rec),
        ]);
        final printerRes = results[0] as (String?, List<PrinterInfo>);
        final selName = printerRes.$1;
        final list = printerRes.$2;
        final jobs = results[1] as List<PrintJob>;

        printers = list;
        selectedPrinter = list.cast<PrinterInfo?>().firstWhere(
              (pr) => pr?.name == selName,
              orElse: () => list.isNotEmpty ? list.first : null,
            );
        if (selectedPrinter != null) {
          printerConnected = selectedPrinter!.isConnected;
          currentSettings = currentSettings.clampToCapabilities(
            selectedPrinter!.capabilities,
          );
        }

        serverJobs = jobs;
        _mergeJobsIntoHistory(jobs);
        needsRePair = false;

        // Auto-flush any offline outbox jobs now that the receiver is back online!
        unawaited(_flushOfflineOutbox());
      } else {
        needsRePair = true;
        activeRouteLabel = 'Tap to Pair';
      }
      if (!silent) lastError = null;
    } on ApiException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403) {
        serverOnline = true;
        printerConnected = false;
        needsRePair = true;
        activeRouteLabel = 'Needs Pairing';
        lastError = 'Device unpaired on Windows. Scan QR or enter Pairing PIN to reconnect.';
      } else {
        serverOnline = false;
        printerConnected = false;
        activeRouteLabel = 'Offline';
        if (!silent) lastError = e.message;
      }
    } catch (e) {
      serverOnline = false;
      printerConnected = false;
      activeRouteLabel = 'Offline';
      if (!silent) lastError = e.toString();
    }
    notifyListeners();
  }

  Future<void> _flushOfflineOutbox() async {
    if (_flushingOutbox || !serverOnline || activeReceiver == null || !activeReceiver!.isPaired) {
      return;
    }
    final queued = printHistory.where((j) => j.isQueuedOffline).toList();
    if (queued.isEmpty) return;
    _flushingOutbox = true;
    try {
      for (final job in queued) {
        final path = job.cachedLocalPath;
        if (path == null || !await File(path).exists()) {
          printHistory.removeWhere((h) => h.id == job.id);
          continue;
        }
        final settings = job.settingsSnapshot != null
            ? PrintSettings.fromJson(job.settingsSnapshot!)
            : currentSettings;
        final submitted = await api.submitPrintJob(
          device: activeReceiver!,
          file: File(path),
          displayFilename: job.filename,
          settings: settings,
          printerName: job.printerName.isNotEmpty ? job.printerName : selectedPrinter?.name,
        );
        printHistory.removeWhere((h) => h.id == job.id);
        printHistory.insert(
          0,
          submitted.copyWith(cachedLocalPath: path, settingsSnapshot: settings.toJson()),
        );
        notifications.notifyJobStatus(
          id: submitted.id.hashCode,
          title: 'Queued Job Sent',
          body: '${submitted.filename} uploaded automatically.',
        );
      }
      await storage.saveHistory(printHistory);
      notifyListeners();
    } catch (_) {
    } finally {
      _flushingOutbox = false;
    }
  }

  Future<void> selectPrinter(PrinterInfo printer) async {
    final rec = activeReceiver;
    if (rec == null || !rec.isPaired) return;
    await api.selectPrinter(rec, printer.name);
    selectedPrinter = printer;
    printerConnected = printer.isConnected;
    currentSettings = currentSettings.clampToCapabilities(printer.capabilities);
    await storage.saveLastSettings(currentSettings);
    notifyListeners();
  }

  void _mergeJobsIntoHistory(List<PrintJob> incoming) {
    final byId = <String, PrintJob>{for (final j in printHistory) j.id: j};
    for (final j in incoming) {
      final prev = byId[j.id];
      byId[j.id] = j.copyWith(
        cachedLocalPath: prev?.cachedLocalPath,
        settingsSnapshot: prev?.settingsSnapshot,
      );
      final prevState = _lastNotifiedState[j.id];
      if (prevState != j.status &&
          (j.isCompleted || j.isFailed || j.isCancelled)) {
        _lastNotifiedState[j.id] = j.status;
        notifications.notifyJobStatus(
          id: j.id.hashCode,
          title: 'smartprintpk: ${j.displayStatus}',
          body: '${j.filename} → ${j.printerName}',
        );
      }
    }
    printHistory = byId.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    storage.saveHistory(printHistory);
  }

  // ---- Print Settings & Presets ----

  Future<void> updateSettings(PrintSettings settings) async {
    currentSettings = selectedPrinter != null
        ? settings.clampToCapabilities(selectedPrinter!.capabilities)
        : settings;
    await storage.saveLastSettings(currentSettings);
    notifyListeners();
  }

  Future<void> savePreset(String name, PrintSettings settings) async {
    presets.insert(
      0,
      PrintPreset(id: _uuid.v4().substring(0, 8), name: name.trim(), settings: settings),
    );
    await storage.savePresets(presets);
    notifyListeners();
  }

  Future<void> deletePreset(String id) async {
    presets.removeWhere((p) => p.id == id);
    await storage.savePresets(presets);
    notifyListeners();
  }

  // ---- Documents ----

  Future<List<DocumentItem>> pickAndImportDocuments() async {
    final added = await docService.pickDocuments();
    if (added.isNotEmpty) {
      documents.insertAll(0, added);
      await storage.saveDocuments(documents);
      notifyListeners();
    }
    return added;
  }

  Future<DocumentItem> registerGeneratedPdf(
    File pdfFile,
    String displayName, {
    String category = 'pdf_tool',
  }) async {
    final stat = await pdfFile.stat();
    final item = DocumentItem(
      id: _uuid.v4().substring(0, 10),
      name: displayName.endsWith('.pdf') ? displayName : '$displayName.pdf',
      path: pdfFile.path,
      extension: 'pdf',
      sizeBytes: stat.size,
      addedAt: DateTime.now(),
      category: category,
    );
    documents.insert(0, item);
    await storage.saveDocuments(documents);
    notifyListeners();
    return item;
  }

  Future<DocumentItem> registerGeneratedImage(
    File imgFile,
    String displayName, {
    String category = 'scanned',
  }) async {
    final stat = await imgFile.stat();
    final ext = p.extension(displayName).replaceFirst('.', '').toLowerCase();
    final safeExt = ext.isEmpty ? 'jpg' : ext;
    final item = DocumentItem(
      id: _uuid.v4().substring(0, 10),
      name: displayName.contains('.') ? displayName : '$displayName.$safeExt',
      path: imgFile.path,
      extension: safeExt,
      sizeBytes: stat.size,
      addedAt: DateTime.now(),
      category: category,
    );
    documents.insert(0, item);
    await storage.saveDocuments(documents);
    notifyListeners();
    return item;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    final val = mode == ThemeMode.light
        ? 'light'
        : mode == ThemeMode.dark
            ? 'dark'
            : 'system';
    await storage.saveThemeMode(val);
    notifyListeners();
  }

  Future<int> clearTemporaryFiles() async {
    int deleted = 0;
    try {
      final tmp = await getTemporaryDirectory();
      if (await tmp.exists()) {
        await for (final entity in tmp.list()) {
          try {
            if (entity is File) {
              await entity.delete();
              deleted++;
            } else if (entity is Directory && entity.path.contains('smartprint')) {
              await entity.delete(recursive: true);
              deleted++;
            }
          } catch (_) {}
        }
      }
    } catch (_) {}
    return deleted;
  }

  Future<void> clearCompletedHistory() async {
    printHistory.removeWhere((j) => j.isCompleted);
    await storage.saveHistory(printHistory);
    notifyListeners();
  }

  Future<void> toggleFavoriteDoc(DocumentItem doc) async {
    final idx = documents.indexWhere((d) => d.id == doc.id);
    if (idx < 0) return;
    documents[idx] = documents[idx].copyWith(isFavorite: !documents[idx].isFavorite);
    await storage.saveDocuments(documents);
    notifyListeners();
  }

  Future<void> renameDoc(DocumentItem doc, String newName) async {
    final idx = documents.indexWhere((d) => d.id == doc.id);
    if (idx < 0) return;
    documents[idx] = await docService.renameDocument(doc, newName);
    await storage.saveDocuments(documents);
    notifyListeners();
  }

  Future<void> deleteDoc(DocumentItem doc) async {
    documents.removeWhere((d) => d.id == doc.id);
    await storage.saveDocuments(documents);
    await docService.deleteDocumentFile(doc);
    notifyListeners();
  }

  // ---- Printing (with automatic Offline Outbox fallback) ----

  Future<PrintJob?> printDocument(
    DocumentItem doc, {
    PrintSettings? overrideSettings,
    bool queueIfOffline = true,
  }) async {
    final rec = activeReceiver;
    if (rec == null || !rec.isPaired) {
      lastError = 'Scan the QR code on Windows to pair first.';
      notifyListeners();
      return null;
    }

    isSubmitting = true;
    lastError = null;
    notifyListeners();

    File? fileToSend;
    String nameToSend = doc.name;
    PrintSettings settings = overrideSettings ?? currentSettings;
    if (selectedPrinter != null) {
      settings = settings.clampToCapabilities(selectedPrinter!.capabilities);
    }

    try {
      fileToSend = File(doc.path);
      if (doc.isDocx || doc.isText) {
        fileToSend = await pdfTools.convertTextDocumentToPdf(doc);
        nameToSend = '${p.basenameWithoutExtension(doc.name)}.pdf';
      }

      var targetDevice = rec;
      if (!serverOnline) {
        final freshUrl = await api.resolveBestBaseUrl(rec);
        if (freshUrl != null && freshUrl != rec.activeBaseUrl) {
          targetDevice = rec.copyWith(activeBaseUrl: freshUrl);
          activeReceiver = targetDevice;
          serverOnline = true;
        }
      }

      PrintJob job;
      try {
        job = await api.submitPrintJob(
          device: targetDevice,
          file: fileToSend,
          displayFilename: nameToSend,
          settings: settings,
          printerName: selectedPrinter?.name,
        );
      } catch (firstErr) {
        if (firstErr is ApiException) rethrow;
        // Route may have switched (e.g. Wi-Fi <-> Hotspot <-> Remote); fail over once immediately
        final freshUrl = await api.resolveBestBaseUrl(targetDevice);
        if (freshUrl == null || freshUrl == targetDevice.baseUrl) rethrow;
        targetDevice = targetDevice.copyWith(activeBaseUrl: freshUrl);
        activeReceiver = targetDevice;
        serverOnline = true;
        job = await api.submitPrintJob(
          device: targetDevice,
          file: fileToSend,
          displayFilename: nameToSend,
          settings: settings,
          printerName: selectedPrinter?.name,
        );
      }

      final enriched = job.copyWith(
        cachedLocalPath: fileToSend.path,
        settingsSnapshot: settings.toJson(),
      );
      serverJobs.insert(0, enriched);
      printHistory.removeWhere((h) => h.id == enriched.id);
      printHistory.insert(0, enriched);
      await storage.saveHistory(printHistory);
      notifications.notifyJobStatus(
        id: enriched.id.hashCode,
        title: 'Print Job Sent',
        body: '${enriched.filename} accepted by smartprintpk.',
      );
      return enriched;
    } catch (e) {
      // Queue locally in offline outbox if receiver is temporarily asleep/unreachable
      if (queueIfOffline && fileToSend != null && e is! ApiException) {
        final now = DateTime.now();
        final queued = PrintJob(
          id: 'outbox_${_uuid.v4().substring(0, 8)}',
          filename: nameToSend,
          fileType: p.extension(nameToSend).replaceFirst('.', '').toLowerCase(),
          fileSizeBytes: await fileToSend.length(),
          printerName: selectedPrinter?.name ?? rec.selectedPrinter ?? 'Default Printer',
          mediaType: settings.mediaType.isEmpty ? null : settings.mediaType,
          paperSource: settings.paperSource.isEmpty ? null : settings.paperSource,
          borderless: settings.borderless,
          status: 'queued_offline',
          uploadCompleted: false,
          statusMessage: 'PC offline — will upload automatically when reachable.',
          createdAt: now,
          updatedAt: now,
          cachedLocalPath: fileToSend.path,
          settingsSnapshot: settings.toJson(),
        );
        printHistory.insert(0, queued);
        await storage.saveHistory(printHistory);
        lastError = 'Laptop unreachable — saved to Offline Queue (auto-sends when online).';
        notifyListeners();
        return queued;
      }
      lastError = e.toString();
      notifyListeners();
      return null;
    } finally {
      isSubmitting = false;
      notifyListeners();
    }
  }

  Future<void> cancelJob(PrintJob job) async {
    if (job.isQueuedOffline) {
      printHistory.removeWhere((h) => h.id == job.id);
      await storage.saveHistory(printHistory);
      notifyListeners();
      return;
    }
    final rec = activeReceiver;
    if (rec == null || !rec.isPaired) return;
    try {
      final updated = await api.cancelJob(rec, job.id);
      _mergeJobsIntoHistory([updated]);
      await refreshConnectionAndJobs(silent: true);
    } catch (e) {
      lastError = e.toString();
      notifyListeners();
    }
  }

  Future<void> retryJob(PrintJob job) async {
    final path = job.cachedLocalPath;
    if (path == null || !await File(path).exists()) {
      lastError = 'Original local file is no longer cached on device.';
      notifyListeners();
      return;
    }
    final tempDoc = DocumentItem(
      id: job.id,
      name: job.filename,
      path: path,
      extension: job.fileType,
      sizeBytes: job.fileSizeBytes,
      addedAt: DateTime.now(),
    );
    final settings = job.settingsSnapshot != null
        ? PrintSettings.fromJson(job.settingsSnapshot!)
        : currentSettings;
    if (job.isQueuedOffline) {
      printHistory.removeWhere((h) => h.id == job.id);
      await storage.saveHistory(printHistory);
    }
    await printDocument(tempDoc, overrideSettings: settings);
  }

  List<PrintJob> get pendingJobs => printHistory.where((j) => j.isActive).toList();
  List<PrintJob> get completedJobs => printHistory.where((j) => j.isCompleted).toList();
  List<PrintJob> get failedJobs => printHistory.where((j) => j.isFailed || j.isCancelled).toList();
  int get offlineOutboxCount => printHistory.where((j) => j.isQueuedOffline).length;
}
