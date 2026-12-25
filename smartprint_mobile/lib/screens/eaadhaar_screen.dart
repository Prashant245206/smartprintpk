import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart' as sfpdf;
import 'package:uuid/uuid.dart';

import '../providers/app_state.dart';
import '../services/cv_engine.dart';
import '../services/photo_studio_service.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';
import '../widgets/printer_picker_sheet.dart';
import 'perspective_crop_screen.dart';
import 'print_settings_screen.dart';

/// e-Aadhaar Print Studio:
/// - Supports e-Aadhaar PDFs (including UIDAI password-protected) AND direct cutout Images
/// - Combined Shop Strip Mode (default): exact 6.7 × 2.23 in (170.18 × 56.64 mm)
///   keeping Front + dotted center fold line + Back together in one crisp strip
/// - Separate Front & Back Mode (85.6 × 54.0 mm each)
/// - Rasterizes PDF at 300 DPI / 295+ DPI source resolution with crisp border & max quality print
class EAadhaarScreen extends StatefulWidget {
  const EAadhaarScreen({super.key});

  @override
  State<EAadhaarScreen> createState() => _EAadhaarScreenState();
}

class _EAadhaarScreenState extends State<EAadhaarScreen> {
  final _uuid = const Uuid();
  final _scanner = ScannerService();
  final _studio = PhotoStudioService();
  final _picker = ImagePicker();

  bool _combinedStripMode = true; // Default: exact 6.7 × 2.23 in combined shop strip
  File? _renderedPageFile;
  File? _stripFile;
  File? _frontCrop;
  File? _backCrop;
  String? _sourceName;

  int _stripCopiesOnPage = 1; // 1, 2, or 3 strips on A4
  IdCardLayout _separateLayout = IdCardLayout.sideBySide;
  String _borderMode = 'black'; // black | grey | none
  double _borderThicknessPt = 1.0;
  int _renderDpi = 300; // 295 / 300 / 600 DPI
  bool _busy = false;
  String? _statusMsg;

  // Exact UIDAI A4 lower card cutout band
  static const _defaultStripQuad = DocumentQuad(
    tl: NormPoint(0.045, 0.615),
    tr: NormPoint(0.955, 0.615),
    br: NormPoint(0.955, 0.935),
    bl: NormPoint(0.045, 0.935),
    confidence: 0.92,
  );

  static const _defaultFrontQuad = DocumentQuad(
    tl: NormPoint(0.045, 0.615),
    tr: NormPoint(0.495, 0.615),
    br: NormPoint(0.495, 0.935),
    bl: NormPoint(0.045, 0.935),
    confidence: 0.9,
  );

  static const _defaultBackQuad = DocumentQuad(
    tl: NormPoint(0.505, 0.615),
    tr: NormPoint(0.955, 0.615),
    br: NormPoint(0.955, 0.935),
    bl: NormPoint(0.505, 0.935),
    confidence: 0.9,
  );

  Future<void> _openEAadhaarPdf() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.single.path == null) return;

    final file = File(res.files.single.path!);
    final rawBytes = await file.readAsBytes();
    Uint8List unlockedBytes = rawBytes;

    try {
      final doc = sfpdf.PdfDocument(inputBytes: rawBytes);
      doc.dispose();
    } catch (_) {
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
            SnackBar(content: Text('Incorrect PDF password ($e).')),
          );
        }
        return;
      }
    }

    setState(() {
      _busy = true;
      _sourceName = p.basename(file.path);
      _statusMsg = 'Rendering e-Aadhaar at 300 DPI locally...';
    });

    try {
      Uint8List? pagePng;
      await for (final raster in Printing.raster(unlockedBytes, pages: const [0], dpi: 300)) {
        pagePng = await raster.toPng();
        break;
      }
      if (pagePng == null) throw StateError('Unable to render page 1.');

      final tmpDir = await getTemporaryDirectory();
      final pageFile = File(p.join(tmpDir.path, 'eaadhaar_pg_${_uuid.v4().substring(0, 6)}.png'));
      await pageFile.writeAsBytes(pagePng);

      final stripAuto = await _scanner.warpAndSave(
        pageFile,
        _defaultStripQuad,
        maxDimension: 2400,
        forcedAspect: kEAadhaarStripAspect,
      );
      final frontAuto = await _scanner.warpAndSave(
        pageFile,
        _defaultFrontQuad,
        maxDimension: 2000,
        forcedAspect: kIdCardAspect,
      );
      final backAuto = await _scanner.warpAndSave(
        pageFile,
        _defaultBackQuad,
        maxDimension: 2000,
        forcedAspect: kIdCardAspect,
      );

      if (mounted) {
        setState(() {
          _renderedPageFile = pageFile;
          _stripFile = stripAuto;
          _frontCrop = frontAuto;
          _backCrop = backAuto;
          _statusMsg = 'Loaded $_sourceName — tap Crop if you want to refine borders.';
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('PDF error: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openStripImage() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 100);
    if (picked == null) return;
    setState(() {
      _busy = true;
      _statusMsg = 'Preparing e-Aadhaar image safely...';
    });
    try {
      final norm = await _studio.normalizeForStudio(File(picked.path), maxDimension: 2200);
      final cropped = mounted
          ? await Navigator.of(context).push<File>(
              MaterialPageRoute(
                builder: (_) => PerspectiveCropScreen(
                  imageFile: norm.file,
                  title: 'Crop 6.7×2.23 in Strip',
                  lockRectangle: true,
                  forcedAspect: _combinedStripMode ? kEAadhaarStripAspect : kIdCardAspect,
                ),
              ),
            )
          : null;
      if (mounted) {
        setState(() {
          _renderedPageFile = norm.file;
          _stripFile = cropped ?? norm.file;
          _combinedStripMode = true;
          _sourceName = p.basename(picked.path);
          _statusMsg = 'Strip loaded (${kEAadhaarStripWidthIn} × $kEAadhaarStripHeightIn in).';
        });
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
              'UIDAI e-Aadhaar password is usually 8 characters: First 4 letters of name in CAPITAL + Birth Year (e.g. RAVI1992).',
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

  Future<void> _cropStrip() async {
    final src = _renderedPageFile ?? _stripFile;
    if (src == null) return;
    final cropped = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PerspectiveCropScreen(
          imageFile: src,
          title: 'Crop 6.7 × 2.23 in Strip',
          lockRectangle: true,
          forcedAspect: kEAadhaarStripAspect,
          initialQuad: _renderedPageFile != null ? _defaultStripQuad : null,
        ),
      ),
    );
    if (cropped != null && mounted) {
      setState(() => _stripFile = cropped);
    }
  }

  Future<void> _cropSide(bool isFront) async {
    final page = _renderedPageFile;
    if (page == null) return;
    final cropped = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PerspectiveCropScreen(
          imageFile: page,
          title: isFront ? 'Crop Front (85.6×54mm)' : 'Crop Back (85.6×54mm)',
          preferCardAspect: true,
          lockRectangle: true,
          forcedAspect: kIdCardAspect,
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

  Future<File> _generateEAadhaarPdf() async {
    pw.BoxDecoration? boxDeco;
    if (_borderMode != 'none') {
      boxDeco = pw.BoxDecoration(
        border: pw.Border.all(
          color: _borderMode == 'black' ? PdfColors.black : PdfColors.grey600,
          width: _borderThicknessPt,
        ),
      );
    }

    final doc = pw.Document();
    if (_combinedStripMode) {
      final stripBytes = await _stripFile!.readAsBytes();
      final stripImg = pw.MemoryImage(stripBytes);
      const stripW = kEAadhaarStripWidthMm * PdfPageFormat.mm; // exact 6.7 in
      const stripH = kEAadhaarStripHeightMm * PdfPageFormat.mm; // exact 2.23 in

      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(10 * PdfPageFormat.mm),
          build: (_) => pw.Align(
            alignment: pw.Alignment.topCenter,
            child: pw.Padding(
              padding: const pw.EdgeInsets.only(top: 10),
              child: pw.Column(
                mainAxisSize: pw.MainAxisSize.min,
                children: List.generate(
                  _stripCopiesOnPage,
                  (i) => pw.Padding(
                    padding: pw.EdgeInsets.only(
                      bottom: i < _stripCopiesOnPage - 1 ? 10 * PdfPageFormat.mm : 0,
                    ),
                    child: pw.Container(
                      width: stripW,
                      height: stripH,
                      decoration: boxDeco,
                      child: pw.Image(stripImg, fit: pw.BoxFit.fill),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    } else {
      final fImg = pw.MemoryImage(await _frontCrop!.readAsBytes());
      final bImg = pw.MemoryImage(await _backCrop!.readAsBytes());
      const cardW = kIdCardWidthMm * PdfPageFormat.mm;
      const cardH = kIdCardHeightMm * PdfPageFormat.mm;
      const gapPt = 8.0 * PdfPageFormat.mm;

      pw.Widget cardBox(pw.MemoryImage im) => pw.Container(
            width: cardW,
            height: cardH,
            decoration: boxDeco,
            child: pw.Image(im, fit: pw.BoxFit.fill),
          );

      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(10 * PdfPageFormat.mm),
          build: (_) {
            switch (_separateLayout) {
              case IdCardLayout.stackedCenter:
                return pw.Align(
                  alignment: pw.Alignment.topCenter,
                  child: pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 10),
                    child: pw.Column(
                      mainAxisSize: pw.MainAxisSize.min,
                      children: [cardBox(fImg), pw.SizedBox(height: gapPt), cardBox(bImg)],
                    ),
                  ),
                );
              case IdCardLayout.stackedTop:
                return pw.Align(
                  alignment: pw.Alignment.topCenter,
                  child: pw.Padding(
                    padding: const pw.EdgeInsets.only(top: 10),
                    child: pw.Row(
                      mainAxisSize: pw.MainAxisSize.min,
                      children: [cardBox(fImg), pw.SizedBox(width: gapPt), cardBox(bImg)],
                    ),
                  ),
                );
              default:
                return pw.Center(
                  child: pw.Row(
                    mainAxisSize: pw.MainAxisSize.min,
                    children: [cardBox(fImg), pw.SizedBox(width: gapPt), cardBox(bImg)],
                  ),
                );
            }
          },
        ),
      );
    }

    final docsDir = await getApplicationDocumentsDirectory();
    final outDir = Directory(p.join(docsDir.path, 'smartprint_generated'));
    if (!await outDir.exists()) await outDir.create(recursive: true);
    final out = File(p.join(outDir.path, 'eaadhaar_hq_${_uuid.v4().substring(0, 6)}.pdf'));
    await out.writeAsBytes(await doc.save());
    return out;
  }

  Future<void> _buildAndPrint({bool directPrint = false}) async {
    if (_combinedStripMode && _stripFile == null) return;
    if (!_combinedStripMode && (_frontCrop == null || _backCrop == null)) return;

    setState(() {
      _busy = true;
      _statusMsg = 'Building exact physical print PDF ($_renderDpi DPI)...';
    });

    try {
      final out = await _generateEAadhaarPdf();
      if (!mounted) return;
      final state = context.read<AppState>();
      if (state.selectedPrinter != null) {
        final caps = state.selectedPrinter!.capabilities;
        final desiredDpi = _renderDpi >= 600 && caps.maxDpi >= 600
            ? 600
            : (_renderDpi <= 300 ? _renderDpi : 300);
        await state.updateSettings(state.currentSettings.copyWith(
          paperSize: 'A4',
          orientation: 'portrait',
          colorMode: caps.supportsColor ? 'color' : 'monochrome',
          quality: caps.qualityModes.contains('photo') ? 'photo' : 'high',
          renderDpi: desiredDpi,
          scaling: 'actual',
          marginMm: 0.0,
        ));
      }

      final docItem = await state.registerGeneratedPdf(
        out,
        _combinedStripMode ? 'eAadhaar_6.7x2.23in.pdf' : 'eAadhaar_Card_HQ.pdf',
        category: 'aadhaar',
      );
      if (!mounted) return;
      if (directPrint) {
        final job = await state.printDocument(docItem);
        if (job != null && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Sent to ${job.printerName}: ${job.displayStatus}')),
          );
        }
      } else {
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

  Future<void> _openA4PrintPreview() async {
    if (_combinedStripMode && _stripFile == null) return;
    if (!_combinedStripMode && (_frontCrop == null || _backCrop == null)) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final borderColor = _borderMode == 'black' ? Colors.black : Colors.grey.shade600;
        final state = ctx.watch<AppState>();
        return Dialog(
          insetPadding: const EdgeInsets.all(14),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'e-Aadhaar A4 Print Preview',
                            style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                          ),
                          Text(
                            _combinedStripMode
                                ? '$_stripCopiesOnPage × Strip (6.7×2.23 in) • $_renderDpi DPI • ${state.selectedPrinter?.name ?? "No printer"}'
                                : 'A4 Front & Back • $_renderDpi DPI • ${state.selectedPrinter?.name ?? "No printer"}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(ctx).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Flexible(
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0E1525),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: InteractiveViewer(
                      minScale: 0.8,
                      maxScale: 4.5,
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: 210.0 / 297.0,
                          child: LayoutBuilder(
                            builder: (_, box) {
                              final mm = box.maxWidth / 210.0;
                              Widget stripBox(File imgFile, double wMm, double hMm) => Container(
                                    width: wMm * mm,
                                    height: hMm * mm,
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      border: _borderMode == 'none'
                                          ? null
                                          : Border.all(
                                              color: borderColor,
                                              width: (_borderThicknessPt * 0.5 * mm).clamp(0.6, 4.0),
                                            ),
                                    ),
                                    child: Image.file(imgFile, fit: BoxFit.fill),
                                  );

                              return Container(
                                color: Colors.white,
                                padding: EdgeInsets.all(10 * mm),
                                child: _combinedStripMode
                                    ? Align(
                                        alignment: Alignment.topCenter,
                                        child: Padding(
                                          padding: EdgeInsets.only(top: 3.5 * mm),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: List.generate(
                                              _stripCopiesOnPage,
                                              (i) => Padding(
                                                padding: EdgeInsets.only(
                                                  bottom: i < _stripCopiesOnPage - 1 ? 10 * mm : 0,
                                                ),
                                                child: stripBox(
                                                  _stripFile!,
                                                  kEAadhaarStripWidthMm,
                                                  kEAadhaarStripHeightMm,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      )
                                    : _separateLayout == IdCardLayout.stackedCenter
                                        ? Align(
                                            alignment: Alignment.topCenter,
                                            child: Padding(
                                              padding: EdgeInsets.only(top: 3.5 * mm),
                                              child: Column(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  stripBox(_frontCrop!, kIdCardWidthMm, kIdCardHeightMm),
                                                  SizedBox(height: 8 * mm),
                                                  stripBox(_backCrop!, kIdCardWidthMm, kIdCardHeightMm),
                                                ],
                                              ),
                                            ),
                                          )
                                        : Align(
                                            alignment: _separateLayout == IdCardLayout.stackedTop
                                                ? Alignment.topCenter
                                                : Alignment.center,
                                            child: Padding(
                                              padding: EdgeInsets.only(
                                                top: _separateLayout == IdCardLayout.stackedTop ? 3.5 * mm : 0,
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  stripBox(_frontCrop!, kIdCardWidthMm, kIdCardHeightMm),
                                                  SizedBox(width: 8 * mm),
                                                  stripBox(_backCrop!, kIdCardWidthMm, kIdCardHeightMm),
                                                ],
                                              ),
                                            ),
                                          ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _buildAndPrint(directPrint: false);
                        },
                        icon: const Icon(Icons.tune_rounded, size: 17),
                        label: const Text('Settings'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _buildAndPrint(directPrint: true);
                        },
                        icon: const Icon(Icons.print_rounded, size: 18),
                        label: const Text('Print Now', style: TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasReadyOutput =
        _combinedStripMode ? _stripFile != null : (_frontCrop != null && _backCrop != null);

    final appState = context.watch<AppState>();

    return Scaffold(
      appBar: AppBar(
        title: const Text('e-Aadhaar Print (6.7 × 2.23 in)'),
        actions: [
          IconButton(
            tooltip: 'Switch Printer',
            icon: const Icon(Icons.print_rounded),
            onPressed: () => showPrinterPickerSheet(context, appState),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 30),
          children: [
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 15)),
                    onPressed: _busy ? null : _openEAadhaarPdf,
                    icon: const Icon(Icons.picture_as_pdf_rounded, size: 19),
                    label: const Text('Open PDF'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 15)),
                    onPressed: _busy ? null : _openStripImage,
                    icon: const Icon(Icons.image_rounded, size: 19),
                    label: const Text('Open Image'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),

            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, label: Text('Combined Strip (6.7×2.23")')),
                ButtonSegment(value: false, label: Text('Separate Cards')),
              ],
              selected: {_combinedStripMode},
              onSelectionChanged: (s) => setState(() => _combinedStripMode = s.first),
            ),

            if (_busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
            ],
            if (_statusMsg != null) ...[
              const SizedBox(height: 8),
              Text(_statusMsg!, style: theme.textTheme.bodySmall, textAlign: TextAlign.center),
            ],

            if (hasReadyOutput) ...[
              const SizedBox(height: 16),
              if (_combinedStripMode && _stripFile != null) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('Combined Strip (6.7 × 2.23 in)',
                                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                            FilledButton.tonalIcon(
                              onPressed: _busy ? null : _cropStrip,
                              icon: const Icon(Icons.crop_free_rounded, size: 17),
                              label: const Text('Crop'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        AspectRatio(
                          aspectRatio: kEAadhaarStripAspect,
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
                            child: Image.file(_stripFile!, fit: BoxFit.fill),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ] else if (_frontCrop != null && _backCrop != null) ...[
                _cropPreviewTile(true, _frontCrop!),
                const SizedBox(height: 10),
                _cropPreviewTile(false, _backCrop!),
              ],

              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Border & Print Quality',
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                      const SizedBox(height: 8),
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
                            const Text('Border Thickness', style: TextStyle(fontSize: 12.5)),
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
                      if (_combinedStripMode) ...[
                        const Text('Strips on A4 Page',
                            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                        const SizedBox(height: 6),
                        SegmentedButton<int>(
                          segments: const [
                            ButtonSegment(value: 1, label: Text('1 Strip')),
                            ButtonSegment(value: 2, label: Text('2 Strips')),
                            ButtonSegment(value: 3, label: Text('3 Strips')),
                          ],
                          selected: {_stripCopiesOnPage},
                          onSelectionChanged: (s) => setState(() => _stripCopiesOnPage = s.first),
                        ),
                      ] else ...[
                        Wrap(
                          spacing: 8,
                          children: [
                            IdCardLayout.sideBySide,
                            IdCardLayout.stackedCenter,
                            IdCardLayout.stackedTop,
                          ]
                              .map((l) => ChoiceChip(
                                    label: Text(l.label),
                                    selected: _separateLayout == l,
                                    onSelected: (_) => setState(() => _separateLayout = l),
                                  ))
                              .toList(),
                        ),
                      ],
                      const SizedBox(height: 12),
                      const Text('Print Resolution',
                          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                      const SizedBox(height: 6),
                      SegmentedButton<int>(
                        segments: const [
                          ButtonSegment(value: 295, label: Text('295 DPI')),
                          ButtonSegment(value: 300, label: Text('300 DPI')),
                          ButtonSegment(value: 600, label: Text('600 Max')),
                        ],
                        selected: {_renderDpi},
                        onSelectionChanged: (s) => setState(() => _renderDpi = s.first),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.print_rounded, color: AppTheme.primary),
                  title: Text(
                    appState.selectedPrinter?.name ?? 'No printer selected',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                  ),
                  subtitle: Text(
                    appState.printerConnected ? 'Ready • Tap to change printer' : 'Tap to select printer',
                    style: const TextStyle(fontSize: 12),
                  ),
                  trailing: const Text('Switch', style: TextStyle(color: AppTheme.primary, fontWeight: FontWeight.w700)),
                  onTap: () => showPrinterPickerSheet(context, appState),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 15)),
                      onPressed: _busy ? null : _openA4PrintPreview,
                      icon: const Icon(Icons.preview_rounded, size: 19),
                      label: const Text('Preview A4'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 15)),
                      onPressed: _busy ? null : () => _buildAndPrint(directPrint: false),
                      icon: const Icon(Icons.print_rounded),
                      label: Text(
                        _combinedStripMode ? 'Print 6.7 × 2.23 in' : 'Print e-Aadhaar',
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                      ),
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
