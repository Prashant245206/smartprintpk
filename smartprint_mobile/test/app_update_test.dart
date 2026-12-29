import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smartprint_mobile/services/app_update_service.dart';

void main() {
  test('AppUpdateService.normalizeVersion strips v prefix and build/prerelease suffixes', () {
    expect(AppUpdateService.normalizeVersion('v3.3.0'), '3.3.0');
    expect(AppUpdateService.normalizeVersion('V3.3.1+10'), '3.3.1');
    expect(AppUpdateService.normalizeVersion('3.4.0-beta.1'), '3.4.0');
    expect(AppUpdateService.normalizeVersion('release-3.3.0'), isNull);
    expect(AppUpdateService.normalizeVersion(''), isNull);
  });

  test('AppUpdateService.isNewerVersion compares semantic versions numerically', () {
    expect(AppUpdateService.isNewerVersion('v3.3.1', '3.3.0'), isTrue);
    expect(AppUpdateService.isNewerVersion('v3.10.0', '3.3.0'), isTrue);
    expect(AppUpdateService.isNewerVersion('4.0.0', '3.9.9'), isTrue);
    expect(AppUpdateService.isNewerVersion('v3.3.0', '3.3.0'), isFalse);
    expect(AppUpdateService.isNewerVersion('v3.2.9', '3.3.0'), isFalse);
    expect(AppUpdateService.isNewerVersion('invalid', '3.3.0'), isFalse);
  });

  test('AppUpdateInfo.fromGitHubJson parses official release and skips drafts/prereleases', () {
    final draft = AppUpdateInfo.fromGitHubJson({
      'tag_name': 'v3.4.0',
      'draft': true,
      'prerelease': false,
      'assets': [],
    });
    expect(draft, isNull);

    final pre = AppUpdateInfo.fromGitHubJson({
      'tag_name': 'v3.4.0',
      'draft': false,
      'prerelease': true,
      'assets': [],
    });
    expect(pre, isNull);

    final official = AppUpdateInfo.fromGitHubJson({
      'tag_name': 'v3.4.0',
      'name': 'smartprintpk v3.4.0',
      'body': '- Faster scanning\n- Better photo studio',
      'html_url': 'https://github.com/Prashant245206/smartprintpk/releases/tag/v3.4.0',
      'draft': false,
      'prerelease': false,
      'assets': [
        {
          'name': 'smartprintpk.ipa',
          'size': 20000000,
          'browser_download_url': 'https://example.com/smartprintpk.ipa',
        },
        {
          'name': 'smartprintpk.apk',
          'size': 45722871,
          'browser_download_url': 'https://example.com/smartprintpk.apk',
        },
      ],
    });

    expect(official, isNotNull);
    expect(official!.version, '3.4.0');
    expect(official.apkDownloadUrl, 'https://example.com/smartprintpk.apk');
    expect(official.apkSizeBytes, 45722871);
    expect(official.apkSizeLabel, '43.6 MB');
    expect(official.notes, contains('Faster scanning'));
  });

  test('AppUpdateService.infoFromRedirectLocation parses GitHub release redirect cleanly', () {
    final info = AppUpdateService.infoFromRedirectLocation(
      'https://github.com/Prashant245206/smartprintpk/releases/tag/v3.4.1',
    );
    expect(info, isNotNull);
    expect(info!.version, '3.4.1');
    expect(info.tagName, 'v3.4.1');
    expect(
      info.apkDownloadUrl,
      'https://github.com/Prashant245206/smartprintpk/releases/download/v3.4.1/smartprintpk.apk',
    );

    final rel = AppUpdateService.infoFromRedirectLocation('/Prashant245206/smartprintpk/releases/tag/v3.5.0?ref=mobile');
    expect(rel, isNotNull);
    expect(rel!.version, '3.5.0');

    expect(AppUpdateService.infoFromRedirectLocation('https://github.com/Prashant245206/smartprintpk'), isNull);
  });

  test('AppVersion stays in sync with pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)', multiLine: true)
        .firstMatch(pubspec);
    expect(match, isNotNull);
    expect(AppVersion.version, match!.group(1));
    expect(AppVersion.buildNumber, int.parse(match.group(2)!));
  });
}
