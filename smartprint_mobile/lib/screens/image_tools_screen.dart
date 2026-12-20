import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/image_tools_service.dart';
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

  PhotoFitMode _fitMode = PhotoFitMode.fit;
  bool _landscape = false;
  int _photosPerPage = 1;
  bool _grayscale = true;
  bool _busy = false;

  Future<void> _addPhotos() async {
    final picked = await _picker.pickMultiImage(imageQuality: 95);
    if (picked.isEmpty) return;
    setState(() => _photos.addAll(picked.map((x) => File(x.path))));
  }

  Future<void> _cropAt(int idx) async {
    final cropped = await _service.cropImage(_photos[idx]);
    if (cropped != null) setState(() => _photos[idx] = cropped);
  }

  Future<void> _rotateAt(int idx) async {
    final rotated = await _service.rotateImage(_photos[idx], 90);
    setState(() => _photos[idx] = rotated);
  }

  Future<void> _convertAndPrint() async {
    if (_photos.isEmpty) return;
    setState(() => _busy = true);
    try {
      final pdfFile = await _service.photosToPdf(
        photos: _photos,
        fitMode: _fitMode,
        landscape: _landscape,
        photosPerPage: _photosPerPage,
        grayscale: _grayscale,
      );
      final doc = await context
          .read<AppState>()
          .registerGeneratedPdf(pdfFile, 'photos_${_photosPerPage}up.pdf');
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Image Printing Tools'),
        actions: [
          IconButton(icon: const Icon(Icons.add_photo_alternate), onPressed: _addPhotos),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Layout Options', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  SegmentedButton<PhotoFitMode>(
                    segments: const [
                      ButtonSegment(value: PhotoFitMode.fit, label: Text('Fit to Page')),
                      ButtonSegment(value: PhotoFitMode.fill, label: Text('Fill Page')),
                    ],
                    selected: {_fitMode},
                    onSelectionChanged: (s) => setState(() => _fitMode = s.first),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [1, 2, 4].map((n) {
                      return ChoiceChip(
                        label: Text('$n per page'),
                        selected: _photosPerPage == n,
                        onSelected: (_) => setState(() => _photosPerPage = n),
                      );
                    }).toList(),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Landscape orientation'),
                    value: _landscape,
                    onChanged: (v) => setState(() => _landscape = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Convert to Black & White (LaserJet)'),
                    value: _grayscale,
                    onChanged: (v) => setState(() => _grayscale = v),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_photos.isEmpty)
            FilledButton.tonalIcon(
              onPressed: _addPhotos,
              icon: const Icon(Icons.add_a_photo),
              label: const Text('Pick Photos'),
            )
          else ...[
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: 0.82,
              ),
              itemCount: _photos.length,
              itemBuilder: (_, idx) => Card(
                clipBehavior: Clip.antiAlias,
                child: Column(
                  children: [
                    Expanded(
                      child: Image.file(
                        _photos[idx],
                        width: double.infinity,
                        fit: _fitMode == PhotoFitMode.fill ? BoxFit.cover : BoxFit.contain,
                      ),
                    ),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          tooltip: 'Crop',
                          icon: const Icon(Icons.crop, size: 19),
                          onPressed: () => _cropAt(idx),
                        ),
                        IconButton(
                          tooltip: 'Rotate',
                          icon: const Icon(Icons.rotate_right, size: 19),
                          onPressed: () => _rotateAt(idx),
                        ),
                        IconButton(
                          tooltip: 'Remove',
                          icon: const Icon(Icons.delete_outline, size: 19),
                          onPressed: () => setState(() => _photos.removeAt(idx)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _convertAndPrint,
              icon: const Icon(Icons.picture_as_pdf),
              label: Text(_busy ? 'Generating PDF...' : 'Convert to PDF & Print'),
            ),
          ],
        ],
      ),
    );
  }
}
