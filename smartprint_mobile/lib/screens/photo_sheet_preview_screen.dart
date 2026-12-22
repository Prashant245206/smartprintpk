import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../providers/app_state.dart';
import '../services/photo_studio_service.dart';
import '../theme/app_theme.dart';
import 'print_settings_screen.dart';

/// Live zoomable print sheet preview showing exact physical photo dimensions,
/// borders, margins, spacing, cutting guides, multi-sheet switcher, and
/// real printer-driver media mapping. Returning preserves full Photo Studio state.
class PhotoSheetPreviewScreen extends StatefulWidget {
  final File inputFile;
  final PhotoEditParams params;
  final PersonAlphaMask? mask;
  final PhotoSheetPlan plan;
  final Uint8List previewPhotoBytes;
  final PhotoFinishOption finish;
  final bool showCutGuides;
  final int dpi;
  final String paperLabel;

  const PhotoSheetPreviewScreen({
    super.key,
    required this.inputFile,
    required this.params,
    required this.mask,
    required this.plan,
    required this.previewPhotoBytes,
    required this.finish,
    required this.showCutGuides,
    required this.dpi,
    required this.paperLabel,
  });

  @override
  State<PhotoSheetPreviewScreen> createState() => _PhotoSheetPreviewScreenState();
}

class _PhotoSheetPreviewScreenState extends State<PhotoSheetPreviewScreen> {
  final _studio = PhotoStudioService();
  int _activeSheet = 0;
  late int _selectedDpi;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _selectedDpi = widget.dpi;
  }

  Future<File> _buildPdf() => _studio.buildPrintSheetPdf(
        inputFile: widget.inputFile,
        params: widget.params,
        mask: widget.mask,
        plan: widget.plan,
        dpi: _selectedDpi,
        showCutGuides: widget.showCutGuides,
      );

  Future<void> _exportAndPrint() async {
    setState(() => _busy = true);
    try {
      final state = context.read<AppState>();
      final pdf = await _buildPdf();
      final doc = await state.registerGeneratedPdf(
        pdf,
        'passport_${widget.plan.totalCopies}x_${_selectedDpi}dpi.pdf',
        category: 'photo_studio',
      );

      // Match exact sheet dimensions to printer driver paper name + orientation + actual physical scale
      final caps = state.selectedPrinter?.capabilities;
      if (caps != null) {
        final targetShort = math.min(widget.plan.paperWidthMm, widget.plan.paperHeightMm);
        final targetLong = math.max(widget.plan.paperWidthMm, widget.plan.paperHeightMm);
        String? matchedPaper;
        for (final ps in caps.paperSizes) {
          if (ps.widthMm != null && ps.heightMm != null) {
            final psShort = math.min(ps.widthMm!, ps.heightMm!);
            final psLong = math.max(ps.widthMm!, ps.heightMm!);
            if ((psShort - targetShort).abs() <= 6.0 && (psLong - targetLong).abs() <= 6.0) {
              matchedPaper = ps.name;
              break;
            }
          }
        }
        final matchedMedia = widget.finish.matchDriverMedia(caps.mediaTypes);
        final supports600 = caps.maxDpi >= 600;
        final desiredDpi = _selectedDpi == 600 && supports600 ? 600 : 300;
        final isPhotoPaper = targetShort < 140; // e.g., 4x6 or 5x7
        await state.updateSettings(
          state.currentSettings.copyWith(
            paperSize: matchedPaper ?? state.currentSettings.paperSize,
            orientation: widget.plan.landscape ? 'landscape' : 'portrait',
            mediaType: matchedMedia ?? state.currentSettings.mediaType,
            quality: caps.qualityModes.contains('photo')
                ? 'photo'
                : (caps.qualityModes.contains('high') ? 'high' : state.currentSettings.quality),
            colorMode: caps.supportsColor ? 'color' : 'monochrome',
            renderDpi: desiredDpi,
            scaling: 'actual', // Critical: preserves exact physical photo mm dimensions!
            borderless: matchedPaper != null && isPhotoPaper && caps.supportsBorderless,
            marginMm: 0.0,
          ),
        );
      }

      if (!mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => PrintSettingsScreen(document: doc)),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Sheet export failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveOrShare({required bool share}) async {
    setState(() => _busy = true);
    try {
      final state = context.read<AppState>();
      final pdf = await _buildPdf();
      final doc = await state.registerGeneratedPdf(
        pdf,
        'passport_${widget.plan.totalCopies}x_${_selectedDpi}dpi.pdf',
        category: 'photo_studio',
      );
      if (!mounted) return;
      if (share) {
        await Share.shareXFiles([XFile(pdf.path)], text: doc.name);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved ${doc.name} (${doc.formattedSize})')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final plan = widget.plan;
    final sheetRects = plan.sheets.isEmpty
        ? const <PlacedPhotoRect>[]
        : plan.sheets[_activeSheet.clamp(0, plan.sheets.length - 1)];

    final caps = state.selectedPrinter?.capabilities;
    final matchedMedia = caps != null ? widget.finish.matchDriverMedia(caps.mediaTypes) : null;
    final supports600 = (caps?.maxDpi ?? 0) >= 600;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sheet Preview'),
        actions: [
          IconButton(
            tooltip: 'Share PDF',
            icon: const Icon(Icons.share_outlined),
            onPressed: _busy ? null : () => _saveOrShare(share: true),
          ),
          IconButton(
            tooltip: 'Save PDF',
            icon: const Icon(Icons.save_alt_rounded),
            onPressed: _busy ? null : () => _saveOrShare(share: false),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_busy) const LinearProgressIndicator(),
          // Info bar
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            color: Theme.of(context).cardTheme.color,
            child: Wrap(
              spacing: 12,
              runSpacing: 6,
              children: [
                _statChip(Icons.aspect_ratio_rounded,
                    '${plan.photoWidthMm.toStringAsFixed(1)}×${plan.photoHeightMm.toStringAsFixed(1)} mm'),
                _statChip(Icons.description_outlined,
                    '${widget.paperLabel} (${plan.landscape ? "Land." : "Port."})'),
                _statChip(Icons.grid_view_rounded,
                    '${plan.totalCopies} copies • ${plan.totalSheets} sheet${plan.totalSheets == 1 ? "" : "s"}'),
                _statChip(Icons.margin_rounded,
                    'M ${plan.marginMm.round()}mm • Gap ${plan.spacingMm.toStringAsFixed(1)}mm'),
              ],
            ),
          ),

          // Multi-sheet selector
          if (plan.totalSheets > 1)
            SizedBox(
              height: 44,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                scrollDirection: Axis.horizontal,
                itemCount: plan.totalSheets,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (_, i) => ChoiceChip(
                  label: Text('Sheet ${i + 1} (${plan.sheets[i].length})'),
                  selected: _activeSheet == i,
                  onSelected: (_) => setState(() => _activeSheet = i),
                ),
              ),
            ),

          // Zoomable Live Sheet Canvas
          Expanded(
            child: Container(
              color: const Color(0xFF0E1525),
              child: InteractiveViewer(
                minScale: 0.7,
                maxScale: 4.5,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: AspectRatio(
                      aspectRatio: plan.paperWidthMm / math.max(1.0, plan.paperHeightMm),
                      child: LayoutBuilder(
                        builder: (ctx, box) {
                          final scale = box.maxWidth / plan.paperWidthMm;
                          final hasBorder = widget.params.borderStyle != PhotoBorderStyle.none &&
                              widget.params.borderThicknessMm > 0;
                          final borderCol = Color(widget.params.effectiveBorderColorArgb);
                          final borderPx = widget.params.borderThicknessMm * scale;

                          return Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withOpacity(0.45),
                                  blurRadius: 18,
                                  offset: const Offset(0, 8),
                                ),
                              ],
                            ),
                            child: Stack(
                              children: [
                                for (final r in sheetRects)
                                  Positioned(
                                    left: r.xMm * scale,
                                    top: r.yMm * scale,
                                    width: r.widthMm * scale,
                                    height: r.heightMm * scale,
                                    child: Container(
                                      decoration: BoxDecoration(
                                        border: hasBorder
                                            ? Border.all(color: borderCol, width: borderPx)
                                            : null,
                                      ),
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          Image.memory(widget.previewPhotoBytes, fit: BoxFit.fill),
                                          if (widget.showCutGuides)
                                            Container(
                                              decoration: BoxDecoration(
                                                border: Border.all(
                                                  color: Colors.black45,
                                                  width: 0.6,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // Bottom Print Control Bar (protected by SafeArea)
          SafeArea(
            top: false,
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: BoxDecoration(
              color: Theme.of(context).cardTheme.color,
              border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        matchedMedia != null
                            ? '${widget.finish.label} → Driver: $matchedMedia'
                            : '${widget.finish.label} (select paper type on driver if needed)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    SegmentedButton<int>(
                      segments: [
                        const ButtonSegment(value: 300, label: Text('300')),
                        ButtonSegment(
                          value: 600,
                          enabled: supports600 || caps == null,
                          label: const Text('600 DPI'),
                        ),
                      ],
                      selected: {_selectedDpi},
                      onSelectionChanged: (s) => setState(() => _selectedDpi = s.first),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Back to Edit'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _exportAndPrint,
                        icon: const Icon(Icons.print_rounded, size: 18),
                        label: Text(
                          _busy ? 'Rendering Sheet...' : 'Print Sheet',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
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

  Widget _statChip(IconData icon, String label) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 13, color: AppTheme.primary),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600)),
      ],
    );
  }
}
