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
import 'bg_refine_screen.dart';
import 'photo_sheet_preview_screen.dart';
import 'smart_camera_screen.dart';

/// SmartPrint Photo Studio — Complete UPLOAD → EDIT → PRINT passport & ID studio.
/// - Import from Gallery, Camera, or File Manager; rotate & replace
/// - On-device AI Background Removal (ML Kit Selfie Segmentation) + manual edge brush
/// - On-device Face Detection & Landmark Alignment (ML Kit Face Detection)
/// - Configurable presets: 1×1.25", 1.2×1.5", 1.5×2", 35×45 mm, 2×2", Custom
/// - Non-destructive Undo / Redo / Reset / Before-After comparison
/// - Auto Enhance + 12 manual tone/color/detail controls
/// - Border & Frame editor + Multi-copy exact-mm sheet packing (2..20+ copies)
/// - Real printer driver media mapping (Glossy/Matte/Semi-gloss/High-gloss)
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
  final _customPhotoW = TextEditingController(text: '35');
  final _customPhotoH = TextEditingController(text: '45');
  final _customPaperW = TextEditingController(text: '101.6');
  final _customPaperH = TextEditingController(text: '152.4');
  final _customCopiesCtrl = TextEditingController(text: '8');

  File? _sourceFile;
  PersonAlphaMask? _personMask;
  Uint8List? _renderedPreview;
  Uint8List? _originalThumb;

  final PhotoEditHistory _history = PhotoEditHistory();
  PhotoEditParams get _params => _history.current;

  int _toolTab = 0; // 0=BG, 1=Crop, 2=Enhance, 3=Border, 4=Copies
  bool _showOriginal = false;
  bool _showGuides = true;
  bool _busy = false;
  String? _busyText;

  // Crop / Size Preset
  String _selectedPhotoPresetId = '1.2x1.5in';
  // Sheet Options
  String _selectedPaperId = '4x6';
  PhotoFinishOption _finish = PhotoFinishOption.highGloss;
  int _copies = 6;
  double _sheetMarginMm = 2.5;
  double _sheetSpacingMm = 2.0;
  bool _showCutGuides = true;
  int _renderDpi = 600;
  bool _autoSheetOrient = true;
  bool _sheetLandscape = false;

  static const _quickCopyOptions = [6, 12, 2, 4, 8, 10, 16, 20];

  @override
  void dispose() {
    _customPhotoW.dispose();
    _customPhotoH.dispose();
    _customPaperW.dispose();
    _customPaperH.dispose();
    _customCopiesCtrl.dispose();
    super.dispose();
  }

  (double w, double h, String label) _activePhotoSizeMm() {
    if (_selectedPhotoPresetId == 'custom') {
      final w = (double.tryParse(_customPhotoW.text.trim()) ?? 35.0).clamp(15.0, 180.0);
      final h = (double.tryParse(_customPhotoH.text.trim()) ?? 45.0).clamp(15.0, 240.0);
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
    final picked = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 100);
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

  Future<void> _loadPhoto(File file) async {
    setState(() {
      _sourceFile = file;
      _personMask = null;
      _history.reset();
      _busy = true;
      _busyText = 'Loading original photo...';
    });
    try {
      final bytes = await file.readAsBytes();
      _originalThumb = bytes;
      // Keep FULL photo initially (no forced auto-crop on upload!).
      // User chooses Auto Face Crop, Offline Best, AI (GPT/Gemini), or manual crop.
      final decoded = await decodeImageFromList(bytes);
      final srcAspect = decoded.width / math.max(1.0, decoded.height.toDouble());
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
    } catch (_) {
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
      _personMask = null;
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

  Future<void> _refreshPreview() async {
    final f = _sourceFile;
    if (f == null) return;
    final (pw, ph, _) = _activePhotoSizeMm();
    final aspect = pw / math.max(0.1, ph);
    const prevW = 540;
    final prevH = (prevW / aspect).round().clamp(240, 860);
    final bytes = await _studio.renderPhotoBytes(
      inputFile: f,
      params: _params,
      mask: _personMask,
      outputWidthPx: prevW,
      outputHeightPx: prevH,
      jpegQuality: 88,
    );
    if (mounted) setState(() => _renderedPreview = bytes);
  }

  void _commitParams(PhotoEditParams next, {bool render = true}) {
    _history.push(next);
    setState(() {});
    if (render) _refreshPreview();
  }

  Future<void> _runAiBackgroundRemoval({int? bgColorArgb}) async {
    final f = _sourceFile;
    if (f == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Running on-device AI segmentation...';
    });
    try {
      _personMask ??= await _studio.segmentPerson(f);
      if (_personMask == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Could not detect a person clearly in this photo.')),
          );
        }
        return;
      }
      _commitParams(_params.copyWith(
        removeBackground: true,
        bgColorArgb: bgColorArgb ?? _params.bgColorArgb ?? 0xFFFFFFFF,
        clearBgImage: bgColorArgb != null,
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('AI background removal failed: $e')),
        );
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

  Future<void> _pickCustomBgImage() async {
    final picked = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 92);
    if (picked == null || _sourceFile == null) return;
    if (_personMask == null) {
      await _runAiBackgroundRemoval(bgColorArgb: 0xFFFFFFFF);
    }
    if (_personMask == null) return;
    _commitParams(_params.copyWith(
      removeBackground: true,
      bgImagePath: picked.path,
    ));
  }

  Future<void> _openManualBgRefine() async {
    if (_sourceFile == null || _personMask == null) return;
    final refined = await Navigator.of(context).push<PersonAlphaMask>(
      MaterialPageRoute(
        builder: (_) => BgRefineScreen(
          imageFile: _sourceFile!,
          mask: _personMask!,
          bgPreviewColor: Color(_params.bgColorArgb ?? 0xFFFFFFFF),
        ),
      ),
    );
    if (refined != null && mounted) {
      setState(() => _personMask = refined);
      await _refreshPreview();
    }
  }

  Future<void> _runAutoFaceAlign() async {
    final f = _sourceFile;
    if (f == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Detecting face landmarks...';
    });
    try {
      final (pw, ph, _) = _activePhotoSizeMm();
      final face = await _studio.detectPrimaryFace(f);
      if (face == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No face detected. Adjust zoom/crop manually.')),
          );
        }
        return;
      }
      _commitParams(_studio.applyFaceAwareCrop(_params, face, pw / ph));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _busyText = null;
        });
      }
    }
  }

  Future<void> _runAutoEnhance() async {
    final f = _sourceFile;
    if (f == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Analyzing lighting & white balance...';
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

  /// Offline Best Quality 1-tap pipeline:
  /// Face Detection Crop -> On-device Selfie Segmentation (Pure White BG) -> Auto Enhance.
  Future<void> _runOfflineBestPassport() async {
    final f = _sourceFile;
    if (f == null) return;
    setState(() {
      _busy = true;
      _busyText = 'Offline Best: Face crop + White BG + Auto Enhance...';
    });
    try {
      var next = _params;
      final (pw, ph, _) = _activePhotoSizeMm();
      final face = await _studio.detectPrimaryFace(f);
      if (face != null) {
        next = _studio.applyFaceAwareCrop(next, face, pw / ph);
      }
      _personMask ??= await _studio.segmentPerson(f);
      if (_personMask != null) {
        next = next.copyWith(
          removeBackground: true,
          bgColorArgb: next.bgColorArgb ?? 0xFFFFFFFF,
          clearBgImage: true,
          edgeSmoothing: 0.55,
        );
      }
      next = await _studio.computeAutoEnhance(f, next);
      _commitParams(next);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Offline Best passport enhancement applied!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Offline processing error: $e')),
        );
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

  /// Uses the saved API key from Settings for 1-tap AI enhancement (White BG),
  /// or opens the sheet if no key is saved yet (or when user taps Configure).
  Future<void> _runSavedAiOrSheet({bool forceSheet = false}) async {
    final f = _sourceFile;
    if (f == null) return;

    final savedProvId = await _storage.loadAiProvider();
    final savedProv = savedProvId == 'openai' ? AiProvider.openai : AiProvider.gemini;
    final savedKey = (await _storage.loadAiApiKey(savedProv.id))?.trim() ?? '';

    if (!forceSheet && savedKey.isNotEmpty) {
      await _executeAiEdit(f, savedProv, savedKey, 'pure solid white', '');
      return;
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
      _busyText = 'Enhancing with ${provider.label} (White BG)...';
    });
    try {
      final resultFile = await _aiService.editPassportPhoto(
        inputFile: f,
        provider: provider,
        apiKey: apiKey,
        backgroundName: bgName,
        extraInstruction: extraInstruction,
      );
      _sourceFile = resultFile;
      _personMask = null;
      _history.reset();
      final bytes = await resultFile.readAsBytes();
      _originalThumb = bytes;
      final (pw, ph, _) = _activePhotoSizeMm();
      final face = await _studio.detectPrimaryFace(resultFile);
      if (face != null) {
        _history.current = _studio.applyFaceAwareCrop(_params, face, pw / ph);
      }
      await _refreshPreview();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('AI passport photo ready via ${provider.label}!')),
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

  /// Opens the optional AI Studio sheet (Google Gemini / OpenAI GPT) with saved/editable key.
  Future<void> _openAiStudioSheet() async {
    final f = _sourceFile;
    if (f == null) return;

    final savedProviderId = await _storage.loadAiProvider();
    AiProvider provider = savedProviderId == 'openai' ? AiProvider.openai : AiProvider.gemini;
    final geminiKey = await _storage.loadAiApiKey(AiProvider.gemini.id) ?? '';
    final openaiKey = await _storage.loadAiApiKey(AiProvider.openai.id) ?? '';
    final keyCtrl = TextEditingController(
      text: provider == AiProvider.gemini ? geminiKey : openaiKey,
    );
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
                const Text('AI Passport Studio', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(
                  'Tip: Save your API key once in Settings → Photo Studio AI Keys so 1-tap AI works anytime.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<AiProvider>(
                    segments: const [
                      ButtonSegment(value: AiProvider.gemini, label: Text('Gemini')),
                      ButtonSegment(value: AiProvider.openai, label: Text('OpenAI GPT')),
                    ],
                    selected: {provider},
                    onSelectionChanged: (s) {
                      setSheetState(() {
                        provider = s.first;
                        keyCtrl.text = provider == AiProvider.gemini ? geminiKey : openaiKey;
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
                    label: Text('Enhance with ${provider.label}'),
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
        SnackBar(content: Text('Enter a valid ${provider.label} API key first.')),
      );
      return;
    }

    await _executeAiEdit(f, provider, apiKey, bgName, promptCtrl.text.trim());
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
    );
    if (!plan.fitsOnPaper) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Photo size is larger than selected paper margins.')),
      );
      return;
    }

    setState(() {
      _busy = true;
      _busyText = 'Generating crisp sheet preview...';
    });
    try {
      final aspect = photoW / math.max(0.1, photoH);
      final bytes = await _studio.renderPhotoBytes(
        inputFile: f,
        params: _params,
        mask: _personMask,
        outputWidthPx: 420,
        outputHeightPx: (420 / aspect).round().clamp(180, 680),
        jpegQuality: 92,
      );
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PhotoSheetPreviewScreen(
            inputFile: f,
            params: _params,
            mask: _personMask,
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

  void _pickCustomColor({required bool forBorder}) {
    const palette = [
      0xFFFFFFFF, 0xFF000000, 0xFFDCEEFF, 0xFF93C5FD,
      0xFF1E4F9C, 0xFFE5E7EB, 0xFF6B7280, 0xFFDC2626,
      0xFF16A34A, 0xFFF59E0B, 0xFF7C3AED, 0xFFEC4899,
    ];
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(forBorder ? 'Border Color' : 'Background Color'),
        content: Wrap(
          spacing: 10,
          runSpacing: 10,
          children: palette
              .map((argb) => InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () {
                      Navigator.pop(context);
                      if (forBorder) {
                        _commitParams(_params.copyWith(
                          borderStyle: PhotoBorderStyle.custom,
                          borderColorArgb: argb,
                        ));
                      } else {
                        _runAiBackgroundRemoval(bgColorArgb: argb);
                      }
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

                // Top Live Photo Canvas (balanced height so controls + bottom CTA always fit cleanly)
                SizedBox(
                  height: math.min(240.0, MediaQuery.sizeOf(context).height * 0.29),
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
                                if (_showGuides && _toolTab == 1)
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
                                      style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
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

                // 2-Option Smart Processing Bar: Offline Best (ML Kit) vs AI (Gemini / GPT)
                Container(
                  color: Theme.of(context).cardTheme.color,
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                          ),
                          onPressed: _busy ? null : _runOfflineBestPassport,
                          icon: const Icon(Icons.verified_rounded, size: 16),
                          label: const Text('Offline Best', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            backgroundColor: const Color(0xFF6D28D9),
                            foregroundColor: Colors.white,
                          ),
                          onPressed: _busy ? null : () => _runSavedAiOrSheet(),
                          icon: const Icon(Icons.auto_awesome, size: 16),
                          label: const Text('AI (GPT/Gemini)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filledTonal(
                        tooltip: 'AI options & prompt',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.tune_rounded, size: 18),
                        onPressed: _busy ? null : () => _runSavedAiOrSheet(forceSheet: true),
                      ),
                    ],
                  ),
                ),

                // Quick Import / Rotate bar
                Container(
                  color: Theme.of(context).cardTheme.color,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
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
                        onPressed: _runAutoFaceAlign,
                        icon: const Icon(Icons.face_retouching_natural, size: 16),
                        label: const Text('Auto Face', style: TextStyle(fontSize: 12)),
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
                        _tabChip(0, Icons.person_outline_rounded, 'Background'),
                        _tabChip(1, Icons.crop_rounded, 'Size & Crop'),
                        _tabChip(2, Icons.tune_rounded, 'Enhance'),
                        _tabChip(3, Icons.border_outer_rounded, 'Border'),
                        _tabChip(4, Icons.grid_view_rounded, 'Copies'),
                      ],
                    ),
                  ),
                ),

                // Active Tool Controls Panel
                Expanded(
                  child: Container(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                      children: [
                        if (_toolTab == 0) _buildBackgroundControls(),
                        if (_toolTab == 1) _buildCropControls(),
                        if (_toolTab == 2) _buildEnhanceControls(),
                        if (_toolTab == 3) _buildBorderControls(),
                        if (_toolTab == 4) _buildCopiesControls(plan, paperLabel),
                      ],
                    ),
                  ),
                ),

                // Bottom CTA -> Live Sheet Preview (protected from Android nav bar)
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardTheme.color,
                    border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
                  ),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _openSheetPreview,
                      icon: const Icon(Icons.preview_rounded, size: 19),
                      label: Text(
                        'Preview Sheet ($_copies × $photoLabel on $paperLabel)',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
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
                'UPLOAD → EDIT → PRINT\nOn-device AI background removal, face-centered cropping, pro tone enhancement, and exact-mm multi-copy print sheets.',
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
        const SizedBox(height: 22),
        const Text('Standard Size Presets', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: PassportPhotoPreset.defaults
              .map((p) => Chip(label: Text('${p.label} • ${p.note}', style: const TextStyle(fontSize: 11.5))))
              .toList(),
        ),
        const SizedBox(height: 18),
        const Card(
          child: ListTile(
            leading: Icon(Icons.shield_outlined, color: AppTheme.success),
            title: Text('Private On-Device AI'),
            subtitle: Text('Face detection and background removal run entirely on your phone with zero cloud uploads.'),
          ),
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

  Widget _buildBackgroundControls() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ...BgPresetColor.defaults.map((c) {
              final selected = c.argb == null
                  ? !_params.removeBackground
                  : (_params.removeBackground && _params.bgColorArgb == c.argb && _params.bgImagePath == null);
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () {
                  if (c.argb == null) {
                    _commitParams(_params.copyWith(removeBackground: false, clearBgColor: true, clearBgImage: true));
                  } else {
                    _runAiBackgroundRemoval(bgColorArgb: c.argb);
                  }
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: selected ? AppTheme.primary : Theme.of(context).dividerColor,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 16,
                        height: 16,
                        decoration: BoxDecoration(
                          color: c.argb != null ? Color(c.argb!) : Colors.transparent,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.grey.shade400),
                        ),
                        child: c.argb == null ? const Icon(Icons.block, size: 11) : null,
                      ),
                      const SizedBox(width: 6),
                      Text(c.label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                    ],
                  ),
                ),
              );
            }),
            ActionChip(
              avatar: const Icon(Icons.palette_outlined, size: 16),
              label: const Text('Custom'),
              onPressed: () => _pickCustomColor(forBorder: false),
            ),
            ActionChip(
              avatar: const Icon(Icons.image_outlined, size: 16),
              label: const Text('BG Image'),
              onPressed: _pickCustomBgImage,
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_personMask != null && _params.removeBackground) ...[
          _slider(
            'Edge Smoothing',
            _params.edgeSmoothing,
            0.0,
            1.0,
            (v) => _commitParams(_params.copyWith(edgeSmoothing: v)),
            '${(_params.edgeSmoothing * 100).round()}%',
          ),
          OutlinedButton.icon(
            onPressed: _openManualBgRefine,
            icon: const Icon(Icons.brush_rounded, size: 18),
            label: const Text('Manual Edge Refine Brush'),
          ),
        ],
      ],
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
        _slider('Zoom', zoomVal, 1.0, 3.0, (z) => _setCropZoom(z), '${zFmt(zoomVal)}×'),
        _slider('Horizontal Pan', _params.cropX, 0.0, math.max(0.0, 1.0 - _params.cropW),
            (x) => _commitParams(_params.copyWith(cropX: x)), '${(_params.cropX * 100).round()}%'),
        _slider('Vertical Pan', _params.cropY, 0.0, math.max(0.0, 1.0 - _params.cropH),
            (y) => _commitParams(_params.copyWith(cropY: y)), '${(_params.cropY * 100).round()}%'),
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

  String zFmt(double v) => v.toStringAsFixed(2);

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
    _commitParams(_params.copyWith(
      cropW: newW,
      cropH: newH,
      cropX: (cx - newW * 0.5).clamp(0.0, 1.0 - newW),
      cropY: (cy - newH * 0.5).clamp(0.0, 1.0 - newH),
    ));
  }

  Widget _buildEnhanceControls() {
    return Column(
      children: [
        _slider('Brightness', _params.brightness, -50, 50,
            (v) => _commitParams(_params.copyWith(brightness: v)), '${_params.brightness.round()}'),
        _slider('Contrast', _params.contrast, -50, 50,
            (v) => _commitParams(_params.copyWith(contrast: v)), '${_params.contrast.round()}'),
        _slider('Exposure', _params.exposure, -1.5, 1.5,
            (v) => _commitParams(_params.copyWith(exposure: v)), _params.exposure.toStringAsFixed(2)),
        _slider('Saturation', _params.saturation, -50, 50,
            (v) => _commitParams(_params.copyWith(saturation: v)), '${_params.saturation.round()}'),
        _slider('Temperature', _params.temperature, -50, 50,
            (v) => _commitParams(_params.copyWith(temperature: v)), '${_params.temperature.round()}'),
        _slider('Tint', _params.tint, -50, 50,
            (v) => _commitParams(_params.copyWith(tint: v)), '${_params.tint.round()}'),
        _slider('Highlights', _params.highlights, -50, 50,
            (v) => _commitParams(_params.copyWith(highlights: v)), '${_params.highlights.round()}'),
        _slider('Shadows', _params.shadows, -50, 50,
            (v) => _commitParams(_params.copyWith(shadows: v)), '${_params.shadows.round()}'),
        _slider('Sharpness', _params.sharpness, 0, 100,
            (v) => _commitParams(_params.copyWith(sharpness: v)), '${_params.sharpness.round()}'),
        _slider('Clarity', _params.clarity, 0, 100,
            (v) => _commitParams(_params.copyWith(clarity: v)), '${_params.clarity.round()}'),
        _slider('Gamma', _params.gamma, 0.6, 1.6,
            (v) => _commitParams(_params.copyWith(gamma: v)), _params.gamma.toStringAsFixed(2)),
        _slider('Noise Reduction', _params.noiseReduction, 0, 100,
            (v) => _commitParams(_params.copyWith(noiseReduction: v)), '${_params.noiseReduction.round()}'),
      ],
    );
  }

  Widget _buildBorderControls() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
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
            ChoiceChip(
              label: const Text('Black'),
              selected: _params.borderStyle == PhotoBorderStyle.black,
              onSelected: (_) => _commitParams(_params.copyWith(borderStyle: PhotoBorderStyle.black), render: false),
            ),
            ActionChip(
              avatar: const Icon(Icons.palette_outlined, size: 16),
              label: const Text('Custom Color'),
              onPressed: () => _pickCustomColor(forBorder: true),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_params.borderStyle != PhotoBorderStyle.none)
          _slider(
            'Border Thickness',
            _params.borderThicknessMm,
            0.2,
            3.0,
            (v) => _commitParams(_params.copyWith(borderThicknessMm: v), render: false),
            '${_params.borderThicknessMm.toStringAsFixed(1)} mm',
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
                  : 'No exact driver media match — printer default will be used.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 8),
        _slider('Margin', _sheetMarginMm, 0, 20, (v) => setState(() => _sheetMarginMm = v),
            '${_sheetMarginMm.round()} mm'),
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
    String display,
  ) {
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

    // Head oval guide
    final oval = Rect.fromCenter(
      center: Offset(size.width * 0.5, size.height * 0.42),
      width: size.width * 0.56,
      height: size.height * 0.54,
    );
    canvas.drawOval(oval, p);

    // Eye line (~38% down)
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
