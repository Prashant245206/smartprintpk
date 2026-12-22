import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart' show Color, Rect;
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:google_mlkit_selfie_segmentation/google_mlkit_selfie_segmentation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:uuid/uuid.dart';

import '../models/printer_info.dart';

const double kMmPerInch = 25.4;

/// Configurable physical passport / ID photo dimensions (in mm).
class PassportPhotoPreset {
  final String id;
  final String label;
  final double widthMm;
  final double heightMm;
  final String note;

  const PassportPhotoPreset({
    required this.id,
    required this.label,
    required this.widthMm,
    required this.heightMm,
    this.note = '',
  });

  double get aspect => widthMm / math.max(0.1, heightMm);

  static const List<PassportPhotoPreset> defaults = [
    PassportPhotoPreset(
      id: '35x45mm',
      label: '35 × 45 mm',
      widthMm: 35.0,
      heightMm: 45.0,
      note: 'Standard / EU / India visa',
    ),
    PassportPhotoPreset(
      id: '2x2in',
      label: '2 × 2 in',
      widthMm: 50.8,
      heightMm: 50.8,
      note: 'US / India passport',
    ),
    PassportPhotoPreset(
      id: '1x1.25in',
      label: '1 × 1.25 in',
      widthMm: 25.4,
      heightMm: 31.75,
      note: 'Stamp size',
    ),
    PassportPhotoPreset(
      id: '1.2x1.5in',
      label: '1.2 × 1.5 in',
      widthMm: 30.48,
      heightMm: 38.1,
      note: 'Small ID card',
    ),
    PassportPhotoPreset(
      id: '1.5x2in',
      label: '1.5 × 2 in',
      widthMm: 38.1,
      heightMm: 50.8,
      note: 'Medium ID photo',
    ),
  ];
}

class StudioPaperPreset {
  final String id;
  final String label;
  final double widthMm;
  final double heightMm;
  final String apiPaperName;

  const StudioPaperPreset({
    required this.id,
    required this.label,
    required this.widthMm,
    required this.heightMm,
    required this.apiPaperName,
  });

  static const List<StudioPaperPreset> defaults = [
    StudioPaperPreset(id: '4x6', label: '4 × 6 in', widthMm: 101.6, heightMm: 152.4, apiPaperName: '4x6'),
    StudioPaperPreset(id: '5x7', label: '5 × 7 in', widthMm: 127.0, heightMm: 177.8, apiPaperName: '5x7'),
    StudioPaperPreset(id: 'a4', label: 'A4', widthMm: 210.0, heightMm: 297.0, apiPaperName: 'A4'),
    StudioPaperPreset(id: 'a5', label: 'A5', widthMm: 148.0, heightMm: 210.0, apiPaperName: 'A5'),
  ];
}

enum PhotoFinishOption { glossy, matte, semiGloss, highGloss }

extension PhotoFinishMeta on PhotoFinishOption {
  String get label {
    switch (this) {
      case PhotoFinishOption.glossy:
        return 'Glossy';
      case PhotoFinishOption.matte:
        return 'Matte';
      case PhotoFinishOption.semiGloss:
        return 'Semi-Gloss';
      case PhotoFinishOption.highGloss:
        return 'High-Gloss';
    }
  }

  /// Maps finish choice to a REAL printer driver media type name (never faked with filters!).
  String? matchDriverMedia(List<MediaTypeInfo> available) {
    if (available.isEmpty) return null;
    final keywords = switch (this) {
      PhotoFinishOption.glossy => ['glossy', 'premium glossy', 'photo glossy', 'gloss', 'photographic'],
      PhotoFinishOption.matte => ['matte', 'heavy matte', 'photo matte'],
      PhotoFinishOption.semiGloss => ['semi-gloss', 'semigloss', 'luster', 'satin'],
      PhotoFinishOption.highGloss => ['premium glossy', 'high-gloss', 'ultra glossy', 'glossy', 'photographic'],
    };
    for (final kw in keywords) {
      for (final m in available) {
        if (m.name.toLowerCase().contains(kw)) return m.name;
      }
    }
    return null;
  }
}

enum PhotoBorderStyle { none, white, black, custom }

class BgPresetColor {
  final String label;
  final int? argb; // null = original background
  const BgPresetColor(this.label, this.argb);

  static const List<BgPresetColor> defaults = [
    BgPresetColor('Original', null),
    BgPresetColor('White', 0xFFFFFFFF),
    BgPresetColor('Light Blue', 0xFFDCEEFF),
    BgPresetColor('Royal Blue', 0xFF1E4F9C),
    BgPresetColor('Light Grey', 0xFFE5E7EB),
    BgPresetColor('Red', 0xFFDC2626),
  ];
}

/// Non-destructive editing parameters supporting full Undo/Redo/Reset.
class PhotoEditParams {
  final double brightness; // -50..50
  final double contrast; // -50..50
  final double exposure; // -1.5..1.5 EV
  final double saturation; // -50..50
  final double temperature; // -50..50 (cool..warm)
  final double tint; // -50..50 (green..magenta)
  final double highlights; // -50..50
  final double shadows; // -50..50
  final double sharpness; // 0..100
  final double clarity; // 0..100
  final double gamma; // 0.6..1.6
  final double noiseReduction; // 0..100

  final bool removeBackground;
  final int? bgColorArgb; // null = original (or custom image if bgImagePath != null)
  final String? bgImagePath;
  final double edgeSmoothing; // 0..1

  final PhotoBorderStyle borderStyle;
  final int borderColorArgb;
  final double borderThicknessMm; // 0..3.0

  // Normalized crop rectangle within rotated source image `[0..1]`
  final double cropX;
  final double cropY;
  final double cropW;
  final double cropH;

  const PhotoEditParams({
    this.brightness = 0,
    this.contrast = 0,
    this.exposure = 0,
    this.saturation = 0,
    this.temperature = 0,
    this.tint = 0,
    this.highlights = 0,
    this.shadows = 0,
    this.sharpness = 0,
    this.clarity = 0,
    this.gamma = 1.0,
    this.noiseReduction = 0,
    this.removeBackground = false,
    this.bgColorArgb,
    this.bgImagePath,
    this.edgeSmoothing = 0.45,
    this.borderStyle = PhotoBorderStyle.white,
    this.borderColorArgb = 0xFFFFFFFF,
    this.borderThicknessMm = 0.6,
    this.cropX = 0.0,
    this.cropY = 0.0,
    this.cropW = 1.0,
    this.cropH = 1.0,
  });

  PhotoEditParams copyWith({
    double? brightness,
    double? contrast,
    double? exposure,
    double? saturation,
    double? temperature,
    double? tint,
    double? highlights,
    double? shadows,
    double? sharpness,
    double? clarity,
    double? gamma,
    double? noiseReduction,
    bool? removeBackground,
    int? bgColorArgb,
    bool clearBgColor = false,
    String? bgImagePath,
    bool clearBgImage = false,
    double? edgeSmoothing,
    PhotoBorderStyle? borderStyle,
    int? borderColorArgb,
    double? borderThicknessMm,
    double? cropX,
    double? cropY,
    double? cropW,
    double? cropH,
  }) =>
      PhotoEditParams(
        brightness: brightness ?? this.brightness,
        contrast: contrast ?? this.contrast,
        exposure: exposure ?? this.exposure,
        saturation: saturation ?? this.saturation,
        temperature: temperature ?? this.temperature,
        tint: tint ?? this.tint,
        highlights: highlights ?? this.highlights,
        shadows: shadows ?? this.shadows,
        sharpness: sharpness ?? this.sharpness,
        clarity: clarity ?? this.clarity,
        gamma: gamma ?? this.gamma,
        noiseReduction: noiseReduction ?? this.noiseReduction,
        removeBackground: removeBackground ?? this.removeBackground,
        bgColorArgb: clearBgColor ? null : (bgColorArgb ?? this.bgColorArgb),
        bgImagePath: clearBgImage ? null : (bgImagePath ?? this.bgImagePath),
        edgeSmoothing: edgeSmoothing ?? this.edgeSmoothing,
        borderStyle: borderStyle ?? this.borderStyle,
        borderColorArgb: borderColorArgb ?? this.borderColorArgb,
        borderThicknessMm: borderThicknessMm ?? this.borderThicknessMm,
        cropX: cropX ?? this.cropX,
        cropY: cropY ?? this.cropY,
        cropW: cropW ?? this.cropW,
        cropH: cropH ?? this.cropH,
      );

  bool get hasEnhancements =>
      brightness != 0 ||
      contrast != 0 ||
      exposure != 0 ||
      saturation != 0 ||
      temperature != 0 ||
      tint != 0 ||
      highlights != 0 ||
      shadows != 0 ||
      sharpness != 0 ||
      clarity != 0 ||
      (gamma - 1.0).abs() > 0.01 ||
      noiseReduction != 0;

  int get effectiveBorderColorArgb {
    switch (borderStyle) {
      case PhotoBorderStyle.none:
        return 0x00000000;
      case PhotoBorderStyle.white:
        return 0xFFFFFFFF;
      case PhotoBorderStyle.black:
        return 0xFF000000;
      case PhotoBorderStyle.custom:
        return borderColorArgb;
    }
  }
}

/// Undo/Redo stack for non-destructive Photo Studio edits.
class PhotoEditHistory {
  final List<PhotoEditParams> _undo = [];
  final List<PhotoEditParams> _redo = [];
  PhotoEditParams current;

  PhotoEditHistory([this.current = const PhotoEditParams()]);

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void push(PhotoEditParams next) {
    _undo.add(current);
    if (_undo.length > 30) _undo.removeAt(0);
    _redo.clear();
    current = next;
  }

  PhotoEditParams undo() {
    if (_undo.isEmpty) return current;
    _redo.add(current);
    current = _undo.removeLast();
    return current;
  }

  PhotoEditParams redo() {
    if (_redo.isEmpty) return current;
    _undo.add(current);
    current = _redo.removeLast();
    return current;
  }

  PhotoEditParams reset() {
    _undo.add(current);
    _redo.clear();
    current = const PhotoEditParams();
    return current;
  }
}

/// Exact physical placement rectangle (mm) on a single paper sheet.
class PlacedPhotoRect {
  final double xMm;
  final double yMm;
  final double widthMm;
  final double heightMm;

  const PlacedPhotoRect({
    required this.xMm,
    required this.yMm,
    required this.widthMm,
    required this.heightMm,
  });
}

/// Result of intelligent exact-dimension multi-copy sheet packing.
class PhotoSheetPlan {
  final double paperWidthMm;
  final double paperHeightMm;
  final bool landscape;
  final double photoWidthMm;
  final double photoHeightMm;
  final int columns;
  final int rows;
  final int maxPerSheet;
  final int totalCopies;
  final int totalSheets;
  final double marginMm;
  final double spacingMm;
  final List<List<PlacedPhotoRect>> sheets;
  final bool fitsOnPaper;

  const PhotoSheetPlan({
    required this.paperWidthMm,
    required this.paperHeightMm,
    required this.landscape,
    required this.photoWidthMm,
    required this.photoHeightMm,
    required this.columns,
    required this.rows,
    required this.maxPerSheet,
    required this.totalCopies,
    required this.totalSheets,
    required this.marginMm,
    required this.spacingMm,
    required this.sheets,
    required this.fitsOnPaper,
  });
}

/// Editable person segmentation alpha mask (0 = background, 255 = person).
class PersonAlphaMask {
  final int width;
  final int height;
  final Uint8List alpha; // length = width * height

  const PersonAlphaMask({
    required this.width,
    required this.height,
    required this.alpha,
  });

  PersonAlphaMask clone() => PersonAlphaMask(
        width: width,
        height: height,
        alpha: Uint8List.fromList(alpha),
      );
}

class DetectedFaceInfo {
  final Rect boundingBox;
  final int imageWidth;
  final int imageHeight;
  final double? leftEyeY;
  final double? rightEyeY;

  const DetectedFaceInfo({
    required this.boundingBox,
    required this.imageWidth,
    required this.imageHeight,
    this.leftEyeY,
    this.rightEyeY,
  });
}

class _RenderPhotoRequest {
  final String inputPath;
  final PhotoEditParams params;
  final int? maskW;
  final int? maskH;
  final Uint8List? maskAlpha;
  final int outputWidthPx;
  final int outputHeightPx;
  final int jpegQuality;

  const _RenderPhotoRequest({
    required this.inputPath,
    required this.params,
    this.maskW,
    this.maskH,
    this.maskAlpha,
    required this.outputWidthPx,
    required this.outputHeightPx,
    required this.jpegQuality,
  });
}

Uint8List _renderPhotoWorker(_RenderPhotoRequest req) {
  final raw = File(req.inputPath).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) throw StateError('Unable to decode studio photo.');
  var work = img.bakeOrientation(decoded);

  final p = req.params;

  // 1) Composite AI background replacement BEFORE cropping so mask coords stay aligned
  if (p.removeBackground &&
      req.maskAlpha != null &&
      req.maskW != null &&
      req.maskH != null &&
      (p.bgColorArgb != null || p.bgImagePath != null)) {
    final mw = req.maskW!;
    final mh = req.maskH!;
    final ma = req.maskAlpha!;
    final smoothR = (p.edgeSmoothing * 2.0).round();

    img.Image? bgImg;
    if (p.bgImagePath != null && File(p.bgImagePath!).existsSync()) {
      final bgRaw = File(p.bgImagePath!).readAsBytesSync();
      final bgDec = img.decodeImage(bgRaw);
      if (bgDec != null) {
        bgImg = img.copyResize(
          img.bakeOrientation(bgDec),
          width: work.width,
          height: work.height,
          interpolation: img.Interpolation.linear,
        );
      }
    }
    final color = Color(p.bgColorArgb ?? 0xFFFFFFFF);
    final bgR = color.red;
    final bgG = color.green;
    final bgB = color.blue;

    // 1) Morphological 3x3 close (fills patchy gaps inside clothing/hair)
    final closed = _morphCloseMask(ma, mw, mh);
    // 2) Smooth separable feather pass scaled with edgeSmoothing
    final smoothR = math.max(1, (p.edgeSmoothing * 3.0).round());
    final alphaBuf = _separableBlurMask(closed, mw, mh, smoothR);

    // Estimate original image edge background tint for spill decontamination
    double estBgR = 0, estBgG = 0, estBgB = 0;
    int estCnt = 0;
    final step = math.max(1, math.min(work.width, work.height) ~/ 64);
    for (int y = 0; y < work.height; y += step) {
      final my = (y * (mh - 1) / math.max(1, work.height - 1)).round();
      for (int x = 0; x < work.width; x += step) {
        final mx = (x * (mw - 1) / math.max(1, work.width - 1)).round();
        if (alphaBuf[my * mw + mx] < 24) {
          final px = work.getPixel(x, y);
          estBgR += px.r;
          estBgG += px.g;
          estBgB += px.b;
          estCnt++;
        }
      }
    }
    if (estCnt > 0) {
      estBgR /= estCnt;
      estBgG /= estCnt;
      estBgB /= estCnt;
    }

    for (int y = 0; y < work.height; y++) {
      final my = (y * (mh - 1) / math.max(1, work.height - 1));
      final my0 = my.floor().clamp(0, mh - 1);
      final my1 = math.min(mh - 1, my0 + 1);
      final fy = my - my0;

      for (int x = 0; x < work.width; x++) {
        final mx = (x * (mw - 1) / math.max(1, work.width - 1));
        final mx0 = mx.floor().clamp(0, mw - 1);
        final mx1 = math.min(mw - 1, mx0 + 1);
        final fx = mx - mx0;

        final a00 = alphaBuf[my0 * mw + mx0];
        final a10 = alphaBuf[my0 * mw + mx1];
        final a01 = alphaBuf[my1 * mw + mx0];
        final a11 = alphaBuf[my1 * mw + mx1];
        double a = (a00 * (1 - fx) * (1 - fy) +
                a10 * fx * (1 - fy) +
                a01 * (1 - fx) * fy +
                a11 * fx * fy) /
            255.0;

        // Smooth Hermite ramp eliminating patchy midtones & leaving uniform background
        a = ((a - 0.14) / 0.72).clamp(0.0, 1.0);
        a = a * a * (3.0 - 2.0 * a);

        final tr = bgImg != null ? bgImg.getPixel(x, y).r : bgR;
        final tg = bgImg != null ? bgImg.getPixel(x, y).g : bgG;
        final tb = bgImg != null ? bgImg.getPixel(x, y).b : bgB;

        if (a <= 0.02) {
          work.setPixelRgba(x, y, tr.toInt(), tg.toInt(), tb.toInt(), 255);
          continue;
        }
        final px = work.getPixel(x, y);
        if (a >= 0.98) {
          work.setPixelRgba(x, y, px.r.toInt(), px.g.toInt(), px.b.toInt(), 255);
          continue;
        }

        // Unmix / decontaminate boundary foreground pixels from original background bleed
        double fgR = px.r.toDouble();
        double fgG = px.g.toDouble();
        double fgB = px.b.toDouble();
        if (estCnt > 0 && a > 0.25) {
          fgR = ((fgR - (1.0 - a) * estBgR) / a).clamp(0.0, 255.0);
          fgG = ((fgG - (1.0 - a) * estBgG) / a).clamp(0.0, 255.0);
          fgB = ((fgB - (1.0 - a) * estBgB) / a).clamp(0.0, 255.0);
        }

        final r = (fgR * a + tr * (1.0 - a)).round().clamp(0, 255);
        final g = (fgG * a + tg * (1.0 - a)).round().clamp(0, 255);
        final b = (fgB * a + tb * (1.0 - a)).round().clamp(0, 255);
        work.setPixelRgba(x, y, r, g, b, 255);
      }
    }
  }

  // 2) Apply normalized passport crop
  final cx = (p.cropX * work.width).round().clamp(0, work.width - 2);
  final cy = (p.cropY * work.height).round().clamp(0, work.height - 2);
  final cw = (p.cropW * work.width).round().clamp(2, work.width - cx);
  final ch = (p.cropH * work.height).round().clamp(2, work.height - cy);
  if (cx > 0 || cy > 0 || cw < work.width || ch < work.height) {
    work = img.copyCrop(work, x: cx, y: cy, width: cw, height: ch);
  }

  // 3) Resize precisely to target print/preview resolution using high-quality interpolation
  if (req.outputWidthPx > 0 && req.outputHeightPx > 0) {
    work = img.copyResize(
      work,
      width: req.outputWidthPx,
      height: req.outputHeightPx,
      interpolation: img.Interpolation.cubic,
    );
  }

  // 4) Optional gentle noise reduction (preserves natural skin texture)
  if (p.noiseReduction > 5) {
    final rad = p.noiseReduction > 60 ? 2 : 1;
    work = img.gaussianBlur(work, radius: rad);
  }

  // 5) Per-pixel non-destructive color/tone adjustments
  final expGain = math.pow(2.0, p.exposure).toDouble();
  final cFactor = (1.0 + p.contrast / 100.0).clamp(0.4, 1.8);
  final bShift = p.brightness * 2.1;
  final satFactor = (1.0 + p.saturation / 100.0).clamp(0.0, 2.0);
  final tempShift = p.temperature * 0.7;
  final tintShift = p.tint * 0.5;
  final hiAdj = p.highlights * 0.6;
  final shAdj = p.shadows * 0.75;
  final invGamma = 1.0 / p.gamma.clamp(0.5, 2.0);
  final clarityBoost = p.clarity / 220.0;

  if (p.hasEnhancements) {
    for (final px in work) {
      double r = px.r.toDouble() * expGain;
      double g = px.g.toDouble() * expGain;
      double b = px.b.toDouble() * expGain;

      // White balance temperature & tint
      r += tempShift;
      b -= tempShift;
      g -= tintShift;
      r += tintShift * 0.5;
      b += tintShift * 0.5;

      // Shadows & Highlights recovery
      final lum01 = ((0.299 * r + 0.587 * g + 0.114 * b) / 255.0).clamp(0.0, 1.0);
      if (shAdj != 0) {
        final shW = math.pow(1.0 - lum01, 2.0).toDouble();
        r += shAdj * shW;
        g += shAdj * shW;
        b += shAdj * shW;
      }
      if (hiAdj != 0) {
        final hiW = math.pow(lum01, 2.0).toDouble();
        r += hiAdj * hiW;
        g += hiAdj * hiW;
        b += hiAdj * hiW;
      }

      // Contrast + gentle mid-tone clarity + brightness
      final effC = cFactor * (1.0 + clarityBoost * 0.35);
      r = (r - 128.0) * effC + 128.0 + bShift;
      g = (g - 128.0) * effC + 128.0 + bShift;
      b = (b - 128.0) * effC + 128.0 + bShift;

      // Gamma curve
      if ((invGamma - 1.0).abs() > 0.01) {
        r = math.pow((r / 255.0).clamp(0.0, 1.0), invGamma) * 255.0;
        g = math.pow((g / 255.0).clamp(0.0, 1.0), invGamma) * 255.0;
        b = math.pow((b / 255.0).clamp(0.0, 1.0), invGamma) * 255.0;
      }

      // Saturation
      if ((satFactor - 1.0).abs() > 0.01) {
        final gray = 0.299 * r + 0.587 * g + 0.114 * b;
        r = gray + (r - gray) * satFactor;
        g = gray + (g - gray) * satFactor;
        b = gray + (b - gray) * satFactor;
      }

      px.r = r.round().clamp(0, 255);
      px.g = g.round().clamp(0, 255);
      px.b = b.round().clamp(0, 255);
    }
  }

  // 6) Gentle sharpening (avoid plastic halo)
  if (p.sharpness > 5) {
    final s = (p.sharpness / 100.0 * 0.55).clamp(0.0, 0.55);
    work = img.convolution(
      work,
      filter: [
        0, -s, 0,
        -s, 1 + 4 * s, -s,
        0, -s, 0,
      ],
    );
  }

  return Uint8List.fromList(img.encodeJpg(work, quality: req.jpegQuality));
}

Uint8List _morphCloseMask(Uint8List src, int w, int h) {
  final dil = Uint8List(w * h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      int m = 0;
      for (int dy = -1; dy <= 1; dy++) {
        final yy = (y + dy).clamp(0, h - 1);
        for (int dx = -1; dx <= 1; dx++) {
          final v = src[yy * w + (x + dx).clamp(0, w - 1)];
          if (v > m) m = v;
        }
      }
      dil[y * w + x] = m;
    }
  }
  final out = Uint8List(w * h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      int m = 255;
      for (int dy = -1; dy <= 1; dy++) {
        final yy = (y + dy).clamp(0, h - 1);
        for (int dx = -1; dx <= 1; dx++) {
          final v = dil[yy * w + (x + dx).clamp(0, w - 1)];
          if (v < m) m = v;
        }
      }
      out[y * w + x] = m;
    }
  }
  return out;
}

Uint8List _separableBlurMask(Uint8List src, int w, int h, int radius) {
  if (radius <= 0) return src;
  final horiz = Uint8List(w * h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      int sum = 0, cnt = 0;
      final x0 = math.max(0, x - radius);
      final x1 = math.min(w - 1, x + radius);
      for (int xx = x0; xx <= x1; xx++) {
        sum += src[y * w + xx];
        cnt++;
      }
      horiz[y * w + x] = (sum / cnt).round();
    }
  }
  final out = Uint8List(w * h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      int sum = 0, cnt = 0;
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      for (int yy = y0; yy <= y1; yy++) {
        sum += horiz[yy * w + x];
        cnt++;
      }
      out[y * w + x] = (sum / cnt).round();
    }
  }
  return out;
}

PhotoEditParams _computeAutoEnhanceWorker(String path) {
  final raw = File(path).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) return const PhotoEditParams();
  final small = img.copyResize(img.bakeOrientation(decoded), width: 120);

  double sumR = 0, sumG = 0, sumB = 0, sumLum = 0;
  final lums = <double>[];
  int n = 0;
  for (final px in small) {
    final r = px.r.toDouble();
    final g = px.g.toDouble();
    final b = px.b.toDouble();
    final lum = 0.299 * r + 0.587 * g + 0.114 * b;
    sumR += r;
    sumG += g;
    sumB += b;
    sumLum += lum;
    lums.add(lum);
    n++;
  }
  if (n == 0) return const PhotoEditParams();
  lums.sort();
  final avgLum = sumLum / n;
  final p5 = lums[(n * 0.05).floor()];
  final p95 = lums[(n * 0.95).floor()];
  final range = math.max(20.0, p95 - p5);

  // Target balanced natural portrait brightness (~140) without washing skin
  final bright = ((138.0 - avgLum) * 0.28).clamp(-18.0, 22.0);
  final contrast = ((190.0 - range) * 0.16).clamp(0.0, 20.0);
  final shadows = p5 < 42 ? 16.0 : 6.0;
  final highlights = p95 > 235 ? -10.0 : 0.0;

  // Gentle gray-world white balance correction capped for natural skin tones
  final avgR = sumR / n;
  final avgB = sumB / n;
  final temp = ((avgB - avgR) * 0.18).clamp(-10.0, 10.0);

  return PhotoEditParams(
    brightness: bright,
    contrast: contrast,
    shadows: shadows,
    highlights: highlights,
    temperature: temp,
    saturation: 6.0,
    sharpness: 18.0,
    clarity: 10.0,
  );
}

class PhotoStudioService {
  final _uuid = const Uuid();

  /// Runs on-device ML Kit Selfie Segmentation (100% local, zero cloud upload).
  Future<PersonAlphaMask?> segmentPerson(File imageFile) async {
    final segmenter = SelfieSegmenter(
      mode: SegmenterMode.single,
      enableRawSizeMask: true,
    );
    try {
      final input = InputImage.fromFilePath(imageFile.path);
      final mask = await segmenter.processImage(input);
      if (mask == null) return null;
      final alpha = Uint8List(mask.confidences.length);
      for (int i = 0; i < mask.confidences.length; i++) {
        alpha[i] = (mask.confidences[i] * 255.0).round().clamp(0, 255);
      }
      return PersonAlphaMask(width: mask.width, height: mask.height, alpha: alpha);
    } finally {
      await segmenter.close();
    }
  }

  /// Runs on-device ML Kit Face Detection with landmarks for automatic passport crop alignment.
  Future<DetectedFaceInfo?> detectPrimaryFace(File imageFile) async {
    final detector = FaceDetector(
      options: FaceDetectorOptions(
        enableLandmarks: true,
        performanceMode: FaceDetectorMode.accurate,
      ),
    );
    try {
      final raw = await imageFile.readAsBytes();
      final decoded = img.decodeImage(raw);
      if (decoded == null) return null;
      final baked = img.bakeOrientation(decoded);

      final input = InputImage.fromFilePath(imageFile.path);
      final faces = await detector.processImage(input);
      if (faces.isEmpty) return null;

      // Pick largest prominent face
      faces.sort((a, b) =>
          (b.boundingBox.width * b.boundingBox.height)
              .compareTo(a.boundingBox.width * a.boundingBox.height));
      final f = faces.first;
      final leftEye = f.landmarks[FaceLandmarkType.leftEye];
      final rightEye = f.landmarks[FaceLandmarkType.rightEye];

      return DetectedFaceInfo(
        boundingBox: f.boundingBox,
        imageWidth: baked.width,
        imageHeight: baked.height,
        leftEyeY: leftEye?.position.y.toDouble(),
        rightEyeY: rightEye?.position.y.toDouble(),
      );
    } finally {
      await detector.close();
    }
  }

  /// Computes a normalized `[0..1]` passport crop box centered on the detected face
  /// with proper headroom (~12-18% above crown) and shoulders framing.
  PhotoEditParams applyFaceAwareCrop(
    PhotoEditParams base,
    DetectedFaceInfo face,
    double targetAspect,
  ) {
    final iw = math.max(1.0, face.imageWidth.toDouble());
    final ih = math.max(1.0, face.imageHeight.toDouble());
    final bb = face.boundingBox;

    // Face height is roughly 52% of ideal passport photo height
    double cropH = (bb.height * 1.92) / ih;
    double cropW = (cropH * ih * targetAspect) / iw;

    // Clamp to image bounds without breaking aspect ratio
    if (cropW > 1.0) {
      final s = 1.0 / cropW;
      cropW *= s;
      cropH *= s;
    }
    if (cropH > 1.0) {
      final s = 1.0 / cropH;
      cropW *= s;
      cropH *= s;
    }

    final faceCenterX = bb.center.dx / iw;
    // Place face center slightly above middle (~46% down) to show shoulders cleanly
    final faceCenterY = bb.center.dy / ih;

    double x = faceCenterX - cropW * 0.5;
    double y = faceCenterY - cropH * 0.44;
    x = x.clamp(0.0, math.max(0.0, 1.0 - cropW));
    y = y.clamp(0.0, math.max(0.0, 1.0 - cropH));

    return base.copyWith(cropX: x, cropY: y, cropW: cropW, cropH: cropH);
  }

  /// Analyzes the photo locally and returns balanced auto-enhancement settings.
  Future<PhotoEditParams> computeAutoEnhance(File imageFile, PhotoEditParams current) async {
    final auto = await Isolate.run(() => _computeAutoEnhanceWorker(imageFile.path));
    return current.copyWith(
      brightness: auto.brightness,
      contrast: auto.contrast,
      shadows: auto.shadows,
      highlights: auto.highlights,
      temperature: auto.temperature,
      saturation: auto.saturation,
      sharpness: auto.sharpness,
      clarity: auto.clarity,
    );
  }

  /// Renders a preview or print-ready photo off the UI thread.
  Future<Uint8List> renderPhotoBytes({
    required File inputFile,
    required PhotoEditParams params,
    PersonAlphaMask? mask,
    required int outputWidthPx,
    required int outputHeightPx,
    int jpegQuality = 95,
  }) {
    return Isolate.run(() => _renderPhotoWorker(_RenderPhotoRequest(
          inputPath: inputFile.path,
          params: params,
          maskW: mask?.width,
          maskH: mask?.height,
          maskAlpha: mask?.alpha,
          outputWidthPx: outputWidthPx,
          outputHeightPx: outputHeightPx,
          jpegQuality: jpegQuality,
        )));
  }

  /// Intelligent exact-dimension multi-copy sheet packing engine.
  /// NEVER shrinks or distorts physical photo dimensions!
  /// Picks portrait or landscape sheet orientation to maximize fit when `autoOrientation` is true.
  static PhotoSheetPlan computeSheetLayout({
    required double paperWidthMm,
    required double paperHeightMm,
    required double photoWidthMm,
    required double photoHeightMm,
    required int copies,
    double marginMm = 5.0,
    double spacingMm = 3.0,
    bool autoOrientation = true,
    bool preferLandscape = false,
  }) {
    final safeCopies = math.max(1, copies);
    final safeMargin = math.max(0.0, marginMm);
    final safeSpacing = math.max(0.0, spacingMm);

    ({int cols, int rows, double pw, double ph, bool land}) calc(double pw, double ph, bool land) {
      final availW = pw - safeMargin * 2;
      final availH = ph - safeMargin * 2;
      if (availW < photoWidthMm || availH < photoHeightMm) {
        return (cols: 0, rows: 0, pw: pw, ph: ph, land: land);
      }
      final cols = ((availW + safeSpacing) / (photoWidthMm + safeSpacing)).floor();
      final rows = ((availH + safeSpacing) / (photoHeightMm + safeSpacing)).floor();
      return (cols: math.max(0, cols), rows: math.max(0, rows), pw: pw, ph: ph, land: land);
    }

    final pShort = math.min(paperWidthMm, paperHeightMm);
    final pLong = math.max(paperWidthMm, paperHeightMm);

    final portrait = calc(pShort, pLong, false);
    final landscape = calc(pLong, pShort, true);

    final chosen = autoOrientation
        ? ((landscape.cols * landscape.rows) > (portrait.cols * portrait.rows)
            ? landscape
            : portrait)
        : (preferLandscape ? landscape : portrait);

    final maxPerSheet = chosen.cols * chosen.rows;
    if (maxPerSheet <= 0) {
      return PhotoSheetPlan(
        paperWidthMm: chosen.pw,
        paperHeightMm: chosen.ph,
        landscape: chosen.land,
        photoWidthMm: photoWidthMm,
        photoHeightMm: photoHeightMm,
        columns: 0,
        rows: 0,
        maxPerSheet: 0,
        totalCopies: safeCopies,
        totalSheets: 0,
        marginMm: safeMargin,
        spacingMm: safeSpacing,
        sheets: const [],
        fitsOnPaper: false,
      );
    }

    final totalSheets = (safeCopies / maxPerSheet).ceil();
    final sheets = <List<PlacedPhotoRect>>[];
    int remaining = safeCopies;

    for (int s = 0; s < totalSheets; s++) {
      final countThisSheet = math.min(remaining, maxPerSheet);
      final usedCols = math.min(chosen.cols, countThisSheet);
      final usedRows = (countThisSheet / chosen.cols).ceil();
      final blockW = usedCols * photoWidthMm + (usedCols - 1) * safeSpacing;
      final blockH = usedRows * photoHeightMm + (usedRows - 1) * safeSpacing;
      final startX = (chosen.pw - blockW) * 0.5;
      final startY = safeMargin + math.max(0.0, (chosen.ph - safeMargin * 2 - blockH) * 0.5);

      final rects = <PlacedPhotoRect>[];
      for (int i = 0; i < countThisSheet; i++) {
        final r = i ~/ chosen.cols;
        final c = i % chosen.cols;
        rects.add(PlacedPhotoRect(
          xMm: startX + c * (photoWidthMm + safeSpacing),
          yMm: startY + r * (photoHeightMm + safeSpacing),
          widthMm: photoWidthMm,
          heightMm: photoHeightMm,
        ));
      }
      sheets.add(rects);
      remaining -= countThisSheet;
    }

    return PhotoSheetPlan(
      paperWidthMm: chosen.pw,
      paperHeightMm: chosen.ph,
      landscape: chosen.land,
      photoWidthMm: photoWidthMm,
      photoHeightMm: photoHeightMm,
      columns: chosen.cols,
      rows: chosen.rows,
      maxPerSheet: maxPerSheet,
      totalCopies: safeCopies,
      totalSheets: totalSheets,
      marginMm: safeMargin,
      spacingMm: safeSpacing,
      sheets: sheets,
      fitsOnPaper: true,
    );
  }

  /// Generates a high-resolution (300 or 600 DPI) exact-physical-mm multi-sheet PDF.
  Future<File> buildPrintSheetPdf({
    required File inputFile,
    required PhotoEditParams params,
    PersonAlphaMask? mask,
    required PhotoSheetPlan plan,
    int dpi = 300,
    bool showCutGuides = true,
  }) async {
    if (!plan.fitsOnPaper) {
      throw StateError('Photo size does not fit inside selected paper margins.');
    }

    final safeDpi = dpi.clamp(300, 600);
    // Keep crisp print bitmap (at least 600 px width even at 300 DPI for razor-sharp photos)
    final pxW = (plan.photoWidthMm / kMmPerInch * safeDpi).round().clamp(600, 2400);
    final pxH = (pxW / (plan.photoWidthMm / math.max(0.1, plan.photoHeightMm)))
        .round()
        .clamp(600, 2800);

    final renderedBytes = await renderPhotoBytes(
      inputFile: inputFile,
      params: params,
      mask: mask,
      outputWidthPx: pxW,
      outputHeightPx: pxH,
      jpegQuality: 98,
    );
    final pdfImg = pw.MemoryImage(renderedBytes);

    final pageFormat = PdfPageFormat(
      plan.paperWidthMm * PdfPageFormat.mm,
      plan.paperHeightMm * PdfPageFormat.mm,
    );

    final hasBorder = params.borderStyle != PhotoBorderStyle.none && params.borderThicknessMm > 0;
    final borderColorPdf = PdfColor.fromInt(params.effectiveBorderColorArgb);
    final borderPt = params.borderThicknessMm * PdfPageFormat.mm;

    final doc = pw.Document();
    for (final sheetRects in plan.sheets) {
      doc.addPage(
        pw.Page(
          pageFormat: pageFormat,
          margin: pw.EdgeInsets.zero,
          build: (_) {
            return pw.Stack(
              children: [
                for (final r in sheetRects) ...[
                  pw.Positioned(
                    left: r.xMm * PdfPageFormat.mm,
                    top: r.yMm * PdfPageFormat.mm,
                    child: pw.Container(
                      width: r.widthMm * PdfPageFormat.mm,
                      height: r.heightMm * PdfPageFormat.mm,
                      decoration: hasBorder
                          ? pw.BoxDecoration(
                              border: pw.Border.all(color: borderColorPdf, width: borderPt),
                            )
                          : null,
                      child: pw.Image(pdfImg, fit: pw.BoxFit.fill),
                    ),
                  ),
                  if (showCutGuides)
                    pw.Positioned(
                      left: r.xMm * PdfPageFormat.mm,
                      top: r.yMm * PdfPageFormat.mm,
                      child: pw.Container(
                        width: r.widthMm * PdfPageFormat.mm,
                        height: r.heightMm * PdfPageFormat.mm,
                        decoration: pw.BoxDecoration(
                          border: pw.Border.all(
                            color: PdfColors.grey500,
                            width: 0.35,
                            style: pw.BorderStyle.dashed,
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            );
          },
        ),
      );
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
    if (!await outDir.exists()) await outDir.create(recursive: true);
    final out = File(p.join(
      outDir.path,
      'passport_sheet_${plan.totalCopies}x_${safeDpi}dpi_${_uuid.v4().substring(0, 6)}.pdf',
    ));
    await out.writeAsBytes(await doc.save());
    return out;
  }
}
