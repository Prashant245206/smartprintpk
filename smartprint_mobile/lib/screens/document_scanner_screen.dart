import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/image_tools_service.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';
import 'print_settings_screen.dart';

/// ClearScanner-style multi-page document scanner:
/// - Camera capture or multi-image gallery import
/// - Per-page crop, rotate 90°, reorder, delete
/// - Live Magic Color / Grayscale / B&W Crisp / Original filters
/// - Brightness & Contrast adjustment
/// - Fast background isolate PDF creation (Save to Quick Print & Print)
class DocumentScannerScreen extends StatefulWidget {
  const DocumentScannerScreen({super.key});

  @override
  State<DocumentScannerScreen> createState() => _DocumentScannerScreenState();
}

class _DocumentScannerScreenState extends State<DocumentScannerScreen> {
  final _picker = ImagePicker();
  final _scanner = ScannerService();
  final _imgTools = ImageToolsService();
  final List<File> _pages = [];

  ScanFilterMode _filter = ScanFilterMode.magicColor;
  double _brightness = 0.0;
  double _contrast = 1.15;
  String _paperSize = 'A4';
  String _qualityPreset = 'Balanced';
  bool _busy = false;

  Future<void> _scanCamera() async {
    final shot = await _picker.pickImage(source: ImageSource.camera, imageQuality: 95);
    if (shot == null) return;
    File file = File(shot.path);
    // Offer immediate crop just like ClearScanner
    final cropped = await _scanner.cropDocument(file);
    if (cropped != null) file = cropped;
    setState(() => _pages.add(file));
  }

  Future<void> _addGallery() async {
    final picked = await _picker.pickMultiImage(imageQuality: 95);
    if (picked.isEmpty) return;
    setState(() => _pages.addAll(picked.map((x) => File(x.path))));
  }

  Future<void> _cropAt(int idx) async {
    final cropped = await _scanner.cropDocument(_pages[idx]);
    if (cropped != null) setState(() => _pages[idx] = cropped);
  }

  Future<void> _rotateAt(int idx) async {
    setState(() => _busy = true);
    try {
      final rotated = await _imgTools.rotateImage(_pages[idx], 90);
      setState(() => _pages[idx] = rotated);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<double> _previewMatrix() {
    double effB = _brightness;
    double effC = _contrast;
    bool gray = false;
    switch (_filter) {
      case ScanFilterMode.original:
        break;
      case ScanFilterMode.magicColor:
        effB += 12.0;
        effC *= 1.25;
        break;
      case ScanFilterMode.grayscale:
        effB += 6.0;
        effC *= 1.15;
        gray = true;
        break;
      case ScanFilterMode.bwCrisp:
        effB += 12.0;
        effC *= 1.55;
        gray = true;
        break;
    }
    final t = (128.0 * (1.0 - effC)) + (effB * 2.55);
    if (gray) {
      final r = 0.299 * effC;
      final g = 0.587 * effC;
      final b = 0.114 * effC;
      return [
        r, g, b, 0, t,
        r, g, b, 0, t,
        r, g, b, 0, t,
        0, 0, 0, 1, 0,
      ];
    }
    return [
      effC, 0, 0, 0, t,
      0, effC, 0, 0, t,
      0, 0, effC, 0, t,
      0, 0, 0, 1, 0,
    ];
  }

  Future<void> _exportPdf({required bool openPrint}) async {
    if (_pages.isEmpty) return;
    setState(() => _busy = true);
    try {
      final format = _paperSize == 'A5'
          ? PdfPageFormat.a5
          : _paperSize == 'Letter'
              ? PdfPageFormat.letter
              : PdfPageFormat.a4;
      final maxDim = _qualityPreset == 'High'
          ? 2200
          : _qualityPreset == 'Small'
              ? 1200
              : 1700;
      final jpgQ = _qualityPreset == 'High'
          ? 92
          : _qualityPreset == 'Small'
              ? 65
              : 82;

      final pdf = await _scanner.buildScannedDocumentPdf(
        pages: _pages,
        filter: _filter,
        brightness: _brightness,
        contrast: _contrast,
        format: format,
        maxDimension: maxDim,
        jpegQuality: jpgQ,
      );
      final doc = await context.read<AppState>().registerGeneratedPdf(
            pdf,
            'scanned_${_pages.length}p.pdf',
          );
      if (!mounted) return;
      if (openPrint) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved ${doc.name} (${doc.formattedSize}) to Quick Print!')),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Scan export failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Document Scanner', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(tooltip: 'Scan camera', icon: const Icon(Icons.camera_alt_outlined), onPressed: _scanCamera),
          IconButton(tooltip: 'Import images', icon: const Icon(Icons.add_photo_alternate_outlined), onPressed: _addGallery),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _scanCamera,
                  icon: const Icon(Icons.document_scanner),
                  label: const Text('Scan Camera'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _addGallery,
                  icon: const Icon(Icons.photo_library),
                  label: const Text('Pick Images'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // ClearScanner Filter Presets
          const Text('Document Filter', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: ScanFilterMode.values
                .map((f) => ChoiceChip(
                      label: Text(f.label),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f),
                    ))
                .toList(),
          ),
          const SizedBox(height: 10),

          // Brightness, Contrast & Output Options
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _paperSize,
                          decoration: const InputDecoration(labelText: 'PDF Size'),
                          items: const ['A4', 'A5', 'Letter']
                              .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _paperSize = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _qualityPreset,
                          decoration: const InputDecoration(labelText: 'PDF Quality'),
                          items: const ['High', 'Balanced', 'Small']
                              .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _qualityPreset = v);
                          },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Brightness', style: TextStyle(fontSize: 13)),
                      Text('${_brightness >= 0 ? "+" : ""}${_brightness.round()}'),
                    ],
                  ),
                  Slider(
                    min: -50,
                    max: 50,
                    divisions: 100,
                    value: _brightness,
                    onChanged: (v) => setState(() => _brightness = v),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Contrast', style: TextStyle(fontSize: 13)),
                      Text('${_contrast.toStringAsFixed(2)}×'),
                    ],
                  ),
                  Slider(
                    min: 0.6,
                    max: 2.0,
                    divisions: 28,
                    value: _contrast,
                    onChanged: (v) => setState(() => _contrast = v),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          if (_pages.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Icon(Icons.document_scanner_outlined, size: 48, color: AppTheme.primaryLight),
                    const SizedBox(height: 10),
                    const Text('Scan notes, receipts, books, or forms', style: TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    Text(
                      'Applies ClearScanner-style Magic Color & B&W Crisp filters cleanly on your phone before creating one multi-page PDF.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            )
          else ...[
            Text(
              'Scanned Pages (${_pages.length}) — Drag to reorder',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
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
              itemBuilder: (_, idx) => Card(
                key: ValueKey('scan_${_pages[idx].path}_$idx'),
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: ColorFiltered(
                      colorFilter: ColorFilter.matrix(_previewMatrix()),
                      child: Image.file(_pages[idx], width: 46, height: 60, fit: BoxFit.cover),
                    ),
                  ),
                  title: Text('Page ${idx + 1}'),
                  subtitle: Text(_filter.label),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(icon: const Icon(Icons.crop, size: 19), onPressed: () => _cropAt(idx)),
                      IconButton(icon: const Icon(Icons.rotate_right, size: 19), onPressed: () => _rotateAt(idx)),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 19),
                        onPressed: () => setState(() => _pages.removeAt(idx)),
                      ),
                      const Icon(Icons.drag_handle),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _busy ? null : () => _exportPdf(openPrint: false),
                    icon: const Icon(Icons.save_alt),
                    label: const Text('Save PDF'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _exportPdf(openPrint: true),
                    icon: const Icon(Icons.print),
                    label: const Text('Create & Print'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
