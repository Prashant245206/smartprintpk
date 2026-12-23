import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_cropper/image_cropper.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:uuid/uuid.dart';

enum PhotoFitMode { fit, fill }

enum CollageLayout {
  single, // 1 photo per sheet
  two, // 2 photos per sheet
  threeHero, // 3 photos: 1 big hero + 2 side-by-side
  threeStrip, // 3 equal rows/columns
  fourGrid, // 2x2 grid
  sixGrid, // 2x3 (or 3x2 landscape)
  nineGrid, // 3x3 contact sheet
}

extension CollageLayoutMeta on CollageLayout {
  int get photosPerPage {
    switch (this) {
      case CollageLayout.single:
        return 1;
      case CollageLayout.two:
        return 2;
      case CollageLayout.threeHero:
      case CollageLayout.threeStrip:
        return 3;
      case CollageLayout.fourGrid:
        return 4;
      case CollageLayout.sixGrid:
        return 6;
      case CollageLayout.nineGrid:
        return 9;
    }
  }

  String get label {
    switch (this) {
      case CollageLayout.single:
        return '1 Full';
      case CollageLayout.two:
        return '2 Split';
      case CollageLayout.threeHero:
        return '3 Hero';
      case CollageLayout.threeStrip:
        return '3 Strip';
      case CollageLayout.fourGrid:
        return '4 Grid';
      case CollageLayout.sixGrid:
        return '6 Grid';
      case CollageLayout.nineGrid:
        return '9 Sheet';
    }
  }
}

class _BatchEncodeRequest {
  final List<String> paths;
  final bool grayscale;
  final int maxDimension;
  final int jpegQuality;

  const _BatchEncodeRequest({
    required this.paths,
    required this.grayscale,
    required this.maxDimension,
    required this.jpegQuality,
  });
}

/// Runs heavy image decode / resize / grayscale / JPEG encode off the UI thread.
List<Uint8List> _encodeBatchWorker(_BatchEncodeRequest req) {
  final out = <Uint8List>[];
  for (final filePath in req.paths) {
    final raw = File(filePath).readAsBytesSync();
    final decoded = img.decodeImage(raw);
    if (decoded == null) {
      out.add(raw);
      continue;
    }
    var working = img.bakeOrientation(decoded);
    final longest = working.width > working.height ? working.width : working.height;
    if (longest > req.maxDimension) {
      if (working.width >= working.height) {
        working = img.copyResize(working, width: req.maxDimension);
      } else {
        working = img.copyResize(working, height: req.maxDimension);
      }
    }
    if (req.grayscale) {
      working = img.grayscale(working);
    }
    out.add(Uint8List.fromList(img.encodeJpg(working, quality: req.jpegQuality)));
  }
  return out;
}

class _RotateRequest {
  final String path;
  final int degrees;
  final String outPath;

  const _RotateRequest(this.path, this.degrees, this.outPath);
}

void _rotateWorker(_RotateRequest req) {
  final bytes = File(req.path).readAsBytesSync();
  final decoded = img.decodeImage(bytes);
  if (decoded == null) throw StateError('Unable to decode image.');
  final baked = img.bakeOrientation(decoded);
  final rotated = img.copyRotate(baked, angle: req.degrees % 360);
  File(req.outPath).writeAsBytesSync(img.encodeJpg(rotated, quality: 92));
}

class ImageToolsService {
  final _uuid = const Uuid();

  Future<File?> cropImage(File file) async {
    final cropped = await ImageCropper().cropImage(
      sourcePath: file.path,
      compressQuality: 92,
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: 'Crop Photo',
          toolbarColor: const Color(0xFF0A0F1E),
          toolbarWidgetColor: Colors.white,
          activeControlsWidgetColor: const Color(0xFF2563EB),
          backgroundColor: const Color(0xFF0A0F1E),
          lockAspectRatio: false,
          initAspectRatio: CropAspectRatioPreset.original,
          aspectRatioPresets: [
            CropAspectRatioPreset.original,
            CropAspectRatioPreset.square,
            CropAspectRatioPreset.ratio4x3,
            CropAspectRatioPreset.ratio3x2,
            CropAspectRatioPreset.ratio16x9,
          ],
        ),
        IOSUiSettings(
          title: 'Crop Photo',
          aspectRatioPresets: [
            CropAspectRatioPreset.original,
            CropAspectRatioPreset.square,
            CropAspectRatioPreset.ratio4x3,
            CropAspectRatioPreset.ratio3x2,
            CropAspectRatioPreset.ratio16x9,
          ],
        ),
      ],
    );
    return cropped != null ? File(cropped.path) : null;
  }

  Future<File> rotateImage(File file, int degrees) async {
    final dir = await getTemporaryDirectory();
    final outPath = p.join(dir.path, 'rot_${_uuid.v4().substring(0, 8)}.jpg');
    await Isolate.run(() => _rotateWorker(_RotateRequest(file.path, degrees, outPath)));
    return File(outPath);
  }

  /// Fast isolate-backed collage & photo PDF builder supporting 1, 2, 3 (Hero/Strip),
  /// 4, 6, or 9 photos per sheet with custom spacing, outer margins, and Fit/Fill.
  Future<File> photosToPdf({
    required List<File> photos,
    required PhotoFitMode fitMode,
    required bool landscape,
    int? photosPerPage,
    CollageLayout? layout,
    bool grayscale = false,
    double spacingPt = 8.0,
    double marginPt = 18.0,
    int maxDimension = 1800,
    PdfPageFormat baseFormat = PdfPageFormat.a4,
  }) async {
    if (photos.isEmpty) throw StateError('Add at least one photo.');

    final effectiveLayout = layout ?? _layoutFromCount(photosPerPage ?? 1);
    final perPage = effectiveLayout.photosPerPage;
    final format = landscape ? baseFormat.landscape : baseFormat.portrait;
    final pwFit = fitMode == PhotoFitMode.fill ? pw.BoxFit.cover : pw.BoxFit.contain;

    final req = _BatchEncodeRequest(
      paths: photos.map((f) => f.path).toList(),
      grayscale: grayscale,
      maxDimension: maxDimension,
      jpegQuality: maxDimension >= 2200 ? 92 : 86,
    );
    final encodedList = await Isolate.run(() => _encodeBatchWorker(req));
    final prepared = encodedList.map((b) => pw.MemoryImage(b)).toList();

    final doc = pw.Document();
    for (var i = 0; i < prepared.length; i += perPage) {
      final chunk = prepared.skip(i).take(perPage).toList();
      doc.addPage(
        pw.Page(
          pageFormat: format,
          margin: pw.EdgeInsets.all(marginPt),
          build: (_) => _buildPdfLayout(
            chunk: chunk,
            layout: effectiveLayout,
            landscape: landscape,
            pwFit: pwFit,
            gap: spacingPt,
          ),
        ),
      );
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
    if (!await outDir.exists()) {
      await outDir.create(recursive: true);
    }
    final out = File(p.join(outDir.path, 'collage_${perPage}up_${_uuid.v4().substring(0, 8)}.pdf'));
    await out.writeAsBytes(await doc.save());
    return out;
  }

  CollageLayout _layoutFromCount(int count) {
    switch (count) {
      case 2:
        return CollageLayout.two;
      case 3:
        return CollageLayout.threeHero;
      case 4:
        return CollageLayout.fourGrid;
      case 6:
        return CollageLayout.sixGrid;
      case 9:
        return CollageLayout.nineGrid;
      default:
        return CollageLayout.single;
    }
  }

  pw.Widget _cell(pw.MemoryImage im, pw.BoxFit fit) {
    return pw.Container(
      color: PdfColors.white,
      child: pw.ClipRect(
        child: pw.Image(im, fit: fit),
      ),
    );
  }

  pw.Widget _buildPdfLayout({
    required List<pw.MemoryImage> chunk,
    required CollageLayout layout,
    required bool landscape,
    required pw.BoxFit pwFit,
    required double gap,
  }) {
    if (chunk.length == 1 || layout == CollageLayout.single) {
      return pw.Align(
        alignment: pw.Alignment.topCenter,
        child: _cell(chunk.first, pwFit),
      );
    }

    switch (layout) {
      case CollageLayout.two:
        final children = <pw.Widget>[];
        for (var i = 0; i < chunk.length; i++) {
          if (i > 0 && gap > 0) {
            children.add(landscape ? pw.SizedBox(width: gap) : pw.SizedBox(height: gap));
          }
          children.add(pw.Expanded(child: _cell(chunk[i], pwFit)));
        }
        return landscape ? pw.Row(children: children) : pw.Column(children: children);

      case CollageLayout.threeHero:
        if (chunk.length == 2) {
          return _buildPdfLayout(
            chunk: chunk,
            layout: CollageLayout.two,
            landscape: landscape,
            pwFit: pwFit,
            gap: gap,
          );
        }
        if (landscape) {
          return pw.Row(
            children: [
              pw.Expanded(flex: 3, child: _cell(chunk[0], pwFit)),
              if (gap > 0) pw.SizedBox(width: gap),
              pw.Expanded(
                flex: 2,
                child: pw.Column(
                  children: [
                    pw.Expanded(child: _cell(chunk[1], pwFit)),
                    if (gap > 0) pw.SizedBox(height: gap),
                    pw.Expanded(child: _cell(chunk[2], pwFit)),
                  ],
                ),
              ),
            ],
          );
        }
        return pw.Column(
          children: [
            pw.Expanded(flex: 3, child: _cell(chunk[0], pwFit)),
            if (gap > 0) pw.SizedBox(height: gap),
            pw.Expanded(
              flex: 2,
              child: pw.Row(
                children: [
                  pw.Expanded(child: _cell(chunk[1], pwFit)),
                  if (gap > 0) pw.SizedBox(width: gap),
                  pw.Expanded(child: _cell(chunk[2], pwFit)),
                ],
              ),
            ),
          ],
        );

      case CollageLayout.threeStrip:
        final children = <pw.Widget>[];
        for (var i = 0; i < chunk.length; i++) {
          if (i > 0 && gap > 0) {
            children.add(landscape ? pw.SizedBox(width: gap) : pw.SizedBox(height: gap));
          }
          children.add(pw.Expanded(child: _cell(chunk[i], pwFit)));
        }
        return landscape ? pw.Row(children: children) : pw.Column(children: children);

      case CollageLayout.fourGrid:
        return _buildExactGrid(chunk, cols: 2, rows: 2, pwFit: pwFit, gap: gap);

      case CollageLayout.sixGrid:
        return _buildExactGrid(
          chunk,
          cols: landscape ? 3 : 2,
          rows: landscape ? 2 : 3,
          pwFit: pwFit,
          gap: gap,
        );

      case CollageLayout.nineGrid:
        return _buildExactGrid(chunk, cols: 3, rows: 3, pwFit: pwFit, gap: gap);

      case CollageLayout.single:
        return pw.Center(child: _cell(chunk.first, pwFit));
    }
  }

  /// Exact Row/Column grid so cells fill the full A4/A5/Letter sheet evenly
  /// with ZERO square-aspect distortion or clipped bottom rows.
  pw.Widget _buildExactGrid(
    List<pw.MemoryImage> chunk, {
    required int cols,
    required int rows,
    required pw.BoxFit pwFit,
    required double gap,
  }) {
    final rowWidgets = <pw.Widget>[];
    for (var r = 0; r < rows; r++) {
      if (r > 0 && gap > 0) rowWidgets.add(pw.SizedBox(height: gap));
      final cellWidgets = <pw.Widget>[];
      for (var c = 0; c < cols; c++) {
        if (c > 0 && gap > 0) cellWidgets.add(pw.SizedBox(width: gap));
        final idx = r * cols + c;
        cellWidgets.add(
          pw.Expanded(
            child: idx < chunk.length ? _cell(chunk[idx], pwFit) : pw.Container(),
          ),
        );
      }
      rowWidgets.add(pw.Expanded(child: pw.Row(children: cellWidgets)));
    }
    return pw.Column(children: rowWidgets);
  }
}
