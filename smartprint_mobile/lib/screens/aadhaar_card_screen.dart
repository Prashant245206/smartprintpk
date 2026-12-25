import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';
import 'eaadhaar_screen.dart';
import 'perspective_crop_screen.dart';
import 'print_settings_screen.dart';
import 'smart_camera_screen.dart';

/// Advanced Aadhaar & ID Card Printing Workflow (100% Local & Privacy-First).
/// - Import Front, Back, or both together (camera or gallery), replace independently
/// - Automatic card-boundary detection + 4-corner perspective correction
/// - Manual 4-corner crop fallback preserving QR codes, photos, and text
/// - Default horizontal Side-by-Side equal CR80 dimensions (85.6 × 54.0 mm)
/// - A4, A5, Custom mm paper; Portrait/Landscape; Actual Size / Fit / Custom scale
/// - Zero external uploads, zero logging of card contents
class AadhaarCardScreen extends StatefulWidget {
  const AadhaarCardScreen({super.key});

  @override
  State<AadhaarCardScreen> createState() => _AadhaarCardScreenState();
}

class _AadhaarCardScreenState extends State<AadhaarCardScreen> {
  final _picker = ImagePicker();
  final _scanner = ScannerService();
  final _customWCtrl = TextEditingController(text: '210');
  final _customHCtrl = TextEditingController(text: '297');

  File? _frontFile;
  File? _backFile;
  bool _frontAutoCropped = false;
  bool _backAutoCropped = false;

  ScanFilterMode _filter = ScanFilterMode.autoEnhance;
  IdCardLayout _layout = IdCardLayout.sideBySide;
  String _paperSize = 'A4'; // A4 | A5 | Custom
  bool _landscape = false;
  String _scaleMode = 'actual'; // actual | fit | custom
  double _cardScale = 1.0;
  double _marginMm = 10.0;
  double _gapMm = 8.0;
  double _customOffsetXMm = 10.0;
  double _customOffsetYMm = 20.0;
  bool _grayscalePrint = false;
  double _brightness = 0.0;
  double _contrast = 1.05;
  bool _autoDetectOnImport = true;
  bool _showBorder = true;
  bool _busy = false;
  String? _statusMsg;

  @override
  void dispose() {
    _customWCtrl.dispose();
    _customHCtrl.dispose();
    super.dispose();
  }

  Future<File> _maybeAutoWarp(File raw, bool isFront) async {
    if (!_autoDetectOnImport) return raw;
    try {
      final quad = await _scanner.detectQuad(raw, preferCardAspect: true);
      if (!quad.isFullFrame && quad.confidence >= 0.42) {
        final warped = await _scanner.warpAndSave(
          raw,
          quad,
          maxDimension: 2000,
          forcedAspect: kIdCardAspect,
        );
        if (isFront) {
          _frontAutoCropped = true;
        } else {
          _backAutoCropped = true;
        }
        return warped;
      }
    } catch (_) {}
    if (isFront) {
      _frontAutoCropped = false;
    } else {
      _backAutoCropped = false;
    }
    return raw;
  }

  Future<void> _pickSide(bool isFront, {required bool useCamera}) async {
    File? chosen;
    if (useCamera) {
      final res = await Navigator.of(context).push<List<File>>(
        MaterialPageRoute(
          builder: (_) => SmartCameraScreen(
            singleShot: true,
            cardAspectGuide: true,
            overlayLabel: isFront ? 'Align Aadhaar FRONT inside frame' : 'Align Aadhaar BACK inside frame',
          ),
        ),
      );
      if (res != null && res.isNotEmpty) chosen = res.first;
    } else {
      final picked = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 96);
      if (picked != null) chosen = File(picked.path);
    }
    if (chosen == null || !mounted) return;

    setState(() {
      _busy = true;
      _statusMsg = 'Detecting card edges locally...';
    });
    try {
      final processed = await _maybeAutoWarp(chosen, isFront);
      if (mounted) {
        setState(() {
          if (isFront) {
            _frontFile = processed;
          } else {
            _backFile = processed;
          }
          _statusMsg = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickBothTogether() async {
    final picked = await _picker.pickMultiImage(imageQuality: 96);
    if (picked.isEmpty || !mounted) return;
    setState(() {
      _busy = true;
      _statusMsg = 'Processing card boundaries locally...';
    });
    try {
      final f = await _maybeAutoWarp(File(picked.first.path), true);
      File? b;
      if (picked.length >= 2) {
        b = await _maybeAutoWarp(File(picked[1].path), false);
      }
      if (mounted) {
        setState(() {
          _frontFile = f;
          if (b != null) _backFile = b;
          _statusMsg = null;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _manualCropSide(bool isFront) async {
    final target = isFront ? _frontFile : _backFile;
    if (target == null) return;
    final cropped = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PerspectiveCropScreen(
          imageFile: target,
          title: isFront ? 'Crop Front Card' : 'Crop Back Card',
          preferCardAspect: true,
        ),
      ),
    );
    if (cropped != null && mounted) {
      setState(() {
        if (isFront) {
          _frontFile = cropped;
          _frontAutoCropped = true;
        } else {
          _backFile = cropped;
          _backAutoCropped = true;
        }
      });
    }
  }

  void _swapSides() {
    setState(() {
      final tmp = _frontFile;
      _frontFile = _backFile;
      _backFile = tmp;
      final tc = _frontAutoCropped;
      _frontAutoCropped = _backAutoCropped;
      _backAutoCropped = tc;
    });
  }

  Future<void> _clearCardFiles() async {
    setState(() {
      _frontFile = null;
      _backFile = null;
      _frontAutoCropped = false;
      _backAutoCropped = false;
    });
    await context.read<AppState>().clearTemporaryFiles();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cleared card images from temporary storage.')),
      );
    }
  }

  PdfPageFormat _selectedBaseFormat() {
    if (_paperSize == 'A5') return PdfPageFormat.a5;
    if (_paperSize == 'Custom') {
      final w = (double.tryParse(_customWCtrl.text.trim()) ?? 210).clamp(100.0, 420.0);
      final h = (double.tryParse(_customHCtrl.text.trim()) ?? 297).clamp(100.0, 594.0);
      return PdfPageFormat(w * PdfPageFormat.mm, h * PdfPageFormat.mm);
    }
    return PdfPageFormat.a4;
  }

  List<double> _previewColorMatrix() => ScannerService.previewColorMatrix(
        filter: _filter,
        brightness: _brightness,
        contrast: _contrast,
        forceGrayscale: _grayscalePrint,
      );

  Future<void> _generateAndPrint() async {
    if (_frontFile == null && _backFile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please upload at least one card image (Front or Back).')),
      );
      return;
    }
    final singleSide = (_frontFile != null) ^ (_backFile != null);
    setState(() {
      _busy = true;
      _statusMsg = singleSide
          ? 'Preparing single-side card at exact ID size...'
          : 'Arranging both sides locally at exact ratio...';
    });
    try {
      final effScale = _scaleMode == 'custom' ? _cardScale : 1.0;
      final pdfFile = await _scanner.buildAadhaarPdf(
        frontFile: _frontFile,
        backFile: _backFile,
        filter: _filter,
        brightness: _brightness,
        contrast: _contrast,
        autoCropCard: false, // already cropped/warped accurately without clipping QR
        layout: _layout,
        showBorder: _showBorder,
        cardScale: effScale,
        baseFormat: _selectedBaseFormat(),
        landscape: _landscape,
        marginMm: _marginMm,
        gapMm: _gapMm,
        customOffsetXMm: _customOffsetXMm,
        customOffsetYMm: _customOffsetYMm,
        forceGrayscale: _grayscalePrint,
        fitToPage: _scaleMode == 'fit',
      );
      final doc = await context.read<AppState>().registerGeneratedPdf(
            pdfFile,
            'aadhaar_id_print.pdf',
            category: 'aadhaar',
          );
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to prepare Aadhaar PDF: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _statusMsg = null;
        });
      }
    }
  }

  Widget _cardPreviewBox(File? file, String placeholder, double w, double h) {
    return Container(
      width: w,
      height: h,
      decoration: _showBorder
          ? BoxDecoration(
              border: Border.all(color: Colors.grey.shade500, width: 0.7),
              color: Colors.white,
            )
          : const BoxDecoration(color: Colors.white),
      child: file == null
          ? Container(
              color: const Color(0xFFE2E8F0),
              child: Center(
                child: Text(
                  placeholder,
                  style: TextStyle(
                    fontSize: math.max(7.0, h * 0.16),
                    color: Colors.blueGrey.shade600,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            )
          : ColorFiltered(
              colorFilter: ColorFilter.matrix(_previewColorMatrix()),
              child: Image.file(file, fit: BoxFit.contain),
            ),
    );
  }

  Widget _buildSheetPreview() {
    final baseFmt = _selectedBaseFormat();
    final pageFmt = _landscape ? baseFmt.landscape : baseFmt.portrait;
    final pageWMm = pageFmt.width / PdfPageFormat.mm;
    final pageHMm = pageFmt.height / PdfPageFormat.mm;

    const maxPreviewW = 280.0;
    const maxPreviewH = 220.0;
    final aspect = pageWMm / math.max(1.0, pageHMm);
    double sheetW = maxPreviewW;
    double sheetH = sheetW / aspect;
    if (sheetH > maxPreviewH) {
      sheetH = maxPreviewH;
      sheetW = sheetH * aspect;
    }

    final mmToPx = sheetW / pageWMm;
    final padPx = _marginMm * mmToPx;
    final gapPx = _gapMm * mmToPx;
    final availW = math.max(20.0, sheetW - padPx * 2);
    final availH = math.max(20.0, sheetH - padPx * 2);

    final effScale = _scaleMode == 'custom' ? _cardScale : 1.0;
    double cw = kIdCardWidthMm * mmToPx * effScale;
    double ch = kIdCardHeightMm * mmToPx * effScale;

    final hasSingleOnly = (_frontFile != null) ^ (_backFile != null);
    final singleFile = _frontFile ?? _backFile;
    final singleLabel = _frontFile != null ? 'FRONT' : 'BACK';

    final pairHorizontal = !hasSingleOnly && _layout != IdCardLayout.stackedCenter;
    if (pairHorizontal && (cw * 2 + gapPx > availW || _scaleMode == 'fit')) {
      final maxW = math.max(10.0, (availW - gapPx) * 0.5);
      if (_scaleMode == 'fit' || maxW < cw) {
        final s = maxW / cw;
        cw *= s;
        ch = cw / kIdCardAspect;
      }
    } else if (!hasSingleOnly && !pairHorizontal && (ch * 2 + gapPx > availH || _scaleMode == 'fit')) {
      final s = math.min((availH - gapPx) * 0.5 / ch, availW / cw);
      if (_scaleMode == 'fit' || s < 1.0) {
        cw *= s;
        ch = cw / kIdCardAspect;
      }
    } else if (hasSingleOnly && (cw > availW || _scaleMode == 'fit')) {
      final s = math.min(availW / cw, availH / ch);
      if (_scaleMode == 'fit' || s < 1.0) {
        cw *= s;
        ch = cw / kIdCardAspect;
      }
    }

    Widget previewRow(double w, double h) {
      if (hasSingleOnly) {
        return _cardPreviewBox(singleFile, singleLabel, w, h);
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _cardPreviewBox(_frontFile, 'FRONT', w, h),
          SizedBox(width: gapPx),
          _cardPreviewBox(_backFile, 'BACK', w, h),
        ],
      );
    }

    Widget content;
    switch (_layout) {
      case IdCardLayout.sideBySide:
        content = Center(child: previewRow(cw, ch));
        break;
      case IdCardLayout.stackedCenter:
        content = Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: hasSingleOnly
                  ? [_cardPreviewBox(singleFile, singleLabel, cw, ch)]
                  : [
                      _cardPreviewBox(_frontFile, 'FRONT', cw, ch),
                      SizedBox(height: gapPx),
                      _cardPreviewBox(_backFile, 'BACK', cw, ch),
                    ],
            ),
          ),
        );
        break;
      case IdCardLayout.stackedTop:
        content = Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: previewRow(cw, ch),
          ),
        );
        break;
      case IdCardLayout.customPosition:
        final totalW = hasSingleOnly ? cw : (cw * 2 + gapPx);
        final ox = (_customOffsetXMm * mmToPx).clamp(0.0, math.max(0.0, availW - totalW)).toDouble();
        final oy = (_customOffsetYMm * mmToPx).clamp(0.0, math.max(0.0, availH - ch)).toDouble();
        content = Stack(
          children: [
            Positioned(left: ox, top: oy, child: previewRow(cw, ch)),
          ],
        );
        break;
      case IdCardLayout.multi2Sets:
        content = Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                previewRow(cw, ch),
                SizedBox(height: math.max(gapPx, 8)),
                previewRow(cw, ch),
              ],
            ),
          ),
        );
        break;
      case IdCardLayout.multi4Sets:
        final maxCellH = math.max(8.0, (availH - gapPx * 3) / 4.0);
        final sw = math.min(cw * 0.96, maxCellH * kIdCardAspect);
        final sh = sw / kIdCardAspect;
        content = Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: List.generate(
                4,
                (i) => Padding(
                  padding: EdgeInsets.only(bottom: i < 3 ? gapPx : 0),
                  child: previewRow(sw, sh),
                ),
              ),
            ),
          ),
        );
        break;
    }

    return Center(
      child: Container(
        width: sheetW,
        height: sheetH,
        padding: EdgeInsets.all(padPx),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.2),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: content,
      ),
    );
  }

  Widget _sideCard(bool isFront) {
    final file = isFront ? _frontFile : _backFile;
    final auto = isFront ? _frontAutoCropped : _backAutoCropped;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  isFront ? 'Front Side (Aadhaar / PAN / ID)' : 'Back Side (Optional for PAN)',
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5),
                ),
                const Spacer(),
                if (file != null) ...[
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        auto ? Icons.verified_rounded : Icons.check_circle_rounded,
                        size: 16,
                        color: AppTheme.success,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        auto ? 'Auto-cropped' : 'Ready',
                        style: const TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: AppTheme.success,
                        ),
                      ),
                    ],
                  ),
                  IconButton(
                    tooltip: 'Remove side',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    onPressed: () => setState(() {
                      if (isFront) {
                        _frontFile = null;
                        _frontAutoCropped = false;
                      } else {
                        _backFile = null;
                        _backAutoCropped = false;
                      }
                    }),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            AspectRatio(
              aspectRatio: kIdCardAspect * 1.15,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: file == null
                    ? Container(
                        color: Theme.of(context).colorScheme.surfaceContainerHighest,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.credit_card_outlined,
                                size: 34, color: Theme.of(context).colorScheme.outline),
                            const SizedBox(height: 6),
                            Text(
                              isFront
                                  ? 'Upload Front Photo (85.6 × 54 mm)'
                                  : 'Upload Back Photo (QR + Address)',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      )
                    : GestureDetector(
                        onTap: !_busy ? () => _manualCropSide(isFront) : null,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColorFiltered(
                              colorFilter: ColorFilter.matrix(_previewColorMatrix()),
                              child: Image.file(file, fit: BoxFit.contain),
                            ),
                            Positioned(
                              right: 6,
                              bottom: 6,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacity(0.62),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.tune_rounded, size: 13, color: Colors.white),
                                    SizedBox(width: 4),
                                    Text(
                                      'Crop • Tilt • Light',
                                      style: TextStyle(color: Colors.white, fontSize: 10.5, fontWeight: FontWeight.w600),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _busy ? null : () => _pickSide(isFront, useCamera: true),
                    icon: const Icon(Icons.camera_alt_rounded, size: 18),
                    label: const Text('Camera'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : () => _pickSide(isFront, useCamera: false),
                    icon: const Icon(Icons.photo_library_rounded, size: 18),
                    label: const Text('Gallery'),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'Crop, fine-rotate tilt, brightness & filter',
                  icon: const Icon(Icons.crop_rotate_rounded, size: 20),
                  onPressed: file != null && !_busy ? () => _manualCropSide(isFront) : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bothReady = _frontFile != null && _backFile != null;
    final canPrint = _frontFile != null || _backFile != null;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Aadhaar & PAN Print'),
        actions: [
          IconButton(
            tooltip: 'Open e-Aadhaar PDF',
            icon: const Icon(Icons.picture_as_pdf_outlined),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const EAadhaarScreen()),
            ),
          ),
          if (bothReady)
            IconButton(
              tooltip: 'Swap Front & Back',
              icon: const Icon(Icons.swap_horiz_rounded),
              onPressed: _swapSides,
            ),
          if (_frontFile != null || _backFile != null)
            IconButton(
              tooltip: 'Clear images',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: _clearCardFiles,
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
        children: [
          // Quick Banner for Combined e-Aadhaar 6.7 × 2.23 in Strip
          Card(
            child: ListTile(
              leading: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppTheme.accentTeal.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(Icons.content_cut_rounded, color: AppTheme.accentTeal),
              ),
              title: const Text('e-Aadhaar Strip (6.7 × 2.23 in)',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
              subtitle: const Text('Have full PDF or combined strip cutout? Open here',
                  style: TextStyle(fontSize: 11.5)),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const EAadhaarScreen()),
              ),
            ),
          ),
          const SizedBox(height: 14),

          // 1. LARGE SPACIOUS UPLOAD SECTION ON TOP
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('1. Upload Aadhaar Sides',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              TextButton.icon(
                onPressed: _busy ? null : _pickBothTogether,
                icon: const Icon(Icons.collections_rounded, size: 17),
                label: const Text('Pick Both'),
              ),
            ],
          ),
          const SizedBox(height: 6),
          _sideCard(true),
          const SizedBox(height: 12),
          _sideCard(false),
          const SizedBox(height: 14),

          if (_busy) ...[
            const LinearProgressIndicator(),
            if (_statusMsg != null) ...[
              const SizedBox(height: 6),
              Text(_statusMsg!, style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
            ],
            const SizedBox(height: 14),
          ],

          // 2. LAYOUT SELECTION
          const Text('2. Arrangement Layout',
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: IdCardLayout.values
                .map((l) => ChoiceChip(
                      label: Text(l.label),
                      selected: _layout == l,
                      onSelected: (_) => setState(() => _layout = l),
                    ))
                .toList(),
          ),
          const SizedBox(height: 16),

          // 3. LIVE PREVIEW (Below Upload so screen feels clean & spacious)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('3. Live Sheet Preview',
                          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$_paperSize • ${_landscape ? "Landscape" : "Portrait"}',
                          style: const TextStyle(
                              fontSize: 11, fontWeight: FontWeight.w700, color: AppTheme.primary),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _buildSheetPreview(),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),

          // Step 3: Paper & Adjustments (uncongested ExpansionTile)
          Card(
            child: ExpansionTile(
              initiallyExpanded: false,
              title: const Text('4. Paper, Scaling & Enhancement',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
              subtitle: Text(
                '$_paperSize • ${_filter.label} • ${_grayscalePrint ? "Grayscale" : "Color"}',
                style: theme.textTheme.bodySmall,
              ),
              childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _paperSize,
                        decoration: const InputDecoration(labelText: 'Paper Size'),
                        items: const ['A4', 'A5', 'Custom']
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
                        value: _scaleMode,
                        decoration: const InputDecoration(labelText: 'Sizing'),
                        items: const [
                          DropdownMenuItem(value: 'actual', child: Text('Actual Size')),
                          DropdownMenuItem(value: 'fit', child: Text('Fit Page')),
                          DropdownMenuItem(value: 'custom', child: Text('Custom %')),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _scaleMode = v);
                        },
                      ),
                    ),
                  ],
                ),
                if (_paperSize == 'Custom') ...[
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _customWCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Width (mm)'),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _customHCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Height (mm)'),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 10),
                if (_scaleMode == 'custom') ...[
                  _sliderRow('Card Scale', _cardScale, 0.85, 1.25, (v) => setState(() => _cardScale = v),
                      '${(_cardScale * 100).round()}%'),
                ],
                _sliderRow('Margin', _marginMm, 0, 25, (v) => setState(() => _marginMm = v),
                    '${_marginMm.round()} mm'),
                _sliderRow('Spacing', _gapMm, 2, 24, (v) => setState(() => _gapMm = v),
                    '${_gapMm.round()} mm'),
                if (_layout == IdCardLayout.customPosition) ...[
                  _sliderRow('Offset X', _customOffsetXMm, 0, 80,
                      (v) => setState(() => _customOffsetXMm = v), '${_customOffsetXMm.round()} mm'),
                  _sliderRow('Offset Y', _customOffsetYMm, 0, 200,
                      (v) => setState(() => _customOffsetYMm = v), '${_customOffsetYMm.round()} mm'),
                ],
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: ScanFilterMode.values
                        .map((f) => ChoiceChip(
                              label: Text(f.label, style: const TextStyle(fontSize: 12)),
                              selected: _filter == f,
                              onSelected: (_) => setState(() => _filter = f),
                            ))
                        .toList(),
                  ),
                ),
                const SizedBox(height: 8),
                _sliderRow('Brightness', _brightness, -40, 40,
                    (v) => setState(() => _brightness = v),
                    '${_brightness >= 0 ? "+" : ""}${_brightness.round()}'),
                _sliderRow('Contrast', _contrast, 0.7, 1.8,
                    (v) => setState(() => _contrast = v), '${_contrast.toStringAsFixed(2)}×'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Landscape orientation'),
                  value: _landscape,
                  onChanged: (v) => setState(() => _landscape = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Grayscale output'),
                  value: _grayscalePrint,
                  onChanged: (v) => setState(() => _grayscalePrint = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Auto-detect card edges on import'),
                  value: _autoDetectOnImport,
                  onChanged: (v) => setState(() => _autoDetectOnImport = v),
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
          const SizedBox(height: 18),

          FilledButton.icon(
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            onPressed: _busy || !canPrint ? null : _generateAndPrint,
            icon: const Icon(Icons.print_rounded),
            label: Text(
              _busy
                  ? 'Preparing Print PDF...'
                  : bothReady
                      ? 'Preview & Print Both Sides'
                      : 'Preview & Print Single Side (PAN / ID)',
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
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
    ValueChanged<double> onChanged,
    String display,
  ) {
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
