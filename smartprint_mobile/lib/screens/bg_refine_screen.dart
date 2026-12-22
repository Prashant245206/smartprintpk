import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../services/photo_studio_service.dart';
import '../theme/app_theme.dart';

/// Interactive manual refinement brush screen for AI background removal.
/// Lets users restore missed hair/shoulder edges or erase leftover background spots.
class BgRefineScreen extends StatefulWidget {
  final File imageFile;
  final PersonAlphaMask mask;
  final Color bgPreviewColor;

  const BgRefineScreen({
    super.key,
    required this.imageFile,
    required this.mask,
    this.bgPreviewColor = Colors.white,
  });

  @override
  State<BgRefineScreen> createState() => _BgRefineScreenState();
}

class _BgRefineScreenState extends State<BgRefineScreen> {
  late PersonAlphaMask _mask;
  final List<Uint8List> _undoStack = [];
  img.Image? _previewSrc;
  ui.Image? _compositeUi;

  bool _restoreMode = true; // true = restore person, false = erase to BG
  double _brushRadius = 0.055; // normalized to min dimension
  bool _loading = true;
  bool _rendering = false;

  @override
  void initState() {
    super.initState();
    _mask = widget.mask.clone();
    _loadSource();
  }

  Future<void> _loadSource() async {
    final bytes = await widget.imageFile.readAsBytes();
    final dec = img.decodeImage(bytes);
    if (dec == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    var baked = img.bakeOrientation(dec);
    if (math.max(baked.width, baked.height) > 720) {
      baked = baked.width >= baked.height
          ? img.copyResize(baked, width: 720)
          : img.copyResize(baked, height: 720);
    }
    _previewSrc = baked;
    await _rebuildPreview();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _rebuildPreview() async {
    final src = _previewSrc;
    if (src == null || _rendering) return;
    _rendering = true;
    try {
      final mw = _mask.width;
      final mh = _mask.height;
      final ma = _mask.alpha;
      final bgR = widget.bgPreviewColor.red;
      final bgG = widget.bgPreviewColor.green;
      final bgB = widget.bgPreviewColor.blue;

      final out = Uint8List(src.width * src.height * 4);
      int pIdx = 0;
      for (int y = 0; y < src.height; y++) {
        final my = (y * (mh - 1) / math.max(1, src.height - 1)).round().clamp(0, mh - 1);
        for (int x = 0; x < src.width; x++) {
          final mx = (x * (mw - 1) / math.max(1, src.width - 1)).round().clamp(0, mw - 1);
          final a = ma[my * mw + mx] / 255.0;
          final px = src.getPixel(x, y);
          out[pIdx++] = (px.r * a + bgR * (1 - a)).round().clamp(0, 255);
          out[pIdx++] = (px.g * a + bgG * (1 - a)).round().clamp(0, 255);
          out[pIdx++] = (px.b * a + bgB * (1 - a)).round().clamp(0, 255);
          out[pIdx++] = 255;
        }
      }

      final completer = ui.ImageDescriptor.raw(
        await ui.ImmutableBuffer.fromUint8List(out),
        width: src.width,
        height: src.height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final codec = await completer.instantiateCodec();
      final frame = await codec.getNextFrame();
      if (mounted) {
        setState(() {
          _compositeUi?.dispose();
          _compositeUi = frame.image;
        });
      }
    } finally {
      _rendering = false;
    }
  }

  void _paintAt(Offset localPos, Size boxSize) {
    final nx = (localPos.dx / boxSize.width).clamp(0.0, 1.0);
    final ny = (localPos.dy / boxSize.height).clamp(0.0, 1.0);
    final cx = nx * _mask.width;
    final cy = ny * _mask.height;
    final rPx = _brushRadius * math.min(_mask.width, _mask.height);
    final r2 = rPx * rPx;
    final targetVal = _restoreMode ? 255 : 0;

    final x0 = math.max(0, (cx - rPx).floor());
    final x1 = math.min(_mask.width - 1, (cx + rPx).ceil());
    final y0 = math.max(0, (cy - rPx).floor());
    final y1 = math.min(_mask.height - 1, (cy + rPx).ceil());

    for (int y = y0; y <= y1; y++) {
      for (int x = x0; x <= x1; x++) {
        final dx = x - cx;
        final dy = y - cy;
        final d2 = dx * dx + dy * dy;
        if (d2 <= r2) {
          final falloff = (1.0 - math.sqrt(d2) / math.max(0.1, rPx)).clamp(0.0, 1.0);
          final strength = (falloff * 1.4).clamp(0.0, 1.0);
          final idx = y * _mask.width + x;
          final cur = _mask.alpha[idx];
          _mask.alpha[idx] = (cur + (targetVal - cur) * strength).round().clamp(0, 255);
        }
      }
    }
    _rebuildPreview();
  }

  @override
  void dispose() {
    _compositeUi?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF070B14),
      appBar: AppBar(
        backgroundColor: const Color(0xFF070B14),
        foregroundColor: Colors.white,
        title: const Text('Refine Edges'),
        actions: [
          IconButton(
            tooltip: 'Undo stroke',
            icon: const Icon(Icons.undo_rounded),
            onPressed: _undoStack.isEmpty
                ? null
                : () {
                    final prev = _undoStack.removeLast();
                    _mask = PersonAlphaMask(width: _mask.width, height: _mask.height, alpha: prev);
                    _rebuildPreview();
                  },
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, _mask),
            child: const Text('Done', style: TextStyle(color: AppTheme.primaryLight, fontWeight: FontWeight.w700)),
          ),
        ],
      ),
      body: _loading || _compositeUi == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: AspectRatio(
                        aspectRatio: _compositeUi!.width / math.max(1, _compositeUi!.height),
                        child: LayoutBuilder(
                          builder: (ctx, box) {
                            final sz = Size(box.maxWidth, box.maxHeight);
                            return GestureDetector(
                              onPanStart: (d) {
                                _undoStack.add(Uint8List.fromList(_mask.alpha));
                                if (_undoStack.length > 20) _undoStack.removeAt(0);
                                _paintAt(d.localPosition, sz);
                              },
                              onPanUpdate: (d) => _paintAt(d.localPosition, sz),
                              child: CustomPaint(
                                painter: _CompositePainter(_compositeUi!),
                                size: sz,
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
                SafeArea(
                  top: false,
                  child: Container(
                    color: const Color(0xFF0E1525),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(
                            value: true,
                            icon: Icon(Icons.brush_rounded, size: 17),
                            label: Text('Restore Person'),
                          ),
                          ButtonSegment(
                            value: false,
                            icon: Icon(Icons.auto_fix_normal_rounded, size: 17),
                            label: Text('Erase BG'),
                          ),
                        ],
                        selected: {_restoreMode},
                        onSelectionChanged: (s) => setState(() => _restoreMode = s.first),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          const Text('Brush Size', style: TextStyle(color: Colors.white70, fontSize: 12)),
                          Expanded(
                            child: Slider(
                              min: 0.02,
                              max: 0.14,
                              value: _brushRadius,
                              onChanged: (v) => setState(() => _brushRadius = v),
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
}

class _CompositePainter extends CustomPainter {
  final ui.Image image;
  _CompositePainter(this.image);

  @override
  void paint(Canvas canvas, Size size) {
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final dst = Rect.fromLTWH(0, 0, size.width, size.height);
    canvas.drawImageRect(image, src, dst, Paint());
  }

  @override
  bool shouldRepaint(covariant _CompositePainter oldDelegate) => oldDelegate.image != image;
}
