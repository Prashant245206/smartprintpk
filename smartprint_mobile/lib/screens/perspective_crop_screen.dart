import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/cv_engine.dart';
import '../services/image_tools_service.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';

/// Precision 4-corner + 4-edge perspective & rectangular cropper featuring:
/// - Circular 3x Magnifier Loupe when dragging corners or edges
/// - Draggable 4 Corner Handles + 4 Edge Midpoint Bars
/// - Optional Lock Rectangle mode (default true for e-Aadhaar)
/// - Full SafeArea protection for Android edge-to-edge navigation bars
class PerspectiveCropScreen extends StatefulWidget {
  final File imageFile;
  final String title;
  final bool preferCardAspect;
  final bool lockRectangle;
  final double? forcedAspect;
  final bool showPassportGuides;
  final DocumentQuad? initialQuad;

  const PerspectiveCropScreen({
    super.key,
    required this.imageFile,
    this.title = 'Precision Crop',
    this.preferCardAspect = false,
    this.lockRectangle = false,
    this.forcedAspect,
    this.showPassportGuides = false,
    this.initialQuad,
  });

  @override
  State<PerspectiveCropScreen> createState() => _PerspectiveCropScreenState();
}

class _PerspectiveCropScreenState extends State<PerspectiveCropScreen> {
  final _scanner = ScannerService();
  final _imgTools = ImageToolsService();

  late File _unrotatedFile;
  late File _workingFile;
  ui.Image? _decodedUiImage;
  DocumentQuad _quad = DocumentQuad.fullFrame;
  int? _activeCorner; // 0..3 corners
  int? _activeEdge; // 0=top, 1=right, 2=bottom, 3=left
  NormPoint? _loupeFocus;
  late bool _rectLock;
  double? _activeAspect;
  int _editorTab = 0; // 0 = Crop & Angle, 1 = Light & Filter
  double _angleDeg = 0.0;
  double _bakedAngleDeg = 0.0;
  bool _draggingAngle = false;
  bool _userMovedQuad = false;
  ScanFilterMode _filter = ScanFilterMode.original;
  double _brightness = 0.0;
  double _contrast = 1.0;
  bool _detecting = false;
  bool _saving = false;
  bool _showWarpedPreview = false;
  Uint8List? _warpedPreviewBytes;

  @override
  void initState() {
    super.initState();
    _unrotatedFile = widget.imageFile;
    _workingFile = widget.imageFile;
    _rectLock = widget.lockRectangle || widget.forcedAspect != null;
    _activeAspect = widget.forcedAspect ?? (widget.preferCardAspect ? kIdCardAspect : null);
    _loadUiImage().then((_) {
      if (mounted && widget.initialQuad == null && _activeAspect != null) {
        _applyAspectToQuad(_activeAspect!);
      }
    });
    if (widget.initialQuad != null) {
      _quad = widget.initialQuad!;
    } else if (!widget.showPassportGuides) {
      _runAutoDetect();
    }
  }

  Future<void> _loadUiImage() async {
    final bytes = await _workingFile.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 1200);
    final frame = await codec.getNextFrame();
    if (mounted) {
      setState(() {
        _decodedUiImage?.dispose();
        _decodedUiImage = frame.image;
      });
    }
  }

  @override
  void dispose() {
    _decodedUiImage?.dispose();
    super.dispose();
  }

  Future<void> _runAutoDetect() async {
    setState(() => _detecting = true);
    try {
      final detected = await _scanner.detectQuad(
        _workingFile,
        preferCardAspect: widget.preferCardAspect,
      );
      if (mounted) {
        setState(() {
          _quad = detected.isFullFrame ? _defaultInsetQuad() : detected;
        });
      }
    } finally {
      if (mounted) setState(() => _detecting = false);
    }
  }

  DocumentQuad _defaultInsetQuad() => const DocumentQuad(
        tl: NormPoint(0.06, 0.06),
        tr: NormPoint(0.94, 0.06),
        br: NormPoint(0.94, 0.94),
        bl: NormPoint(0.06, 0.94),
        confidence: 0.0,
      );

  void _applyAspectToQuad(double aspect) {
    final imgObj = _decodedUiImage;
    if (imgObj == null) return;
    final iw = imgObj.width.toDouble();
    final ih = imgObj.height.toDouble();
    double curW = (_quad.tr.x - _quad.tl.x).abs().clamp(0.25, 0.92);
    double pixW = curW * iw;
    double pixH = pixW / aspect;
    double normH = pixH / ih;
    if (normH > 0.92) {
      normH = 0.88;
      pixH = normH * ih;
      pixW = pixH * aspect;
      curW = (pixW / iw).clamp(0.15, 0.94);
    }
    final cx = ((_quad.tl.x + _quad.tr.x) * 0.5).clamp(curW * 0.5 + 0.02, 0.98 - curW * 0.5);
    final cy = widget.showPassportGuides
        ? ((_quad.tl.y + _quad.bl.y) * 0.45).clamp(normH * 0.5 + 0.02, 0.98 - normH * 0.5)
        : ((_quad.tl.y + _quad.bl.y) * 0.5).clamp(normH * 0.5 + 0.02, 0.98 - normH * 0.5);
    final left = cx - curW * 0.5;
    final top = cy - normH * 0.5;
    setState(() {
      _quad = DocumentQuad(
        tl: NormPoint(left, top),
        tr: NormPoint(left + curW, top),
        br: NormPoint(left + curW, top + normH),
        bl: NormPoint(left, top + normH),
        confidence: 1.0,
      );
      _rectLock = true;
    });
  }

  void _moveWholeQuad(double dxNorm, double dyNorm) {
    final minX = _quad.tl.x;
    final maxX = _quad.tr.x;
    final minY = _quad.tl.y;
    final maxY = _quad.bl.y;
    final clampedDx = dxNorm.clamp(-minX, 1.0 - maxX).toDouble();
    final clampedDy = dyNorm.clamp(-minY, 1.0 - maxY).toDouble();
    setState(() {
      _quad = DocumentQuad(
        tl: NormPoint(_quad.tl.x + clampedDx, _quad.tl.y + clampedDy),
        tr: NormPoint(_quad.tr.x + clampedDx, _quad.tr.y + clampedDy),
        br: NormPoint(_quad.br.x + clampedDx, _quad.br.y + clampedDy),
        bl: NormPoint(_quad.bl.x + clampedDx, _quad.bl.y + clampedDy),
        confidence: 1.0,
      );
    });
  }

  void _updateCorner(int index, NormPoint target) {
    final c = target.clamp01();
    if (!_rectLock) {
      setState(() {
        _quad = _quad.copyWithCorner(index, c);
        _loupeFocus = c;
      });
      return;
    }

    // Keep exact aspect ratio when both Rectangle Lock & Active Aspect are ON
    if (_activeAspect != null && _decodedUiImage != null) {
      final iw = _decodedUiImage!.width.toDouble();
      final ih = _decodedUiImage!.height.toDouble();
      final aspect = _activeAspect!;
      final oppositeIdx = (index + 2) % 4;
      final anchor = _quad.points[oppositeIdx];

      double wNorm = (c.x - anchor.x).abs().clamp(0.12, 0.98);
      double hNorm = (wNorm * iw / aspect) / ih;
      if (hNorm < 0.12) {
        hNorm = 0.12;
        wNorm = (hNorm * ih * aspect) / iw;
      }

      final signX = index == 0 || index == 3 ? -1.0 : 1.0;
      final signY = index == 0 || index == 1 ? -1.0 : 1.0;
      final maxWAvail = signX < 0 ? anchor.x : (1.0 - anchor.x);
      final maxHAvail = signY < 0 ? anchor.y : (1.0 - anchor.y);
      if (wNorm > maxWAvail) {
        wNorm = maxWAvail.clamp(0.10, 1.0);
        hNorm = (wNorm * iw / aspect) / ih;
      }
      if (hNorm > maxHAvail) {
        hNorm = maxHAvail.clamp(0.10, 1.0);
        wNorm = (hNorm * ih * aspect) / iw;
      }

      final nx = (anchor.x + signX * wNorm).clamp(0.0, 1.0);
      final ny = (anchor.y + signY * hNorm).clamp(0.0, 1.0);
      final left = nx < anchor.x ? nx : anchor.x;
      final right = nx > anchor.x ? nx : anchor.x;
      final top = ny < anchor.y ? ny : anchor.y;
      final bottom = ny > anchor.y ? ny : anchor.y;

      setState(() {
        _quad = DocumentQuad(
          tl: NormPoint(left, top),
          tr: NormPoint(right, top),
          br: NormPoint(right, bottom),
          bl: NormPoint(left, bottom),
          confidence: 1.0,
        );
        _loupeFocus = NormPoint(nx, ny);
      });
      return;
    }

    // Keep axis-aligned upright rectangle when Rect Lock is ON (free aspect)
    var tl = _quad.tl;
    var tr = _quad.tr;
    var br = _quad.br;
    var bl = _quad.bl;
    switch (index) {
      case 0: // TL
        tl = c;
        bl = NormPoint(c.x, bl.y);
        tr = NormPoint(tr.x, c.y);
        break;
      case 1: // TR
        tr = c;
        br = NormPoint(c.x, br.y);
        tl = NormPoint(tl.x, c.y);
        break;
      case 2: // BR
        br = c;
        tr = NormPoint(c.x, tr.y);
        bl = NormPoint(bl.x, c.y);
        break;
      case 3: // BL
        bl = c;
        tl = NormPoint(c.x, tl.y);
        br = NormPoint(br.x, c.y);
        break;
    }
    setState(() {
      _quad = DocumentQuad(tl: tl, tr: tr, br: br, bl: bl, confidence: 1.0);
      _loupeFocus = c;
    });
  }

  void _moveEdge(int edgeIdx, double dxNorm, double dyNorm) {
    var tl = _quad.tl;
    var tr = _quad.tr;
    var br = _quad.br;
    var bl = _quad.bl;
    switch (edgeIdx) {
      case 0: // Top edge -> move Y
        tl = NormPoint(tl.x, (tl.y + dyNorm).clamp(0.0, 0.95));
        tr = NormPoint(tr.x, (tr.y + dyNorm).clamp(0.0, 0.95));
        _loupeFocus = NormPoint((tl.x + tr.x) * 0.5, (tl.y + tr.y) * 0.5);
        break;
      case 1: // Right edge -> move X
        tr = NormPoint((tr.x + dxNorm).clamp(0.05, 1.0), tr.y);
        br = NormPoint((br.x + dxNorm).clamp(0.05, 1.0), br.y);
        _loupeFocus = NormPoint((tr.x + br.x) * 0.5, (tr.y + br.y) * 0.5);
        break;
      case 2: // Bottom edge -> move Y
        bl = NormPoint(bl.x, (bl.y + dyNorm).clamp(0.05, 1.0));
        br = NormPoint(br.x, (br.y + dyNorm).clamp(0.05, 1.0));
        _loupeFocus = NormPoint((bl.x + br.x) * 0.5, (bl.y + br.y) * 0.5);
        break;
      case 3: // Left edge -> move X
        tl = NormPoint((tl.x + dxNorm).clamp(0.0, 0.95), tl.y);
        bl = NormPoint((bl.x + dxNorm).clamp(0.0, 0.95), bl.y);
        _loupeFocus = NormPoint((tl.x + bl.x) * 0.5, (tl.y + bl.y) * 0.5);
        break;
    }
    setState(() {
      _quad = DocumentQuad(tl: tl, tr: tr, br: br, bl: bl, confidence: 1.0);
    });
  }

  Future<void> _rotate90() async {
    setState(() {
      _saving = true;
      _showWarpedPreview = false;
      _warpedPreviewBytes = null;
    });
    try {
      final rotated = await _imgTools.rotateImage(_unrotatedFile, 90);
      if (mounted) {
        setState(() {
          _unrotatedFile = rotated;
          _workingFile = rotated;
          _angleDeg = 0.0;
          _bakedAngleDeg = 0.0;
          _userMovedQuad = false;
        });
        await _loadUiImage();
        await _runAutoDetect();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _bakeStraightenAngle() async {
    final targetAngle = _angleDeg;
    if ((targetAngle - _bakedAngleDeg).abs() < 0.05) return;
    setState(() {
      _saving = true;
      _showWarpedPreview = false;
      _warpedPreviewBytes = null;
    });
    try {
      final File updated;
      if (targetAngle.abs() < 0.05) {
        updated = _unrotatedFile;
        _bakedAngleDeg = 0.0;
      } else {
        updated = await _scanner.rotateFreeAngleAndSave(_unrotatedFile, targetAngle);
        _bakedAngleDeg = targetAngle;
      }
      if (mounted) {
        setState(() => _workingFile = updated);
        await _loadUiImage();
        if (!_userMovedQuad && !widget.showPassportGuides) {
          await _runAutoDetect();
        }
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _resetEdits() async {
    final angleChanged = _bakedAngleDeg.abs() >= 0.05 || _angleDeg.abs() >= 0.05;
    setState(() {
      _angleDeg = 0.0;
      _bakedAngleDeg = 0.0;
      _filter = ScanFilterMode.original;
      _brightness = 0.0;
      _contrast = 1.0;
      _showWarpedPreview = false;
      _warpedPreviewBytes = null;
      if (angleChanged) _workingFile = _unrotatedFile;
    });
    if (angleChanged) {
      await _loadUiImage();
    }
  }

  Future<void> _togglePreview() async {
    if (_showWarpedPreview) {
      setState(() => _showWarpedPreview = false);
      return;
    }
    await _bakeStraightenAngle();
    setState(() => _saving = true);
    try {
      final warped = await _scanner.warpAndSave(
        _workingFile,
        _quad.normalizedOrder(),
        maxDimension: 1400,
        forcedAspect: _activeAspect,
        filter: _filter,
        brightness: _brightness,
        contrast: _contrast,
      );
      final bytes = await warped.readAsBytes();
      if (mounted) {
        setState(() {
          _warpedPreviewBytes = bytes;
          _showWarpedPreview = true;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _applyAndReturn() async {
    await _bakeStraightenAngle();
    setState(() => _saving = true);
    try {
      final out = await _scanner.warpAndSave(
        _workingFile,
        _quad.normalizedOrder(),
        maxDimension: 2400,
        forcedAspect: _activeAspect,
        filter: _filter,
        brightness: _brightness,
        contrast: _contrast,
      );
      if (mounted) Navigator.pop(context, out);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Crop failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeFocus = _loupeFocus;

    return Scaffold(
      backgroundColor: const Color(0xFF050811),
      appBar: AppBar(
        backgroundColor: const Color(0xFF050811),
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        titleTextStyle: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: _rectLock ? 'Rectangle Lock: ON' : 'Rectangle Lock: OFF (Free Perspective)',
            icon: Icon(
              _rectLock ? Icons.crop_square_rounded : Icons.crop_free_rounded,
              color: _rectLock ? AppTheme.primaryLight : Colors.white,
            ),
            onPressed: () => setState(() => _rectLock = !_rectLock),
          ),
          IconButton(
            tooltip: 'Auto-detect edges',
            icon: const Icon(Icons.auto_fix_high_rounded),
            onPressed: _detecting || _saving ? null : _runAutoDetect,
          ),
          IconButton(
            tooltip: 'Rotate 90°',
            icon: const Icon(Icons.rotate_right_rounded),
            onPressed: _saving ? null : _rotate90,
          ),
          IconButton(
            tooltip: 'Full image',
            icon: const Icon(Icons.fit_screen_rounded),
            onPressed: () => setState(() {
              _showWarpedPreview = false;
              _quad = DocumentQuad.fullFrame;
            }),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_detecting || _saving) const LinearProgressIndicator(),
          Expanded(
            child: Stack(
              children: [
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: _showWarpedPreview && _warpedPreviewBytes != null
                        ? InteractiveViewer(
                            minScale: 1.0,
                            maxScale: 5.0,
                            child: Image.memory(_warpedPreviewBytes!, fit: BoxFit.contain),
                          )
                        : LayoutBuilder(
                            builder: (ctx, constraints) {
                              return _InteractiveQuadCanvas(
                                imageFile: _workingFile,
                                uiImage: _decodedUiImage,
                                quad: _quad,
                                activeCorner: _activeCorner,
                                activeEdge: _activeEdge,
                                maxWidth: constraints.maxWidth,
                                maxHeight: constraints.maxHeight,
                                liveAngleRad: (_angleDeg - _bakedAngleDeg) * math.pi / 180.0,
                                showHorizonGrid: _draggingAngle,
                                colorMatrix: ScannerService.previewColorMatrix(
                                  filter: _filter,
                                  brightness: _brightness,
                                  contrast: _contrast,
                                ),
                                onCornerDragStart: (i) => setState(() {
                                  _userMovedQuad = true;
                                  _activeCorner = i;
                                  _loupeFocus = _quad.points[i];
                                }),
                                onCornerDragUpdate: _updateCorner,
                                onCornerDragEnd: () => setState(() {
                                  _activeCorner = null;
                                  _loupeFocus = null;
                                }),
                                onEdgeDragStart: (e) => setState(() {
                                  _userMovedQuad = true;
                                  _activeEdge = e;
                                }),
                                onEdgeDragUpdate: _moveEdge,
                                onEdgeDragEnd: () => setState(() {
                                  _activeEdge = null;
                                  _loupeFocus = null;
                                }),
                                onBoxDragUpdate: _rectLock
                                    ? (dx, dy) {
                                        _userMovedQuad = true;
                                        _moveWholeQuad(dx, dy);
                                      }
                                    : null,
                                showPassportGuides: widget.showPassportGuides,
                              );
                            },
                          ),
                  ),
                ),
                if (!_showWarpedPreview && activeFocus != null && _decodedUiImage != null)
                  Positioned(
                    top: 12,
                    left: activeFocus.x < 0.5 ? null : 14,
                    right: activeFocus.x < 0.5 ? 14 : null,
                    child: Container(
                      width: 112,
                      height: 112,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: AppTheme.primaryLight, width: 3),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.65), blurRadius: 12),
                        ],
                      ),
                      child: ClipOval(
                        child: CustomPaint(
                          painter: _LoupePainter(_decodedUiImage!, activeFocus),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
              color: const Color(0xFF0C1221),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!_showWarpedPreview) ...[
                    Row(
                      children: [
                        _dockTabChip(0, Icons.crop_rotate_rounded, 'Crop & Angle'),
                        const SizedBox(width: 8),
                        _dockTabChip(1, Icons.tune_rounded, 'Light & Filter'),
                        const Spacer(),
                        if (_angleDeg.abs() >= 0.05 ||
                            _brightness.abs() >= 0.5 ||
                            (_contrast - 1.0).abs() >= 0.01 ||
                            _filter != ScanFilterMode.original)
                          TextButton.icon(
                            onPressed: _saving ? null : _resetEdits,
                            style: TextButton.styleFrom(
                              foregroundColor: Colors.amberAccent,
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(horizontal: 8),
                            ),
                            icon: const Icon(Icons.restart_alt_rounded, size: 16),
                            label: const Text('Reset', style: TextStyle(fontSize: 12)),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (_editorTab == 0) ...[
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            if (widget.showPassportGuides) ...[
                              _ratioChip('1.2×1.5 in', 1.2 / 1.5),
                              const SizedBox(width: 6),
                              _ratioChip('35×45 mm', 35.0 / 45.0),
                              const SizedBox(width: 6),
                              _ratioChip('2×2 in', 1.0),
                              const SizedBox(width: 6),
                              _ratioChip('Free', null),
                            ] else ...[
                              _ratioChip('Free', null),
                              const SizedBox(width: 6),
                              _ratioChip('6.7×2.23 Strip', kEAadhaarStripAspect),
                              const SizedBox(width: 6),
                              _ratioChip('ID Card', kIdCardAspect),
                              const SizedBox(width: 6),
                              _ratioChip('1.2×1.5 Photo', 1.2 / 1.5),
                              const SizedBox(width: 6),
                              _ratioChip('A4', 210.0 / 297.0),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          const Icon(Icons.straighten_rounded, size: 16, color: Colors.white70),
                          const SizedBox(width: 6),
                          const Text(
                            'Tilt',
                            style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: _angleDeg.abs() >= 0.05
                                  ? AppTheme.primaryLight.withOpacity(0.22)
                                  : Colors.white10,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '${_angleDeg >= 0 ? '+' : ''}${_angleDeg.toStringAsFixed(1)}°',
                              style: TextStyle(
                                color: _angleDeg.abs() >= 0.05 ? AppTheme.primaryLight : Colors.white70,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 2.5,
                                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                                overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
                              ),
                              child: Slider(
                                value: _angleDeg,
                                min: -45.0,
                                max: 45.0,
                                divisions: 180,
                                activeColor: AppTheme.primaryLight,
                                inactiveColor: Colors.white24,
                                onChangeStart: (_) => setState(() => _draggingAngle = true),
                                onChanged: (v) => setState(() => _angleDeg = v),
                                onChangeEnd: (_) {
                                  setState(() => _draggingAngle = false);
                                  _bakeStraightenAngle();
                                },
                              ),
                            ),
                          ),
                          if (_angleDeg.abs() >= 0.05)
                            IconButton(
                              tooltip: 'Zero angle (0°)',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                              icon: const Icon(Icons.replay_rounded, size: 17, color: Colors.white70),
                              onPressed: _saving
                                  ? null
                                  : () {
                                      setState(() => _angleDeg = 0.0);
                                      _bakeStraightenAngle();
                                    },
                            ),
                        ],
                      ),
                    ] else ...[
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: ScanFilterMode.values.map((m) {
                            final selected = _filter == m;
                            return Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ChoiceChip(
                                label: Text(m.label, style: const TextStyle(fontSize: 11.5)),
                                selected: selected,
                                onSelected: (_) => setState(() {
                                  _filter = m;
                                  _showWarpedPreview = false;
                                  _warpedPreviewBytes = null;
                                }),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      const SizedBox(height: 4),
                      _compactSliderRow(
                        icon: Icons.brightness_6_rounded,
                        label: 'Bright',
                        valueText: '${_brightness >= 0 ? '+' : ''}${_brightness.round()}',
                        value: _brightness,
                        min: -40.0,
                        max: 40.0,
                        onChanged: (v) => setState(() => _brightness = v),
                      ),
                      _compactSliderRow(
                        icon: Icons.contrast_rounded,
                        label: 'Contrast',
                        valueText: '${_contrast.toStringAsFixed(2)}×',
                        value: _contrast,
                        min: 0.70,
                        max: 1.80,
                        onChanged: (v) => setState(() => _contrast = v),
                      ),
                    ],
                  ] else
                    const Text(
                      'Pinch to zoom preview • Tap "Edit Crop" to adjust',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            backgroundColor: const Color(0xFF172033),
                            side: const BorderSide(color: Colors.white24),
                          ),
                          onPressed: _saving ? null : _togglePreview,
                          icon: Icon(_showWarpedPreview ? Icons.crop_free : Icons.preview_rounded, size: 18),
                          label: Text(_showWarpedPreview ? 'Edit Crop' : 'Preview'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: _saving ? null : _applyAndReturn,
                          icon: const Icon(Icons.check_rounded, size: 18),
                          label: const Text('Apply Crop'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dockTabChip(int index, IconData icon, String label) {
    final selected = _editorTab == index;
    return InkWell(
      borderRadius: BorderRadius.circular(18),
      onTap: () => setState(() => _editorTab = index),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? AppTheme.primaryLight.withOpacity(0.20) : const Color(0xFF172033),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected ? AppTheme.primaryLight : Colors.white12,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: selected ? AppTheme.primaryLight : Colors.white70),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: selected ? Colors.white : Colors.white70,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _compactSliderRow({
    required IconData icon,
    required String label,
    required String valueText,
    required double value,
    required double min,
    required double max,
    required ValueChanged<double> onChanged,
  }) {
    return Row(
      children: [
        Icon(icon, size: 15, color: Colors.white70),
        const SizedBox(width: 6),
        SizedBox(
          width: 52,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 11.5, fontWeight: FontWeight.w600),
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            valueText,
            style: const TextStyle(color: AppTheme.primaryLight, fontSize: 11.5, fontWeight: FontWeight.w700),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2.5,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 13),
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              activeColor: AppTheme.primaryLight,
              inactiveColor: Colors.white24,
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }

  Widget _ratioChip(String label, double? aspect) {
    final selected = (_activeAspect == null && aspect == null) ||
        (_activeAspect != null && aspect != null && (_activeAspect! - aspect).abs() < 0.02);
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 11.5)),
      selected: selected,
      onSelected: (_) {
        setState(() {
          _activeAspect = aspect;
          if (aspect != null && _decodedUiImage != null) {
            final iw = _decodedUiImage!.width.toDouble();
            final ih = _decodedUiImage!.height.toDouble();
            // Adjust height around current top/center to visually match selected ratio
            final curW = (_quad.tr.x - _quad.tl.x).abs().clamp(0.15, 0.96);
            final pixW = curW * iw;
            final pixH = pixW / aspect;
            final normH = (pixH / ih).clamp(0.1, 0.9);
            final cy = (_quad.tl.y + _quad.bl.y) * 0.5;
            final top = (cy - normH * 0.5).clamp(0.02, 0.98 - normH);
            final left = _quad.tl.x.clamp(0.02, 0.98 - curW);
            _quad = DocumentQuad(
              tl: NormPoint(left, top),
              tr: NormPoint(left + curW, top),
              br: NormPoint(left + curW, top + normH),
              bl: NormPoint(left, top + normH),
              confidence: 1.0,
            );
            _rectLock = true;
          }
        });
      },
    );
  }
}

class _InteractiveQuadCanvas extends StatelessWidget {
  final File imageFile;
  final ui.Image? uiImage;
  final DocumentQuad quad;
  final int? activeCorner;
  final int? activeEdge;
  final double maxWidth;
  final double maxHeight;
  final ValueChanged<int> onCornerDragStart;
  final void Function(int index, NormPoint normPos) onCornerDragUpdate;
  final VoidCallback onCornerDragEnd;
  final ValueChanged<int> onEdgeDragStart;
  final void Function(int edgeIdx, double dxNorm, double dyNorm) onEdgeDragUpdate;
  final VoidCallback onEdgeDragEnd;
  final void Function(double dxNorm, double dyNorm)? onBoxDragUpdate;
  final bool showPassportGuides;
  final double liveAngleRad;
  final bool showHorizonGrid;
  final List<double> colorMatrix;

  const _InteractiveQuadCanvas({
    required this.imageFile,
    required this.uiImage,
    required this.quad,
    required this.activeCorner,
    required this.activeEdge,
    required this.maxWidth,
    required this.maxHeight,
    required this.onCornerDragStart,
    required this.onCornerDragUpdate,
    required this.onCornerDragEnd,
    required this.onEdgeDragStart,
    required this.onEdgeDragUpdate,
    required this.onEdgeDragEnd,
    this.onBoxDragUpdate,
    this.showPassportGuides = false,
    this.liveAngleRad = 0.0,
    this.showHorizonGrid = false,
    required this.colorMatrix,
  });

  @override
  Widget build(BuildContext context) {
    final imgAspect = uiImage != null && uiImage!.height > 0
        ? uiImage!.width / uiImage!.height
        : 0.75;
    double renderW = maxWidth;
    double renderH = renderW / imgAspect;
    if (renderH > maxHeight) {
      renderH = maxHeight;
      renderW = renderH * imgAspect;
    }

    final pts = quad.points.map((p) => Offset(p.x * renderW, p.y * renderH)).toList();

    return SizedBox(
      width: renderW,
      height: renderH,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ClipRect(
              child: ColorFiltered(
                colorFilter: ColorFilter.matrix(colorMatrix),
                child: Transform.rotate(
                  angle: liveAngleRad,
                  child: Image.file(imageFile, fit: BoxFit.fill),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanUpdate: onBoxDragUpdate != null
                  ? (d) => onBoxDragUpdate!(d.delta.dx / renderW, d.delta.dy / renderH)
                  : null,
              child: CustomPaint(
                painter: _QuadOverlayPainter(
                  pts,
                  showPassportGuides: showPassportGuides,
                  showHorizonGrid: showHorizonGrid,
                ),
              ),
            ),
          ),

          // 4 Edge Midpoint Bars (top=0, right=1, bottom=2, left=3)
          ...List.generate(4, (e) {
            final a = pts[e];
            final b = pts[(e + 1) % 4];
            final mid = Offset((a.dx + b.dx) * 0.5, (a.dy + b.dy) * 0.5);
            final horizontal = e == 0 || e == 2;
            final isActive = activeEdge == e;
            return Positioned(
              left: mid.dx - 22,
              top: mid.dy - 22,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => onEdgeDragStart(e),
                onPanUpdate: (d) => onEdgeDragUpdate(e, d.delta.dx / renderW, d.delta.dy / renderH),
                onPanEnd: (_) => onEdgeDragEnd(),
                child: SizedBox(
                  width: 44,
                  height: 44,
                  child: Center(
                    child: Container(
                      width: horizontal ? 28 : 8,
                      height: horizontal ? 8 : 28,
                      decoration: BoxDecoration(
                        color: isActive ? Colors.amberAccent : Colors.white,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: AppTheme.primaryDeep, width: 2),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.55), blurRadius: 4),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),

          // 4 High-Contrast Corner Handles
          ...List.generate(4, (i) {
            final pos = pts[i];
            final isActive = activeCorner == i;
            return Positioned(
              left: pos.dx - 26,
              top: pos.dy - 26,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: (_) => onCornerDragStart(i),
                onPanUpdate: (d) {
                  final nx = (pos.dx + d.delta.dx) / renderW;
                  final ny = (pos.dy + d.delta.dy) / renderH;
                  onCornerDragUpdate(i, NormPoint(nx, ny));
                },
                onPanEnd: (_) => onCornerDragEnd(),
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: Center(
                    child: Container(
                      width: isActive ? 32 : 24,
                      height: isActive ? 32 : 24,
                      decoration: BoxDecoration(
                        color: isActive ? Colors.amberAccent : AppTheme.primaryLight,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2.5),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.65), blurRadius: 6),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          }),
        ],
      ),
    );
  }
}

class _QuadOverlayPainter extends CustomPainter {
  final List<Offset> pts;
  final bool showPassportGuides;
  final bool showHorizonGrid;
  _QuadOverlayPainter(
    this.pts, {
    this.showPassportGuides = false,
    this.showHorizonGrid = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (showHorizonGrid) {
      final horizonPaint = Paint()
        ..color = Colors.cyanAccent.withOpacity(0.38)
        ..strokeWidth = 0.8;
      for (var i = 1; i < 8; i++) {
        final f = i / 8.0;
        canvas.drawLine(Offset(0, size.height * f), Offset(size.width, size.height * f), horizonPaint);
        canvas.drawLine(Offset(size.width * f, 0), Offset(size.width * f, size.height), horizonPaint);
      }
    }
    final path = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();

    final outside = Path()
      ..addRect(Rect.fromLTWH(0, 0, size.width, size.height))
      ..addPath(path, Offset.zero);
    outside.fillType = PathFillType.evenOdd;
    canvas.drawPath(outside, Paint()..color = Colors.black.withOpacity(0.45));

    final guidePaint = Paint()
      ..color = Colors.white.withOpacity(0.32)
      ..strokeWidth = 0.9;
    for (final t in [1 / 3, 2 / 3]) {
      canvas.drawLine(Offset.lerp(pts[0], pts[3], t)!, Offset.lerp(pts[1], pts[2], t)!, guidePaint);
      canvas.drawLine(Offset.lerp(pts[0], pts[1], t)!, Offset.lerp(pts[3], pts[2], t)!, guidePaint);
    }

    if (showPassportGuides) {
      final left = pts[0].dx;
      final top = pts[0].dy;
      final w = (pts[1].dx - pts[0].dx).abs();
      final h = (pts[3].dy - pts[0].dy).abs();
      if (w > 24 && h > 24) {
        final oval = Rect.fromCenter(
          center: Offset(left + w * 0.5, top + h * 0.42),
          width: w * 0.56,
          height: h * 0.52,
        );
        canvas.drawOval(
          oval,
          Paint()
            ..color = Colors.white.withOpacity(0.72)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.3,
        );
        final eyeY = top + h * 0.38;
        canvas.drawLine(
          Offset(left, eyeY),
          Offset(left + w, eyeY),
          Paint()
            ..color = AppTheme.primaryLight.withOpacity(0.75)
            ..strokeWidth = 1.2,
        );
      }
    }

    canvas.drawPath(
      path,
      Paint()
        ..color = AppTheme.primaryLight
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );
  }

  @override
  bool shouldRepaint(covariant _QuadOverlayPainter oldDelegate) => true;
}

class _LoupePainter extends CustomPainter {
  final ui.Image image;
  final NormPoint focus;
  _LoupePainter(this.image, this.focus);

  @override
  void paint(Canvas canvas, Size size) {
    final iw = image.width.toDouble();
    final ih = image.height.toDouble();
    final span = (iw < ih ? iw : ih) * 0.22;
    final cx = focus.x * iw;
    final cy = focus.y * ih;
    final src = Rect.fromCenter(center: Offset(cx, cy), width: span, height: span);
    final dst = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawRect(dst, Paint()..color = Colors.black);
    canvas.drawImageRect(image, src, dst, Paint()..filterQuality = FilterQuality.high);

    final crossPaint = Paint()
      ..color = Colors.amberAccent
      ..strokeWidth = 1.6;
    canvas.drawLine(Offset(size.width * 0.5, 0), Offset(size.width * 0.5, size.height), crossPaint);
    canvas.drawLine(Offset(0, size.height * 0.5), Offset(size.width, size.height * 0.5), crossPaint);
    canvas.drawCircle(
      Offset(size.width * 0.5, size.height * 0.5),
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );
  }

  @override
  bool shouldRepaint(covariant _LoupePainter oldDelegate) => true;
}
