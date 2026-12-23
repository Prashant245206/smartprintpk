import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/ai_photo_service.dart';
import '../services/image_tools_service.dart';
import '../services/photo_studio_service.dart';
import '../services/storage_service.dart';
import '../theme/app_theme.dart';
import 'perspective_crop_screen.dart';
import 'photo_sheet_preview_screen.dart';
import 'smart_camera_screen.dart';

/// Fast, crash-proof Passport & ID Photo Studio:
/// - Camera or Gallery import (safe Isolate downscaling prevents OOM on high-MP cameras)
/// - AI Background Removal & Studio Enhancement (Gemini / OpenAI GPT using one-time Settings key)
/// - Precision 1.2x1.5in / 35x45mm / 2x2in / Custom crop with finger pan + magnifier crop screen
/// - Auto Enhance + manual controls + Borders
/// - 6 / 12+ copies on 4x6, 5x7, A4, A5 at 300/600 DPI High-Gloss Quality
class PhotoStudioScreen extends StatefulWidget {
  const PhotoStudioScreen({super.key});

  @override
  State<PhotoStudioScreen> createState() => _PhotoStudioScreenState();
}

class _PhotoStudioScreenState extends State<PhotoStudioScreen> {
  final _picker = ImagePicker();
  final _studio = PhotoStudioService();
  final _aiService = AiPhotoService();
  final _storage = StorageService();
  final _imgTools = ImageToolsService();
  final _customPhotoW = TextEditingController(text: '30.5');
  final _customPhotoH = TextEditingController(text: '38.1');
  final _customPaperW = TextEditingController(text: '101.6');
  final _customPaperH = TextEditingController(text: '152.4');
  final _customCopiesCtrl = TextEditingController(text: '6');

  File? _sourceFile;
  bool _hasAlphaCutout = false;
  Uint8List? _renderedPreview;
  Uint8List? _originalThumb;
  Timer? _debounceRender;

  final PhotoEditHistory _history = PhotoEditHistory();
  PhotoEditParams get _params => _history.current;

  int _toolTab = 0; // 0=Crop & Size, 1=Enhance, 2=Border, 3=Copies
  bool _showOriginal = false;
  bool _showGuides = true;
  bool _busy = false;
  String? _busyText;

  String _selectedPhotoPresetId = '1.2x1.5in';
  String _selectedPaperId = '4x6';
  PhotoFinishOption _finish = PhotoFinishOption.highGloss;
  int _copies = 6;
  double _sheetMarginMm = 2.5;
  double _sheetSpacingMm = 2.0;
  bool _showCutGuides = true;
  int _renderDpi = 600;
  bool _autoSheetOrient = true;
  bool _sheetLandscape = false;
  bool _alignTop = true;

  static const _quickCopyOptions = [6, 12, 2, 4, 8, 10, 16, 20];

  @override
  void dispose() {
    _debounceRender?.cancel();
    _customPhotoW.dispose();
    _customPhotoH.dispose();
    _customPaperW.dispose();
    _customPaperH.dispose();
    _customCopiesCtrl.dispose();
    super.dispose();
  }

  (double w, double h, String label) _activePhotoSizeMm() {
    if (_selectedPhotoPresetId == 'custom') {
      final w = (double.tryParse(_customPhotoW.text.trim()) ?? 30.48).clamp(15.0, 180.0);
      final h = (double.tryParse(_customPhotoH.text.trim()) ?? 38.1).clamp(15.0, 240.0);
      return (w, h, '${w.toStringAsFixed(0)} × ${h.toStringAsFixed(0)} mm');
    }
    final preset = PassportPhotoPreset.defaults.firstWhere(
      (p) => p.id == _selectedPhotoPresetId,
      orElse: () => PassportPhotoPreset.defaults.first,
    );
    return (preset.widthMm, preset.heightMm, preset.label);
  }

  (double w, double h, String label) _activePaperSizeMm() {
    if (_selectedPaperId == 'custom') {
      final w = (double.tryParse(_customPaperW.text.trim()) ?? 101.6).clamp(70.0, 420.0);
      final h = (double.tryParse(_customPaperH.text.trim()) ?? 152.4).clamp(70.0, 594.0);
      return (w, h, '${w.toStringAsFixed(0)}×${h.toStringAsFixed(0)}mm');
    }
    final preset = StudioPaperPreset.defaults.firstWhere(
      (p) => p.id == _selectedPaperId,
      orElse: () => StudioPaperPreset.defaults.first,
    );
    return (preset.widthMm, preset.heightMm, preset.label);
  }

  Future<void> _importFromGallery() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 96);
    if (picked != null) await _loadPhoto(File(picked.path));
  }

  Future<void> _importFromCamera() async {
    final res = await Navigator.of(context).push<List<File>>(
      MaterialPageRoute(
        builder: (_) => const SmartCameraScreen(
          singleShot: true,
          overlayLabel: 'Center face & shoulders inside frame',
        ),
      ),
    );
    if (res != null && res.isNotEmpty) await _loadPhoto(res.first);
  }

  Future<void> _importFromFiles() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png'],
    );
    if (res != null && res.files.single.path != null) {
      await _loadPhoto(File(res.files.single.path!));
    }
  }

  Future<void> _loadPhoto(File rawFile, {bool keepStyle = false}) async {
    setState(() {
      _busy = true;
      _busyText = 'Optimizing photo safely...';
    });
    try {
      // Safe off-thread normalization (prevents OOM crashes & keeps PNG transparency from remove.bg)
      final norm = await _studio.normalizeForStudio(rawFile, maxDimension: 1600);
      final normBytes = await norm.file.readAsBytes();
      _sourceFile = norm.file;
      _hasAlphaCutout = norm.hasAlpha;
      _originalThumb = normBytes;
      final prevStyle = _params;
      _history.reset();
      if (keepStyle) {
        _history.current = prevStyle.copyWith(
          cropX: 0.0,
          cropY: 0.0,
          cropW: 1.0,
          cropH: 1.0,
        );
      }

      // Keep full uncropped framing matching target aspect (no surprise crop on upload!)
      final srcAspect = norm.width / math.max(1.0, norm.height.toDouble());
      final (pw, ph, _) = _activePhotoSizeMm();
      final targetAspect = pw / math.max(0.1, ph);
      double w = 1.0, h = 1.0;
      if (srcAspect > targetAspect) {
        w = (targetAspect / srcAspect).clamp(0.2, 1.0);
      } else {
        h = (srcAspect / targetAspect).clamp(0.2, 1.0);
      }
      _history.current = _params.copyWith(
        cropX: (1.0 - w) * 0.5,
        cropY: (1.0 - h) * 0.5,
        cropW: w,
        cropH: h,
      );
      await _refreshPreview();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Unable to load photo: $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  Future<void> _rotateSource() async {
    final f = _sourceFile;
    if (f == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Rotating photo...';
    });
    try {
      final rot = await _imgTools.rotateImage(f, 90);
      _sourceFile = rot;
      _originalThumb = await rot.readAsBytes();
      await _refreshPreview();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  Future<void> _openPrecisionCrop() async {
    final f = _sourceFile;
    if (f == null) return;
    final (pw, ph, label) = _activePhotoSizeMm();
    final cropped = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PerspectiveCropScreen(
          imageFile: f,
          title: 'Crop $label',
          lockRectangle: true,
          forcedAspect: pw / math.max(0.1, ph),
          showPassportGuides: true,
        ),
      ),
    );
    if (cropped != null && mounted) {
      await _loadPhoto(cropped, keepStyle: true);
    }
  }

  Future<void> _refreshPreview() async {
    final f = _sourceFile;
    if (f == null) return;
    final (pw, ph, _) = _activePhotoSizeMm();
    final aspect = pw / math.max(0.1, ph);
    const prevW = 420;
    final prevH = (prevW / aspect).round().clamp(200, 680);
    final bytes = await _studio.renderPhotoBytes(
      inputFile: f,
      params: _params,
      outputWidthPx: prevW,
      outputHeightPx: prevH,
      jpegQuality: 86,
    );
    if (mounted) setState(() => _renderedPreview = bytes);
  }

  void _commitParams(PhotoEditParams next, {bool render = true, bool debounce = false}) {
    _history.push(next);
    setState(() {});
    if (!render) return;
    if (debounce) {
      _debounceRender?.cancel();
      _debounceRender = Timer(const Duration(milliseconds: 110), _refreshPreview);
    } else {
      _refreshPreview();
    }
  }

  Future<void> _runAutoEnhance() async {
    final f = _sourceFile;
    if (f == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Optimizing lighting & white balance...';
    });
    try {
      final next = await _studio.computeAutoEnhance(f, _params);
      _commitParams(next);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  /// Uses saved one-time API key from Settings (remove.bg / Gemini / OpenAI) for instant BG removal.
  Future<void> _runSavedAiOrSheet({bool forceSheet = false}) async {
    final f = _sourceFile;
    if (f == null) return;

    if (!forceSheet) {
      final savedProvId = await _storage.loadAiProvider();
      final preferred = AiProviderMeta.fromId(savedProvId);
      final order = <AiProvider>[
        preferred,
        AiProvider.removebg,
        AiProvider.gemini,
        AiProvider.openai,
      ];
      for (final p in order) {
        final key = (await _storage.loadAiApiKey(p.id))?.trim() ?? '';
        if (key.isNotEmpty) {
          await _executeAiEdit(f, p, key, 'pure solid white', '');
          return;
        }
      }
    }
    await _openAiStudioSheet();
  }

  Future<void> _executeAiEdit(
    File f,
    AiProvider provider,
    String apiKey,
    String bgName,
    String extraInstruction,
  ) async {
    setState(() {
      _busy = true;
      _busyText = provider == AiProvider.removebg
          ? 'Removing background via remove.bg...'
          : 'AI Passport Processing (${provider.label})...';
    });
    try {
      final resultFile = await _aiService.editPassportPhoto(
        inputFile: f,
        provider: provider,
        apiKey: apiKey,
        backgroundName: bgName,
        extraInstruction: extraInstruction,
      );
      await _loadPhoto(resultFile, keepStyle: true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Background updated via ${provider.label}!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  Future<void> _openAiStudioSheet() async {
    final f = _sourceFile;
    if (f == null) return;

    final savedProviderId = await _storage.loadAiProvider();
    AiProvider provider = AiProviderMeta.fromId(savedProviderId);
    final removeBgKey = await _storage.loadAiApiKey(AiProvider.removebg.id) ?? '';
    final geminiKey = await _storage.loadAiApiKey(AiProvider.gemini.id) ?? '';
    final openaiKey = await _storage.loadAiApiKey(AiProvider.openai.id) ?? '';
    String keyFor(AiProvider p) {
      switch (p) {
        case AiProvider.removebg:
          return removeBgKey;
        case AiProvider.gemini:
          return geminiKey;
        case AiProvider.openai:
          return openaiKey;
      }
    }

    final keyCtrl = TextEditingController(text: keyFor(provider));
    final promptCtrl = TextEditingController();
    String bgName = 'pure solid white';

    if (!mounted) return;
    final run = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
          padding: EdgeInsets.fromLTRB(20, 4, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Background Removal & AI Studio', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(
                  'Use remove.bg for 100% real-face cutout (recommended for shops) or Gemini / OpenAI GPT.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<AiProvider>(
                    segments: const [
                      ButtonSegment(value: AiProvider.removebg, label: Text('remove.bg')),
                      ButtonSegment(value: AiProvider.gemini, label: Text('Gemini')),
                      ButtonSegment(value: AiProvider.openai, label: Text('OpenAI')),
                    ],
                    selected: {provider},
                    onSelectionChanged: (s) {
                      setSheetState(() {
                        provider = s.first;
                        keyCtrl.text = keyFor(provider);
                      });
                    },
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: keyCtrl,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: '${provider.label} API Key',
                    hintText: provider.keyHint,
                    prefixIcon: const Icon(Icons.key_rounded),
                  ),
                ),
                const SizedBox(height: 12),
                if (provider != AiProvider.removebg) ...[
                  const Text('Background Color', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    children: const [
                      ('White', 'pure solid white'),
                      ('Light Blue', 'clean light blue'),
                      ('Royal Blue', 'studio royal blue'),
                      ('Light Grey', 'soft light grey'),
                    ]
                        .map((e) => ChoiceChip(
                              label: Text(e.$1, style: const TextStyle(fontSize: 12)),
                              selected: bgName == e.$2,
                              onSelected: (_) => setSheetState(() => bgName = e.$2),
                            ))
                        .toList(),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: promptCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Optional extra request',
                      hintText: 'e.g. Dark formal blazer & white shirt',
                    ),
                  ),
                ] else
                  Text(
                    'Tip: remove.bg returns a transparent PNG cutout so you can switch White / Blue / Grey / Red backgrounds instantly without extra credits.',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () async {
                      await _storage.saveAiProvider(provider.id);
                      await _storage.saveAiApiKey(provider.id, keyCtrl.text);
                      if (ctx.mounted) Navigator.pop(ctx, true);
                    },
                    icon: const Icon(Icons.auto_awesome),
                    label: Text(
                      provider == AiProvider.removebg
                          ? 'Remove Background (remove.bg)'
                          : 'Run AI (${provider.label})',
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    if (run != true || !mounted) return;
    final apiKey = keyCtrl.text.trim();
    if (apiKey.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save your ${provider.label} API key in Settings first.')),
      );
      return;
    }
    await _executeAiEdit(f, provider, apiKey, bgName, promptCtrl.text.trim());
  }

  Future<void> _openSinglePhotoPreview() async {
    final f = _sourceFile;
    if (f == null) return;
    final (photoW, photoH, photoLabel) = _activePhotoSizeMm();
    if (_renderedPreview == null) {
      await _refreshPreview();
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Photo Print Preview',
                        style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                      ),
                      Text(
                        '${photoW.toStringAsFixed(1)}×${photoH.toStringAsFixed(1)} mm ($photoLabel) • $_renderDpi DPI',
                        style: Theme.of(ctx).textTheme.bodySmall,
                      ),
                    ],
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E1525),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: InteractiveViewer(
                    minScale: 0.8,
                    maxScale: 4.0,
                    child: Center(
                      child: AspectRatio(
                        aspectRatio: photoW / math.max(0.1, photoH),
                        child: Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            border: _params.borderStyle != PhotoBorderStyle.none &&
                                    _params.borderThicknessMm > 0
                                ? Border.all(
                                    color: Color(_params.effectiveBorderColorArgb),
                                    width: (_params.borderThicknessMm * 3.0).clamp(1.0, 10.0),
                                  )
                                : null,
                            boxShadow: [
                              BoxShadow(color: Colors.black.withOpacity(0.5), blurRadius: 16),
                            ],
                          ),
                          child: _renderedPreview != null
                              ? Image.memory(_renderedPreview!, fit: BoxFit.fill)
                              : Image.file(f, fit: BoxFit.cover),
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
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Back to Edit'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _openSheetPreview();
                      },
                      icon: const Icon(Icons.grid_view_rounded, size: 18),
                      label: Text('Sheet ($_copies×)'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openSheetPreview() async {
    final f = _sourceFile;
    if (f == null) return;
    final (photoW, photoH, _) = _activePhotoSizeMm();
    final (paperW, paperH, paperLabel) = _activePaperSizeMm();
    final plan = PhotoStudioService.computeSheetLayout(
      paperWidthMm: paperW,
      paperHeightMm: paperH,
      photoWidthMm: photoW,
      photoHeightMm: photoH,
      copies: _copies,
      marginMm: _sheetMarginMm,
      spacingMm: _sheetSpacingMm,
      autoOrientation: _autoSheetOrient,
      preferLandscape: _sheetLandscape,
      alignTop: _alignTop,
    );
    if (!plan.fitsOnPaper) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Photo size is larger than selected paper margins.')),
      );
      return;
    }

    setState(() {
      _busy = true;
      _busyText = 'Generating sheet preview...';
    });
    try {
      final aspect = photoW / math.max(0.1, photoH);
      final bytes = await _studio.renderPhotoBytes(
        inputFile: f,
        params: _params,
        outputWidthPx: 440,
        outputHeightPx: (440 / aspect).round().clamp(180, 680),
        jpegQuality: 92,
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PhotoSheetPreviewScreen(
            inputFile: f,
            params: _params,
            plan: plan,
            previewPhotoBytes: bytes,
            finish: _finish,
            showCutGuides: _showCutGuides,
            dpi: _renderDpi,
            paperLabel: paperLabel,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  void _pickBorderColor() {
    const palette = [
      0xFFFFFFFF, 0xFF000000, 0xFFDBEAFE, 0xFF93C5FD,
      0xFF1E4F9C, 0xFFE5E7EB, 0xFF6B7280, 0xFFDC2626,
    ];
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Border Color'),
        content: Wrap(
          spacing: 10,
          runSpacing: 10,
          children: palette
              .map((argb) => InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () {
                      Navigator.pop(context);
                      _commitParams(
                        _params.copyWith(borderStyle: PhotoBorderStyle.custom, borderColorArgb: argb),
                        render: false,
                      );
                    },
                    child: Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: Color(argb),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.grey.shade400),
                      ),
                    ),
                  ))
              .toList(),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final (photoW, photoH, photoLabel) = _activePhotoSizeMm();
    final (paperW, paperH, paperLabel) = _activePaperSizeMm();
    final plan = PhotoStudioService.computeSheetLayout(
      paperWidthMm: paperW,
      paperHeightMm: paperH,
      photoWidthMm: photoW,
      photoHeightMm: photoH,
      copies: _copies,
      marginMm: _sheetMarginMm,
      spacingMm: _sheetSpacingMm,
      autoOrientation: _autoSheetOrient,
      preferLandscape: _sheetLandscape,
      alignTop: _alignTop,
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Photo Studio'),
        actions: [
          if (_sourceFile != null) ...[
            IconButton(
              tooltip: 'Undo',
              icon: const Icon(Icons.undo_rounded),
              onPressed: _history.canUndo
                  ? () {
                      _history.undo();
                      setState(() {});
                      _refreshPreview();
                    }
                  : null,
            ),
            IconButton(
              tooltip: 'Redo',
              icon: const Icon(Icons.redo_rounded),
              onPressed: _history.canRedo
                  ? () {
                      _history.redo();
                      setState(() {});
                      _refreshPreview();
                    }
                  : null,
            ),
            IconButton(
              tooltip: _showOriginal ? 'Show Edited' : 'Compare Original',
              icon: Icon(_showOriginal ? Icons.auto_awesome : Icons.compare_rounded),
              onPressed: () => setState(() => _showOriginal = !_showOriginal),
            ),
            IconButton(
              tooltip: 'Reset edits',
              icon: const Icon(Icons.restart_alt_rounded),
              onPressed: () {
                _history.reset();
                setState(() {});
                _refreshPreview();
              },
            ),
          ],
        ],
      ),
      body: SafeArea(
        top: false,
        child: _sourceFile == null
            ? _buildUploadLanding(context)
            : Column(
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (_busy && _busyText != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(_busyText!, style: Theme.of(context).textTheme.bodySmall),
                    ),

                  // Preview Canvas (drag inside box to adjust crop framing!)
                  SizedBox(
                    height: math.min(235.0, MediaQuery.sizeOf(context).height * 0.28),
                    width: double.infinity,
                    child: Container(
                      color: const Color(0xFF0A0F1E),
                      padding: const EdgeInsets.all(10),
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: photoW / math.max(0.1, photoH),
                          child: GestureDetector(
                            onLongPressStart: (_) => setState(() => _showOriginal = true),
                            onLongPressEnd: (_) => setState(() => _showOriginal = false),
                            onPanUpdate: (d) {
                              final maxX = math.max(0.0, 1.0 - _params.cropW);
                              final maxY = math.max(0.0, 1.0 - _params.cropH);
                              if (maxX <= 0.001 && maxY <= 0.001) return;
                              final nx = (_params.cropX - d.delta.dx * 0.0025).clamp(0.0, maxX).toDouble();
                              final ny = (_params.cropY - d.delta.dy * 0.0025).clamp(0.0, maxY).toDouble();
                              _history.current = _params.copyWith(cropX: nx, cropY: ny);
                              setState(() {});
                            },
                            onPanEnd: (_) => _refreshPreview(),
                            child: Container(
                              decoration: BoxDecoration(
                                color: Colors.white,
                                border: _params.borderStyle != PhotoBorderStyle.none &&
                                        _params.borderThicknessMm > 0
                                    ? Border.all(
                                        color: Color(_params.effectiveBorderColorArgb),
                                        width: (_params.borderThicknessMm * 2.8).clamp(1.0, 10.0),
                                      )
                                    : null,
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacity(0.45),
                                    blurRadius: 16,
                                    offset: const Offset(0, 6),
                                  ),
                                ],
                              ),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  if (_showOriginal && _originalThumb != null)
                                    Image.memory(_originalThumb!, fit: BoxFit.cover)
                                  else if (_renderedPreview != null)
                                    Image.memory(_renderedPreview!, fit: BoxFit.fill)
                                  else
                                    Image.file(_sourceFile!, fit: BoxFit.cover),
                                  if (_showGuides && _toolTab == 0)
                                    CustomPaint(painter: _PassportGuidePainter()),
                                  Positioned(
                                    bottom: 6,
                                    left: 6,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: Colors.black54,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Text(
                                        _showOriginal ? 'ORIGINAL' : photoLabel,
                                        style: const TextStyle(
                                            color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // AI Studio + Precision Crop Quick Row
                  Container(
                    color: Theme.of(context).cardTheme.color,
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              backgroundColor: const Color(0xFF6D28D9),
                              foregroundColor: Colors.white,
                            ),
                            onPressed: _busy ? null : () => _runSavedAiOrSheet(),
                            icon: const Icon(Icons.auto_awesome, size: 16),
                            label: const Text('Remove BG (White)',
                                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton.filledTonal(
                          tooltip: 'Switch provider (remove.bg / Gemini / OpenAI)',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.tune_rounded, size: 18),
                          onPressed: _busy ? null : () => _runSavedAiOrSheet(forceSheet: true),
                        ),
                        const SizedBox(width: 6),
                        FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
                          onPressed: _busy ? null : _openPrecisionCrop,
                          icon: const Icon(Icons.crop_free_rounded, size: 16),
                          label: Text('Crop $photoLabel', style: const TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                  ),

                  // Quick Replace / Rotate / Auto Fix strip
                  Container(
                    color: Theme.of(context).cardTheme.color,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        TextButton.icon(
                          onPressed: _importFromGallery,
                          icon: const Icon(Icons.photo_library_outlined, size: 16),
                          label: const Text('Replace', style: TextStyle(fontSize: 12)),
                        ),
                        TextButton.icon(
                          onPressed: _rotateSource,
                          icon: const Icon(Icons.rotate_right_rounded, size: 16),
                          label: const Text('Rotate', style: TextStyle(fontSize: 12)),
                        ),
                        TextButton.icon(
                          onPressed: _runAutoEnhance,
                          icon: const Icon(Icons.auto_fix_high_rounded, size: 16),
                          label: const Text('Auto Fix', style: TextStyle(fontSize: 12)),
                        ),
                      ],
                    ),
                  ),

                  // Tool Tabs
                  Container(
                    decoration: BoxDecoration(
                      color: Theme.of(context).cardTheme.color,
                      border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      child: Row(
                        children: [
                          _tabChip(0, Icons.crop_rounded, 'Size & Crop'),
                          _tabChip(1, Icons.tune_rounded, 'Enhance'),
                          _tabChip(2, Icons.border_outer_rounded, 'Border & BG'),
                          _tabChip(3, Icons.grid_view_rounded, 'Copies & Print'),
                        ],
                      ),
                    ),
                  ),

                  // Active Controls
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                      children: [
                        if (_toolTab == 0) _buildCropControls(),
                        if (_toolTab == 1) _buildEnhanceControls(),
                        if (_toolTab == 2) _buildBorderControls(),
                        if (_toolTab == 3) _buildCopiesControls(plan, paperLabel),
                      ],
                    ),
                  ),

                  // Bottom CTA
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                    decoration: BoxDecoration(
                      color: Theme.of(context).cardTheme.color,
                      border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _busy ? null : _openSinglePhotoPreview,
                            icon: const Icon(Icons.zoom_in_rounded, size: 18),
                            label: const Text('Preview Photo'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 2,
                          child: FilledButton.icon(
                            onPressed: _busy ? null : _openSheetPreview,
                            icon: const Icon(Icons.grid_view_rounded, size: 18),
                            label: Text(
                              'Sheet ($_copies × $photoLabel)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildUploadLanding(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            gradient: AppTheme.studioGradient,
            borderRadius: BorderRadius.circular(22),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.portrait_rounded, size: 40, color: Colors.white),
              SizedBox(height: 12),
              Text(
                'Passport & ID Photo Studio',
                style: TextStyle(color: Colors.white, fontSize: 21, fontWeight: FontWeight.w800),
              ),
              SizedBox(height: 6),
              Text(
                'Shop-grade studio: crop 1.2×1.5 in, remove background via remove.bg / Gemini / OpenAI, add thin black border, preview, and print 6 or 12+ copies at 300/600 DPI.',
                style: TextStyle(color: Colors.white70, fontSize: 13, height: 1.4),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 18)),
                onPressed: _importFromCamera,
                icon: const Icon(Icons.camera_alt_rounded, size: 22),
                label: const Text('Camera', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.tonalIcon(
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 18)),
                onPressed: _importFromGallery,
                icon: const Icon(Icons.photo_library_rounded, size: 22),
                label: const Text('Gallery', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Center(
          child: TextButton.icon(
            onPressed: _importFromFiles,
            icon: const Icon(Icons.folder_open_rounded, size: 16),
            label: const Text('Pick from File Manager', style: TextStyle(fontSize: 12.5)),
          ),
        ),
        const SizedBox(height: 18),
        const Text('Standard Size Presets', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: PassportPhotoPreset.defaults
              .map((p) => Chip(label: Text('${p.label} • ${p.note}', style: const TextStyle(fontSize: 11.5))))
              .toList(),
        ),
      ],
    );
  }

  Widget _tabChip(int idx, IconData icon, String label) {
    final active = _toolTab == idx;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        avatar: Icon(icon, size: 16),
        label: Text(label, style: const TextStyle(fontSize: 12)),
        selected: active,
        onSelected: (_) => setState(() => _toolTab = idx),
      ),
    );
  }

  Widget _buildCropControls() {
    final zoomVal = (1.0 / _params.cropW).clamp(1.0, 3.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ...PassportPhotoPreset.defaults.map((preset) => ChoiceChip(
                  label: Text(preset.label, style: const TextStyle(fontSize: 12)),
                  selected: _selectedPhotoPresetId == preset.id,
                  onSelected: (_) {
                    setState(() => _selectedPhotoPresetId = preset.id);
                    _adjustCropAspect(preset.aspect);
                  },
                )),
            ChoiceChip(
              label: const Text('Custom', style: TextStyle(fontSize: 12)),
              selected: _selectedPhotoPresetId == 'custom',
              onSelected: (_) {
                setState(() => _selectedPhotoPresetId = 'custom');
                final (w, h, _) = _activePhotoSizeMm();
                _adjustCropAspect(w / h);
              },
            ),
          ],
        ),
        if (_selectedPhotoPresetId == 'custom') ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _customPhotoW,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Width (mm)'),
                  onChanged: (_) {
                    final (w, h, _) = _activePhotoSizeMm();
                    _adjustCropAspect(w / h);
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _customPhotoH,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Height (mm)'),
                  onChanged: (_) {
                    final (w, h, _) = _activePhotoSizeMm();
                    _adjustCropAspect(w / h);
                  },
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        _slider('Zoom', zoomVal, 1.0, 3.0, (z) => _setCropZoom(z), '${zoomVal.toStringAsFixed(2)}×',
            debounce: true),
        _slider('Horizontal Pan', _params.cropX, 0.0, math.max(0.0, 1.0 - _params.cropW),
            (x) => _commitParams(_params.copyWith(cropX: x), debounce: true), '${(_params.cropX * 100).round()}%'),
        _slider('Vertical Pan', _params.cropY, 0.0, math.max(0.0, 1.0 - _params.cropH),
            (y) => _commitParams(_params.copyWith(cropY: y), debounce: true), '${(_params.cropY * 100).round()}%'),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Show eye-line & oval alignment guides'),
          value: _showGuides,
          onChanged: (v) => setState(() => _showGuides = v),
        ),
      ],
    );
  }

  void _adjustCropAspect(double targetAspect) {
    final cx = _params.cropX + _params.cropW * 0.5;
    final cy = _params.cropY + _params.cropH * 0.5;
    double newH = _params.cropH;
    double newW = newH * targetAspect;
    if (newW > 1.0) {
      newW = 1.0;
      newH = newW / targetAspect;
    }
    if (newH > 1.0) {
      newH = 1.0;
      newW = newH * targetAspect;
    }
    _commitParams(_params.copyWith(
      cropW: newW,
      cropH: newH,
      cropX: (cx - newW * 0.5).clamp(0.0, 1.0 - newW),
      cropY: (cy - newH * 0.5).clamp(0.0, 1.0 - newH),
    ));
  }

  void _setCropZoom(double zoom) {
    final (pw, ph, _) = _activePhotoSizeMm();
    final aspect = pw / math.max(0.1, ph);
    final cx = _params.cropX + _params.cropW * 0.5;
    final cy = _params.cropY + _params.cropH * 0.5;
    double newW = (1.0 / zoom).clamp(0.3, 1.0);
    double newH = (newW / aspect).clamp(0.3, 1.0);
    if (newH >= 1.0) {
      newH = 1.0;
      newW = (newH * aspect).clamp(0.3, 1.0);
    }
    _commitParams(
      _params.copyWith(
        cropW: newW,
        cropH: newH,
        cropX: (cx - newW * 0.5).clamp(0.0, 1.0 - newW),
        cropY: (cy - newH * 0.5).clamp(0.0, 1.0 - newH),
      ),
      debounce: true,
    );
  }

  Widget _buildEnhanceControls() {
    return Column(
      children: [
        _slider('Brightness', _params.brightness, -50, 50,
            (v) => _commitParams(_params.copyWith(brightness: v), debounce: true), '${_params.brightness.round()}'),
        _slider('Contrast', _params.contrast, -50, 50,
            (v) => _commitParams(_params.copyWith(contrast: v), debounce: true), '${_params.contrast.round()}'),
        _slider('Exposure', _params.exposure, -1.5, 1.5,
            (v) => _commitParams(_params.copyWith(exposure: v), debounce: true), _params.exposure.toStringAsFixed(2)),
        _slider('Saturation', _params.saturation, -50, 50,
            (v) => _commitParams(_params.copyWith(saturation: v), debounce: true), '${_params.saturation.round()}'),
        _slider('Temperature', _params.temperature, -50, 50,
            (v) => _commitParams(_params.copyWith(temperature: v), debounce: true), '${_params.temperature.round()}'),
        _slider('Tint', _params.tint, -50, 50,
            (v) => _commitParams(_params.copyWith(tint: v), debounce: true), '${_params.tint.round()}'),
        _slider('Highlights', _params.highlights, -50, 50,
            (v) => _commitParams(_params.copyWith(highlights: v), debounce: true), '${_params.highlights.round()}'),
        _slider('Shadows', _params.shadows, -50, 50,
            (v) => _commitParams(_params.copyWith(shadows: v), debounce: true), '${_params.shadows.round()}'),
        _slider('Sharpness', _params.sharpness, 0, 100,
            (v) => _commitParams(_params.copyWith(sharpness: v), debounce: true), '${_params.sharpness.round()}'),
        _slider('Clarity', _params.clarity, 0, 100,
            (v) => _commitParams(_params.copyWith(clarity: v), debounce: true), '${_params.clarity.round()}'),
        _slider('Gamma', _params.gamma, 0.6, 1.6,
            (v) => _commitParams(_params.copyWith(gamma: v), debounce: true), _params.gamma.toStringAsFixed(2)),
        _slider('Noise Reduction', _params.noiseReduction, 0, 100,
            (v) => _commitParams(_params.copyWith(noiseReduction: v), debounce: true), '${_params.noiseReduction.round()}'),
      ],
    );
  }

  Widget _buildBorderControls() {
    const bgSwatches = [
      ('White', 0xFFFFFFFF),
      ('Light Blue', 0xFFD9EEFF),
      ('Sky Blue', 0xFF93C5FD),
      ('Royal Blue', 0xFF1E4F9C),
      ('Grey', 0xFFE5E7EB),
      ('Red', 0xFFDC2626),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_hasAlphaCutout) ...[
          const Text('Cutout Background Color (Instant)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: bgSwatches
                .map((bg) => ChoiceChip(
                      avatar: Container(
                        width: 14,
                        height: 14,
                        decoration: BoxDecoration(
                          color: Color(bg.$2),
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.black38),
                        ),
                      ),
                      label: Text(bg.$1, style: const TextStyle(fontSize: 11.5)),
                      selected: _params.backgroundColorArgb == bg.$2,
                      onSelected: (_) => _commitParams(
                        _params.copyWith(backgroundColorArgb: bg.$2),
                      ),
                    ))
                .toList(),
          ),
          const SizedBox(height: 12),
        ],
        const Text('Photo Border', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          children: [
            ChoiceChip(
              label: const Text('Thin Black'),
              selected: _params.borderStyle == PhotoBorderStyle.black,
              onSelected: (_) => _commitParams(
                _params.copyWith(borderStyle: PhotoBorderStyle.black, borderThicknessMm: 0.35),
                render: false,
              ),
            ),
            ChoiceChip(
              label: const Text('None'),
              selected: _params.borderStyle == PhotoBorderStyle.none,
              onSelected: (_) => _commitParams(_params.copyWith(borderStyle: PhotoBorderStyle.none), render: false),
            ),
            ChoiceChip(
              label: const Text('White'),
              selected: _params.borderStyle == PhotoBorderStyle.white,
              onSelected: (_) => _commitParams(_params.copyWith(borderStyle: PhotoBorderStyle.white), render: false),
            ),
            ActionChip(
              avatar: const Icon(Icons.palette_outlined, size: 16),
              label: const Text('Custom Color'),
              onPressed: _pickBorderColor,
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_params.borderStyle != PhotoBorderStyle.none)
          _slider(
            'Border Thickness',
            _params.borderThicknessMm,
            0.15,
            2.5,
            (v) => _commitParams(_params.copyWith(borderThicknessMm: v), render: false),
            '${_params.borderThicknessMm.toStringAsFixed(2)} mm',
          ),
      ],
    );
  }

  Widget _buildCopiesControls(PhotoSheetPlan plan, String paperLabel) {
    final caps = context.watch<AppState>().selectedPrinter?.capabilities;
    final matchedMedia = caps != null ? _finish.matchDriverMedia(caps.mediaTypes) : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Copies (max ${plan.maxPerSheet}/sheet → ${plan.totalSheets} sheet${plan.totalSheets == 1 ? "" : "s"})',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ..._quickCopyOptions.map((c) => ChoiceChip(
                  label: Text('$c'),
                  selected: _copies == c,
                  onSelected: (_) => setState(() {
                    _copies = c;
                    _customCopiesCtrl.text = '$c';
                  }),
                )),
            SizedBox(
              width: 82,
              child: TextField(
                controller: _customCopiesCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: 'Custom',
                  contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                ),
                onChanged: (v) {
                  final parsed = int.tryParse(v.trim());
                  if (parsed != null && parsed >= 1 && parsed <= 100) {
                    setState(() => _copies = parsed);
                  }
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        const Text('Paper Size', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ...StudioPaperPreset.defaults.map((p) => ChoiceChip(
                  label: Text(p.label, style: const TextStyle(fontSize: 12)),
                  selected: _selectedPaperId == p.id,
                  onSelected: (_) => setState(() => _selectedPaperId = p.id),
                )),
            ChoiceChip(
              label: const Text('Custom', style: TextStyle(fontSize: 12)),
              selected: _selectedPaperId == 'custom',
              onSelected: (_) => setState(() => _selectedPaperId = 'custom'),
            ),
          ],
        ),
        if (_selectedPaperId == 'custom') ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _customPaperW,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Paper W (mm)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _customPaperH,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Paper H (mm)'),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        const Text('Paper Finish (Driver Media)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: PhotoFinishOption.values
              .map((f) => ChoiceChip(
                    label: Text(f.label, style: const TextStyle(fontSize: 12)),
                    selected: _finish == f,
                    onSelected: (_) => setState(() => _finish = f),
                  ))
              .toList(),
        ),
        if (caps != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              matchedMedia != null
                  ? 'Maps to printer driver media: "$matchedMedia"'
                  : 'No exact driver media match — printer Photo default will be used.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 8),
        _slider('Margin', _sheetMarginMm, 0, 20, (v) => setState(() => _sheetMarginMm = v),
            '${_sheetMarginMm.toStringAsFixed(1)} mm'),
        _slider('Spacing', _sheetSpacingMm, 0, 12, (v) => setState(() => _sheetSpacingMm = v),
            '${_sheetSpacingMm.toStringAsFixed(1)} mm'),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text('Render Resolution', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
            SegmentedButton<int>(
              segments: const [
                ButtonSegment(value: 300, label: Text('300 DPI')),
                ButtonSegment(value: 600, label: Text('600 DPI')),
              ],
              selected: {_renderDpi},
              onSelectionChanged: (s) => setState(() => _renderDpi = s.first),
            ),
          ],
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Place photos at top of page'),
          subtitle: const Text('Starts from top edge so unused bottom glossy sheet stays reusable'),
          value: _alignTop,
          onChanged: (v) => setState(() => _alignTop = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Auto-choose sheet orientation for max fit'),
          value: _autoSheetOrient,
          onChanged: (v) => setState(() => _autoSheetOrient = v),
        ),
        if (!_autoSheetOrient)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Landscape sheet'),
            value: _sheetLandscape,
            onChanged: (v) => setState(() => _sheetLandscape = v),
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Show cutting guide lines'),
          value: _showCutGuides,
          onChanged: (v) => setState(() => _showCutGuides = v),
        ),
      ],
    );
  }

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    ValueChanged<double> onChanged,
    String display, {
    bool debounce = false,
  }) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            Text(display, style: const TextStyle(fontSize: 11.5)),
          ],
        ),
        Slider(value: value.clamp(min, max), min: min, max: max, onChanged: onChanged),
      ],
    );
  }
}

class _PassportGuidePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white.withOpacity(0.65)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    final oval = Rect.fromCenter(
      center: Offset(size.width * 0.5, size.height * 0.42),
      width: size.width * 0.56,
      height: size.height * 0.54,
    );
    canvas.drawOval(oval, p);

    final eyeY = size.height * 0.38;
    canvas.drawLine(
      Offset(0, eyeY),
      Offset(size.width, eyeY),
      p..color = AppTheme.primaryLight.withOpacity(0.7),
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
