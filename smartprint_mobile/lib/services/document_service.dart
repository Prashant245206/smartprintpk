import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';

import '../models/document_item.dart';

class DocumentService {
  static const allowedExtensions = ['pdf', 'jpg', 'jpeg', 'png', 'docx', 'txt'];
  final _uuid = const Uuid();

  Future<Directory> _docsDir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(base.path, 'smartprint_docs'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<List<DocumentItem>> pickDocuments() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: allowedExtensions,
    );
    if (result == null || result.files.isEmpty) return [];

    final imported = <DocumentItem>[];
    for (final f in result.files) {
      if (f.path == null) continue;
      final doc = await importLocalFile(File(f.path!), originalName: f.name);
      if (doc != null) imported.add(doc);
    }
    return imported;
  }

  Future<DocumentItem?> importLocalFile(File source, {String? originalName}) async {
    if (!await source.exists()) return null;
    final rawName = originalName ?? p.basename(source.path);
    final ext = p.extension(rawName).replaceFirst('.', '').toLowerCase();
    if (!allowedExtensions.contains(ext)) return null;

    final dir = await _docsDir();
    final id = _uuid.v4().substring(0, 10);
    final safeName = rawName.replaceAll(RegExp(r'[^A-Za-z0-9._ -]'), '_');
    final dest = File(p.join(dir.path, '${id}_$safeName'));
    await source.copy(dest.path);
    final stat = await dest.stat();
    return DocumentItem(
      id: id,
      name: rawName,
      path: dest.path,
      extension: ext,
      sizeBytes: stat.size,
      addedAt: DateTime.now(),
    );
  }

  Future<DocumentItem> renameDocument(DocumentItem doc, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty) return doc;
    final withExt = p.extension(trimmed).isEmpty ? '$trimmed.${doc.extension}' : trimmed;
    return doc.copyWith(name: withExt);
  }

  Future<void> deleteDocumentFile(DocumentItem doc) async {
    final f = File(doc.path);
    if (await f.exists()) {
      await f.delete();
    }
  }

  /// Extracts readable text from TXT or DOCX (word/document.xml) on-device.
  Future<String> extractText(DocumentItem doc) async {
    final file = File(doc.path);
    if (!await file.exists()) return '';

    if (doc.isText) {
      return utf8.decode(await file.readAsBytes(), allowMalformed: true);
    }

    if (doc.isDocx) {
      final bytes = await file.readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);
      final xmlFile = archive.findFile('word/document.xml');
      if (xmlFile == null) {
        return '[Could not locate word/document.xml inside DOCX archive]';
      }
      final xmlText = utf8.decode(xmlFile.content as List<int>, allowMalformed: true);
      final document = XmlDocument.parse(xmlText);
      final buffer = StringBuffer();
      for (final paragraph in document.findAllElements('w:p')) {
        final line = paragraph
            .findAllElements('w:t')
            .map((node) => node.innerText)
            .join();
        buffer.writeln(line);
      }
      return buffer.toString().trim();
    }

    return '';
  }
}
