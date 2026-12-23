import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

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
      id: '1.2x1.5in',
      label: '1.2 × 1.5 in',
      widthMm: 30.48,
      heightMm: 38.1,
      note: 'Standard studio stamp/ID',
    ),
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

/// Non-destructive editing parameters supporting full Undo/Redo/Reset.
class PhotoEditParams {
  final double brightness; // -50..50
  final double contrast; // -50..50
  final double exposure; // -1.5..1.5 EV
  final double saturation; // -50..50
  final double temperature; // -50..50
  final double tint; // -50..50
  final double highlights; // -50..50
  final double shadows; // -50..50
  final double sharpness; // 0..100
  final double clarity; // 0..100
  final double gamma; // 0.6..1.6
  final double noiseReduction; // 0..100

  final PhotoBorderStyle borderStyle;
  final int borderColorArgb;
  final double borderThicknessMm;
  final int backgroundColorArgb;

  // Normalized crop rectangle within source image `[0..1]`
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
    this.borderStyle = PhotoBorderStyle.black,
    this.borderColorArgb = 0xFF000000,
    this.borderThicknessMm = 0.35,
    this.backgroundColorArgb = 0xFFFFFFFF,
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
    PhotoBorderStyle? borderStyle,
    int? borderColorArgb,
    double? borderThicknessMm,
    int? backgroundColorArgb,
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
        borderStyle: borderStyle ?? this.borderStyle,
        borderColorArgb: borderColorArgb ?? this.borderColorArgb,
        borderThicknessMm: borderThicknessMm ?? this.borderThicknessMm,
        backgroundColorArgb: backgroundColorArgb ?? this.backgroundColorArgb,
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

class _NormalizeReq {
  final String inputPath;
  final String outJpgPath;
  final String outPngPath;
  final int maxDimension;
  const _NormalizeReq(this.inputPath, this.outJpgPath, this.outPngPath, this.maxDimension);
}

({int width, int height, bool isPng}) _normalizeWorker(_NormalizeReq req) {
  final raw = File(req.inputPath).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) throw StateError('Unable to decode image.');
  var work = img.bakeOrientation(decoded);
  final longest = math.max(work.width, work.height);
  if (longest > req.maxDimension) {
    work = work.width >= work.height
        ? img.copyResize(work, width: req.maxDimension, interpolation: img.Interpolation.linear)
        : img.copyResize(work, height: req.maxDimension, interpolation: img.Interpolation.linear);
  }
  final keepAlpha = work.hasAlpha && work.numChannels >= 4;
  if (keepAlpha) {
    File(req.outPngPath).writeAsBytesSync(img.encodePng(work));
    return (width: work.width, height: work.height, isPng: true);
  }
  File(req.outJpgPath).writeAsBytesSync(img.encodeJpg(work, quality: 95));
  return (width: work.width, height: work.height, isPng: false);
}

class _RenderPhotoRequest {
  final String inputPath;
  final PhotoEditParams params;
  final int outputWidthPx;
  final int outputHeightPx;
  final int jpegQuality;

  const _RenderPhotoRequest({
    required this.inputPath,
    required this.params,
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

  // Apply normalized crop safely
  final cx = (p.cropX * work.width).round().clamp(0, math.max(0, work.width - 2)).toInt();
  final cy = (p.cropY * work.height).round().clamp(0, math.max(0, work.height - 2)).toInt();
  final cw = (p.cropW * work.width).round().clamp(2, math.max(2, work.width - cx)).toInt();
  final ch = (p.cropH * work.height).round().clamp(2, math.max(2, work.height - cy)).toInt();
  if (cx > 0 || cy > 0 || cw < work.width || ch < work.height) {
    work = img.copyCrop(work, x: cx, y: cy, width: cw, height: ch);
  }

  // High-quality resize
  if (req.outputWidthPx > 0 && req.outputHeightPx > 0) {
    work = img.copyResize(
      work,
      width: req.outputWidthPx,
      height: req.outputHeightPx,
      interpolation: img.Interpolation.cubic,
    );
  }

  if (p.noiseReduction > 5) {
    final rad = p.noiseReduction > 60 ? 2 : 1;
    work = img.gaussianBlur(work, radius: rad);
  }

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

      r += tempShift;
      b -= tempShift;
      g -= tintShift;
      r += tintShift * 0.5;
      b += tintShift * 0.5;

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

      final effC = cFactor * (1.0 + clarityBoost * 0.35);
      r = (r - 128.0) * effC + 128.0 + bShift;
      g = (g - 128.0) * effC + 128.0 + bShift;
      b = (b - 128.0) * effC + 128.0 + bShift;

      if ((invGamma - 1.0).abs() > 0.01) {
        r = math.pow((r / 255.0).clamp(0.0, 1.0), invGamma) * 255.0;
        g = math.pow((g / 255.0).clamp(0.0, 1.0), invGamma) * 255.0;
        b = math.pow((b / 255.0).clamp(0.0, 1.0), invGamma) * 255.0;
      }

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

  if (p.sharpness > 5) {
    final s = (p.sharpness / 100.0 * 0.5).clamp(0.0, 0.5);
    work = img.convolution(
      work,
      filter: [
        0, -s, 0,
        -s, 1 + 4 * s, -s,
        0, -s, 0,
      ],
    );
  }

  // Composite transparent cutouts (e.g. from remove.bg) cleanly over selected background color.
  if (work.hasAlpha && work.numChannels >= 4) {
    final bgR = (p.backgroundColorArgb >> 16) & 0xFF;
    final bgG = (p.backgroundColorArgb >> 8) & 0xFF;
    final bgB = p.backgroundColorArgb & 0xFF;
    final flat = img.Image(width: work.width, height: work.height, numChannels: 3);
    for (int y = 0; y < work.height; y++) {
      for (int x = 0; x < work.width; x++) {
        final px = work.getPixel(x, y);
        final a = (px.a / 255.0).clamp(0.0, 1.0);
        final r = (px.r * a + bgR * (1.0 - a)).round().clamp(0, 255);
        final g = (px.g * a + bgG * (1.0 - a)).round().clamp(0, 255);
        final b = (px.b * a + bgB * (1.0 - a)).round().clamp(0, 255);
        flat.setPixelRgb(x, y, r, g, b);
      }
    }
    work = flat;
  }

  return Uint8List.fromList(img.encodeJpg(work, quality: req.jpegQuality));
}

PhotoEditParams _computeAutoEnhanceWorker(String path) {
  final raw = File(path).readAsBytesSync();
  final decoded = img.decodeImage(raw);
  if (decoded == null) return const PhotoEditParams();
  final small = img.copyResize(img.bakeOrientation(decoded), width: 120);

  double sumR = 0, sumB = 0, sumLum = 0;
  final lums = <double>[];
  int n = 0;
  for (final px in small) {
    final r = px.r.toDouble();
    final g = px.g.toDouble();
    final b = px.b.toDouble();
    final lum = 0.299 * r + 0.587 * g + 0.114 * b;
    sumR += r;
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

  return PhotoEditParams(
    brightness: ((138.0 - avgLum) * 0.26).clamp(-16.0, 20.0),
    contrast: ((190.0 - range) * 0.15).clamp(0.0, 18.0),
    shadows: p5 < 42 ? 14.0 : 4.0,
    highlights: p95 > 235 ? -8.0 : 0.0,
    temperature: (((sumB / n) - (sumR / n)) * 0.16).clamp(-8.0, 8.0),
    saturation: 5.0,
    sharpness: 16.0,
    clarity: 8.0,
  );
}

/// Lightweight, crash-free Photo Studio engine (Isolate-backed, zero native ML Kit OOM).
class PhotoStudioService {
  final _uuid = const Uuid();

  /// Safely bakes EXIF orientation & caps oversized 48MP camera images to <= 1600px
  /// while preserving PNG alpha transparency (e.g. remove.bg cutouts) so editing is fast and crash-free.
  Future<({File file, int width, int height, bool hasAlpha})> normalizeForStudio(
    File input, {
    int maxDimension = 1600,
  }) async {
    final dir = await getTemporaryDirectory();
    final stem = 'studio_norm_${_uuid.v4().substring(0, 8)}';
    final outJpgPath = p.join(dir.path, '$stem.jpg');
    final outPngPath = p.join(dir.path, '$stem.png');
    final dims = await Isolate.run(
      () => _normalizeWorker(_NormalizeReq(input.path, outJpgPath, outPngPath, maxDimension)),
    );
    return (
      file: File(dims.isPng ? outPngPath : outJpgPath),
      width: dims.width,
      height: dims.height,
      hasAlpha: dims.isPng,
    );
  }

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

  Future<Uint8List> renderPhotoBytes({
    required File inputFile,
    required PhotoEditParams params,
    required int outputWidthPx,
    required int outputHeightPx,
    int jpegQuality = 95,
  }) {
    return Isolate.run(() => _renderPhotoWorker(_RenderPhotoRequest(
          inputPath: inputFile.path,
          params: params,
          outputWidthPx: outputWidthPx,
          outputHeightPx: outputHeightPx,
          jpegQuality: jpegQuality,
        )));
  }

  /// Exact physical-mm multi-copy sheet packer. NEVER shrinks or distorts photo size!
  static PhotoSheetPlan computeSheetLayout({
    required double paperWidthMm,
    required double paperHeightMm,
    required double photoWidthMm,
    required double photoHeightMm,
    required int copies,
    double marginMm = 2.5,
    double spacingMm = 2.0,
    bool autoOrientation = true,
    bool preferLandscape = false,
    bool alignTop = true,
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
      final startY = alignTop
          ? safeMargin
          : safeMargin + math.max(0.0, (chosen.ph - safeMargin * 2 - blockH) * 0.5);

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
    required PhotoSheetPlan plan,
    int dpi = 300,
    bool showCutGuides = true,
  }) async {
    if (!plan.fitsOnPaper) {
      throw StateError('Photo size does not fit inside selected paper margins.');
    }

    final safeDpi = dpi.clamp(300, 600);
    final pxW = (plan.photoWidthMm / kMmPerInch * safeDpi).round().clamp(600, 2000);
    final pxH = (pxW / (plan.photoWidthMm / math.max(0.1, plan.photoHeightMm)))
        .round()
        .clamp(600, 2400);

    final renderedBytes = await renderPhotoBytes(
      inputFile: inputFile,
      params: params,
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
                  if (showCutGuides && params.borderStyle != PhotoBorderStyle.black)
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
