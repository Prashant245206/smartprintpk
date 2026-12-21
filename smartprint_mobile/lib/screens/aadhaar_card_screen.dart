import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';
import 'print_settings_screen.dart';

class AadhaarCardScreen extends StatefulWidget {
  const AadhaarCardScreen({super.key});

  @override
  State<AadhaarCardScreen> createState() => _AadhaarCardScreenState();
}

class _AadhaarCardScreenState extends State<AadhaarCardScreen> {
  final _picker = ImagePicker();
  final _scanner = ScannerService();

  File? _frontFile;
  File? _backFile;
  ScanFilterMode _filter = ScanFilterMode.magicColor;
  IdCardLayout _layout = IdCardLayout.sideBySide;
  double _brightness = 0.0; // -50..50
  double _contrast = 1.1; // 0.5..2.0
  double _cardScale = 1.0; // 0.85..1.15
  bool _autoCropCard = true;
  bool _showBorder = true;
  bool _busy = false;

  Future<void> _pickSide(bool isFront, ImageSource source) async {
    final picked = await _picker.pickImage(source: source, imageQuality: 96);
    if (picked == null) return;
    setState(() {
      if (isFront) {
        _frontFile = File(picked.path);
      } else {
        _backFile = File(picked.path);
      }
    });
  }

  Future<void> _cropSide(bool isFront) async {
    final target = isFront ? _frontFile : _backFile;
    if (target == null) return;
    final cropped = await _scanner.cropForIdCard(target);
    if (cropped != null) {
      setState(() {
        if (isFront) {
          _frontFile = cropped;
        } else {
          _backFile = cropped;
        }
      });
    }
  }

  void _swapSides() {
    setState(() {
      final tmp = _frontFile;
      _frontFile = _backFile;
      _backFile = tmp;
    });
  }

  void _resetAdjustments() {
    setState(() {
      _brightness = 0.0;
      _contrast = 1.1;
      _cardScale = 1.0;
      _filter = ScanFilterMode.magicColor;
      _autoCropCard = true;
      _showBorder = true;
    });
  }

  /// Fast 60 FPS GPU preview color matrix matching the isolate export filter.
  List<double> _previewColorMatrix() {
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

  Future<void> _generateAndPrint() async {
    if (_frontFile == null || _backFile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please upload both Front and Back sides of the Aadhaar / ID card.')),
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final pdfFile = await _scanner.buildAadhaarPdf(
        frontFile: _frontFile!,
        backFile: _backFile!,
        filter: _filter,
        brightness: _brightness,
        contrast: _contrast,
        autoCropCard: _autoCropCard,
        layout: _layout,
        showBorder: _showBorder,
        cardScale: _cardScale,
      );
      final doc = await context.read<AppState>().registerGeneratedPdf(
            pdfFile,
            'aadhaar_both_sides.pdf',
          );
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to generate ID card PDF: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _cardPreviewBox(File? file, String placeholder, double w, double h) {
    final content = file == null
        ? Container(
            width: w,
            height: h,
            color: const Color(0xFFE2E8F0),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.credit_card_outlined, size: h * 0.34, color: Colors.blueGrey.shade400),
                const SizedBox(height: 2),
                Text(
                  placeholder,
                  style: TextStyle(fontSize: 9, color: Colors.blueGrey.shade600, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          )
        : ColorFiltered(
            colorFilter: ColorFilter.matrix(_previewColorMatrix()),
            child: SizedBox(
              width: w,
              height: h,
              child: Image.file(file, fit: BoxFit.cover),
            ),
          );

    return Container(
      decoration: _showBorder
          ? BoxDecoration(
              border: Border.all(color: Colors.grey.shade500, width: 0.8),
            )
          : null,
      child: content,
    );
  }

  Widget _buildA4Preview() {
    // Scaled A4 (210x297mm -> 210x297 logical px * 0.92)
    const sheetW = 200.0;
    const sheetH = 282.0;
    final mmPx = (sheetW / 210.0) * _cardScale;
    final cw = kIdCardWidthMm * mmPx;
    final ch = kIdCardHeightMm * mmPx;

    Widget layoutWidget;
    switch (_layout) {
      case IdCardLayout.stackedCenter:
        layoutWidget = Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _cardPreviewBox(_frontFile, 'FRONT', cw, ch),
              const SizedBox(height: 10),
              _cardPreviewBox(_backFile, 'BACK', cw, ch),
            ],
          ),
        );
        break;
      case IdCardLayout.sideBySide:
        layoutWidget = Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _cardPreviewBox(_frontFile, 'FRONT', cw, ch),
              const SizedBox(width: 6),
              _cardPreviewBox(_backFile, 'BACK', cw, ch),
            ],
          ),
        );
        break;
      case IdCardLayout.stackedTop:
        layoutWidget = Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _cardPreviewBox(_frontFile, 'FRONT', cw, ch),
                const SizedBox(width: 6),
                _cardPreviewBox(_backFile, 'BACK', cw, ch),
              ],
            ),
          ),
        );
        break;
      case IdCardLayout.multi2Sets:
        layoutWidget = Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _cardPreviewBox(_frontFile, 'FRONT', cw, ch),
                  const SizedBox(width: 6),
                  _cardPreviewBox(_backFile, 'BACK', cw, ch),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _cardPreviewBox(_frontFile, 'FRONT', cw, ch),
                  const SizedBox(width: 6),
                  _cardPreviewBox(_backFile, 'BACK', cw, ch),
                ],
              ),
            ],
          ),
        );
        break;
      case IdCardLayout.multi4Sets:
        final sw = cw * 0.94;
        final sh = ch * 0.94;
        layoutWidget = Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: List.generate(
              4,
              (i) => Padding(
                padding: EdgeInsets.only(bottom: i < 3 ? 6 : 0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _cardPreviewBox(_frontFile, 'FRONT', sw, sh),
                    const SizedBox(width: 5),
                    _cardPreviewBox(_backFile, 'BACK', sw, sh),
                  ],
                ),
              ),
            ),
          ),
        );
        break;
    }

    return Container(
      width: sheetW,
      height: sheetH,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(6),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.28),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: layoutWidget,
    );
  }

  Widget _uploadSideCard(bool isFront) {
    final file = isFront ? _frontFile : _backFile;
    final label = isFront ? 'Front Side' : 'Back Side';

    return Expanded(
      child: Card(
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  if (file != null)
                    const Icon(Icons.check_circle, size: 16, color: AppTheme.success),
                ],
              ),
              const SizedBox(height: 8),
              AspectRatio(
                aspectRatio: kIdCardAspect,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: file == null
                      ? Container(
                          color: Theme.of(context).colorScheme.surfaceContainerHighest,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.credit_card, size: 28, color: Colors.blueGrey.shade400),
                              const SizedBox(height: 4),
                              Text(
                                'Tap Camera or Gallery',
                                style: TextStyle(fontSize: 10, color: Colors.blueGrey.shade400),
                              ),
                            ],
                          ),
                        )
                      : ColorFiltered(
                          colorFilter: ColorFilter.matrix(_previewColorMatrix()),
                          child: Image.file(file, fit: BoxFit.cover),
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton.filledTonal(
                    tooltip: 'Camera',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.camera_alt, size: 18),
                    onPressed: () => _pickSide(isFront, ImageSource.camera),
                  ),
                  IconButton.filledTonal(
                    tooltip: 'Gallery',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.photo_library, size: 18),
                    onPressed: () => _pickSide(isFront, ImageSource.gallery),
                  ),
                  IconButton.filledTonal(
                    tooltip: 'Manual Crop',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.crop, size: 18),
                    onPressed: file != null ? () => _cropSide(isFront) : null,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _frontFile != null && _backFile != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Aadhaar / ID Card Print', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          if (ready)
            IconButton(
              tooltip: 'Swap Front & Back',
              icon: const Icon(Icons.swap_horiz),
              onPressed: _swapSides,
            ),
          IconButton(
            tooltip: 'Reset filters',
            icon: const Icon(Icons.restart_alt),
            onPressed: _resetAdjustments,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
        children: [
          // Live A4 Sheet Preview
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Live A4 Preview', style: TextStyle(fontWeight: FontWeight.w700)),
                      Text(
                        'Actual ID Size (85.6 × 54 mm)',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildA4Preview(),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Upload Front & Back Side Cards
          Row(
            children: [
              _uploadSideCard(true),
              const SizedBox(width: 10),
              _uploadSideCard(false),
            ],
          ),
          const SizedBox(height: 14),

          // Layout Picker
          const Text('Page Arrangement', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: IdCardLayout.values
                .map(
                  (l) => ChoiceChip(
                    label: Text(l.label),
                    selected: _layout == l,
                    onSelected: (_) => setState(() => _layout = l),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 14),

          // Filter Presets (ClearScanner style)
          const Text('Scan Filter', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: ScanFilterMode.values
                .map(
                  (f) => ChoiceChip(
                    label: Text(f.label),
                    selected: _filter == f,
                    onSelected: (_) => setState(() => _filter = f),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 12),

          // Brightness, Contrast, Auto-Crop & Size Card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Brightness', style: TextStyle(fontWeight: FontWeight.w600)),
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
                      const Text('Contrast', style: TextStyle(fontWeight: FontWeight.w600)),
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
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Card Size', style: TextStyle(fontWeight: FontWeight.w600)),
                      Text('${(_cardScale * 100).round()}%'),
                    ],
                  ),
                  Slider(
                    min: 0.85,
                    max: 1.15,
                    divisions: 12,
                    value: _cardScale,
                    onChanged: (v) => setState(() => _cardScale = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Auto-crop & align to ID card ratio'),
                    subtitle: const Text('Trims background borders & auto-rotates sideways cards'),
                    value: _autoCropCard,
                    onChanged: (v) => setState(() => _autoCropCard = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Show thin cut outline border'),
                    value: _showBorder,
                    onChanged: (v) => setState(() => _showBorder = v),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),

          if (_busy) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 10),
          ],

          FilledButton.icon(
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
            ),
            onPressed: _busy ? null : _generateAndPrint,
            icon: const Icon(Icons.print),
            label: Text(
              _busy ? 'Arranging & Enhancing Both Sides...' : 'Print Both Sides on 1 Page',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
