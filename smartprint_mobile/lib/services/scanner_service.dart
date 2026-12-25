import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_cropper/image_cropper.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:uuid/uuid.dart';

import 'cv_engine.dart';

/// Standard ISO/IEC 7810 ID-1 / Indian Aadhaar / PAN / Voter ID card ratio.
const double kIdCardWidthMm = 85.6;
const double kIdCardHeightMm = 54.0;
const double kIdCardAspect = kIdCardWidthMm / kIdCardHeightMm; // ~1.585

/// Combined UIDAI e-Aadhaar front+back shop strip dimensions (6.7 × 2.23 in).
const double kEAadhaarStripWidthIn = 6.7;
const double kEAadhaarStripHeightIn = 2.23;
const double kEAadhaarStripWidthMm = kEAadhaarStripWidthIn * 25.4; // 170.18 mm
const double kEAadhaarStripHeightMm = kEAadhaarStripHeightIn * 25.4; // 56.642 mm
const double kEAadhaarStripAspect = kEAadhaarStripWidthMm / kEAadhaarStripHeightMm; // ~3.004

enum ScanFilterMode {
  original,
  autoEnhance,
  magicColor,
  grayscale,
  bwCrisp,
  highContrast,
  shadowReduction,
}

extension ScanFilterMeta on ScanFilterMode {
  String get label {
    switch (this) {
      case ScanFilterMode.original:
        return 'Original';
      case ScanFilterMode.autoEnhance:
        return 'Auto Enhance';
      case ScanFilterMode.magicColor:
        return 'Magic Color';
      case ScanFilterMode.grayscale:
        return 'Grayscale';
      case ScanFilterMode.bwCrisp:
        return 'B&W';
      case ScanFilterMode.highContrast:
        return 'High Contrast';
      case ScanFilterMode.shadowReduction:
        return 'No Shadow';
    }
  }
}

enum IdCardLayout {
  sideBySide, // Default: Front & Back horizontally on one page
  stackedCenter, // Vertically arranged centered
  stackedTop, // Top half (classic xerox style)
  customPosition, // User-controlled X/Y offset and gap
  multi2Sets, // 2 sets on 1 page
  multi4Sets, // 4 sets on 1 page
}

extension IdCardLayoutMeta on IdCardLayout {
  String get label {
    switch (this) {
      case IdCardLayout.sideBySide:
        return 'Side-by-Side';
      case IdCardLayout.stackedCenter:
        return 'Vertical';
      case IdCardLayout.stackedTop:
        return 'Top Half';
      case IdCardLayout.customPosition:
        return 'Custom Pos';
      case IdCardLayout.multi2Sets:
        return '2 Sets';
      case IdCardLayout.multi4Sets:
        return '4 Sets';
    }
  }
}

class ScanAdjustments {
  final ScanFilterMode filter;
  final double brightness; // -50..50
  final double contrast; // 0.5..2.0
  final double sharpness; // 0..1.0
  final double exposure; // -1.0..1.0
  final double noiseReduction; // 0..1.0

  const ScanAdjustments({
    this.filter = ScanFilterMode.magicColor,
    this.brightness = 0.0,
    this.contrast = 1.0,
    this.sharpness = 0.0,
    this.exposure = 0.0,
    this.noiseReduction = 0.0,
  });

  ScanAdjustments copyWith({
    ScanFilterMode? filter,
    double? brightness,
    double? contrast,
    double? sharpness,
    double? exposure,
    double? noiseReduction,
  }) =>
      ScanAdjustments(
        filter: filter ?? this.filter,
        brightness: brightness ?? this.brightness,
        contrast: contrast ?? this.contrast,
        sharpness: sharpness ?? this.sharpness,
        exposure: exposure ?? this.exposure,
        noiseReduction: noiseReduction ?? this.noiseReduction,
      );
}

class _ProcessRequest {
  final String inputPath;
  final String outputPath;
  final ScanFilterMode filter;
  final double brightness;
  final double contrast;
  final double sharpness;
  final double exposure;
  final double noiseReduction;
  final bool autoCropCard;
  final bool detectPerspective;
  final List<double>? quadCoords; // 8 values: tl.x,tl.y,tr.x,tr.y,br.x,br.y,bl.x,bl.y
  final int maxDimension;
  final int jpegQuality;

  const _ProcessRequest({
    required this.inputPath,
    required this.outputPath,
    required this.filter,
    required this.brightness,
    required this.contrast,
    required this.sharpness,
    required this.exposure,
    required this.noiseReduction,
    required this.autoCropCard,
    required this.detectPerspective,
    required this.quadCoords,
    required this.maxDimension,
    required this.jpegQuality,
  });
}

/// Applies perspective warp, optional ID card alignment, shadow reduction,
/// noise reduction, sharpening, and ClearScanner/Adobe Scan-style filters off-thread.
img.Image _applyEnhancements(
  img.Image source, {
  required ScanFilterMode filter,
  required double brightness,
  required double contrast,
  required double sharpness,
  required double exposure,
  required double noiseReduction,
  required bool autoCropCard,
  required bool detectPerspective,
  DocumentQuad? manualQuad,
  required int maxDimension,
}) {
  var work = img.bakeOrientation(source);

  // Perspective correction from manual 4-corner quad or auto detection
  if (manualQuad != null && !manualQuad.isFullFrame) {
    work = CvEngine.warpPerspective(
      work,
      manualQuad,
      maxDimension: maxDimension,
      forcedAspect: autoCropCard ? kIdCardAspect : null,
    );
  } else if (detectPerspective) {
    final autoQuad = CvEngine.detectDocumentQuad(work, preferCardAspect: autoCropCard);
    if (!autoQuad.isFullFrame && autoQuad.confidence >= 0.4) {
      work = CvEngine.warpPerspective(
        work,
        autoQuad,
        maxDimension: maxDimension,
        forcedAspect: autoCropCard ? kIdCardAspect : null,
      );
    }
  }

  // Rotate portrait ID card shots to landscape automatically
  if (autoCropCard && work.height > work.width * 1.06) {
    work = img.copyRotate(work, angle: 90);
  }

  // Trim uniform borders & normalize CR80 aspect gently (never stretching!)
  if (autoCropCard && manualQuad == null) {
    work = _trimUniformBorder(work);
    final currentAspect = work.width / math.max(1, work.height);
    if ((currentAspect - kIdCardAspect).abs() > 0.05) {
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

  // Mild noise reduction (gentle blur before contrast/sharpen)
  if (noiseReduction > 0.08) {
    final radius = noiseReduction > 0.55 ? 2 : 1;
    work = img.gaussianBlur(work, radius: radius);
  }

  // Shadow reduction: normalize uneven lighting against low-frequency illumination map
  if (filter == ScanFilterMode.shadowReduction || filter == ScanFilterMode.magicColor) {
    work = _reduceShadows(
      work,
      strength: filter == ScanFilterMode.shadowReduction ? 0.78 : 0.35,
    );
  }

  // Combine user sliders with filter defaults
  var effBrightness = brightness;
  var effContrast = contrast;
  var effSaturation = 1.0;
  var effExposure = math.pow(2.0, exposure).toDouble();

  switch (filter) {
    case ScanFilterMode.original:
      break;
    case ScanFilterMode.autoEnhance:
      effBrightness += 8.0;
      effContrast *= 1.18;
      effSaturation = 1.08;
      break;
    case ScanFilterMode.magicColor:
      effBrightness += 12.0;
      effContrast *= 1.28;
      effSaturation = 1.18;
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
    case ScanFilterMode.highContrast:
      effBrightness += 4.0;
      effContrast *= 1.48;
      effSaturation = 1.05;
      break;
    case ScanFilterMode.shadowReduction:
      effBrightness += 6.0;
      effContrast *= 1.12;
      effSaturation = 1.06;
      break;
  }

  final bShift = effBrightness * 2.55;
  final isBw = filter == ScanFilterMode.bwCrisp;
  final isGray = filter == ScanFilterMode.grayscale || isBw;

  for (final pixel in work) {
    double r = pixel.r.toDouble() * effExposure;
    double g = pixel.g.toDouble() * effExposure;
    double b = pixel.b.toDouble() * effExposure;

    if (isGray) {
      double lum = 0.299 * r + 0.587 * g + 0.114 * b;
      lum = ((lum - 128.0) * effContrast) + 128.0 + bShift;
      if (isBw) {
        if (lum > 194) {
          lum = 255;
        } else if (lum < 84) {
          lum = 0;
        } else {
          lum = ((lum - 84) / (194 - 84)) * 255.0;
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
        final maxC = math.max(r, math.max(g, b));
        final minC = math.min(r, math.min(g, b));
        if (minC > 196 && (maxC - minC) < 28) {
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

  // Gentle unsharp/convolution sharpening without destroying fine text/QR
  if (sharpness > 0.05) {
    final s = (sharpness * 0.65).clamp(0.0, 0.7);
    work = img.convolution(
      work,
      filter: [
        0, -s, 0,
        -s, 1 + 4 * s, -s,
        0, -s, 0,
      ],
    );
  }

  return work;
}

/// Fast illumination division to flatten shadows across paper documents.
img.Image _reduceShadows(img.Image src, {required double strength}) {
  final smallW = math.max(12, src.width ~/ 16);
  final smallH = math.max(12, src.height ~/ 16);
  final bgSmall = img.copyResize(src, width: smallW, height: smallH, interpolation: img.Interpolation.average);
  final blurred = img.gaussianBlur(bgSmall, radius: 4);
  final bgFull = img.copyResize(blurred, width: src.width, height: src.height, interpolation: img.Interpolation.linear);

  final out = img.Image.from(src);
  final keep = 1.0 - strength;
  for (int y = 0; y < src.height; y++) {
    for (int x = 0; x < src.width; x++) {
      final p = src.getPixel(x, y);
      final b = bgFull.getPixel(x, y);
      final bgLum = math.max(30.0, 0.299 * b.r + 0.587 * b.g + 0.114 * b.b);
      final gain = (238.0 / bgLum).clamp(0.85, 2.2);
      final factor = keep + strength * gain;
      out.setPixelRgba(
        x,
        y,
        (p.r * factor).round().clamp(0, 255),
        (p.g * factor).round().clamp(0, 255),
        (p.b * factor).round().clamp(0, 255),
        255,
      );
    }
  }
  return out;
}

img.Image _trimUniformBorder(img.Image src) {
  final w = src.width;
  final h = src.height;
  if (w < 120 || h < 80) return src;

  double cornerLum(int x, int y) {
    final px = src.getPixel(x, y);
    return 0.299 * px.r + 0.587 * px.g + 0.114 * px.b;
  }

  final bg = (cornerLum(4, 4) + cornerLum(w - 5, 4) + cornerLum(4, h - 5) + cornerLum(w - 5, h - 5)) / 4.0;
  final stepX = math.max(1, w ~/ 80);
  final stepY = math.max(1, h ~/ 60);
  const threshold = 28.0;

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

  final cropW = maxX - minX;
  final cropH = maxY - minY;
  if (cropW < w * 0.35 || cropH < h * 0.35 || (cropW > w * 0.96 && cropH > h * 0.96)) {
    return src;
  }

  final padX = (w * 0.012).round();
  final padY = (h * 0.012).round();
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
  DocumentQuad? quad;
  if (req.quadCoords != null && req.quadCoords!.length == 8) {
    final c = req.quadCoords!;
    quad = DocumentQuad(
      tl: NormPoint(c[0], c[1]),
      tr: NormPoint(c[2], c[3]),
      br: NormPoint(c[4], c[5]),
      bl: NormPoint(c[6], c[7]),
    );
  }
  final enhanced = _applyEnhancements(
    decoded,
    filter: req.filter,
    brightness: req.brightness,
    contrast: req.contrast,
    sharpness: req.sharpness,
    exposure: req.exposure,
    noiseReduction: req.noiseReduction,
    autoCropCard: req.autoCropCard,
    detectPerspective: req.detectPerspective,
    manualQuad: quad,
    maxDimension: req.maxDimension,
  );
  final encoded = Uint8List.fromList(img.encodeJpg(enhanced, quality: req.jpegQuality));
  if (req.outputPath.isNotEmpty) {
    File(req.outputPath).writeAsBytesSync(encoded);
  }
  return encoded;
}

class _DetectQuadRequest {
  final String path;
  final bool preferCardAspect;
  const _DetectQuadRequest(this.path, this.preferCardAspect);
}

List<double> _detectQuadWorker(_DetectQuadRequest req) {
  final raw = File(req.path).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) {
    return [0, 0, 1, 0, 1, 1, 0, 1, 0];
  }
  final q = CvEngine.detectDocumentQuad(decoded, preferCardAspect: req.preferCardAspect);
  return [q.tl.x, q.tl.y, q.tr.x, q.tr.y, q.br.x, q.br.y, q.bl.x, q.bl.y, q.confidence];
}

class _FreeRotateRequest {
  final String inputPath;
  final String outputPath;
  final double angleDeg;
  const _FreeRotateRequest(this.inputPath, this.outputPath, this.angleDeg);
}

void _freeRotateWorker(_FreeRotateRequest req) {
  final raw = File(req.inputPath).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) throw StateError('Unable to decode image.');
  final baked = img.bakeOrientation(decoded);
  final rotated = CvEngine.rotateFreeAngle(baked, req.angleDeg);
  File(req.outputPath).writeAsBytesSync(img.encodeJpg(rotated, quality: 95));
}

class _WarpSaveRequest {
  final String inputPath;
  final String outputPath;
  final List<double> quadCoords;
  final int maxDimension;
  final double? forcedAspect;
  final double angleDeg;
  final ScanFilterMode filter;
  final double brightness;
  final double contrast;
  const _WarpSaveRequest(
    this.inputPath,
    this.outputPath,
    this.quadCoords,
    this.maxDimension,
    this.forcedAspect, {
    this.angleDeg = 0.0,
    this.filter = ScanFilterMode.original,
    this.brightness = 0.0,
    this.contrast = 1.0,
  });
}

void _warpSaveWorker(_WarpSaveRequest req) {
  final raw = File(req.inputPath).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) throw StateError('Unable to decode image.');
  var work = img.bakeOrientation(decoded);
  if (req.angleDeg.abs() >= 0.05) {
    work = CvEngine.rotateFreeAngle(work, req.angleDeg);
  }
  final c = req.quadCoords;
  final q = DocumentQuad(
    tl: NormPoint(c[0], c[1]),
    tr: NormPoint(c[2], c[3]),
    br: NormPoint(c[4], c[5]),
    bl: NormPoint(c[6], c[7]),
  );
  var outImg = CvEngine.warpPerspective(
    work,
    q,
    maxDimension: req.maxDimension,
    forcedAspect: req.forcedAspect,
  );
  final hasAdjustments = req.filter != ScanFilterMode.original ||
      req.brightness.abs() > 0.5 ||
      (req.contrast - 1.0).abs() > 0.01;
  if (hasAdjustments) {
    outImg = _applyEnhancements(
      outImg,
      filter: req.filter,
      brightness: req.brightness,
      contrast: req.contrast,
      sharpness: 0.0,
      exposure: 0.0,
      noiseReduction: 0.0,
      autoCropCard: false,
      detectPerspective: false,
      manualQuad: null,
      maxDimension: req.maxDimension,
    );
  }
  File(req.outputPath).writeAsBytesSync(img.encodeJpg(outImg, quality: 94));
}

class ScannerService {
  final _uuid = const Uuid();

  /// Shared 4x5 preview color matrix matching [_applyEnhancements] for WYSIWYG Flutter rendering.
  static List<double> previewColorMatrix({
    required ScanFilterMode filter,
    required double brightness,
    required double contrast,
    bool forceGrayscale = false,
  }) {
    var effB = brightness;
    var effC = contrast;
    var gray = forceGrayscale;

    switch (filter) {
      case ScanFilterMode.original:
        break;
      case ScanFilterMode.autoEnhance:
        effB += 8.0;
        effC *= 1.18;
        break;
      case ScanFilterMode.magicColor:
        effB += 12.0;
        effC *= 1.28;
        break;
      case ScanFilterMode.grayscale:
        effB += 6.0;
        effC *= 1.15;
        gray = true;
        break;
      case ScanFilterMode.bwCrisp:
        effB += 12.0;
        effC *= 1.65;
        gray = true;
        break;
      case ScanFilterMode.highContrast:
        effB += 4.0;
        effC *= 1.48;
        break;
      case ScanFilterMode.shadowReduction:
        effB += 6.0;
        effC *= 1.12;
        break;
    }

    final translate = (128.0 * (1.0 - effC)) + (effB * 2.55);
    if (gray) {
      final r = 0.299 * effC;
      final g = 0.587 * effC;
      final b = 0.114 * effC;
      return <double>[
        r, g, b, 0, translate,
        r, g, b, 0, translate,
        r, g, b, 0, translate,
        0, 0, 0, 1, 0,
      ];
    }
    return <double>[
      effC, 0, 0, 0, translate,
      0, effC, 0, 0, translate,
      0, 0, effC, 0, translate,
      0, 0, 0, 1, 0,
    ];
  }

  /// Runs on-device Sobel + contrast document/card 4-corner detection off the UI thread.
  Future<DocumentQuad> detectQuad(File file, {bool preferCardAspect = false}) async {
    final res = await Isolate.run(() => _detectQuadWorker(_DetectQuadRequest(file.path, preferCardAspect)));
    return DocumentQuad(
      tl: NormPoint(res[0], res[1]),
      tr: NormPoint(res[2], res[3]),
      br: NormPoint(res[4], res[5]),
      bl: NormPoint(res[6], res[7]),
      confidence: res[8],
    );
  }

  /// Rotates an image by an arbitrary angle (e.g. -45..+45 deg) off the UI thread.
  Future<File> rotateFreeAngleAndSave(File input, double angleDeg) async {
    if (angleDeg.abs() < 0.05) return input;
    final dir = await getTemporaryDirectory();
    final outPath = p.join(dir.path, 'smartprint_rot_${_uuid.v4().substring(0, 8)}.jpg');
    await Isolate.run(() => _freeRotateWorker(_FreeRotateRequest(input.path, outPath, angleDeg)));
    return File(outPath);
  }

  /// Warps an image using the given 4-corner quad (plus optional straighten angle and light/filter edits).
  Future<File> warpAndSave(
    File input,
    DocumentQuad quad, {
    int maxDimension = 2200,
    double? forcedAspect,
    double angleDeg = 0.0,
    ScanFilterMode filter = ScanFilterMode.original,
    double brightness = 0.0,
    double contrast = 1.0,
  }) async {
    final dir = await getTemporaryDirectory();
    final outPath = p.join(dir.path, 'smartprint_warp_${_uuid.v4().substring(0, 8)}.jpg');
    final coords = [
      quad.tl.x, quad.tl.y,
      quad.tr.x, quad.tr.y,
      quad.br.x, quad.br.y,
      quad.bl.x, quad.bl.y,
    ];
    await Isolate.run(() => _warpSaveWorker(_WarpSaveRequest(
          input.path,
          outPath,
          coords,
          maxDimension,
          forcedAspect,
          angleDeg: angleDeg,
          filter: filter,
          brightness: brightness,
          contrast: contrast,
        )));
    return File(outPath);
  }

  Future<File?> cropForIdCard(File file) async {
    final cropped = await ImageCropper().cropImage(
      sourcePath: file.path,
      compressQuality: 95,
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
      compressQuality: 94,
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

  Future<Uint8List> processImageBytes(
    File file, {
    required ScanFilterMode filter,
    double brightness = 0.0,
    double contrast = 1.0,
    double sharpness = 0.0,
    double exposure = 0.0,
    double noiseReduction = 0.0,
    bool autoCropCard = false,
    bool detectPerspective = false,
    DocumentQuad? manualQuad,
    int maxDimension = 1800,
    int jpegQuality = 90,
  }) async {
    final req = _ProcessRequest(
      inputPath: file.path,
      outputPath: '',
      filter: filter,
      brightness: brightness,
      contrast: contrast,
      sharpness: sharpness,
      exposure: exposure,
      noiseReduction: noiseReduction,
      autoCropCard: autoCropCard,
      detectPerspective: detectPerspective,
      quadCoords: manualQuad != null
          ? [
              manualQuad.tl.x, manualQuad.tl.y,
              manualQuad.tr.x, manualQuad.tr.y,
              manualQuad.br.x, manualQuad.br.y,
              manualQuad.bl.x, manualQuad.bl.y,
            ]
          : null,
      maxDimension: maxDimension,
      jpegQuality: jpegQuality,
    );
    return Isolate.run(() => _processToFileWorker(req));
  }

  Future<File> exportEnhancedJpg(
    File file, {
    required ScanAdjustments adjustments,
    required String baseName,
    int maxDimension = 2200,
    int jpegQuality = 92,
  }) async {
    final bytes = await processImageBytes(
      file,
      filter: adjustments.filter,
      brightness: adjustments.brightness,
      contrast: adjustments.contrast,
      sharpness: adjustments.sharpness,
      exposure: adjustments.exposure,
      noiseReduction: adjustments.noiseReduction,
      maxDimension: maxDimension,
      jpegQuality: jpegQuality,
    );
    final docsDir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
    if (!await outDir.exists()) await outDir.create(recursive: true);
    final safe = baseName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final fileName = safe.toLowerCase().endsWith('.jpg') ? safe : '$safe.jpg';
    final out = File(p.join(outDir.path, fileName));
    await out.writeAsBytes(bytes);
    return out;
  }

  /// Generates an exact-scale PDF placing Front & Back Aadhaar/ID Card sides
  /// cleanly on one page with strict CR80 aspect ratio (no stretching/distortion).
  Future<File> buildAadhaarPdf({
    File? frontFile,
    File? backFile,
    required ScanFilterMode filter,
    required double brightness,
    required double contrast,
    required bool autoCropCard,
    required IdCardLayout layout,
    bool showBorder = true,
    double cardScale = 1.0,
    PdfPageFormat baseFormat = PdfPageFormat.a4,
    bool landscape = false,
    double marginMm = 10.0,
    double gapMm = 8.0,
    double customOffsetXMm = 0.0,
    double customOffsetYMm = 0.0,
    bool forceGrayscale = false,
    bool fitToPage = false,
    DocumentQuad? frontQuad,
    DocumentQuad? backQuad,
  }) async {
    if (frontFile == null && backFile == null) {
      throw StateError('Upload at least one card side (Front or Back).');
    }

    final effectiveFilter = forceGrayscale &&
            filter != ScanFilterMode.grayscale &&
            filter != ScanFilterMode.bwCrisp
        ? ScanFilterMode.grayscale
        : filter;

    final cards = <pw.MemoryImage>[];
    if (frontFile != null) {
      final frontBytes = await processImageBytes(
        frontFile,
        filter: effectiveFilter,
        brightness: brightness,
        contrast: contrast,
        autoCropCard: autoCropCard,
        detectPerspective: autoCropCard && frontQuad == null,
        manualQuad: frontQuad,
        maxDimension: 2000,
        jpegQuality: 94,
      );
      cards.add(pw.MemoryImage(frontBytes));
    }
    if (backFile != null) {
      final backBytes = await processImageBytes(
        backFile,
        filter: effectiveFilter,
        brightness: brightness,
        contrast: contrast,
        autoCropCard: autoCropCard,
        detectPerspective: autoCropCard && backQuad == null,
        manualQuad: backQuad,
        maxDimension: 2000,
        jpegQuality: 94,
      );
      cards.add(pw.MemoryImage(backBytes));
    }

    final fImg = cards.first;
    final bImg = cards.length > 1 ? cards[1] : null;

    final pageFormat = landscape ? baseFormat.landscape : baseFormat.portrait;
    final marginPt = marginMm * PdfPageFormat.mm;
    final gapPt = gapMm * PdfPageFormat.mm;
    final availW = math.max(40.0, pageFormat.width - marginPt * 2);
    final availH = math.max(40.0, pageFormat.height - marginPt * 2);

    double cardW = kIdCardWidthMm * PdfPageFormat.mm * cardScale;
    double cardH = kIdCardHeightMm * PdfPageFormat.mm * cardScale;

    final pairHorizontal = bImg != null &&
        (layout == IdCardLayout.sideBySide ||
            layout == IdCardLayout.stackedTop ||
            layout == IdCardLayout.multi2Sets ||
            layout == IdCardLayout.multi4Sets ||
            layout == IdCardLayout.customPosition);

    if (pairHorizontal && (cardW * 2 + gapPt > availW || fitToPage)) {
      final maxW = (availW - gapPt) * 0.5;
      if (fitToPage || maxW < cardW) {
        final s = maxW / cardW;
        cardW *= s;
        cardH = cardW / kIdCardAspect;
      }
    } else if (bImg != null && !pairHorizontal && (cardH * 2 + gapPt > availH || fitToPage)) {
      final maxH = (availH - gapPt) * 0.5;
      final maxW = availW;
      final s = math.min(maxH / cardH, maxW / cardW);
      if (fitToPage || s < 1.0) {
        cardW *= s;
        cardH = cardW / kIdCardAspect;
      }
    } else if (bImg == null && (cardW > availW || fitToPage)) {
      final s = math.min(availW / cardW, availH / cardH);
      if (fitToPage || s < 1.0) {
        cardW *= s;
        cardH = cardW / kIdCardAspect;
      }
    }

    pw.Widget cardBox(pw.MemoryImage im, double w, double h) {
      return pw.Container(
        width: w,
        height: h,
        decoration: showBorder
            ? pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey500, width: 0.7),
              )
            : null,
        child: pw.Image(im, fit: pw.BoxFit.contain),
      );
    }

    pw.Widget buildRow(double w, double h) {
      if (bImg == null) return cardBox(fImg, w, h);
      return pw.Row(
        mainAxisSize: pw.MainAxisSize.min,
        children: [
          cardBox(fImg, w, h),
          pw.SizedBox(width: gapPt),
          cardBox(bImg, w, h),
        ],
      );
    }

    final doc = pw.Document();
    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        margin: pw.EdgeInsets.all(marginPt),
        build: (_) {
          switch (layout) {
            case IdCardLayout.sideBySide:
              return pw.Center(child: buildRow(cardW, cardH));

            case IdCardLayout.stackedCenter:
              return pw.Align(
                alignment: pw.Alignment.topCenter,
                child: pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 10),
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      cardBox(fImg, cardW, cardH),
                      if (bImg != null) ...[
                        pw.SizedBox(height: gapPt),
                        cardBox(bImg, cardW, cardH),
                      ],
                    ],
                  ),
                ),
              );

            case IdCardLayout.stackedTop:
              return pw.Align(
                alignment: pw.Alignment.topCenter,
                child: pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 10),
                  child: buildRow(cardW, cardH),
                ),
              );

            case IdCardLayout.customPosition:
              final totalW = bImg != null ? (cardW * 2 + gapPt) : cardW;
              final ox = (customOffsetXMm * PdfPageFormat.mm)
                  .clamp(0.0, math.max(0.0, availW - totalW))
                  .toDouble();
              final oy = (customOffsetYMm * PdfPageFormat.mm)
                  .clamp(0.0, math.max(0.0, availH - cardH))
                  .toDouble();
              return pw.Stack(
                children: [
                  pw.Positioned(
                    left: ox,
                    top: oy,
                    child: buildRow(cardW, cardH),
                  ),
                ],
              );

            case IdCardLayout.multi2Sets:
              return pw.Align(
                alignment: pw.Alignment.topCenter,
                child: pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 10),
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      buildRow(cardW, cardH),
                      pw.SizedBox(height: math.max(gapPt, 18)),
                      buildRow(cardW, cardH),
                    ],
                  ),
                ),
              );

            case IdCardLayout.multi4Sets:
              final maxCellH = (availH - gapPt * 3) / 4.0;
              final sw = math.min(cardW * 0.96, maxCellH * kIdCardAspect);
              final sh = sw / kIdCardAspect;
              return pw.Align(
                alignment: pw.Alignment.topCenter,
                child: pw.Padding(
                  padding: const pw.EdgeInsets.only(top: 10),
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: List.generate(
                      4,
                      (idx) => pw.Padding(
                        padding: pw.EdgeInsets.only(bottom: idx < 3 ? gapPt : 0),
                        child: buildRow(sw, sh),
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

  /// SmartScan multi-page PDF builder with full enhancement parameters.
  Future<File> buildScannedDocumentPdf({
    required List<File> pages,
    required ScanFilterMode filter,
    double brightness = 0.0,
    double contrast = 1.0,
    double sharpness = 0.0,
    double exposure = 0.0,
    double noiseReduction = 0.0,
    PdfPageFormat format = PdfPageFormat.a4,
    int maxDimension = 1900,
    int jpegQuality = 88,
    String? customName,
  }) async {
    if (pages.isEmpty) throw StateError('Add at least one scanned page.');
    final doc = pw.Document();
    for (final file in pages) {
      final bytes = await processImageBytes(
        file,
        filter: filter,
        brightness: brightness,
        contrast: contrast,
        sharpness: sharpness,
        exposure: exposure,
        noiseReduction: noiseReduction,
        autoCropCard: false,
        maxDimension: maxDimension,
        jpegQuality: jpegQuality,
      );
      final pdfImg = pw.MemoryImage(bytes);
      doc.addPage(
        pw.Page(
          pageFormat: format,
          margin: const pw.EdgeInsets.all(8),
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
    final base = (customName ?? 'scan_${_uuid.v4().substring(0, 8)}')
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final fileName = base.toLowerCase().endsWith('.pdf') ? base : '$base.pdf';
    final out = File(p.join(outDir.path, fileName));
    await out.writeAsBytes(await doc.save());
    return out;
  }
}
