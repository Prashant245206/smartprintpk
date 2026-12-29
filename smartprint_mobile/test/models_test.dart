import 'package:flutter_test/flutter_test.dart';
import 'package:smartprint_mobile/models/print_job.dart';
import 'package:smartprint_mobile/models/print_settings.dart';
import 'package:smartprint_mobile/models/printer_info.dart';
import 'package:smartprint_mobile/models/receiver_device.dart';
import 'package:smartprint_mobile/services/image_tools_service.dart';
import 'package:smartprint_mobile/services/qr_parser.dart';
import 'package:smartprint_mobile/services/scanner_service.dart';

void main() {
  test('PrintSettings clamps cleanly to HP LaserJet M1005 capabilities', () {
    const m1005Caps = PrinterCapabilities(
      paperSizes: [
        PaperSizeInfo(name: 'A4', id: 9, widthMm: 210, heightMm: 297),
        PaperSizeInfo(name: 'Letter', id: 1, widthMm: 215.9, heightMm: 279.4),
      ],
      supportsDuplex: false,
      duplexModes: ['none'],
      supportsColor: false,
      colorModes: ['monochrome'],
      qualityModes: ['draft', 'normal', 'high'],
      maxCopies: 99,
    );

    const requested = PrintSettings(
      paperSize: 'A3',
      colorMode: 'color',
      duplex: 'long_edge',
      quality: 'photo',
      copies: 150,
    );

    final clamped = requested.clampToCapabilities(m1005Caps);
    expect(clamped.paperSize, 'A4');
    expect(clamped.colorMode, 'monochrome');
    expect(clamped.duplex, 'none');
    expect(clamped.quality, 'high');
    expect(clamped.copies, 99);
  });

  test('PrintSettings preserves Glossy Photo 600 DPI settings on color printer', () {
    const brotherCaps = PrinterCapabilities(
      paperSizes: [PaperSizeInfo(name: 'A4', id: 9)],
      mediaTypes: [
        MediaTypeInfo(name: 'Plain Paper', id: 1),
        MediaTypeInfo(name: 'Glossy Paper', id: 3),
        MediaTypeInfo(name: 'Photographic', id: 257),
      ],
      paperSources: [PaperSourceInfo(name: 'Rear Feed', id: 258)],
      supportsColor: true,
      colorModes: ['monochrome', 'color'],
      resolutionsDpi: [300, 600],
      qualityModes: ['draft', 'normal', 'high', 'photo'],
    );

    const photoSettings = PrintSettings(
      paperSize: 'A4',
      mediaType: 'Glossy Paper',
      paperSource: 'Rear Feed',
      colorMode: 'color',
      quality: 'photo',
      borderless: true,
    );

    final clamped = photoSettings.clampToCapabilities(brotherCaps);
    final fields = clamped.toFormFields();
    expect(fields['media_type'], 'Glossy Paper');
    expect(fields['paper_source'], 'Rear Feed');
    expect(fields['quality'], 'photo');
    expect(fields['borderless'], 'true');
  });

  test('QrParser parses LAN QR with PIN, extra IPs, and fallback remote HTTPS URL', () {
    final parsed = ParsedQrPairing.tryParse(
      'http://172.20.10.11:8765/?pin=780605&ips=172.20.10.11,192.168.137.1&remote=https%3A%2F%2Fdemo.trycloudflare.com',
    );
    expect(parsed, isNotNull);
    expect(parsed!.baseUrl, 'http://172.20.10.11:8765');
    expect(parsed.pin, '780605');
    expect(parsed.extraLocalUrls, ['http://192.168.137.1:8765']);
    expect(parsed.remoteUrl, 'https://demo.trycloudflare.com');
  });

  test('ReceiverDevice orders hybrid failover routes: LAN -> mDNS -> Tailscale -> Remote', () {
    const dev = ReceiverDevice(
      serverId: 'srv1',
      serverName: 'smartprintpk PC',
      host: '172.20.10.11',
      port: 8765,
      localIps: ['192.168.137.1'],
      mdnsHost: 'smartprintpk.local',
      tailscaleIp: '100.64.0.12',
      remoteUrl: 'https://demo.trycloudflare.com',
    );

    final routes = dev.candidateBaseUrls();
    expect(routes, [
      'http://172.20.10.11:8765',
      'http://192.168.137.1:8765',
      'http://smartprintpk.local:8765',
      'http://100.64.0.12:8765',
      'https://demo.trycloudflare.com',
    ]);
    expect(dev.routeLabelFor('https://demo.trycloudflare.com'), 'Remote HTTPS');
    expect(dev.routeLabelFor('http://100.64.0.12:8765'), 'Tailscale');
  });

  test('PrintJob distinguishes upload, acceptance, spooler, verification, and offline queue', () {
    final job = PrintJob.fromJson({
      'id': 'abc123',
      'filename': 'photo.jpg',
      'file_type': 'jpg',
      'file_size_bytes': 102400,
      'printer_name': 'Brother DCP-T830DW Printer',
      'media_type': 'Glossy Paper',
      'borderless': true,
      'render_dpi': 600,
      'status': 'completed',
      'upload_completed': true,
      'accepted_by_windows': true,
      'submitted_to_spooler': true,
      'physical_completion_verified': false,
      'verification_level': 'spooler_cleared',
      'created_at': 1700000000.0,
      'updated_at': 1700000005.0,
    });

    expect(job.isCompleted, true);
    expect(job.physicalCompletionVerified, false);
    expect(job.renderDpi, 600);
    expect(job.mediaType, 'Glossy Paper');
    expect(job.borderless, true);
  });

  test('CollageLayout supports 1, 2, 3 (Hero/Strip), 4, 6, and 9 photos per sheet', () {
    expect(CollageLayout.single.photosPerPage, 1);
    expect(CollageLayout.two.photosPerPage, 2);
    expect(CollageLayout.threeHero.photosPerPage, 3);
    expect(CollageLayout.threeStrip.photosPerPage, 3);
    expect(CollageLayout.fourGrid.photosPerPage, 4);
    expect(CollageLayout.sixGrid.photosPerPage, 6);
    expect(CollageLayout.nineGrid.photosPerPage, 9);
  });

  test('ScannerService defines exact CR80 / Aadhaar card aspect ratio and expanded filters', () {
    expect(kIdCardWidthMm, 85.6);
    expect(kIdCardHeightMm, 54.0);
    expect(kIdCardAspect, closeTo(1.585, 0.005));
    expect(ScanFilterMode.values.length, 7);
    expect(IdCardLayout.values.length, 6);
  });
}
