import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../theme/app_theme.dart';

/// Live SmartScan camera with flash control, tap-to-focus, zoom, exposure,
/// camera switching, quality presets, auto-capture countdown, and multi-page capture.
/// Falls back gracefully to system camera picker if live camera cannot initialize.
class SmartCameraScreen extends StatefulWidget {
  final bool singleShot;
  final String overlayLabel;
  final bool cardAspectGuide;

  const SmartCameraScreen({
    super.key,
    this.singleShot = false,
    this.overlayLabel = 'Align document inside frame',
    this.cardAspectGuide = false,
  });

  @override
  State<SmartCameraScreen> createState() => _SmartCameraScreenState();
}

class _SmartCameraScreenState extends State<SmartCameraScreen> {
  List<CameraDescription> _cameras = [];
  CameraController? _controller;
  int _camIdx = 0;
  ResolutionPreset _preset = ResolutionPreset.high;
  FlashMode _flash = FlashMode.off;

  double _minZoom = 1.0;
  double _maxZoom = 1.0;
  double _zoom = 1.0;
  double _minExp = -1.0;
  double _maxExp = 1.0;
  double _exposure = 0.0;

  bool _initializing = true;
  bool _capturing = false;
  bool _autoCapture = false;
  int _autoCountdown = 0;
  Timer? _autoTimer;
  Offset? _focusPoint;
  String? _error;

  final List<File> _captured = [];

  @override
  void initState() {
    super.initState();
    _initCamera();
  }

  Future<void> _initCamera() async {
    setState(() {
      _initializing = true;
      _error = null;
    });
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        setState(() {
          _error = 'No camera detected on this device.';
          _initializing = false;
        });
        return;
      }
      await _setupController(_camIdx);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Camera unavailable ($e). Use System Camera below.';
          _initializing = false;
        });
      }
    }
  }

  Future<void> _setupController(int index) async {
    await _controller?.dispose();
    final cam = _cameras[index % _cameras.length];
    final ctrl = CameraController(
      cam,
      _preset,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    await ctrl.initialize();
    await ctrl.setFlashMode(_flash);
    final minZ = await ctrl.getMinZoomLevel();
    final maxZ = await ctrl.getMaxZoomLevel();
    final minE = await ctrl.getMinExposureOffset();
    final maxE = await ctrl.getMaxExposureOffset();
    if (!mounted) {
      await ctrl.dispose();
      return;
    }
    setState(() {
      _controller = ctrl;
      _minZoom = minZ;
      _maxZoom = maxZ > 4.0 ? 4.0 : maxZ;
      _zoom = minZ;
      _minExp = minE;
      _maxExp = maxE;
      _exposure = 0.0.clamp(minE, maxE);
      _initializing = false;
    });
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  void _cycleFlash() async {
    final ctrl = _controller;
    if (ctrl == null) return;
    final next = _flash == FlashMode.off
        ? FlashMode.auto
        : _flash == FlashMode.auto
            ? FlashMode.torch
            : FlashMode.off;
    try {
      await ctrl.setFlashMode(next);
      setState(() => _flash = next);
    } catch (_) {}
  }

  void _switchCamera() async {
    if (_cameras.length < 2) return;
    _camIdx = (_camIdx + 1) % _cameras.length;
    setState(() => _initializing = true);
    await _setupController(_camIdx);
  }

  void _toggleAutoCapture() {
    _autoTimer?.cancel();
    final next = !_autoCapture;
    setState(() {
      _autoCapture = next;
      _autoCountdown = next ? 3 : 0;
    });
    if (next) {
      _autoTimer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted || !_autoCapture) {
          t.cancel();
          return;
        }
        if (_autoCountdown <= 1) {
          t.cancel();
          setState(() => _autoCountdown = 0);
          _capture();
        } else {
          setState(() => _autoCountdown -= 1);
        }
      });
    }
  }

  Future<void> _capture() async {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isInitialized || _capturing) return;
    setState(() => _capturing = true);
    try {
      final shot = await ctrl.takePicture();
      final f = File(shot.path);
      if (widget.singleShot) {
        if (mounted) Navigator.pop(context, [f]);
        return;
      }
      setState(() => _captured.add(f));
      if (_autoCapture && mounted) {
        setState(() => _autoCapture = false);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Capture failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _fallbackSystemCamera() async {
    final shot = await ImagePicker().pickImage(source: ImageSource.camera, imageQuality: 96);
    if (shot == null || !mounted) return;
    final f = File(shot.path);
    if (widget.singleShot) {
      Navigator.pop(context, [f]);
    } else {
      setState(() => _captured.add(f));
    }
  }

  Future<void> _onTapFocus(TapDownDetails details, BoxConstraints box) async {
    final ctrl = _controller;
    if (ctrl == null) return;
    final norm = Offset(
      (details.localPosition.dx / box.maxWidth).clamp(0.0, 1.0),
      (details.localPosition.dy / box.maxHeight).clamp(0.0, 1.0),
    );
    setState(() => _focusPoint = details.localPosition);
    try {
      await ctrl.setFocusPoint(norm);
      await ctrl.setExposurePoint(norm);
    } catch (_) {}
    Future.delayed(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _focusPoint = null);
    });
  }

  IconData _flashIcon() {
    switch (_flash) {
      case FlashMode.auto:
        return Icons.flash_auto_rounded;
      case FlashMode.torch:
        return Icons.flash_on_rounded;
      default:
        return Icons.flash_off_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(widget.singleShot ? 'Capture' : 'SmartScan Camera'),
        actions: [
          if (ctrl != null) ...[
            IconButton(
              tooltip: 'Flash mode',
              icon: Icon(_flashIcon()),
              onPressed: _cycleFlash,
            ),
            PopupMenuButton<ResolutionPreset>(
              tooltip: 'Capture Quality',
              icon: const Icon(Icons.high_quality_rounded),
              onSelected: (p) async {
                setState(() {
                  _preset = p;
                  _initializing = true;
                });
                await _setupController(_camIdx);
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: ResolutionPreset.medium, child: Text('Standard (Fast)')),
                PopupMenuItem(value: ResolutionPreset.high, child: Text('High Quality')),
                PopupMenuItem(value: ResolutionPreset.veryHigh, child: Text('Ultra High')),
              ],
            ),
            if (_cameras.length > 1)
              IconButton(
                tooltip: 'Switch Camera',
                icon: const Icon(Icons.cameraswitch_rounded),
                onPressed: _switchCamera,
              ),
          ],
        ],
      ),
      body: _initializing
          ? const Center(child: CircularProgressIndicator())
          : (_error != null || ctrl == null || !ctrl.value.isInitialized)
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.no_photography_outlined, size: 52, color: Colors.white54),
                        const SizedBox(height: 12),
                        Text(
                          _error ?? 'Camera unavailable.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white70),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: _fallbackSystemCamera,
                          icon: const Icon(Icons.camera_alt),
                          label: const Text('Open System Camera'),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Expanded(
                      child: LayoutBuilder(
                        builder: (ctx, box) => GestureDetector(
                          onTapDown: (d) => _onTapFocus(d, box),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              CameraPreview(ctrl),
                              // Framing Guide Overlay
                              Center(
                                child: FractionallySizedBox(
                                  widthFactor: widget.cardAspectGuide ? 0.86 : 0.84,
                                  child: AspectRatio(
                                    aspectRatio: widget.cardAspectGuide ? 1.585 : 0.707,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(12),
                                        border: Border.all(
                                          color: _autoCapture
                                              ? AppTheme.success
                                              : AppTheme.primaryLight.withOpacity(0.85),
                                          width: 2.2,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                top: 14,
                                left: 16,
                                right: 16,
                                child: Center(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: Colors.black54,
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      _autoCountdown > 0
                                          ? 'Hold steady • Auto-capturing in $_autoCountdown...'
                                          : widget.overlayLabel,
                                      style: const TextStyle(color: Colors.white, fontSize: 12),
                                    ),
                                  ),
                                ),
                              ),
                              if (_focusPoint != null)
                                Positioned(
                                  left: _focusPoint!.dx - 24,
                                  top: _focusPoint!.dy - 24,
                                  child: Container(
                                    width: 48,
                                    height: 48,
                                    decoration: BoxDecoration(
                                      border: Border.all(color: Colors.amberAccent, width: 2),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    // Controls: Zoom + Exposure + Shutter
                    SafeArea(
                      top: false,
                      child: Container(
                        color: const Color(0xFF0A0F1E),
                        padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_maxZoom > _minZoom)
                            Row(
                              children: [
                                const Icon(Icons.zoom_in_rounded, color: Colors.white70, size: 18),
                                Expanded(
                                  child: Slider(
                                    min: _minZoom,
                                    max: _maxZoom,
                                    value: _zoom.clamp(_minZoom, _maxZoom),
                                    onChanged: (v) async {
                                      setState(() => _zoom = v);
                                      await ctrl.setZoomLevel(v);
                                    },
                                  ),
                                ),
                                Text(
                                  '${_zoom.toStringAsFixed(1)}×',
                                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                                ),
                              ],
                            ),
                          if (_maxExp > _minExp)
                            Row(
                              children: [
                                const Icon(Icons.wb_sunny_outlined, color: Colors.white70, size: 18),
                                Expanded(
                                  child: Slider(
                                    min: _minExp,
                                    max: _maxExp,
                                    value: _exposure.clamp(_minExp, _maxExp),
                                    onChanged: (v) async {
                                      setState(() => _exposure = v);
                                      await ctrl.setExposureOffset(v);
                                    },
                                  ),
                                ),
                                Text(
                                  _exposure.toStringAsFixed(1),
                                  style: const TextStyle(color: Colors.white70, fontSize: 11),
                                ),
                              ],
                            ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceAround,
                            children: [
                              Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton.filledTonal(
                                    style: IconButton.styleFrom(
                                      backgroundColor:
                                          _autoCapture ? AppTheme.success : Colors.white12,
                                      foregroundColor: Colors.white,
                                    ),
                                    icon: const Icon(Icons.timer_rounded),
                                    onPressed: _toggleAutoCapture,
                                  ),
                                  const SizedBox(height: 3),
                                  const Text('Auto', style: TextStyle(color: Colors.white70, fontSize: 11)),
                                ],
                              ),
                              GestureDetector(
                                onTap: _capturing ? null : _capture,
                                child: Container(
                                  width: 72,
                                  height: 72,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(color: Colors.white, width: 4),
                                    color: _capturing ? Colors.white38 : Colors.white24,
                                  ),
                                  child: Center(
                                    child: Container(
                                      width: 54,
                                      height: 54,
                                      decoration: const BoxDecoration(
                                        color: Colors.white,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (!widget.singleShot)
                                FilledButton(
                                  onPressed: _captured.isEmpty
                                      ? null
                                      : () => Navigator.pop(context, _captured),
                                  child: Text('Done (${_captured.length})'),
                                )
                              else
                                IconButton(
                                  tooltip: 'System Camera',
                                  icon: const Icon(Icons.photo_camera_back, color: Colors.white70),
                                  onPressed: _fallbackSystemCamera,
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
