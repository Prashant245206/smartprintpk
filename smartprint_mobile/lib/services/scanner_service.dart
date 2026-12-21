import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_cropper/image_cropper.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:uuid/uuid.dart';

/// Standard ISO/IEC 7810 ID-1 / Indian Aadhaar / PAN / Voter ID card ratio.
const double kIdCardWidthMm = 85.6;
const double kIdCardHeightMm = 54.0;
const double kIdCardAspect = kIdCardWidthMm / kIdCardHeightMm; // ~1.585

enum ScanFilterMode {
  original,
  magicColor, // Brightened white paper + crisp vivid ink (ClearScanner look)
  grayscale, // Smooth shaded gray document
  bwCrisp, // High-contrast sharp B&W for LaserJet xerox look
}

extension ScanFilterMeta on ScanFilterMode {
  String get label {
    switch (this) {
      case ScanFilterMode.original:
        return 'Original';
      case ScanFilterMode.magicColor:
        return 'Magic Color';
      case ScanFilterMode.grayscale:
        return 'Grayscale';
      case ScanFilterMode.bwCrisp:
        return 'B&W Crisp';
    }
  }
}

enum IdCardLayout {
  stackedCenter, // Front above Back, actual ID size (85.6 x 54 mm)
  sideBySide, // Front left, Back right on A4 width
  stackedTop, // Front & Back near top half (classic xerox style)
  multi2Sets, // 2 sets of Front+Back on 1 A4 sheet
  multi4Sets, // 4 sets of Front+Back (grid) on 1 A4 sheet
}

extension IdCardLayoutMeta on IdCardLayout {
  String get label {
    switch (this) {
      case IdCardLayout.stackedCenter:
        return '1 Set (Stacked)';
      case IdCardLayout.sideBySide:
        return '1 Set (Side-by-Side)';
      case IdCardLayout.stackedTop:
        return 'Top Half (Xerox)';
      case IdCardLayout.multi2Sets:
        return '2 Sets / Page';
      case IdCardLayout.multi4Sets:
        return '4 Sets / Page';
    }
  }
}

class _ProcessRequest {
  final String inputPath;
  final String outputPath;
  final ScanFilterMode filter;
  final double brightness; // -50 .. +50
  final double contrast; // 0.5 .. 2.0
  final bool autoCropCard;
  final int maxDimension;
  final int jpegQuality;

  const _ProcessRequest({
    required this.inputPath,
    required this.outputPath,
    required this.filter,
    required this.brightness,
    required this.contrast,
    required this.autoCropCard,
    required this.maxDimension,
    required this.jpegQuality,
  });
}

/// Applies brightness, contrast, optional ID card aspect auto-crop, and
/// ClearScanner-style document filters off the UI thread.
img.Image _applyEnhancements(
  img.Image source, {
  required ScanFilterMode filter,
  required double brightness,
  required double contrast,
  required bool autoCropCard,
  required int maxDimension,
}) {
  var work = img.bakeOrientation(source);

  // Rotate portrait ID card shots to landscape automatically
  if (autoCropCard && work.height > work.width * 1.05) {
    work = img.copyRotate(work, angle: 90);
  }

  // Trim uniform dark/bright margins lightly and center-crop to crisp CR80 card ratio
  if (autoCropCard) {
    work = _trimUniformBorder(work);
    final currentAspect = work.width / math.max(1, work.height);
    if ((currentAspect - kIdCardAspect).abs() > 0.04) {
      if (currentAspect > kIdCardAspect) {
        final newW = math.max(1, (work.height * kIdCardAspect).round());
        final x0 = (work.width - newW) ~/ 2;
        work = img.copyCrop(work, x: x0, y: 0, width: newW, height: work.height);
      } else {
        final newH = math.max(1, (work.width / kIdCardAspect).round());
        final y0 = (work.height - newH) ~/ 2;
        work = img.copyCrop(work, x: 0, y: y0, width: work.width, height: newH);
      }
    }
  }

  final longest = math.max(work.width, work.height);
  if (longest > maxDimension) {
    if (work.width >= work.height) {
      work = img.copyResize(work, width: maxDimension, interpolation: img.Interpolation.linear);
    } else {
      work = img.copyResize(work, height: maxDimension, interpolation: img.Interpolation.linear);
    }
  }

  // Combine user sliders with filter defaults
  var effBrightness = brightness; // -50..50
  var effContrast = contrast; // 0.5..2.0
  var effSaturation = 1.0;

  switch (filter) {
    case ScanFilterMode.original:
      break;
    case ScanFilterMode.magicColor:
      effBrightness += 14.0;
      effContrast *= 1.32;
      effSaturation = 1.22;
      break;
    case ScanFilterMode.grayscale:
      effBrightness += 6.0;
      effContrast *= 1.15;
      effSaturation = 0.0;
      break;
    case ScanFilterMode.bwCrisp:
      effBrightness += 12.0;
      effContrast *= 1.65;
      effSaturation = 0.0;
      break;
  }

  final bShift = effBrightness * 2.55; // map -50..50 to -127..127
  final isBw = filter == ScanFilterMode.bwCrisp;
  final isGray = filter == ScanFilterMode.grayscale || isBw;

  // Fast single-pass LUT-like pixel enhancement
  for (final pixel in work) {
    double r = pixel.r.toDouble();
    double g = pixel.g.toDouble();
    double b = pixel.b.toDouble();

    if (isGray) {
      double lum = 0.299 * r + 0.587 * g + 0.114 * b;
      lum = ((lum - 128.0) * effContrast) + 128.0 + bShift;
      if (isBw) {
        // Push near-white background cleanly to pure white while preserving text edges
        if (lum > 196) {
          lum = 255;
        } else if (lum < 85) {
          lum = 0;
        } else {
          lum = ((lum - 85) / (196 - 85)) * 255.0;
        }
      }
      final v = lum.clamp(0, 255).toInt();
      pixel.r = v;
      pixel.g = v;
      pixel.b = v;
    } else {
      r = ((r - 128.0) * effContrast) + 128.0 + bShift;
      g = ((g - 128.0) * effContrast) + 128.0 + bShift;
      b = ((b - 128.0) * effContrast) + 128.0 + bShift;

      if (filter == ScanFilterMode.magicColor) {
        // Whiten light paper background like ClearScanner Magic Color
        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        if (minC > 192 && (maxC - minC) < 28) {
          r = 255;
          g = 255;
          b = 255;
        }
      }

      if (effSaturation != 1.0) {
        final gray = 0.299 * r + 0.587 * g + 0.114 * b;
        r = gray + (r - gray) * effSaturation;
        g = gray + (g - gray) * effSaturation;
        b = gray + (b - gray) * effSaturation;
      }

      pixel.r = r.clamp(0, 255).toInt();
      pixel.g = g.clamp(0, 255).toInt();
      pixel.b = b.clamp(0, 255).toInt();
    }
  }

  return work;
}

/// Lightly trims near-uniform outer table/background borders from an ID photo.
img.Image _trimUniformBorder(img.Image src) {
  final w = src.width;
  final h = src.height;
  if (w < 120 || h < 80) return src;

  // Sample average corner luminance as background estimate
  double cornerLum(int x, int y) {
    final px = src.getPixel(x, y);
    return 0.299 * px.r + 0.587 * px.g + 0.114 * px.b;
  }

  final bg = (cornerLum(4, 4) + cornerLum(w - 5, 4) + cornerLum(4, h - 5) + cornerLum(w - 5, h - 5)) / 4.0;
  final stepX = math.max(1, w ~/ 80);
  final stepY = math.max(1, h ~/ 60);
  const threshold = 30.0;

  int minX = w, maxX = 0, minY = h, maxY = 0;
  for (int y = 0; y < h; y += stepY) {
    for (int x = 0; x < w; x += stepX) {
      final px = src.getPixel(x, y);
      final lum = 0.299 * px.r + 0.587 * px.g + 0.114 * px.b;
      if ((lum - bg).abs() > threshold) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }

  // Only apply trim if detected card occupies a plausible area (30% - 96%)
  final cropW = maxX - minX;
  final cropH = maxY - minY;
  if (cropW < w * 0.35 || cropH < h * 0.35 || (cropW > w * 0.96 && cropH > h * 0.96)) {
    return src;
  }

  final padX = (w * 0.01).round();
  final padY = (h * 0.01).round();
  final x0 = math.max(0, minX - padX);
  final y0 = math.max(0, minY - padY);
  final x1 = math.min(w - 1, maxX + padX);
  final y1 = math.min(h - 1, maxY + padY);
  return img.copyCrop(src, x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1);
}

Uint8List _processToFileWorker(_ProcessRequest req) {
  final raw = File(req.inputPath).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) throw StateError('Unable to decode image.');
  final enhanced = _applyEnhancements(
    decoded,
    filter: req.filter,
    brightness: req.brightness,
    contrast: req.contrast,
    autoCropCard: req.autoCropCard,
    maxDimension: req.maxDimension,
  );
  final encoded = Uint8List.fromList(img.encodeJpg(enhanced, quality: req.jpegQuality));
  if (req.outputPath.isNotEmpty) {
    File(req.outputPath).writeAsBytesSync(encoded);
  }
  return encoded;
}

class ScannerService {
  final _uuid = const Uuid();

  Future<File?> cropForIdCard(File file) async {
    final cropped = await ImageCropper().cropImage(
      sourcePath: file.path,
      compressQuality: 94,
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: 'Crop Aadhaar / ID Card',
          toolbarColor: const Color(0xFF0A0F1E),
          toolbarWidgetColor: Colors.white,
          activeControlsWidgetColor: const Color(0xFF2563EB),
          backgroundColor: const Color(0xFF0A0F1E),
          lockAspectRatio: false,
          initAspectRatio: CropAspectRatioPreset.ratio3x2,
          aspectRatioPresets: [
            CropAspectRatioPreset.ratio3x2,
            CropAspectRatioPreset.ratio16x9,
            CropAspectRatioPreset.ratio4x3,
            CropAspectRatioPreset.original,
          ],
        ),
        IOSUiSettings(
          title: 'Crop Aadhaar / ID Card',
          aspectRatioPresets: [
            CropAspectRatioPreset.ratio3x2,
            CropAspectRatioPreset.ratio16x9,
            CropAspectRatioPreset.original,
          ],
        ),
      ],
    );
    return cropped != null ? File(cropped.path) : null;
  }

  Future<File?> cropDocument(File file) async {
    final cropped = await ImageCropper().cropImage(
      sourcePath: file.path,
      compressQuality: 92,
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: 'Crop Document Page',
          toolbarColor: const Color(0xFF0A0F1E),
          toolbarWidgetColor: Colors.white,
          activeControlsWidgetColor: const Color(0xFF2563EB),
          backgroundColor: const Color(0xFF0A0F1E),
          lockAspectRatio: false,
          initAspectRatio: CropAspectRatioPreset.original,
        ),
        IOSUiSettings(title: 'Crop Document Page'),
      ],
    );
    return cropped != null ? File(cropped.path) : null;
  }

  /// Processes an image (auto-crop ID card, filter, brightness, contrast) off the UI thread.
  Future<Uint8List> processImageBytes(
    File file, {
    required ScanFilterMode filter,
    double brightness = 0.0,
    double contrast = 1.0,
    bool autoCropCard = false,
    int maxDimension = 1600,
    int jpegQuality = 88,
  }) async {
    final req = _ProcessRequest(
      inputPath: file.path,
      outputPath: '',
      filter: filter,
      brightness: brightness,
      contrast: contrast,
      autoCropCard: autoCropCard,
      maxDimension: maxDimension,
      jpegQuality: jpegQuality,
    );
    return Isolate.run(() => _processToFileWorker(req));
  }

  /// Generates an exact-scale A4 PDF placing Front & Back Aadhaar/ID Card sides
  /// cleanly on ONE page (with optional cut border and 1/2/4-set layouts).
  Future<File> buildAadhaarPdf({
    required File frontFile,
    required File backFile,
    required ScanFilterMode filter,
    required double brightness,
    required double contrast,
    required bool autoCropCard,
    required IdCardLayout layout,
    bool showBorder = true,
    double cardScale = 1.0, // 0.85 .. 1.15
  }) async {
    final frontBytes = await processImageBytes(
      frontFile,
      filter: filter,
      brightness: brightness,
      contrast: contrast,
      autoCropCard: autoCropCard,
      maxDimension: 1800,
      jpegQuality: 92,
    );
    final backBytes = await processImageBytes(
      backFile,
      filter: filter,
      brightness: brightness,
      contrast: contrast,
      autoCropCard: autoCropCard,
      maxDimension: 1800,
      jpegQuality: 92,
    );

    final fImg = pw.MemoryImage(frontBytes);
    final bImg = pw.MemoryImage(backBytes);

    final cardW = kIdCardWidthMm * PdfPageFormat.mm * cardScale;
    final cardH = kIdCardHeightMm * PdfPageFormat.mm * cardScale;

    pw.Widget cardBox(pw.MemoryImage im, double w, double h) {
      return pw.Container(
        width: w,
        height: h,
        decoration: showBorder
            ? pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey500, width: 0.7),
              )
            : null,
        child: pw.Image(im, fit: pw.BoxFit.cover),
      );
    }

    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(20),
        build: (_) {
          switch (layout) {
            case IdCardLayout.stackedCenter:
              return pw.Center(
                child: pw.Column(
                  mainAxisSize: pw.MainAxisSize.min,
                  children: [
                    cardBox(fImg, cardW, cardH),
                    pw.SizedBox(height: 18),
                    cardBox(bImg, cardW, cardH),
                  ],
                ),
              );

            case IdCardLayout.sideBySide:
              return pw.Center(
                child: pw.Row(
                  mainAxisSize: pw.MainAxisSize.min,
                  children: [
                    cardBox(fImg, cardW, cardH),
                    pw.SizedBox(width: 14),
                    cardBox(bImg, cardW, cardH),
                  ],
                ),
              );

            case IdCardLayout.stackedTop:
              return pw.Align(
                alignment: pw.Alignment.topCenter,
                child: pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 16),
                  child: pw.Row(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      cardBox(fImg, cardW, cardH),
                      pw.SizedBox(width: 14),
                      cardBox(bImg, cardW, cardH),
                    ],
                  ),
                ),
              );

            case IdCardLayout.multi2Sets:
              return pw.Center(
                child: pw.Column(
                  mainAxisSize: pw.MainAxisSize.min,
                  children: [
                    pw.Row(
                      mainAxisSize: pw.MainAxisSize.min,
                      children: [
                        cardBox(fImg, cardW, cardH),
                        pw.SizedBox(width: 14),
                        cardBox(bImg, cardW, cardH),
                      ],
                    ),
                    pw.SizedBox(height: 26),
                    pw.Row(
                      mainAxisSize: pw.MainAxisSize.min,
                      children: [
                        cardBox(fImg, cardW, cardH),
                        pw.SizedBox(width: 14),
                        cardBox(bImg, cardW, cardH),
                      ],
                    ),
                  ],
                ),
              );

            case IdCardLayout.multi4Sets:
              final smallW = cardW * 0.96;
              final smallH = cardH * 0.96;
              return pw.Center(
                child: pw.Column(
                  mainAxisSize: pw.MainAxisSize.min,
                  children: List.generate(
                    4,
                    (idx) => pw.Padding(
                      padding: pw.EdgeInsets.only(bottom: idx < 3 ? 16 : 0),
                      child: pw.Row(
                        mainAxisSize: pw.MainAxisSize.min,
                        children: [
                          cardBox(fImg, smallW, smallH),
                          pw.SizedBox(width: 12),
                          cardBox(bImg, smallW, smallH),
                        ],
                      ),
                    ),
                  ),
                ),
              );
          }
        },
      ),
    );

    final docsDir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
    if (!await outDir.exists()) {
      await outDir.create(recursive: true);
    }
    final out = File(p.join(outDir.path, 'aadhaar_id_${_uuid.v4().substring(0, 8)}.pdf'));
    await out.writeAsBytes(await doc.save());
    return out;
  }

  /// ClearScanner-style multi-page document scanner PDF builder.
  Future<File> buildScannedDocumentPdf({
    required List<File> pages,
    required ScanFilterMode filter,
    double brightness = 0.0,
    double contrast = 1.0,
    PdfPageFormat format = PdfPageFormat.a4,
    int maxDimension = 1800,
    int jpegQuality = 86,
  }) async {
    if (pages.isEmpty) throw StateError('Add at least one scanned page.');
    final doc = pw.Document();
    for (final file in pages) {
      final bytes = await processImageBytes(
        file,
        filter: filter,
        brightness: brightness,
        contrast: contrast,
        autoCropCard: false,
        maxDimension: maxDimension,
        jpegQuality: jpegQuality,
      );
      final pdfImg = pw.MemoryImage(bytes);
      doc.addPage(
        pw.Page(
          pageFormat: format,
          margin: const pw.EdgeInsets.all(10),
          build: (_) => pw.Center(
            child: pw.Image(pdfImg, fit: pw.BoxFit.contain),
          ),
        ),
      );
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
    if (!await outDir.exists()) {
      await outDir.create(recursive: true);
    }
    final out = File(p.join(outDir.path, 'scan_${_uuid.v4().substring(0, 8)}.pdf'));
    await out.writeAsBytes(await doc.save());
    return out;
  }
}
