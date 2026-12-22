import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pdf/pdf.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/image_tools_service.dart';
import '../theme/app_theme.dart';
import 'perspective_crop_screen.dart';
import 'print_settings_screen.dart';

class ImageToolsScreen extends StatefulWidget {
  const ImageToolsScreen({super.key});

  @override
  State<ImageToolsScreen> createState() => _ImageToolsScreenState();
}

class _ImageToolsScreenState extends State<ImageToolsScreen> {
  final _picker = ImagePicker();
  final _service = ImageToolsService();
  final List<File> _photos = [];

  CollageLayout _layout = CollageLayout.threeHero;
  PhotoFitMode _fitMode = PhotoFitMode.fill;
  bool _landscape = false;
  bool _grayscale = false;
  bool _highQuality = true;
  double _spacingPt = 8.0;
  double _marginPt = 16.0;
  String _sheetSize = 'A4';
  bool _busy = false;

  PdfPageFormat _selectedFormat() {
    switch (_sheetSize) {
      case 'A5':
        return PdfPageFormat.a5;
      case 'Letter':
        return PdfPageFormat.letter;
      case '4×6 Photo':
        return const PdfPageFormat(4 * PdfPageFormat.inch, 6 * PdfPageFormat.inch);
      default:
        return PdfPageFormat.a4;
    }
  }

  Future<void> _addGalleryPhotos() async {
    final picked = await _picker.pickMultiImage(imageQuality: 95);
    if (picked.isEmpty) return;
    setState(() {
      _photos.addAll(picked.map((x) => File(x.path)));
      if (_photos.length == 1 && _layout != CollageLayout.single) {
        _layout = CollageLayout.single;
      } else if (_photos.length == 2) {
        _layout = CollageLayout.two;
      } else if (_photos.length == 3 && _layout.photosPerPage != 3) {
        _layout = CollageLayout.threeHero;
      } else if (_photos.length == 4 && _layout.photosPerPage < 4) {
        _layout = CollageLayout.fourGrid;
      }
    });
  }

  Future<void> _takeCameraPhoto() async {
    final shot = await _picker.pickImage(source: ImageSource.camera, imageQuality: 95);
    if (shot == null) return;
    setState(() => _photos.add(File(shot.path)));
  }

  Future<void> _cropAt(int idx) async {
    final cropped = await Navigator.of(context).push<File>(
      MaterialPageRoute(
        builder: (_) => PerspectiveCropScreen(
          imageFile: _photos[idx],
          title: 'Crop Photo',
          lockRectangle: true,
        ),
      ),
    );
    if (cropped != null && mounted) setState(() => _photos[idx] = cropped);
  }

  Future<void> _rotateAt(int idx) async {
    setState(() => _busy = true);
    try {
      final rotated = await _service.rotateImage(_photos[idx], 90);
      setState(() => _photos[idx] = rotated);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _movePhoto(int from, int to) {
    if (to < 0 || to >= _photos.length) return;
    setState(() {
      final item = _photos.removeAt(from);
      _photos.insert(to, item);
    });
  }

  Future<void> _convertAndPrint() async {
    if (_photos.isEmpty) return;
    setState(() => _busy = true);
    try {
      final pdfFile = await _service.photosToPdf(
        photos: _photos,
        fitMode: _fitMode,
        landscape: _landscape,
        layout: _layout,
        grayscale: _grayscale,
        spacingPt: _spacingPt,
        marginPt: _marginPt,
        maxDimension: _highQuality ? 2200 : 1400,
        baseFormat: _selectedFormat(),
      );
      final doc = await context.read<AppState>().registerGeneratedPdf(
            pdfFile,
            'collage_${_layout.photosPerPage}up_${_sheetSize.replaceAll(' ', '')}.pdf',
          );
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to build collage: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final perPage = _layout.photosPerPage;
    final sheetCount = _photos.isEmpty ? 0 : (_photos.length / perPage).ceil();
    final previewChunk = _photos.take(perPage).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Photo Collage Studio', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            tooltip: 'Camera',
            icon: const Icon(Icons.photo_camera_outlined),
            onPressed: _takeCameraPhoto,
          ),
          IconButton(
            tooltip: 'Add photos',
            icon: const Icon(Icons.add_photo_alternate_outlined),
            onPressed: _addGalleryPhotos,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
        children: [
          // Live WYSIWYG Sheet Preview
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Live Sheet Preview',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withOpacity(0.16),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          _photos.isEmpty
                              ? '$_sheetSize • ${_layout.label}'
                              : '${_photos.length} photo(s) → $sheetCount sheet(s)',
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.primaryLight,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Center(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      width: _landscape ? 290 : 206,
                      height: _landscape ? 206 : 290,
                      padding: EdgeInsets.all(math.max(2, _marginPt * 0.45)),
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
                      child: _buildPreviewContent(previewChunk),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // Add Photos CTA when empty or compact bar when populated
          if (_photos.isEmpty)
            Container(
              decoration: BoxDecoration(
                gradient: AppTheme.heroGradient,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: _addGalleryPhotos,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18, horizontal: 20),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add_photo_alternate, color: Colors.white),
                        SizedBox(width: 10),
                        Text(
                          'Select Photos for Collage / Print',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else ...[
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _addGalleryPhotos,
                    icon: const Icon(Icons.add_photo_alternate, size: 18),
                    label: const Text('Add More'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _takeCameraPhoto,
                    icon: const Icon(Icons.camera_alt, size: 18),
                    label: const Text('Camera'),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),

          // Collage Layout Selector (1, 2, 3 Hero, 3 Strip, 4, 6, 9)
          const Text(
            'Collage Layout',
            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 76,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: CollageLayout.values.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final l = CollageLayout.values[idx];
                final selected = _layout == l;
                return InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => setState(() => _layout = l),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    width: 72,
                    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                    decoration: BoxDecoration(
                      color: selected
                          ? AppTheme.primary.withOpacity(0.18)
                          : Theme.of(context).cardTheme.color,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: selected ? AppTheme.primary : AppTheme.borderDark,
                        width: selected ? 2 : 1,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _MiniLayoutGlyph(layout: l, active: selected),
                        const SizedBox(height: 6),
                        Text(
                          l.label,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                            color: selected ? AppTheme.primaryLight : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 14),

          // Sheet & Crop Style Options
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField<String>(
                          value: _sheetSize,
                          decoration: const InputDecoration(labelText: 'Sheet Size'),
                          items: const ['A4', 'A5', 'Letter', '4×6 Photo']
                              .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                              .toList(),
                          onChanged: (v) {
                            if (v != null) setState(() => _sheetSize = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: SegmentedButton<PhotoFitMode>(
                          segments: const [
                            ButtonSegment(value: PhotoFitMode.fill, label: Text('Fill')),
                            ButtonSegment(value: PhotoFitMode.fit, label: Text('Fit')),
                          ],
                          selected: {_fitMode},
                          onSelectionChanged: (s) => setState(() => _fitMode = s.first),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Gap between photos', style: TextStyle(fontSize: 13)),
                      Text('${_spacingPt.round()} pt', style: const TextStyle(fontWeight: FontWeight.w600)),
                    ],
                  ),
                  Slider(
                    min: 0,
                    max: 24,
                    divisions: 12,
                    value: _spacingPt,
                    onChanged: (v) => setState(() => _spacingPt = v),
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('White sheet border', style: TextStyle(fontSize: 13)),
                      Text('${_marginPt.round()} pt', style: const TextStyle(fontWeight: FontWeight.w600)),
                    ],
                  ),
                  Slider(
                    min: 0,
                    max: 36,
                    divisions: 12,
                    value: _marginPt,
                    onChanged: (v) => setState(() => _marginPt = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Landscape sheet'),
                    value: _landscape,
                    onChanged: (v) => setState(() => _landscape = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Fast High-Res Photo (up to 2200px)'),
                    subtitle: const Text('Off = ultra-fast compact draft'),
                    value: _highQuality,
                    onChanged: (v) => setState(() => _highQuality = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Black & White (for LaserJet)'),
                    value: _grayscale,
                    onChanged: (v) => setState(() => _grayscale = v),
                  ),
                ],
              ),
            ),
          ),

          if (_photos.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              'Selected Photos (${_photos.length}) — Tap Crop or Reorder',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 8),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 0.78,
              ),
              itemCount: _photos.length,
              itemBuilder: (_, idx) => Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    Expanded(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          ColorFiltered(
                            colorFilter: _grayscale
                                ? const ColorFilter.mode(Colors.grey, BlendMode.saturation)
                                : const ColorFilter.mode(Colors.transparent, BlendMode.multiply),
                            child: Image.file(
                              _photos[idx],
                              fit: BoxFit.cover,
                            ),
                          ),
                          Positioned(
                            top: 6,
                            left: 6,
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.65),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                '#${idx + 1}',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            top: 2,
                            right: 2,
                            child: IconButton.filledTonal(
                              visualDensity: VisualDensity.compact,
                              style: IconButton.styleFrom(
                                backgroundColor: Colors.black.withOpacity(0.6),
                                foregroundColor: Colors.white,
                              ),
                              icon: const Icon(Icons.close, size: 15),
                              onPressed: () => setState(() => _photos.removeAt(idx)),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          tooltip: 'Crop',
                          icon: const Icon(Icons.crop, size: 19),
                          onPressed: _busy ? null : () => _cropAt(idx),
                        ),
                        IconButton(
                          tooltip: 'Rotate 90°',
                          icon: const Icon(Icons.rotate_right, size: 19),
                          onPressed: _busy ? null : () => _rotateAt(idx),
                        ),
                        IconButton(
                          tooltip: 'Move left',
                          icon: const Icon(Icons.chevron_left, size: 20),
                          onPressed: idx > 0 ? () => _movePhoto(idx, idx - 1) : null,
                        ),
                        IconButton(
                          tooltip: 'Move right',
                          icon: const Icon(Icons.chevron_right, size: 20),
                          onPressed: idx < _photos.length - 1 ? () => _movePhoto(idx, idx + 1) : null,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
              onPressed: _busy ? null : _convertAndPrint,
              icon: const Icon(Icons.print),
              label: Text(
                _busy
                    ? 'Building Collage PDF (Fast Isolate)...'
                    : 'Create Collage & Print ($sheetCount sheet${sheetCount == 1 ? "" : "s"})',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ],
        ),
      ),
    );
  }

  Widget _previewSlot(List<File> files, int index) {
    final fit = _fitMode == PhotoFitMode.fill ? BoxFit.cover : BoxFit.contain;
    if (index >= files.length) {
      return Container(
        decoration: BoxDecoration(
          color: const Color(0xFFE2E8F0),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Center(
          child: Icon(Icons.photo_outlined, size: 20, color: Colors.blueGrey.shade400),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: ColorFiltered(
        colorFilter: _grayscale
            ? const ColorFilter.mode(Colors.grey, BlendMode.saturation)
            : const ColorFilter.mode(Colors.transparent, BlendMode.multiply),
        child: Image.file(files[index], fit: fit),
      ),
    );
  }

  Widget _buildPreviewContent(List<File> files) {
    final g = math.max(0.0, _spacingPt * 0.4);
    switch (_layout) {
      case CollageLayout.single:
        return _previewSlot(files, 0);

      case CollageLayout.two:
        final children = [
          Expanded(child: _previewSlot(files, 0)),
          if (g > 0) _landscape ? SizedBox(width: g) : SizedBox(height: g),
          Expanded(child: _previewSlot(files, 1)),
        ];
        return _landscape
            ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);

      case CollageLayout.threeHero:
        if (_landscape) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 3, child: _previewSlot(files, 0)),
              if (g > 0) SizedBox(width: g),
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _previewSlot(files, 1)),
                    if (g > 0) SizedBox(height: g),
                    Expanded(child: _previewSlot(files, 2)),
                  ],
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 3, child: _previewSlot(files, 0)),
            if (g > 0) SizedBox(height: g),
            Expanded(
              flex: 2,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _previewSlot(files, 1)),
                  if (g > 0) SizedBox(width: g),
                  Expanded(child: _previewSlot(files, 2)),
                ],
              ),
            ),
          ],
        );

      case CollageLayout.threeStrip:
        final children = [
          Expanded(child: _previewSlot(files, 0)),
          if (g > 0) _landscape ? SizedBox(width: g) : SizedBox(height: g),
          Expanded(child: _previewSlot(files, 1)),
          if (g > 0) _landscape ? SizedBox(width: g) : SizedBox(height: g),
          Expanded(child: _previewSlot(files, 2)),
        ];
        return _landscape
            ? Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)
            : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);

      case CollageLayout.fourGrid:
        return GridView.count(
          crossAxisCount: 2,
          crossAxisSpacing: g,
          mainAxisSpacing: g,
          physics: const NeverScrollableScrollPhysics(),
          children: List.generate(4, (i) => _previewSlot(files, i)),
        );

      case CollageLayout.sixGrid:
        return GridView.count(
          crossAxisCount: _landscape ? 3 : 2,
          crossAxisSpacing: g,
          mainAxisSpacing: g,
          physics: const NeverScrollableScrollPhysics(),
          children: List.generate(6, (i) => _previewSlot(files, i)),
        );

      case CollageLayout.nineGrid:
        return GridView.count(
          crossAxisCount: 3,
          crossAxisSpacing: g,
          mainAxisSpacing: g,
          physics: const NeverScrollableScrollPhysics(),
          children: List.generate(9, (i) => _previewSlot(files, i)),
        );
    }
  }
}

class _MiniLayoutGlyph extends StatelessWidget {
  final CollageLayout layout;
  final bool active;

  const _MiniLayoutGlyph({required this.layout, required this.active});

  Widget _box() => Expanded(
        child: Container(
          decoration: BoxDecoration(
            color: active ? AppTheme.primaryLight : Colors.blueGrey.shade400,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    Widget body;
    switch (layout) {
      case CollageLayout.single:
        body = Column(children: [_box()]);
        break;
      case CollageLayout.two:
        body = Column(children: [_box(), const SizedBox(height: 2), _box()]);
        break;
      case CollageLayout.threeHero:
        body = Column(children: [
          Expanded(flex: 3, child: Row(children: [_box()])),
          const SizedBox(height: 2),
          Expanded(flex: 2, child: Row(children: [_box(), const SizedBox(width: 2), _box()])),
        ]);
        break;
      case CollageLayout.threeStrip:
        body = Column(children: [_box(), const SizedBox(height: 2), _box(), const SizedBox(height: 2), _box()]);
        break;
      case CollageLayout.fourGrid:
        body = Column(children: [
          Expanded(child: Row(children: [_box(), const SizedBox(width: 2), _box()])),
          const SizedBox(height: 2),
          Expanded(child: Row(children: [_box(), const SizedBox(width: 2), _box()])),
        ]);
        break;
      case CollageLayout.sixGrid:
        body = Column(children: [
          Expanded(child: Row(children: [_box(), const SizedBox(width: 2), _box()])),
          const SizedBox(height: 2),
          Expanded(child: Row(children: [_box(), const SizedBox(width: 2), _box()])),
          const SizedBox(height: 2),
          Expanded(child: Row(children: [_box(), const SizedBox(width: 2), _box()])),
        ]);
        break;
      case CollageLayout.nineGrid:
        body = Column(children: [
          Expanded(child: Row(children: [_box(), const SizedBox(width: 1.5), _box(), const SizedBox(width: 1.5), _box()])),
          const SizedBox(height: 1.5),
          Expanded(child: Row(children: [_box(), const SizedBox(width: 1.5), _box(), const SizedBox(width: 1.5), _box()])),
          const SizedBox(height: 1.5),
          Expanded(child: Row(children: [_box(), const SizedBox(width: 1.5), _box(), const SizedBox(width: 1.5), _box()])),
        ]);
        break;
    }
    return SizedBox(width: 24, height: 30, child: body);
  }
}
