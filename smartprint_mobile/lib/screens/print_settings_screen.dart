import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/document_item.dart';
import '../models/print_settings.dart';
import '../models/printer_info.dart';
import '../providers/app_state.dart';
import '../theme/app_theme.dart';
import '../widgets/printer_picker_sheet.dart';

class PrintSettingsScreen extends StatefulWidget {
  final DocumentItem document;

  const PrintSettingsScreen({super.key, required this.document});

  @override
  State<PrintSettingsScreen> createState() => _PrintSettingsScreenState();
}

class _PrintSettingsScreenState extends State<PrintSettingsScreen> {
  late PrintSettings _settings;
  late TextEditingController _rangeCtrl;

  @override
  void initState() {
    super.initState();
    final state = context.read<AppState>();
    _settings = state.selectedPrinter != null
        ? state.currentSettings.clampToCapabilities(state.selectedPrinter!.capabilities)
        : state.currentSettings;
    _rangeCtrl = TextEditingController(text: _settings.pageRange);
  }

  @override
  void dispose() {
    _rangeCtrl.dispose();
    super.dispose();
  }

  String _qualityLabel(String q) {
    switch (q) {
      case 'draft':
        return 'Draft';
      case 'normal':
        return 'Normal';
      case 'high':
        return 'High 300';
      case 'photo':
        return 'Photo 600';
      default:
        return q;
    }
  }

  double _paperAspect(PrinterCapabilities caps) {
    double w = 210.0;
    double h = 297.0;
    for (final ps in caps.paperSizes) {
      if (ps.name == _settings.paperSize && ps.widthMm != null && ps.heightMm != null) {
        w = ps.widthMm!;
        h = ps.heightMm!;
        break;
      }
    }
    final name = _settings.paperSize.toLowerCase();
    if (name.contains('4x6') || name.contains('4×6')) {
      w = 101.6;
      h = 152.4;
    } else if (name.contains('5x7') || name.contains('5×7')) {
      w = 127.0;
      h = 177.8;
    } else if (name.contains('a5')) {
      w = 148.0;
      h = 210.0;
    } else if (name.contains('letter')) {
      w = 215.9;
      h = 279.4;
    }
    final shortSide = math.min(w, h);
    final longSide = math.max(w, h);
    return _settings.orientation == 'landscape' ? (longSide / shortSide) : (shortSide / longSide);
  }

  static const ColorFilter _grayscaleFilter = ColorFilter.matrix([
    0.2126, 0.7152, 0.0722, 0, 0,
    0.2126, 0.7152, 0.0722, 0, 0,
    0.2126, 0.7152, 0.0722, 0, 0,
    0,      0,      0,      1, 0,
  ]);

  BoxFit _previewBoxFit() {
    switch (_settings.scaling) {
      case 'fill':
        return BoxFit.cover;
      case 'actual':
        return BoxFit.scaleDown;
      case 'fit':
      default:
        return BoxFit.contain;
    }
  }

  Widget _buildPaperPhotoPreview(File imgFile, PrinterCapabilities caps, {bool compact = true}) {
    final aspect = _paperAspect(caps);
    final isMono = _settings.colorMode == 'monochrome';
    final padFraction = _settings.borderless ? 0.0 : (_settings.marginMm / 210.0).clamp(0.0, 0.14);

    Widget imgWidget = Image.file(imgFile, fit: _previewBoxFit());
    if (isMono) {
      imgWidget = ColorFiltered(colorFilter: _grayscaleFilter, child: imgWidget);
    }

    return AspectRatio(
      aspectRatio: aspect,
      child: LayoutBuilder(
        builder: (ctx, box) {
          final pad = box.maxWidth * padFraction;
          return Container(
            padding: EdgeInsets.all(pad),
            decoration: BoxDecoration(
              color: Colors.white,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.4),
                  blurRadius: compact ? 10 : 18,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: ClipRect(child: imgWidget),
          );
        },
      ),
    );
  }

  void _openFullPhotoPrintPreview(File imgFile, PrinterCapabilities caps) {
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(14),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Photo Print Preview',
                          style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                        ),
                        Text(
                          '${_settings.paperSize} • ${_settings.orientation} • ${_settings.scaling.toUpperCase()} • ${_settings.colorMode == 'monochrome' ? 'B&W' : 'Color'}',
                          style: Theme.of(ctx).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Flexible(
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0E1525),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: InteractiveViewer(
                    minScale: 0.8,
                    maxScale: 4.5,
                    child: Center(child: _buildPaperPhotoPreview(imgFile, caps, compact: false)),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Done Preview'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final caps = state.selectedPrinter?.capabilities ?? const PrinterCapabilities();
    final papers = caps.paperSizes.map((e) => e.name).toList();
    if (papers.isEmpty) papers.addAll(['A4', 'A5', 'Letter']);
    final imageFile = widget.document.isImage ? File(widget.document.path) : null;
    final hasPhotoPreview = imageFile != null && imageFile.existsSync();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Print Settings'),
        actions: [
          IconButton(
            tooltip: 'Save as favourite preset',
            icon: const Icon(Icons.bookmark_add_outlined),
            onPressed: () => _promptSavePreset(context, state),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.description),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.document.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            Text(
                              '${state.selectedPrinter?.name ?? "No printer"} • ${widget.document.formattedSize}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final picked = await showPrinterPickerSheet(context, state);
                          if (picked != null && mounted) {
                            setState(() {
                              _settings = _settings.clampToCapabilities(picked.capabilities);
                            });
                          }
                        },
                        icon: const Icon(Icons.swap_horiz_rounded, size: 17),
                        label: const Text('Printer'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Chip(
                        visualDensity: VisualDensity.compact,
                        label: Text(caps.supportsColor ? 'Color & B&W' : 'Mono B&W', style: const TextStyle(fontSize: 11)),
                      ),
                      if (caps.maxDpi > 0)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text('Up to ${caps.maxDpi} DPI', style: const TextStyle(fontSize: 11)),
                        ),
                      if (caps.mediaTypes.isNotEmpty)
                        Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text('${caps.mediaTypes.length} media types', style: const TextStyle(fontSize: 11)),
                        ),
                      if (caps.supportsDuplex)
                        const Chip(
                          visualDensity: VisualDensity.compact,
                          label: Text('Duplex', style: TextStyle(fontSize: 11)),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (caps.driverNotes != null) ...[
            const SizedBox(height: 6),
            Text(caps.driverNotes!, style: Theme.of(context).textTheme.bodySmall),
          ],
          if (hasPhotoPreview) ...[
            const SizedBox(height: 12),
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.preview_rounded, size: 18, color: AppTheme.primary),
                            const SizedBox(width: 8),
                            Text(
                              'Print Preview (${_settings.paperSize})',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                            ),
                          ],
                        ),
                        TextButton.icon(
                          onPressed: () => _openFullPhotoPrintPreview(imageFile, caps),
                          icon: const Icon(Icons.zoom_in_rounded, size: 17),
                          label: const Text('Zoom'),
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _openFullPhotoPrintPreview(imageFile, caps),
                    child: Container(
                      width: double.infinity,
                      height: 190,
                      color: const Color(0xFF0E1525),
                      padding: const EdgeInsets.all(14),
                      child: Center(child: _buildPaperPhotoPreview(imageFile, caps)),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),

          // Copies
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Copies', style: TextStyle(fontWeight: FontWeight.w600)),
              Row(
                children: [
                  IconButton.filledTonal(
                    onPressed: _settings.copies > 1
                        ? () => setState(() => _settings = _settings.copyWith(copies: _settings.copies - 1))
                        : null,
                    icon: const Icon(Icons.remove),
                  ),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '${_settings.copies}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton.filledTonal(
                    onPressed: _settings.copies < caps.maxCopies
                        ? () => setState(() => _settings = _settings.copyWith(copies: _settings.copies + 1))
                        : null,
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),

          // Paper Size
          DropdownButtonFormField<String>(
            value: papers.contains(_settings.paperSize) ? _settings.paperSize : papers.first,
            decoration: const InputDecoration(labelText: 'Paper Size'),
            items: papers.map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
            onChanged: (v) {
              if (v != null) setState(() => _settings = _settings.copyWith(paperSize: v));
            },
          ),
          const SizedBox(height: 12),

          // Paper / Media Type (Plain, Glossy, Photographic, Matte, Heavy...)
          if (caps.mediaTypes.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              value: caps.mediaTypes.any((m) => m.name == _settings.mediaType)
                  ? _settings.mediaType
                  : '',
              decoration: const InputDecoration(labelText: 'Paper / Media Type'),
              items: [
                const DropdownMenuItem(value: '', child: Text('Driver Default')),
                ...caps.mediaTypes.map((m) => DropdownMenuItem(value: m.name, child: Text(m.name))),
              ],
              onChanged: (v) => setState(() => _settings = _settings.copyWith(mediaType: v ?? '')),
            ),
            const SizedBox(height: 12),
          ],

          // Paper Source / Tray
          if (caps.paperSources.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              value: caps.paperSources.any((b) => b.name == _settings.paperSource)
                  ? _settings.paperSource
                  : '',
              decoration: const InputDecoration(labelText: 'Paper Tray / Source'),
              items: [
                const DropdownMenuItem(value: '', child: Text('Auto Select')),
                ...caps.paperSources.map((b) => DropdownMenuItem(value: b.name, child: Text(b.name))),
              ],
              onChanged: (v) => setState(() => _settings = _settings.copyWith(paperSource: v ?? '')),
            ),
            const SizedBox(height: 12),
          ],

          // Orientation
          if (caps.orientations.length > 1) ...[
            const Text('Orientation', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: caps.orientations
                  .map((o) => ButtonSegment(
                        value: o,
                        label: Text(o == 'landscape' ? 'Landscape' : 'Portrait'),
                      ))
                  .toList(),
              selected: {_settings.orientation},
              onSelectionChanged: (s) =>
                  setState(() => _settings = _settings.copyWith(orientation: s.first)),
            ),
            const SizedBox(height: 12),
          ],

          // Page Range
          TextField(
            controller: _rangeCtrl,
            decoration: const InputDecoration(
              labelText: 'Page Range (optional)',
              hintText: 'e.g. 1-3, 5 (leave blank for all)',
            ),
            onChanged: (v) => _settings = _settings.copyWith(pageRange: v),
          ),
          const SizedBox(height: 12),

          // Color Mode
          if (caps.supportsColor) ...[
            const Text('Color Mode', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'monochrome', label: Text('Black & White')),
                ButtonSegment(value: 'color', label: Text('Color')),
              ],
              selected: {_settings.colorMode},
              onSelectionChanged: (s) =>
                  setState(() => _settings = _settings.copyWith(colorMode: s.first)),
            ),
            const SizedBox(height: 12),
          ],

          // Print Quality (incl. Photo 600 DPI)
          if (caps.qualityModes.length > 1) ...[
            const Text('Print Quality', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: caps.qualityModes
                  .map((q) => ChoiceChip(
                        label: Text(_qualityLabel(q)),
                        selected: _settings.quality == q,
                        onSelected: (_) =>
                            setState(() => _settings = _settings.copyWith(quality: q)),
                      ))
                  .toList(),
            ),
            const SizedBox(height: 12),
          ],

          // Duplex
          if (caps.supportsDuplex) ...[
            DropdownButtonFormField<String>(
              value: caps.duplexModes.contains(_settings.duplex) ? _settings.duplex : 'none',
              decoration: const InputDecoration(labelText: 'Sides'),
              items: caps.duplexModes
                  .map((d) => DropdownMenuItem(
                        value: d,
                        child: Text(d == 'none'
                            ? 'Single-sided'
                            : d == 'long_edge'
                                ? 'Two-sided (Long Edge)'
                                : 'Two-sided (Short Edge)'),
                      ))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _settings = _settings.copyWith(duplex: v));
              },
            ),
            const SizedBox(height: 12),
          ],

          // Scaling
          const Text('Scaling', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'fit', label: Text('Fit')),
              ButtonSegment(value: 'fill', label: Text('Fill')),
              ButtonSegment(value: 'actual', label: Text('Actual')),
            ],
            selected: {_settings.scaling},
            onSelectionChanged: (s) =>
                setState(() => _settings = _settings.copyWith(scaling: s.first)),
          ),
          const SizedBox(height: 8),

          // Borderless Photo Mode
          if (caps.supportsBorderless)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Borderless (edge-to-edge photo)'),
              subtitle: const Text('Fills the full sheet with no white borders'),
              value: _settings.borderless,
              onChanged: (v) => setState(() => _settings = _settings.copyWith(borderless: v)),
            ),

          if (!_settings.borderless) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Extra Margin', style: TextStyle(fontWeight: FontWeight.w600)),
                Text('${_settings.marginMm.toStringAsFixed(0)} mm'),
              ],
            ),
            Slider(
              min: 0,
              max: 20,
              divisions: 20,
              value: _settings.marginMm.clamp(0, 20),
              onChanged: (v) => setState(() => _settings = _settings.copyWith(marginMm: v)),
            ),
          ],

          // Pages Per Sheet
          const Text('Pages per Sheet', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: caps.supportsPagesPerSheet
                .map((n) => ChoiceChip(
                      label: Text('$n-up'),
                      selected: _settings.pagesPerSheet == n,
                      onSelected: (_) =>
                          setState(() => _settings = _settings.copyWith(pagesPerSheet: n)),
                    ))
                .toList(),
          ),
          const SizedBox(height: 22),

          if (state.lastError != null) ...[
            Text(state.lastError!, style: const TextStyle(color: Colors.redAccent)),
            const SizedBox(height: 10),
          ],

          FilledButton.icon(
            style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
            onPressed: state.isSubmitting
                ? null
                : () async {
                    final finalSettings = _settings.copyWith(pageRange: _rangeCtrl.text.trim());
                    await state.updateSettings(finalSettings);
                    final job = await state.printDocument(
                      widget.document,
                      overrideSettings: finalSettings,
                    );
                    if (job != null && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Job #${job.id}: ${job.displayStatus}')),
                      );
                      Navigator.pop(context);
                    }
                  },
            icon: const Icon(Icons.print),
            label: Text(state.isSubmitting ? 'Uploading...' : 'Send to Printer'),
          ),
        ],
        ),
      ),
    );
  }

  void _promptSavePreset(BuildContext context, AppState state) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Save Favourite Preset'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. Glossy 4x6 Photo'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                state.savePreset(ctrl.text, _settings);
              }
              Navigator.pop(context);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }
}
