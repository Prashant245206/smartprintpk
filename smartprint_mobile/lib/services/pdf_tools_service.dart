import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:uuid/uuid.dart';

import '../models/document_item.dart';
import 'document_service.dart';

class PdfPageThumb {
  final int originalIndex; // 0-based
  final Uint8List pngBytes;
  int rotationDegrees; // 0, 90, 180, 270
  bool selected;

  PdfPageThumb({
    required this.originalIndex,
    required this.pngBytes,
    this.rotationDegrees = 0,
    this.selected = true,
  });
}

/// Performs ALL heavy document & PDF processing on the mobile device so the
/// Windows receiver stays ultra-fast and minimal.
class PdfToolsService {
  final _uuid = const Uuid();
  final _docService = DocumentService();

  Future<File> _outputPdf(String prefix) async {
    final dir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(dir.path, 'smartprint_generated'));
    if (!await outDir.exists()) {
      await outDir.create(recursive: true);
    }
    return File(p.join(outDir.path, '${prefix}_${_uuid.v4().substring(0, 8)}.pdf'));
  }

  /// Renders PDF pages into thumbnails for multi-page preview, selection,
  /// reordering, rotation, removal, split, merge, and compression.
  Future<List<PdfPageThumb>> renderPdfPages(File pdfFile, {double dpi = 96}) async {
    final bytes = await pdfFile.readAsBytes();
    final pages = <PdfPageThumb>[];
    var idx = 0;
    await for (final raster in Printing.raster(bytes, dpi: dpi)) {
      pages.add(PdfPageThumb(
        originalIndex: idx++,
        pngBytes: await raster.toPng(),
      ));
    }
    return pages;
  }

  /// Rebuilds a PDF from ordered, rotated, selected pages (handles reorder,
  /// remove, rotate, split, and compression).
  Future<File> buildPdfFromPages({
    required List<PdfPageThumb> pages,
    required String prefix,
    double dpi = 150,
    int jpegQuality = 82,
    File? sourcePdfForHighRes,
    PdfPageFormat format = PdfPageFormat.a4,
  }) async {
    final activePages = pages.where((e) => e.selected).toList();
    if (activePages.isEmpty) {
      throw StateError('Select at least one page.');
    }

    Map<int, Uint8List>? highResMap;
    if (sourcePdfForHighRes != null) {
      final bytes = await sourcePdfForHighRes.readAsBytes();
      highResMap = {};
      final needed = activePages.map((e) => e.originalIndex).toList();
      await for (final raster in Printing.raster(bytes, pages: needed, dpi: dpi)) {
        highResMap[needed[highResMap.length]] = await raster.toPng();
      }
    }

    final doc = pw.Document();
    for (final page in activePages) {
      Uint8List raw = highResMap?[page.originalIndex] ?? page.pngBytes;
      img.Image? decoded = img.decodeImage(raw);
      if (decoded != null) {
        if (page.rotationDegrees % 360 != 0) {
          decoded = img.copyRotate(decoded, angle: page.rotationDegrees % 360);
        }
        raw = Uint8List.fromList(img.encodeJpg(decoded, quality: jpegQuality));
      }
      final pdfImg = pw.MemoryImage(raw);
      doc.addPage(
        pw.Page(
          pageFormat: format,
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.Center(
            child: pw.Image(pdfImg, fit: pw.BoxFit.contain),
          ),
        ),
      );
    }

    final out = await _outputPdf(prefix);
    await out.writeAsBytes(await doc.save());
    return out;
  }

  /// Merges multiple PDF files into one print-ready PDF on-device.
  Future<File> mergePdfs(List<File> pdfFiles, {double dpi = 150, int jpegQuality = 84}) async {
    final doc = pw.Document();
    for (final file in pdfFiles) {
      final bytes = await file.readAsBytes();
      await for (final raster in Printing.raster(bytes, dpi: dpi)) {
        final png = await raster.toPng();
        final decoded = img.decodeImage(png);
        final jpg = decoded != null
            ? Uint8List.fromList(img.encodeJpg(decoded, quality: jpegQuality))
            : png;
        doc.addPage(
          pw.Page(
            pageFormat: PdfPageFormat.a4,
            margin: pw.EdgeInsets.zero,
            build: (_) => pw.Center(child: pw.Image(pw.MemoryImage(jpg), fit: pw.BoxFit.contain)),
          ),
        );
      }
    }
    final out = await _outputPdf('merged');
    await out.writeAsBytes(await doc.save());
    return out;
  }

  /// Splits a PDF into a new file containing only the selected page indices (1-based input).
  Future<File> splitPdf(File pdfFile, List<int> oneBasedPages) async {
    final bytes = await pdfFile.readAsBytes();
    final zeroBased = oneBasedPages.map((e) => e - 1).where((e) => e >= 0).toList();
    if (zeroBased.isEmpty) throw StateError('No valid pages specified.');
    final doc = pw.Document();
    await for (final raster in Printing.raster(bytes, pages: zeroBased, dpi: 150)) {
      final png = await raster.toPng();
      final decoded = img.decodeImage(png);
      final jpg = decoded != null
          ? Uint8List.fromList(img.encodeJpg(decoded, quality: 85))
          : png;
      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.Center(child: pw.Image(pw.MemoryImage(jpg), fit: pw.BoxFit.contain)),
        ),
      );
    }
    final out = await _outputPdf('split');
    await out.writeAsBytes(await doc.save());
    return out;
  }

  /// Compresses a PDF by re-rendering pages at lower DPI / JPEG quality.
  Future<File> compressPdf(File pdfFile, {double dpi = 110, int jpegQuality = 55}) async {
    return mergePdfs([pdfFile], dpi: dpi, jpegQuality: jpegQuality);
  }

  /// Converts TXT or DOCX documents into a clean print-ready PDF on-device.
  Future<File> convertTextDocumentToPdf(DocumentItem docItem, {PdfPageFormat format = PdfPageFormat.a4}) async {
    final content = await _docService.extractText(docItem);
    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: format,
        margin: const pw.EdgeInsets.all(40),
        header: (_) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 12),
          child: pw.Text(
            docItem.name,
            style: pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
          ),
        ),
        build: (_) => content
            .split('\n')
            .map(
              (line) => pw.Paragraph(
                text: line.isEmpty ? ' ' : line,
                style: const pw.TextStyle(fontSize: 11, lineSpacing: 3),
              ),
            )
            .toList(),
      ),
    );
    final out = await _outputPdf(p.basenameWithoutExtension(docItem.name));
    await out.writeAsBytes(await doc.save());
    return out;
  }
}
