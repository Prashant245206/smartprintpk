import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../providers/app_state.dart';
import '../services/image_tools_service.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';
import 'perspective_crop_screen.dart';
import 'print_settings_screen.dart';
import 'smart_camera_screen.dart';

/// SmartScan — Professional multi-page document scanner:
/// - Live camera with flash/focus/exposure/zoom/auto-capture
/// - Automatic & manual 4-corner perspective crop
/// - 7 enhancement filters + brightness, contrast, sharpness, exposure, noise reduction
/// - Before/After comparison toggle
/// - Multi-page add, retake, rotate, delete, drag-reorder
/// - Export named PDF or JPG, Save, Share, or Direct Print
class DocumentScannerScreen extends StatefulWidget {
  const DocumentScannerScreen({super.key});

  @override
  State<DocumentScannerScreen> createState() => _DocumentScannerScreenState();
}

class _DocumentScannerScreenState extends State<DocumentScannerScreen> {
  final _picker = ImagePicker();
  final _scanner = ScannerService();
  final _imgTools = ImageToolsService();
  final _nameCtrl = TextEditingController(text: 'SmartScan_Document');
  final List<File> _pages = [];

  int _selectedIdx = 0;
  ScanFilterMode _filter = ScanFilterMode.magicColor;
  double _brightness = 0.0;
  double _contrast = 1.12;
  double _sharpness = 0.25;
  double _exposure = 0.0;
  double _noiseReduction = 0.0;
  bool _showOriginal = false;
  bool _showAdvancedSliders = false;
  String _paperSize = 'A4';
  String _qualityPreset = 'High';
  bool _busy = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _openLiveCamera({int? retakeIndex}) async {
    final res = await Navigator.of(context).push<List<File>>(
      MaterialPageRoute(
        builder: (_) => SmartCameraScreen(
          singleShot: retakeIndex != null,
          overlayLabel: 'Align document inside frame',
        ),
      ),
    );
    if (res == null || res.isEmpty || !mounted) return;
    if (retakeIndex != null) {
      final cropped = await _openPerspectiveCrop(res.first);
      setState(() => _pages[retakeIndex] = cropped);
    } else if (res.length == 1) {
      final cropped = await _openPerspectiveCrop(res.first);
      setState(() {
        _pages.add(cropped);
        _selectedIdx = _pages.length - 1;
      });
    } else {
      setState(() {
        _pages.addAll(res);
        _selectedIdx = _pages.length - 1;
      });
    }
  }

  Future<File> _openPerspectiveCrop(File file) async {
    final cropped = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PerspectiveCropScreen(
          imageFile: file,
          title: 'Adjust Document Corners',
        ),
      ),
    );
    return cropped ?? file;
  }

  Future<void> _addGallery() async {
    final picked = await _picker.pickMultiImage(imageQuality: 96);
    if (picked.isEmpty) return;
    setState(() {
      _pages.addAll(picked.map((x) => File(x.path)));
      _selectedIdx = _pages.length - 1;
    });
  }

  Future<void> _cropAt(int idx) async {
    final cropped = await _openPerspectiveCrop(_pages[idx]);
    if (mounted) setState(() => _pages[idx] = cropped);
  }

  Future<void> _rotateAt(int idx) async {
    setState(() => _busy = true);
    try {
      final rotated = await _imgTools.rotateImage(_pages[idx], 90);
      if (mounted) setState(() => _pages[idx] = rotated);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<double> _previewMatrix() {
    if (_showOriginal || _filter == ScanFilterMode.original && _brightness == 0 && _contrast == 1.0 && _exposure == 0) {
      return const [
        1, 0, 0, 0, 0,
        0, 1, 0, 0, 0,
        0, 0, 1, 0, 0,
        0, 0, 0, 1, 0,
      ];
    }
    double effB = _brightness + _exposure * 24.0;
    double effC = _contrast;
    bool gray = false;
    switch (_filter) {
      case ScanFilterMode.original:
        break;
      case ScanFilterMode.autoEnhance:
        effB += 8.0;
        effC *= 1.18;
        break;
      case ScanFilterMode.magicColor:
        effB += 12.0;
        effC *= 1.26;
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
      case ScanFilterMode.highContrast:
        effB += 4.0;
        effC *= 1.45;
        break;
      case ScanFilterMode.shadowReduction:
        effB += 14.0;
        effC *= 1.12;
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

  String _safeBaseName() {
    final t = _nameCtrl.text.trim();
    return t.isEmpty ? 'scan_${_pages.length}p' : t;
  }

  Future<void> _exportPdf({required bool openPrint, bool share = false}) async {
    if (_pages.isEmpty) return;
    setState(() => _busy = true);
    try {
      final format = _paperSize == 'A5'
          ? PdfPageFormat.a5
          : _paperSize == 'Letter'
              ? PdfPageFormat.letter
              : PdfPageFormat.a4;
      final maxDim = _qualityPreset == 'High'
          ? 2400
          : _qualityPreset == 'Small'
              ? 1300
              : 1850;
      final jpgQ = _qualityPreset == 'High'
          ? 94
          : _qualityPreset == 'Small'
              ? 70
              : 86;

      final pdf = await _scanner.buildScannedDocumentPdf(
        pages: _pages,
        filter: _filter,
        brightness: _brightness,
        contrast: _contrast,
        sharpness: _sharpness,
        exposure: _exposure,
        noiseReduction: _noiseReduction,
        format: format,
        maxDimension: maxDim,
        jpegQuality: jpgQ,
        customName: _safeBaseName(),
      );
      final doc = await context.read<AppState>().registerGeneratedPdf(
            pdf,
            '${_safeBaseName()}.pdf',
            category: 'scanned',
          );
      if (!mounted) return;
      if (share) {
        await Share.shareXFiles([XFile(pdf.path)], text: doc.name);
      } else if (openPrint) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved ${doc.name} (${doc.formattedSize})')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportCurrentJpg({bool share = false}) async {
    if (_pages.isEmpty) return;
    setState(() => _busy = true);
    try {
      final idx = _selectedIdx.clamp(0, _pages.length - 1);
      final jpg = await _scanner.exportEnhancedJpg(
        _pages[idx],
        adjustments: ScanAdjustments(
          filter: _filter,
          brightness: _brightness,
          contrast: _contrast,
          sharpness: _sharpness,
          exposure: _exposure,
          noiseReduction: _noiseReduction,
        ),
        baseName: '${_safeBaseName()}_p${idx + 1}.jpg',
      );
      final doc = await context.read<AppState>().registerGeneratedImage(
            jpg,
            '${_safeBaseName()}_p${idx + 1}.jpg',
            category: 'scanned',
          );
      if (!mounted) return;
      if (share) {
        await Share.shareXFiles([XFile(jpg.path)], text: doc.name);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved JPG: ${doc.name} (${doc.formattedSize})')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('JPG export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final safeIdx = _pages.isEmpty ? 0 : _selectedIdx.clamp(0, _pages.length - 1);

    return Scaffold(
      appBar: AppBar(
        title: const Text('SmartScan'),
        actions: [
          if (_pages.isNotEmpty)
            IconButton(
              tooltip: _showOriginal ? 'Show Enhanced' : 'Compare Original',
              icon: Icon(_showOriginal ? Icons.auto_awesome : Icons.compare_rounded),
              onPressed: () => setState(() => _showOriginal = !_showOriginal),
            ),
          IconButton(
            tooltip: 'Scan camera',
            icon: const Icon(Icons.camera_alt_outlined),
            onPressed: _busy ? null : () => _openLiveCamera(),
          ),
          IconButton(
            tooltip: 'Pick images',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: _busy ? null : _addGallery,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
        children: [
          if (_pages.isEmpty) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        color: AppTheme.accentViolet.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: const Icon(
                        Icons.document_scanner_rounded,
                        size: 34,
                        color: AppTheme.accentViolet,
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Smart Document Scanner',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Auto 4-corner detection, perspective flattening, shadow removal, Magic Color & multi-page PDF export — 100% on-device.',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () => _openLiveCamera(),
                            icon: const Icon(Icons.camera_alt_rounded, size: 18),
                            label: const Text('Scan Camera'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _addGallery,
                            icon: const Icon(Icons.photo_library_rounded, size: 18),
                            label: const Text('Gallery'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            // Selected Page Hero Preview with Hold-to-Compare
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  GestureDetector(
                    onLongPressStart: (_) => setState(() => _showOriginal = true),
                    onLongPressEnd: (_) => setState(() => _showOriginal = false),
                    child: Container(
                      height: 290,
                      width: double.infinity,
                      color: const Color(0xFF0A0F1E),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColorFiltered(
                            colorFilter: ColorFilter.matrix(_previewMatrix()),
                            child: Image.file(_pages[safeIdx], fit: BoxFit.contain),
                          ),
                          Positioned(
                            top: 10,
                            left: 10,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.68),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                _showOriginal
                                    ? 'ORIGINAL • Page ${safeIdx + 1}/${_pages.length}'
                                    : '${_filter.label} • Page ${safeIdx + 1}/${_pages.length}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        TextButton.icon(
                          onPressed: _busy ? null : () => _cropAt(safeIdx),
                          icon: const Icon(Icons.crop_free_rounded, size: 17),
                          label: const Text('Crop'),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : () => _rotateAt(safeIdx),
                          icon: const Icon(Icons.rotate_right_rounded, size: 17),
                          label: const Text('Rotate'),
                        ),
                        TextButton.icon(
                          onPressed: _busy ? null : () => _openLiveCamera(retakeIndex: safeIdx),
                          icon: const Icon(Icons.refresh_rounded, size: 17),
                          label: const Text('Retake'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),

            // Filter Strip (7 Modes)
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: ScanFilterMode.values.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) {
                  final f = ScanFilterMode.values[i];
                  return ChoiceChip(
                    label: Text(f.label),
                    selected: _filter == f,
                    onSelected: (_) => setState(() {
                      _filter = f;
                      _showOriginal = false;
                    }),
                  );
                },
              ),
            ),
            const SizedBox(height: 12),

            // Adjustments Card
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Enhancements', style: TextStyle(fontWeight: FontWeight.w700)),
                        TextButton(
                          onPressed: () => setState(() => _showAdvancedSliders = !_showAdvancedSliders),
                          child: Text(_showAdvancedSliders ? 'Less' : 'More Controls'),
                        ),
                      ],
                    ),
                    _sliderRow('Brightness', _brightness, -50, 50, (v) => setState(() => _brightness = v),
                        display: '${_brightness >= 0 ? "+" : ""}${_brightness.round()}'),
                    _sliderRow('Contrast', _contrast, 0.6, 2.0, (v) => setState(() => _contrast = v),
                        display: '${_contrast.toStringAsFixed(2)}×'),
                    if (_showAdvancedSliders) ...[
                      _sliderRow('Exposure', _exposure, -1.0, 1.0, (v) => setState(() => _exposure = v),
                          display: _exposure.toStringAsFixed(2)),
                      _sliderRow('Sharpness', _sharpness, 0.0, 1.0, (v) => setState(() => _sharpness = v),
                          display: '${(_sharpness * 100).round()}%'),
                      _sliderRow('Noise Reduction', _noiseReduction, 0.0, 1.0,
                          (v) => setState(() => _noiseReduction = v),
                          display: '${(_noiseReduction * 100).round()}%'),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Multi-page strip (Add / Drag Reorder / Delete)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Pages (${_pages.length}) — Drag to reorder',
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                Row(
                  children: [
                    IconButton(
                      tooltip: 'Add from camera',
                      icon: const Icon(Icons.add_a_photo_outlined, size: 20),
                      onPressed: _busy ? null : () => _openLiveCamera(),
                    ),
                    IconButton(
                      tooltip: 'Add from gallery',
                      icon: const Icon(Icons.add_photo_alternate_outlined, size: 20),
                      onPressed: _busy ? null : _addGallery,
                    ),
                  ],
                ),
              ],
            ),
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _pages.length,
              onReorder: (oldIdx, newIdx) {
                setState(() {
                  if (newIdx > oldIdx) newIdx -= 1;
                  final item = _pages.removeAt(oldIdx);
                  _pages.insert(newIdx, item);
                  _selectedIdx = newIdx;
                });
              },
              itemBuilder: (_, idx) => Card(
                key: ValueKey('sc_${_pages[idx].path}_$idx'),
                margin: const EdgeInsets.only(bottom: 8),
                color: idx == safeIdx
                    ? Theme.of(context).colorScheme.primary.withOpacity(0.08)
                    : null,
                child: ListTile(
                  onTap: () => setState(() => _selectedIdx = idx),
                  leading: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: ColorFiltered(
                      colorFilter: ColorFilter.matrix(_previewMatrix()),
                      child: Image.file(_pages[idx], width: 42, height: 54, fit: BoxFit.cover),
                    ),
                  ),
                  title: Text('Page ${idx + 1}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(_filter.label, style: Theme.of(context).textTheme.bodySmall),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.crop_free_rounded, size: 18),
                        onPressed: () => _cropAt(idx),
                      ),
                      IconButton(
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () => setState(() {
                          _pages.removeAt(idx);
                          if (_selectedIdx >= _pages.length && _pages.isNotEmpty) {
                            _selectedIdx = _pages.length - 1;
                          }
                        }),
                      ),
                      const Icon(Icons.drag_handle_rounded),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),

            // Output Naming & PDF Options
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    TextField(
                      controller: _nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'File Name',
                        prefixIcon: Icon(Icons.edit_note_rounded),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            value: _paperSize,
                            decoration: const InputDecoration(labelText: 'Paper Size'),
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
                            decoration: const InputDecoration(labelText: 'Quality'),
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
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: 10),

            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : () => _exportCurrentJpg(),
                    icon: const Icon(Icons.image_outlined, size: 18),
                    label: const Text('Save JPG'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : () => _exportPdf(openPrint: false, share: true),
                    icon: const Icon(Icons.share_outlined, size: 18),
                    label: const Text('Share PDF'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _busy ? null : () => _exportPdf(openPrint: false),
                    icon: const Icon(Icons.save_alt_rounded, size: 18),
                    label: const Text('Save PDF'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _exportPdf(openPrint: true),
                    icon: const Icon(Icons.print_rounded, size: 18),
                    label: const Text('Print PDF'),
                  ),
                ),
              ],
            ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _sliderRow(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged, {
    required String display,
  }) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            Text(display, style: const TextStyle(fontSize: 12)),
          ],
        ),
        Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
      ],
    );
  }
}
