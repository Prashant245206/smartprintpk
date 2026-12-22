import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/document_item.dart';
import '../models/print_job.dart';
import '../models/print_preset.dart';
import '../models/print_settings.dart';
import '../models/receiver_device.dart';

class StorageService {
  static const _keyReceivers = 'saved_receivers_v1';
  static const _keyActiveServerId = 'active_server_id_v1';
  static const _keyDocs = 'documents_v1';
  static const _keyHistory = 'print_history_v1';
  static const _keyPresets = 'print_presets_v1';
  static const _keyLastSettings = 'last_settings_v1';
  static const _keyThemeMode = 'theme_mode_v1';
  static const _keyAiProvider = 'ai_provider_v1';
  static const _keyAiKeyPrefix = 'ai_api_key_';
  static const _keyTokenPrefix = 'receiver_token_';

  final FlutterSecureStorage _secure = const FlutterSecureStorage();
  SharedPreferences? _prefs;

  Future<SharedPreferences> _getPrefs() async {
    _prefs ??= await SharedPreferences.getInstance();
    return _prefs!;
  }

  // ---- Paired Receivers & Secure Tokens ----

  Future<List<ReceiverDevice>> loadReceivers() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_keyReceivers);
    if (raw == null || raw.isEmpty) return [];
    final list = (jsonDecode(raw) as List)
        .map((e) => ReceiverDevice.fromJson(Map<String, dynamic>.from(e)))
        .toList();
    final hydrated = <ReceiverDevice>[];
    for (final dev in list) {
      final tok = await _secure.read(key: '$_keyTokenPrefix${dev.serverId}');
      hydrated.add(dev.copyWith(token: tok));
    }
    return hydrated;
  }

  Future<void> saveReceivers(List<ReceiverDevice> devices) async {
    final prefs = await _getPrefs();
    await prefs.setString(
      _keyReceivers,
      jsonEncode(devices.map((d) => d.toJson()).toList()),
    );
    for (final d in devices) {
      if (d.token != null && d.token!.isNotEmpty) {
        await _secure.write(
          key: '$_keyTokenPrefix${d.serverId}',
          value: d.token,
        );
      }
    }
  }

  Future<void> removeReceiverToken(String serverId) async {
    await _secure.delete(key: '$_keyTokenPrefix$serverId');
  }

  Future<String?> loadActiveServerId() async {
    final prefs = await _getPrefs();
    return prefs.getString(_keyActiveServerId);
  }

  Future<void> saveActiveServerId(String? id) async {
    final prefs = await _getPrefs();
    if (id == null) {
      await prefs.remove(_keyActiveServerId);
    } else {
      await prefs.setString(_keyActiveServerId, id);
    }
  }

  // ---- Documents ----

  Future<List<DocumentItem>> loadDocuments() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_keyDocs);
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List)
        .map((e) => DocumentItem.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<void> saveDocuments(List<DocumentItem> docs) async {
    final prefs = await _getPrefs();
    await prefs.setString(
      _keyDocs,
      jsonEncode(docs.map((d) => d.toJson()).toList()),
    );
  }

  // ---- Print History ----

  Future<List<PrintJob>> loadHistory() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_keyHistory);
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List)
        .map((e) => PrintJob.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<void> saveHistory(List<PrintJob> jobs) async {
    final prefs = await _getPrefs();
    final trimmed = jobs.take(150).toList();
    await prefs.setString(
      _keyHistory,
      jsonEncode(trimmed.map((j) => j.toJson()).toList()),
    );
  }

  // ---- Favorite Print Presets ----

  Future<List<PrintPreset>> loadPresets() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_keyPresets);
    if (raw == null || raw.isEmpty) {
      return [
        PrintPreset(
          id: 'default_a4_bw',
          name: 'A4 B&W Fast',
          settings: const PrintSettings(
            paperSize: 'A4',
            orientation: 'portrait',
            colorMode: 'monochrome',
            quality: 'draft',
            scaling: 'fit',
          ),
        ),
        PrintPreset(
          id: 'default_a4_hq',
          name: 'A4 Sharp Text',
          settings: const PrintSettings(
            paperSize: 'A4',
            orientation: 'portrait',
            colorMode: 'monochrome',
            quality: 'high',
            scaling: 'fit',
          ),
        ),
        PrintPreset(
          id: 'default_2up',
          name: 'Eco 2-Up Notes',
          settings: const PrintSettings(
            paperSize: 'A4',
            orientation: 'landscape',
            colorMode: 'monochrome',
            quality: 'normal',
            pagesPerSheet: 2,
          ),
        ),
        PrintPreset(
          id: 'default_glossy_photo',
          name: 'Glossy Photo 600 DPI',
          settings: const PrintSettings(
            paperSize: 'A4',
            mediaType: 'Glossy Paper',
            orientation: 'portrait',
            colorMode: 'color',
            quality: 'photo',
            borderless: true,
            scaling: 'fill',
          ),
        ),
      ];
    }
    return (jsonDecode(raw) as List)
        .map((e) => PrintPreset.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<void> savePresets(List<PrintPreset> presets) async {
    final prefs = await _getPrefs();
    await prefs.setString(
      _keyPresets,
      jsonEncode(presets.map((p) => p.toJson()).toList()),
    );
  }

  // ---- Last Used Print Settings ----

  Future<PrintSettings> loadLastSettings() async {
    final prefs = await _getPrefs();
    final raw = prefs.getString(_keyLastSettings);
    if (raw == null || raw.isEmpty) return const PrintSettings();
    return PrintSettings.fromJson(Map<String, dynamic>.from(jsonDecode(raw)));
  }

  Future<void> saveLastSettings(PrintSettings settings) async {
    final prefs = await _getPrefs();
    await prefs.setString(_keyLastSettings, jsonEncode(settings.toJson()));
  }

  // ---- Appearance (light | dark | system) ----

  Future<String> loadThemeMode() async {
    final prefs = await _getPrefs();
    return prefs.getString(_keyThemeMode) ?? 'system';
  }

  Future<void> saveThemeMode(String mode) async {
    final prefs = await _getPrefs();
    await prefs.setString(_keyThemeMode, mode);
  }

  // ---- Optional Cloud AI Provider & Encrypted API Keys (Photo Studio) ----

  Future<String> loadAiProvider() async {
    final prefs = await _getPrefs();
    return prefs.getString(_keyAiProvider) ?? 'gemini';
  }

  Future<void> saveAiProvider(String provider) async {
    final prefs = await _getPrefs();
    await prefs.setString(_keyAiProvider, provider);
  }

  Future<String?> loadAiApiKey(String provider) async {
    return _secure.read(key: '$_keyAiKeyPrefix$provider');
  }

  Future<void> saveAiApiKey(String provider, String apiKey) async {
    final trimmed = apiKey.trim();
    if (trimmed.isEmpty) {
      await _secure.delete(key: '$_keyAiKeyPrefix$provider');
    } else {
      await _secure.write(key: '$_keyAiKeyPrefix$provider', value: trimmed);
    }
  }
}
