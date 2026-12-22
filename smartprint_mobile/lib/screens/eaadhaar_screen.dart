import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sfpdf;
import 'package:uuid/uuid.dart';

import '../providers/app_state.dart';
import '../services/cv_engine.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'perspective_crop_screen.dart';
import 'print_settings_screen.dart';

/// e-Aadhaar PDF Crop & High-Quality Print Tool:
/// - Opens normal or UIDAI password-protected e-Aadhaar PDFs 100% locally
/// - Rasterizes at crisp 300 DPI so QR codes, micro-text & photos stay razor sharp
/// - Precision 4-corner Magnifier Loupe cropper for Front & Back cutouts
/// - Clean border options + Photo-grade 600 DPI / Photo quality print submission
class EAadhaarScreen extends StatefulWidget {
  const EAadhaarScreen({super.key});

  @override
  State<EAadhaarScreen> createState() => _EAadhaarScreenState();
}

class _EAadhaarScreenState extends State<EAadhaarScreen> {
  final _uuid = const Uuid();
  final _scanner = ScannerService();

  File? _renderedPageFile;
  File? _frontCrop;
  File? _backCrop;
  String? _pdfName;

  IdCardLayout _layout = IdCardLayout.sideBySide;
  String _borderMode = 'black'; // none | grey | black
  double _borderThicknessPt = 0.9;
  bool _highQualityPhoto = true;
  bool _busy = false;
  String? _statusMsg;

  // Standard UIDAI e-Aadhaar A4 bottom half starting regions so users only tweak tiny offsets
  static const _defaultFrontQuad = DocumentQuad(
    tl: NormPoint(0.05, 0.62),
    tr: NormPoint(0.49, 0.62),
    br: NormPoint(0.49, 0.93),
    bl: NormPoint(0.05, 0.93),
    confidence: 0.9,
  );

  static const _defaultBackQuad = DocumentQuad(
    tl: NormPoint(0.51, 0.62),
    tr: NormPoint(0.95, 0.62),
    br: NormPoint(0.95, 0.93),
    bl: NormPoint(0.51, 0.93),
    confidence: 0.9,
  );

  Future<void> _pickAndOpenEAadhaar() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.single.path == null) return;

    final file = File(res.files.single.path!);
    final rawBytes = await file.readAsBytes();
    Uint8List unlockedBytes = rawBytes;

    // Try opening with Syncfusion PDF to check password protection
    try {
      final doc = sfpdf.PdfDocument(inputBytes: rawBytes);
      doc.dispose();
    } catch (_) {
      // Prompt user for UIDAI e-Aadhaar password
      if (!mounted) return;
      final pwText = await _askPasswordDialog();
      if (pwText == null || pwText.isEmpty) return;

      try {
        final encrypted = sfpdf.PdfDocument(inputBytes: rawBytes, password: pwText);
        encrypted.security.userPassword = '';
        encrypted.security.ownerPassword = '';
        unlockedBytes = Uint8List.fromList(await encrypted.save());
        encrypted.dispose();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Incorrect PDF password or unable to unlock ($e).')),
          );
        }
        return;
      }
    }

    setState(() {
      _busy = true;
      _pdfName = p.basename(file.path);
      _statusMsg = 'Rendering e-Aadhaar at 300 DPI locally...';
    });

    try {
      Uint8List? pagePng;
      await for (final raster in Printing.raster(unlockedBytes, pages: const [0], dpi: 300)) {
        pagePng = await raster.toPng();
        break;
      }
      if (pagePng == null) {
        throw StateError('Could not render page 1 of e-Aadhaar PDF.');
      }

      final tmpDir = await getTemporaryDirectory();
      final pageFile = File(p.join(tmpDir.path, 'eaadhaar_page_${_uuid.v4().substring(0, 6)}.png'));
      await pageFile.writeAsBytes(pagePng);

      // Immediately pre-warp front & back cutouts using default UIDAI coordinates,
      // while allowing the user to refine either side with the 3x Magnifier Loupe cropper!
      final frontAuto = await _scanner.warpAndSave(
        pageFile,
        _defaultFrontQuad,
        maxDimension: 2200,
        forcedAspect: kIdCardAspect,
      );
      final backAuto = await _scanner.warpAndSave(
        pageFile,
        _defaultBackQuad,
        maxDimension: 2200,
        forcedAspect: kIdCardAspect,
      );

      if (mounted) {
        setState(() {
          _renderedPageFile = pageFile;
          _frontCrop = frontAuto;
          _backCrop = backAuto;
          _statusMsg = 'Loaded $_pdfName — tap Crop on Front & Back to fine-tune with 3× loupe.';
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to render e-Aadhaar: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _askPasswordDialog() {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Unlock e-Aadhaar PDF'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'UIDAI e-Aadhaar password is usually 8 characters: First 4 letters of your name in CAPITAL + Birth Year (e.g. RAVI1992).',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              textCapitalization: TextCapitalization.characters,
              decoration: const InputDecoration(
                labelText: 'PDF Password',
                hintText: 'e.g. RAVI1992',
                prefixIcon: Icon(Icons.lock_open_rounded),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Unlock'),
          ),
        ],
      ),
    );
  }

  Future<void> _cropSide(bool isFront) async {
    final page = _renderedPageFile;
    if (page == null) return;
    final cropped = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PerspectiveCropScreen(
          imageFile: page,
          title: isFront ? 'Crop e-Aadhaar Front' : 'Crop e-Aadhaar Back',
          preferCardAspect: true,
          lockRectangle: true,
          initialQuad: isFront ? _defaultFrontQuad : _defaultBackQuad,
        ),
      ),
    );
    if (cropped != null && mounted) {
      setState(() {
        if (isFront) {
          _frontCrop = cropped;
        } else {
          _backCrop = cropped;
        }
      });
    }
  }

  Future<void> _buildAndPrint() async {
    if (_frontCrop == null || _backCrop == null) return;
    setState(() {
      _busy = true;
      _statusMsg = 'Creating ultra-sharp CR80 e-Aadhaar print PDF...';
    });
    try {
      final fBytes = await _frontCrop!.readAsBytes();
      final bBytes = await _backCrop!.readAsBytes();
      final fImg = pw.MemoryImage(fBytes);
      final bImg = pw.MemoryImage(bBytes);

      final cardW = kIdCardWidthMm * PdfPageFormat.mm;
      final cardH = kIdCardHeightMm * PdfPageFormat.mm;
      const gapPt = 8.0 * PdfPageFormat.mm;

      pw.BoxDecoration? boxDeco;
      if (_borderMode != 'none') {
        boxDeco = pw.BoxDecoration(
          border: pw.Border.all(
            color: _borderMode == 'black' ? PdfColors.black : PdfColors.grey600,
            width: _borderThicknessPt,
          ),
        );
      }

      pw.Widget cardBox(pw.MemoryImage im, double w, double h) => pw.Container(
            width: w,
            height: h,
            decoration: boxDeco,
            child: pw.Image(im, fit: pw.BoxFit.fill),
          );

      final doc = pw.Document();
      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(10 * PdfPageFormat.mm),
          build: (_) {
            switch (_layout) {
              case IdCardLayout.sideBySide:
              case IdCardLayout.customPosition:
                return pw.Center(
                  child: pw.Row(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      cardBox(fImg, cardW, cardH),
                      pw.SizedBox(width: gapPt),
                      cardBox(bImg, cardW, cardH),
                    ],
                  ),
                );
              case IdCardLayout.stackedCenter:
                return pw.Center(
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      cardBox(fImg, cardW, cardH),
                      pw.SizedBox(height: gapPt),
                      cardBox(bImg, cardW, cardH),
                    ],
                  ),
                );
              case IdCardLayout.stackedTop:
                return pw.Align(
                  alignment: pw.Alignment.topCenter,
                  child: pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 12),
                    child: pw.Row(
                      mainAxisSize: pw.MainAxisSize.min,
                      children: [
                        cardBox(fImg, cardW, cardH),
                        pw.SizedBox(width: gapPt),
                        cardBox(bImg, cardW, cardH),
                      ],
                    ),
                  ),
                );
              case IdCardLayout.multi2Sets:
                return pw.Center(
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [
                      pw.Row(
                        mainAxisSize: pw.MainAxisSize.min,
                        children: [
                          cardBox(fImg, cardW, cardH),
                          pw.SizedBox(width: gapPt),
                          cardBox(bImg, cardW, cardH),
                        ],
                      ),
                      pw.SizedBox(height: 20),
                      pw.Row(
                        mainAxisSize: pw.MainAxisSize.min,
                        children: [
                          cardBox(fImg, cardW, cardH),
                          pw.SizedBox(width: gapPt),
                          cardBox(bImg, cardW, cardH),
                        ],
                      ),
                    ],
                  ),
                );
              case IdCardLayout.multi4Sets:
                return pw.Center(
                  child: pw.Column(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: List.generate(
                      4,
                      (i) => pw.Padding(
                        padding: pw.EdgeInsets.only(bottom: i < 3 ? 10 : 0),
                        child: pw.Row(
                          mainAxisSize: pw.MainAxisSize.min,
                          children: [
                            cardBox(fImg, cardW * 0.94, cardH * 0.94),
                            pw.SizedBox(width: gapPt),
                            cardBox(bImg, cardW * 0.94, cardH * 0.94),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
            }
          },
        ),
      );

      final docsDir = await getApplicationDocumentsDirectory();
      final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
      if (!await outDir.exists()) await outDir.create(recursive: true);
      final out = File(p.join(outDir.path, 'eaadhaar_hq_${_uuid.v4().substring(0, 6)}.pdf'));
      await out.writeAsBytes(await doc.save());

      if (!mounted) return;
      final state = context.read<AppState>();
      if (_highQualityPhoto && state.selectedPrinter != null) {
        final caps = state.selectedPrinter!.capabilities;
        await state.updateSettings(state.currentSettings.copyWith(
          paperSize: 'A4',
          orientation: 'portrait',
          colorMode: caps.supportsColor ? 'color' : 'monochrome',
          quality: caps.qualityModes.contains('photo') ? 'photo' : 'high',
          renderDpi: caps.maxDpi >= 600 ? 600 : 300,
          scaling: 'actual',
          marginMm: 0.0,
        ));
      }

      final docItem = await state.registerGeneratedPdf(
        out,
        'eAadhaar_Card_HQ.pdf',
        category: 'aadhaar',
      );
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: docItem)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to generate e-Aadhaar print PDF: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('e-Aadhaar PDF Print')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 30),
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: AppTheme.success.withOpacity(0.1),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppTheme.success.withOpacity(0.28)),
            ),
            child: const Row(
              children: [
                Icon(Icons.shield_outlined, size: 16, color: AppTheme.success),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '100% local unlocking & cropping — supports password-protected UIDAI PDFs.',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),

          FilledButton.icon(
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            onPressed: _busy ? null : _pickAndOpenEAadhaar,
            icon: const Icon(Icons.picture_as_pdf_rounded),
            label: Text(_renderedPageFile == null ? 'Open e-Aadhaar PDF' : 'Open Another e-Aadhaar PDF'),
          ),

          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (_statusMsg != null) ...[
            const SizedBox(height: 8),
            Text(_statusMsg!, style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
          ],

          if (_frontCrop != null && _backCrop != null) ...[
            const SizedBox(height: 18),
            const Text('1. Crop Front & Back (3× Magnifier)',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 10),
            _cropPreviewTile(true, _frontCrop!),
            const SizedBox(height: 10),
            _cropPreviewTile(false, _backCrop!),
            const SizedBox(height: 16),

            const Text('2. Border & Layout', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Card Border', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                    const SizedBox(height: 6),
                    SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'black', label: Text('Black')),
                        ButtonSegment(value: 'grey', label: Text('Grey')),
                        ButtonSegment(value: 'none', label: Text('None')),
                      ],
                      selected: {_borderMode},
                      onSelectionChanged: (s) => setState(() => _borderMode = s.first),
                    ),
                    if (_borderMode != 'none') ...[
                      const SizedBox(height: 8),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Border Width', style: TextStyle(fontSize: 12.5)),
                          Text('${_borderThicknessPt.toStringAsFixed(1)} pt'),
                        ],
                      ),
                      Slider(
                        min: 0.4,
                        max: 2.4,
                        value: _borderThicknessPt,
                        onChanged: (v) => setState(() => _borderThicknessPt = v),
                      ),
                    ],
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        IdCardLayout.sideBySide,
                        IdCardLayout.stackedCenter,
                        IdCardLayout.stackedTop,
                        IdCardLayout.multi2Sets,
                      ]
                          .map((l) => ChoiceChip(
                                label: Text(l.label),
                                selected: _layout == l,
                                onSelected: (_) => setState(() => _layout = l),
                              ))
                          .toList(),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: const Text('Photo-Grade High Quality (600 DPI / Photo mode)'),
                      subtitle: const Text('Maps automatically to max crisp quality on Windows'),
                      value: _highQualityPhoto,
                      onChanged: (v) => setState(() => _highQualityPhoto = v),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            FilledButton.icon(
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
              onPressed: _busy ? null : _buildAndPrint,
              icon: const Icon(Icons.print_rounded),
              label: const Text('Print e-Aadhaar (High Quality)',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _cropPreviewTile(bool isFront, File imgFile) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  isFront ? 'Front Cutout (85.6 × 54 mm)' : 'Back Cutout (85.6 × 54 mm)',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                ),
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _cropSide(isFront),
                  icon: const Icon(Icons.crop_free_rounded, size: 17),
                  label: const Text('Crop'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            AspectRatio(
              aspectRatio: kIdCardAspect,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  border: _borderMode == 'none'
                      ? null
                      : Border.all(
                          color: _borderMode == 'black' ? Colors.black : Colors.grey.shade600,
                          width: _borderThicknessPt,
                        ),
                ),
                child: Image.file(imgFile, fit: BoxFit.fill),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
