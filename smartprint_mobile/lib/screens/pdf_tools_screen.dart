import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_state.dart';
import '../services/pdf_tools_service.dart';
import 'aadhaar_card_screen.dart';
import 'document_scanner_screen.dart';
import 'eaadhaar_screen.dart';
import 'image_tools_screen.dart';
import 'photo_studio_screen.dart';
import 'print_settings_screen.dart';

/// Complete ClearScanner-style Tools Suite (100% on-device):
/// - Document Scanner (Camera/Gallery -> Magic Color / B&W Crisp -> Multi-page PDF)
/// - Aadhaar / ID Card Both-Side Print (auto-crop, brightness/contrast, 1/2/4 sets)
/// - Multiple Images -> PDF
/// - Merge PDFs
/// - Split / Reorder / Rotate / Remove Pages
/// - Compress PDF (High / Balanced / Small)
/// - Photo Collage Studio (1/2/3/4/6/9 exact grid)
class PdfToolsScreen extends StatefulWidget {
  const PdfToolsScreen({super.key});

  @override
  State<PdfToolsScreen> createState() => _PdfToolsScreenState();
}

class _PdfToolsScreenState extends State<PdfToolsScreen> {
  final _service = PdfToolsService();
  File? _activePdf;
  List<PdfPageThumb> _pages = [];
  bool _busy = false;
  String? _status;

  Future<void> _loadPdf() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.single.path == null) return;
    setState(() {
      _busy = true;
      _status = 'Rendering page thumbnails on-device...';
    });
    try {
      final f = File(res.files.single.path!);
      final thumbs = await _service.renderPdfPages(f, dpi: 90);
      setState(() {
        _activePdf = f;
        _pages = thumbs;
        _status = 'Loaded ${thumbs.length} pages. Tap checkbox to keep/remove, drag to reorder.';
      });
    } catch (e) {
      setState(() => _status = 'Error: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _mergePdfs() async {
    final res = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.length < 2) {
      setState(() => _status = 'Pick at least 2 PDFs to merge.');
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Merging ${res.files.length} PDFs on-device...';
    });
    try {
      final files = res.files.where((f) => f.path != null).map((f) => File(f.path!)).toList();
      final merged = await _service.mergePdfs(files);
      final doc = await context.read<AppState>().registerGeneratedPdf(merged, 'merged_document.pdf');
      setState(() => _status = 'Merged PDF saved (${doc.formattedSize}).');
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      setState(() => _status = 'Merge failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _compressPdfDialog() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.single.path == null) return;
    final target = File(res.files.single.path!);

    if (!mounted) return;
    final level = await showDialog<String>(
      context: context,
      builder: (_) => SimpleDialog(
        title: const Text('Choose Compression Level'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'high'),
            child: const Text('Light (150 DPI • crisp text & photos)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'balanced'),
            child: const Text('Balanced (110 DPI • recommended)'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'small'),
            child: const Text('Maximum (85 DPI • smallest file size)'),
          ),
        ],
      ),
    );
    if (level == null) return;

    final dpi = level == 'high' ? 150.0 : level == 'small' ? 85.0 : 110.0;
    final jpgQ = level == 'high' ? 75 : level == 'small' ? 42 : 55;

    setState(() {
      _busy = true;
      _status = 'Compressing PDF on-device...';
    });
    try {
      final out = await _service.compressPdf(target, dpi: dpi, jpegQuality: jpgQ);
      final doc = await context.read<AppState>().registerGeneratedPdf(out, 'compressed.pdf');
      setState(() => _status = 'Compressed PDF ready (${doc.formattedSize}).');
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      setState(() => _status = 'Compress failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _exportEditedAndPrint() async {
    if (_pages.isEmpty || _activePdf == null) return;
    setState(() {
      _busy = true;
      _status = 'Building edited PDF on-device...';
    });
    try {
      final out = await _service.buildPdfFromPages(
        pages: _pages,
        prefix: 'edited',
        sourcePdfForHighRes: _activePdf,
      );
      final doc = await context.read<AppState>().registerGeneratedPdf(out, 'edited_pdf.pdf');
      setState(() => _status = 'Ready (${doc.formattedSize}).');
      if (mounted) {
        Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
        );
      }
    } catch (e) {
      setState(() => _status = 'Export failed: $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Scanner & PDF Tools', style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
        children: [
          // ClearScanner-style Tools Grid
          GridView.count(
            crossAxisCount: 2,
            crossAxisSpacing: 10,
            mainAxisSpacing: 10,
            childAspectRatio: 1.48,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            children: [
              _ToolCard(
                icon: Icons.badge_rounded,
                title: 'Aadhaar / ID Card',
                subtitle: 'Both sides on 1 page',
                color: const Color(0xFF0EA5E9),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const AadhaarCardScreen()),
                ),
              ),
              _ToolCard(
                icon: Icons.picture_as_pdf_rounded,
                title: 'e-Aadhaar PDF Print',
                subtitle: 'Unlock, crop & HQ print',
                color: const Color(0xFF0D9488),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const EAadhaarScreen()),
                ),
              ),
              _ToolCard(
                icon: Icons.document_scanner_rounded,
                title: 'Scan Document',
                subtitle: 'Camera + Magic Color',
                color: const Color(0xFF7C3AED),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const DocumentScannerScreen()),
                ),
              ),
              _ToolCard(
                icon: Icons.merge_type_rounded,
                title: 'Merge PDFs',
                subtitle: 'Combine 2+ PDF files',
                color: const Color(0xFF2563EB),
                onTap: _busy ? null : _mergePdfs,
              ),
              _ToolCard(
                icon: Icons.edit_document,
                title: 'Edit / Split PDF',
                subtitle: 'Rotate, reorder & remove',
                color: const Color(0xFF10B981),
                onTap: _busy ? null : _loadPdf,
              ),
              _ToolCard(
                icon: Icons.compress_rounded,
                title: 'Compress PDF',
                subtitle: 'Shrink file size fast',
                color: const Color(0xFFF59E0B),
                onTap: _busy ? null : _compressPdfDialog,
              ),
              _ToolCard(
                icon: Icons.portrait_rounded,
                title: 'Photo Studio',
                subtitle: 'Passport, AI BG & sheets',
                color: const Color(0xFFDB2777),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const PhotoStudioScreen()),
                ),
              ),
              _ToolCard(
                icon: Icons.grid_view_rounded,
                title: 'Photo Collage',
                subtitle: '2, 3, 4, 6, 9 per sheet',
                color: const Color(0xFFEC4899),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const ImageToolsScreen()),
                ),
              ),
            ],
          ),

          if (_busy) ...[
            const SizedBox(height: 14),
            const LinearProgressIndicator(),
          ],
          if (_status != null) ...[
            const SizedBox(height: 10),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_status!, style: Theme.of(context).textTheme.bodySmall),
              ),
            ),
          ],

          if (_pages.isNotEmpty) ...[
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Pages (${_pages.where((p) => p.selected).length}/${_pages.length} kept)',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                FilledButton.icon(
                  onPressed: _busy ? null : _exportEditedAndPrint,
                  icon: const Icon(Icons.print),
                  label: const Text('Export & Print'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _pages.length,
              onReorder: (oldIdx, newIdx) {
                setState(() {
                  if (newIdx > oldIdx) newIdx -= 1;
                  final item = _pages.removeAt(oldIdx);
                  _pages.insert(newIdx, item);
                });
              },
              itemBuilder: (_, idx) {
                final pg = _pages[idx];
                return Card(
                  key: ValueKey('pg_${pg.originalIndex}_$idx'),
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: Transform.rotate(
                      angle: pg.rotationDegrees * 3.14159265 / 180,
                      child: Image.memory(pg.pngBytes, width: 42, height: 56, fit: BoxFit.contain),
                    ),
                    title: Text('Page ${pg.originalIndex + 1}'),
                    subtitle: Text(
                      '${pg.selected ? "Included" : "Removed"} • ${pg.rotationDegrees}°',
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Rotate 90°',
                          icon: const Icon(Icons.rotate_right),
                          onPressed: () => setState(() {
                            pg.rotationDegrees = (pg.rotationDegrees + 90) % 360;
                          }),
                        ),
                        Checkbox(
                          value: pg.selected,
                          onChanged: (v) => setState(() => pg.selected = v ?? true),
                        ),
                        const Icon(Icons.drag_handle),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback? onTap;

  const _ToolCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: color.withOpacity(0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(height: 10),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
