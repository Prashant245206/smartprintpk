import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../services/cv_engine.dart';
import '../services/image_tools_service.dart';
import '../services/scanner_service.dart';
import '../theme/app_theme.dart';

/// Precision 4-corner perspective cropper featuring:
/// - High-accuracy auto-detection (trimmed line-fit CV engine)
/// - Circular 3x Magnifier Loupe when dragging corners for pixel-exact alignment
/// - Optional aspect preservation for ID cards
/// - Rotate 90°, reset corners, and zoomable warped preview
class PerspectiveCropScreen extends StatefulWidget {
  final File imageFile;
  final String title;
  final bool preferCardAspect;
  final DocumentQuad? initialQuad;

  const PerspectiveCropScreen({
    super.key,
    required this.imageFile,
    this.title = 'Precision Crop',
    this.preferCardAspect = false,
    this.initialQuad,
  });

  @override
  State<PerspectiveCropScreen> createState() => _PerspectiveCropScreenState();
}

class _PerspectiveCropScreenState extends State<PerspectiveCropScreen> {
  final _scanner = ScannerService();
  final _imgTools = ImageToolsService();

  late File _workingFile;
  ui.Image? _decodedUiImage;
  DocumentQuad _quad = DocumentQuad.fullFrame;
  int? _activeCorner;
  bool _detecting = false;
  bool _saving = false;
  bool _showWarpedPreview = false;
  Uint8List? _warpedPreviewBytes;

  @override
  void initState() {
    super.initState();
    _workingFile = widget.imageFile;
    _loadUiImage();
    if (widget.initialQuad != null) {
      _quad = widget.initialQuad!;
    } else {
      _runAutoDetect();
    }
  }

  Future<void> _loadUiImage() async {
    final bytes = await _workingFile.readAsBytes();
    final imgUi = await decodeImageFromList(bytes);
    if (mounted) {
      setState(() {
        _decodedUiImage?.dispose();
        _decodedUiImage = imgUi;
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

  Future<void> _rotate90() async {
    setState(() {
      _saving = true;
      _showWarpedPreview = false;
      _warpedPreviewBytes = null;
    });
    try {
      final rotated = await _imgTools.rotateImage(_workingFile, 90);
      if (mounted) {
        setState(() => _workingFile = rotated);
        await _loadUiImage();
        await _runAutoDetect();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _togglePreview() async {
    if (_showWarpedPreview) {
      setState(() => _showWarpedPreview = false);
      return;
    }
    setState(() => _saving = true);
    try {
      final warped = await _scanner.warpAndSave(
        _workingFile,
        _quad.normalizedOrder(),
        maxDimension: 1400,
        forcedAspect: widget.preferCardAspect ? kIdCardAspect : null,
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
    setState(() => _saving = true);
    try {
      final out = await _scanner.warpAndSave(
        _workingFile,
        _quad.normalizedOrder(),
        maxDimension: 2400,
        forcedAspect: widget.preferCardAspect ? kIdCardAspect : null,
      );
      if (mounted) Navigator.pop(context, out);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Crop failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final pts = _quad.points;
    final activeNorm = _activeCorner != null ? pts[_activeCorner!] : null;

    return Scaffold(
      backgroundColor: const Color(0xFF050811),
      appBar: AppBar(
        backgroundColor: const Color(0xFF050811),
        foregroundColor: Colors.white,
        title: Text(widget.title),
        actions: [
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
            tooltip: 'Reset corners',
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: () => setState(() {
              _showWarpedPreview = false;
              _quad = _defaultInsetQuad();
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
                  padding: const EdgeInsets.all(18),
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
                                maxWidth: constraints.maxWidth,
                                maxHeight: constraints.maxHeight,
                                onCornerDragStart: (i) => setState(() => _activeCorner = i),
                                onCornerDragUpdate: (i, np) => setState(() {
                                  _quad = _quad.copyWithCorner(i, np);
                                }),
                                onCornerDragEnd: () => setState(() => _activeCorner = null),
                              );
                            },
                          ),
                  ),
                ),

                // Precision 3x Magnifier Loupe positioned cleanly away from finger
                if (!_showWarpedPreview && activeNorm != null && _decodedUiImage != null)
                  Positioned(
                    top: 14,
                    left: activeNorm.x < 0.5 ? null : 16,
                    right: activeNorm.x < 0.5 ? 16 : null,
                    child: Container(
                      width: 112,
                      height: 112,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: AppTheme.primaryLight, width: 3),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.65),
                            blurRadius: 12,
                          ),
                        ],
                      ),
                      child: ClipOval(
                        child: CustomPaint(
                          painter: _LoupePainter(_decodedUiImage!, activeNorm),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            color: const Color(0xFF0C1221),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _showWarpedPreview
                      ? 'Pinch to zoom preview • Tap "Edit Corners" to refine'
                      : 'Drag corners with 3× magnifier loupe to align exact edges',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white24),
                        ),
                        onPressed: _saving ? null : _togglePreview,
                        icon: Icon(_showWarpedPreview ? Icons.crop_free : Icons.preview_rounded, size: 18),
                        label: Text(_showWarpedPreview ? 'Edit Corners' : 'Preview'),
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
        ],
      ),
    );
  }
}

class _InteractiveQuadCanvas extends StatelessWidget {
  final File imageFile;
  final ui.Image? uiImage;
  final DocumentQuad quad;
  final int? activeCorner;
  final double maxWidth;
  final double maxHeight;
  final ValueChanged<int> onCornerDragStart;
  final void Function(int index, NormPoint normPos) onCornerDragUpdate;
  final VoidCallback onCornerDragEnd;

  const _InteractiveQuadCanvas({
    required this.imageFile,
    required this.uiImage,
    required this.quad,
    required this.activeCorner,
    required this.maxWidth,
    required this.maxHeight,
    required this.onCornerDragStart,
    required this.onCornerDragUpdate,
    required this.onCornerDragEnd,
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
          Positioned.fill(child: Image.file(imageFile, fit: BoxFit.fill)),
          Positioned.fill(child: CustomPaint(painter: _QuadOverlayPainter(pts))),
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
                        color: isActive ? AppTheme.primaryLight : Colors.white,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppTheme.primary, width: 3),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.5), blurRadius: 6),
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
  _QuadOverlayPainter(this.pts);

  @override
  void paint(Canvas canvas, Size size) {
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

    // Rule-of-thirds internal guides for straight edge verification
    final guidePaint = Paint()
      ..color = Colors.white.withOpacity(0.28)
      ..strokeWidth = 0.8;
    for (final t in [1 / 3, 2 / 3]) {
      canvas.drawLine(Offset.lerp(pts[0], pts[3], t)!, Offset.lerp(pts[1], pts[2], t)!, guidePaint);
      canvas.drawLine(Offset.lerp(pts[0], pts[1], t)!, Offset.lerp(pts[3], pts[2], t)!, guidePaint);
    }

    canvas.drawPath(
      path,
      Paint()
        ..color = AppTheme.primaryLight
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );

    for (int i = 0; i < 4; i++) {
      final mid = Offset.lerp(pts[i], pts[(i + 1) % 4], 0.5)!;
      canvas.drawCircle(mid, 4, Paint()..color = Colors.white70);
    }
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
    final span = (iw < ih ? iw : ih) * 0.22; // ~3x zoom region
    final cx = focus.x * iw;
    final cy = focus.y * ih;
    final src = Rect.fromCenter(center: Offset(cx, cy), width: span, height: span);
    final dst = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawRect(dst, Paint()..color = Colors.black);
    canvas.drawImageRect(image, src, dst, Paint()..filterQuality = FilterQuality.high);

    final crossPaint = Paint()
      ..color = AppTheme.primaryLight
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
