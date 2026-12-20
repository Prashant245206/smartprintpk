import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/pdf_tools_service.dart';
import 'image_tools_screen.dart';
import 'print_settings_screen.dart';

class PdfToolsScreen extends StatefulWidget {
  const PdfToolsScreen({super.key});

  @override
  State<PdfToolsScreen> createState() => _PdfToolsScreenState();
}

class _PdfToolsScreenState extends State<PdfToolsScreen> {
  final _service = PdfToolsService();
  File? _activePdf;
  List<PdfPageThumb> _pages = [];
  bool _busy = false;
  String? _status;

  Future<void> _loadPdf() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.single.path == null) return;
    setState(() {
      _busy = true;
      _status = 'Rendering page thumbnails on-device...';
    });
    try {
      final f = File(res.files.single.path!);
      final thumbs = await _service.renderPdfPages(f, dpi: 90);
      setState(() {
        _activePdf = f;
        _pages = thumbs;
        _status = 'Loaded ${thumbs.length} pages. Tap to toggle, drag to reorder.';
      });
    } catch (e) {
      setState(() => _status = 'Error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _mergePdfs() async {
    final res = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.length < 2) {
      setState(() => _status = 'Pick at least 2 PDFs to merge.');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Merging ${res.files.length} PDFs on-device...';
    });
    try {
      final files = res.files.where((f) => f.path != null).map((f) => File(f.path!)).toList();
      final merged = await _service.mergePdfs(files);
      final doc = await context.read<AppState>().registerGeneratedPdf(merged, 'merged_document.pdf');
      setState(() => _status = 'Merged PDF saved (${doc.formattedSize}).');
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      setState(() => _status = 'Merge failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _compressPdf() async {
    final target = _activePdf;
    if (target == null) {
      await _loadPdf();
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Compressing PDF on-device...';
    });
    try {
      final out = await _service.compressPdf(target, dpi: 110, jpegQuality: 55);
      final doc = await context.read<AppState>().registerGeneratedPdf(out, 'compressed.pdf');
      setState(() => _status = 'Compressed PDF ready (${doc.formattedSize}).');
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      setState(() => _status = 'Compress failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _exportEditedAndPrint() async {
    if (_pages.isEmpty || _activePdf == null) return;
    setState(() {
      _busy = true;
      _status = 'Building edited PDF on-device...';
    });
    try {
      final out = await _service.buildPdfFromPages(
        pages: _pages,
        prefix: 'edited',
        sourcePdfForHighRes: _activePdf,
      );
      final doc = await context.read<AppState>().registerGeneratedPdf(out, 'edited_pdf.pdf');
      setState(() => _status = 'Ready (${doc.formattedSize}).');
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      setState(() => _status = 'Export failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PDF & Image Tools'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : _loadPdf,
                icon: const Icon(Icons.picture_as_pdf),
                label: const Text('Open PDF'),
              ),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _mergePdfs,
                icon: const Icon(Icons.merge_type),
                label: const Text('Merge PDFs'),
              ),
              FilledButton.tonalIcon(
                onPressed: _busy ? null : _compressPdf,
                icon: const Icon(Icons.compress),
                label: const Text('Compress PDF'),
              ),
              FilledButton.tonalIcon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ImageToolsScreen()),
                ),
                icon: const Icon(Icons.photo_library),
                label: const Text('Image → PDF Tool'),
              ),
            ],
          ),
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (_status != null) ...[
            const SizedBox(height: 10),
            Text(_status!, style: Theme.of(context).textTheme.bodySmall),
          ],
          const SizedBox(height: 16),
          if (_pages.isNotEmpty) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Pages (${_pages.where((p) => p.selected).length}/${_pages.length} selected)',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                FilledButton.icon(
                  onPressed: _busy ? null : _exportEditedAndPrint,
                  icon: const Icon(Icons.print),
                  label: const Text('Export & Print'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _pages.length,
              onReorder: (oldIdx, newIdx) {
                setState(() {
                  if (newIdx > oldIdx) newIdx -= 1;
                  final item = _pages.removeAt(oldIdx);
                  _pages.insert(newIdx, item);
                });
              },
              itemBuilder: (_, idx) {
                final pg = _pages[idx];
                return Card(
                  key: ValueKey('pg_${pg.originalIndex}_$idx'),
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Transform.rotate(
                      angle: pg.rotationDegrees * 3.14159265 / 180,
                      child: Image.memory(pg.pngBytes, width: 42, height: 56, fit: BoxFit.contain),
                    ),
                    title: Text('Page ${pg.originalIndex + 1}'),
                    subtitle: Text(
                      '${pg.selected ? "Included" : "Removed"} • ${pg.rotationDegrees}°',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Rotate 90°',
                          icon: const Icon(Icons.rotate_right),
                          onPressed: () => setState(() {
                            pg.rotationDegrees = (pg.rotationDegrees + 90) % 360;
                          }),
                        ),
                        Checkbox(
                          value: pg.selected,
                          onChanged: (v) => setState(() => pg.selected = v ?? true),
                        ),
                        const Icon(Icons.drag_handle),
                      ],
                    ),
                  ),
                );
              },
            ),
          ] else ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: const [
                    Text('On-Device Processing', style: TextStyle(fontWeight: FontWeight.bold)),
                    SizedBox(height: 6),
                    Text(
                      'All PDF operations (preview, rotate, reorder, remove pages, split, merge, compress, and image-to-PDF) run locally on your phone so the Windows receiver stays ultra-fast and lightweight.',
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
