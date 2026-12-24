import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Central version descriptor — keep synced with pubspec.yaml & android/app/build.gradle.
class AppVersion {
  static const String version = '3.4.0';
  static const int buildNumber = 12;
  static const String display = '$version+$buildNumber';
}

class AppUpdateInfo {
  final String version;
  final String tagName;
  final String title;
  final String notes;
  final String releaseUrl;
  final String? apkDownloadUrl;
  final int? apkSizeBytes;
  final DateTime? publishedAt;

  const AppUpdateInfo({
    required this.version,
    required this.tagName,
    required this.title,
    required this.notes,
    required this.releaseUrl,
    this.apkDownloadUrl,
    this.apkSizeBytes,
    this.publishedAt,
  });

  String? get apkSizeLabel {
    final bytes = apkSizeBytes;
    if (bytes == null || bytes <= 0) return null;
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  /// Parses GitHub `/releases/latest` JSON. Returns null for drafts,
  /// pre-releases, or releases without a parseable semantic version tag.
  static AppUpdateInfo? fromGitHubJson(Map<String, dynamic> json) {
    if (json['draft'] == true || json['prerelease'] == true) {
      return null;
    }

    final rawTag = (json['tag_name'] ?? '').toString().trim();
    final cleanVersion = AppUpdateService.normalizeVersion(rawTag);
    if (cleanVersion == null) return null;

    String? apkUrl;
    int? apkSize;
    final assets = json['assets'];
    if (assets is List) {
      for (final item in assets) {
        if (item is! Map) continue;
        final name = (item['name'] ?? '').toString().toLowerCase();
        final url = (item['browser_download_url'] ?? '').toString().trim();
        if (url.isEmpty || !name.endsWith('.apk')) continue;
        apkUrl = url;
        final rawSize = item['size'];
        apkSize = rawSize is int ? rawSize : int.tryParse('$rawSize');
        if (name == 'smartprintpk.apk') {
          break; // Preferred canonical asset name
        }
      }
    }

    final titleRaw = (json['name'] ?? '').toString().trim();
    final notesRaw = (json['body'] ?? '').toString().trim();
    final htmlUrl = (json['html_url'] ??
            'https://github.com/Prashant245206/smartprintpk/releases/latest')
        .toString()
        .trim();
    final publishedRaw = json['published_at']?.toString();

    return AppUpdateInfo(
      version: cleanVersion,
      tagName: rawTag,
      title: titleRaw.isNotEmpty ? titleRaw : 'smartprintpk $rawTag',
      notes: notesRaw,
      releaseUrl: htmlUrl,
      apkDownloadUrl: apkUrl,
      apkSizeBytes: apkSize,
      publishedAt: publishedRaw != null ? DateTime.tryParse(publishedRaw) : null,
    );
  }
}

/// Checks GitHub Releases (`releases/latest`) for official published updates
/// and handles in-app APK download + Android installer launch.
/// Never triggers on unreleased main-branch commits or pre-releases.
class AppUpdateService {
  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/Prashant245206/smartprintpk/releases/latest';
  static const String _prefSkippedVersion = 'smartprint_skipped_update_version';
  static const String _prefAutoCheck = 'smartprint_auto_check_updates';

  const AppUpdateService();

  /// Normalizes strings like `"v3.3.0"`, `"V3.3.0+9"`, `"3.3.0-hotfix"` -> `"3.3.0"`.
  static String? normalizeVersion(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    if (s.startsWith('v') || s.startsWith('V')) {
      s = s.substring(1).trim();
    }
    final plusIdx = s.indexOf('+');
    if (plusIdx != -1) s = s.substring(0, plusIdx);
    final dashIdx = s.indexOf('-');
    if (dashIdx != -1) s = s.substring(0, dashIdx);

    final parts = s.split('.');
    if (parts.isEmpty || parts.length > 4) return null;
    for (final part in parts) {
      if (int.tryParse(part) == null) return null;
    }
    return parts.join('.');
  }

  /// Numeric semantic version comparison: true iff [remoteVersion] > [currentVersion].
  static bool isNewerVersion(String remoteVersion, String currentVersion) {
    final normRemote = normalizeVersion(remoteVersion);
    final normCurrent = normalizeVersion(currentVersion);
    if (normRemote == null || normCurrent == null) return false;

    final rParts = normRemote.split('.').map(int.parse).toList();
    final cParts = normCurrent.split('.').map(int.parse).toList();
    final len = rParts.length > cParts.length ? rParts.length : cParts.length;

    for (var i = 0; i < len; i++) {
      final r = i < rParts.length ? rParts[i] : 0;
      final c = i < cParts.length ? cParts[i] : 0;
      if (r > c) return true;
      if (r < c) return false;
    }
    return false;
  }

  Future<bool> isAutoCheckEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefAutoCheck) ?? true;
  }

  Future<void> setAutoCheckEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefAutoCheck, enabled);
  }

  Future<String?> getSkippedVersion() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_prefSkippedVersion);
  }

  Future<void> skipVersion(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefSkippedVersion, version);
  }

  Future<void> clearSkippedVersion() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefSkippedVersion);
  }

  /// Queries GitHub's latest published release.
  /// Returns null cleanly when offline, on timeout, when already up to date,
  /// or when [ignoreSkipped] is false and the user skipped this version.
  Future<AppUpdateInfo?> checkForReleaseUpdate({
    bool ignoreSkipped = false,
    bool throwOnNetworkError = false,
  }) async {
    try {
      final resp = await http.get(
        Uri.parse(latestReleaseApiUrl),
        headers: const {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'smartprintpk-mobile/${AppVersion.version}',
        },
      ).timeout(const Duration(seconds: 8));

      if (resp.statusCode == 404) {
        // No releases published yet.
        return null;
      }
      if (resp.statusCode != 200) {
        if (throwOnNetworkError) {
          throw Exception('GitHub returned HTTP ${resp.statusCode}');
        }
        return null;
      }

      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) return null;

      final info = AppUpdateInfo.fromGitHubJson(decoded);
      if (info == null) return null;
      if (!isNewerVersion(info.version, AppVersion.version)) return null;

      if (Platform.isAndroid && (info.apkDownloadUrl == null || info.apkDownloadUrl!.isEmpty)) {
        // Release exists but APK asset isn't attached yet (e.g. CI still building).
        return null;
      }

      if (!ignoreSkipped) {
        final skipped = await getSkippedVersion();
        if (skipped == info.version) return null;
      }

      return info;
    } catch (e) {
      if (throwOnNetworkError) rethrow;
      return null;
    }
  }

  /// Downloads the release APK into temporary cache with live progress callbacks.
  Future<File> downloadReleaseApk(
    AppUpdateInfo info, {
    required void Function(double? progress, int receivedBytes, int? totalBytes)
        onProgress,
  }) async {
    final url = info.apkDownloadUrl;
    if (url == null || url.isEmpty) {
      throw Exception('No APK asset attached to release ${info.tagName}.');
    }

    final tempDir = await getTemporaryDirectory();
    await _cleanupOldApks(tempDir);

    final targetPath = p.join(tempDir.path, 'smartprintpk_update_${info.version}.apk');
    final partPath = '$targetPath.part';
    final partFile = File(partPath);
    if (await partFile.exists()) {
      await partFile.delete();
    }

    final client = http.Client();
    IOSink? sink;
    try {
      final request = http.Request('GET', Uri.parse(url));
      request.headers['User-Agent'] = 'smartprintpk-mobile/${AppVersion.version}';
      final streamed = await client.send(request).timeout(const Duration(seconds: 25));

      if (streamed.statusCode != 200) {
        throw Exception('Download failed (HTTP ${streamed.statusCode}).');
      }

      final total = streamed.contentLength ?? info.apkSizeBytes;
      var received = 0;
      sink = partFile.openWrite();

      await for (final chunk in streamed.stream.timeout(const Duration(seconds: 30))) {
        sink.add(chunk);
        received += chunk.length;
        final progress = (total != null && total > 0)
            ? (received / total).clamp(0.0, 1.0).toDouble()
            : null;
        onProgress(progress, received, total);
      }

      await sink.flush();
      await sink.close();
      sink = null;

      // Verify APK file integrity (ZIP/APK header PK\x03\x04 and minimum size)
      final size = await partFile.length();
      if (size < 10 * 1024 * 1024) {
        throw Exception('Downloaded APK is incomplete (${(size / (1024 * 1024)).toStringAsFixed(1)} MB).');
      }
      final raf = await partFile.open();
      final header = await raf.read(4);
      await raf.close();
      if (header.length < 4 ||
          header[0] != 0x50 ||
          header[1] != 0x4B ||
          header[2] != 0x03 ||
          header[3] != 0x04) {
        throw Exception('Downloaded file is not a valid APK package.');
      }

      final finalFile = File(targetPath);
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      return await partFile.rename(targetPath);
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      if (await partFile.exists()) {
        try {
          await partFile.delete();
        } catch (_) {}
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  /// Launches the native Android APK installer for a downloaded APK file.
  Future<OpenResult> installDownloadedApk(File apkFile) async {
    return OpenFilex.open(
      apkFile.path,
      type: 'application/vnd.android.package-archive',
    );
  }

  Future<void> _cleanupOldApks(Directory tempDir) async {
    try {
      await for (final entity in tempDir.list()) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (name.startsWith('smartprintpk_update_') &&
              (name.endsWith('.apk') || name.endsWith('.part'))) {
            await entity.delete();
          }
        }
      }
    } catch (_) {}
  }
}
