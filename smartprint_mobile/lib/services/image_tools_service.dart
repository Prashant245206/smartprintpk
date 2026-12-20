import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:image_cropper/image_cropper.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:uuid/uuid.dart';

enum PhotoFitMode { fit, fill }

class ImageToolsService {
  final _uuid = const Uuid();

  Future<File?> cropImage(File file) async {
    final cropped = await ImageCropper().cropImage(
      sourcePath: file.path,
      uiSettings: [
        AndroidUiSettings(
          toolbarTitle: 'Crop Photo for Print',
          lockAspectRatio: false,
        ),
        IOSUiSettings(title: 'Crop Photo for Print'),
      ],
    );
    return cropped != null ? File(cropped.path) : null;
  }

  Future<File> rotateImage(File file, int degrees) async {
    final bytes = await file.readAsBytes();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) throw StateError('Unable to decode image.');
    final rotated = img.copyRotate(decoded, angle: degrees % 360);
    final dir = await getTemporaryDirectory();
    final out = File(p.join(dir.path, 'rot_${_uuid.v4().substring(0, 8)}.jpg'));
    await out.writeAsBytes(img.encodeJpg(rotated, quality: 92));
    return out;
  }

  /// Converts one or multiple images into a print-ready PDF supporting:
  /// - fit to page / fill page
  /// - portrait / landscape orientation
  /// - 1, 2, or 4 photos per page
  Future<File> photosToPdf({
    required List<File> photos,
    required PhotoFitMode fitMode,
    required bool landscape,
    required int photosPerPage, // 1 | 2 | 4
    bool grayscale = false,
    PdfPageFormat baseFormat = PdfPageFormat.a4,
  }) async {
    if (photos.isEmpty) throw StateError('Add at least one photo.');
    final format = landscape ? baseFormat.landscape : baseFormat.portrait;
    final perPage = const {1, 2, 4}.contains(photosPerPage) ? photosPerPage : 1;
    final pwFit = fitMode == PhotoFitMode.fill ? pw.BoxFit.cover : pw.BoxFit.contain;

    final prepared = <pw.MemoryImage>[];
    for (final file in photos) {
      Uint8List bytes = await file.readAsBytes();
      final decoded = img.decodeImage(bytes);
      if (decoded != null) {
        final processed = grayscale ? img.grayscale(decoded) : decoded;
        bytes = Uint8List.fromList(img.encodeJpg(processed, quality: 88));
      }
      prepared.add(pw.MemoryImage(bytes));
    }

    final doc = pw.Document();
    for (var i = 0; i < prepared.length; i += perPage) {
      final chunk = prepared.skip(i).take(perPage).toList();
      doc.addPage(
        pw.Page(
          pageFormat: format,
          margin: const pw.EdgeInsets.all(20),
          build: (_) {
            if (perPage == 1) {
              return pw.Center(
                child: pw.Image(chunk.first, fit: pwFit),
              );
            }
            if (perPage == 2) {
              final children = chunk
                  .map(
                    (im) => pw.Expanded(
                      child: pw.Padding(
                        padding: const pw.EdgeInsets.all(6),
                        child: pw.Image(im, fit: pwFit),
                      ),
                    ),
                  )
                  .toList();
              return landscape ? pw.Row(children: children) : pw.Column(children: children);
            }
            // 4 photos per page (2x2 grid)
            return pw.GridView(
              crossAxisCount: 2,
              crossAxisSpacing: 8,
              mainAxisSpacing: 8,
              children: chunk
                  .map((im) => pw.ClipRect(child: pw.Image(im, fit: pwFit)))
                  .toList(),
            );
          },
        ),
      );
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
    if (!await outDir.exists()) {
      await outDir.create(recursive: true);
    }
    final out = File(p.join(outDir.path, 'photos_${_uuid.v4().substring(0, 8)}.pdf'));
    await out.writeAsBytes(await doc.save());
    return out;
  }
}
