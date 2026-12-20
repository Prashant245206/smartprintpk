import 'printer_info.dart';

class PrintSettings {
  final int copies;
  final String paperSize;
  final String mediaType; // empty = driver default (e.g. Glossy Paper, Photographic)
  final String paperSource; // empty = auto select (e.g. Rear Feed, Multipurpose tray)
  final bool borderless;
  final double marginMm;
  final int? renderDpi;
  final String orientation; // portrait | landscape
  final String pageRange; // empty = all
  final String colorMode; // monochrome | color
  final String quality; // draft | normal | high | photo
  final String scaling; // fit | fill | actual
  final String duplex; // none | long_edge | short_edge
  final int pagesPerSheet; // 1 | 2 | 4

  const PrintSettings({
    this.copies = 1,
    this.paperSize = 'A4',
    this.mediaType = '',
    this.paperSource = '',
    this.borderless = false,
    this.marginMm = 0.0,
    this.renderDpi,
    this.orientation = 'portrait',
    this.pageRange = '',
    this.colorMode = 'monochrome',
    this.quality = 'normal',
    this.scaling = 'fit',
    this.duplex = 'none',
    this.pagesPerSheet = 1,
  });

  PrintSettings copyWith({
    int? copies,
    String? paperSize,
    String? mediaType,
    String? paperSource,
    bool? borderless,
    double? marginMm,
    int? renderDpi,
    String? orientation,
    String? pageRange,
    String? colorMode,
    String? quality,
    String? scaling,
    String? duplex,
    int? pagesPerSheet,
  }) =>
      PrintSettings(
        copies: copies ?? this.copies,
        paperSize: paperSize ?? this.paperSize,
        mediaType: mediaType ?? this.mediaType,
        paperSource: paperSource ?? this.paperSource,
        borderless: borderless ?? this.borderless,
        marginMm: marginMm ?? this.marginMm,
        renderDpi: renderDpi ?? this.renderDpi,
        orientation: orientation ?? this.orientation,
        pageRange: pageRange ?? this.pageRange,
        colorMode: colorMode ?? this.colorMode,
        quality: quality ?? this.quality,
        scaling: scaling ?? this.scaling,
        duplex: duplex ?? this.duplex,
        pagesPerSheet: pagesPerSheet ?? this.pagesPerSheet,
      );

  /// Clamps settings so only driver-supported options are ever submitted.
  PrintSettings clampToCapabilities(PrinterCapabilities caps) {
    final validPapers = caps.paperSizes.map((p) => p.name).toList();
    final safePaper = validPapers.isEmpty || validPapers.contains(paperSize)
        ? paperSize
        : validPapers.first;
    final validMedia = caps.mediaTypes.map((m) => m.name).toList();
    final safeMedia = mediaType.isEmpty || validMedia.isEmpty || validMedia.contains(mediaType)
        ? mediaType
        : '';
    final validTrays = caps.paperSources.map((b) => b.name).toList();
    final safeTray = paperSource.isEmpty || validTrays.isEmpty || validTrays.contains(paperSource)
        ? paperSource
        : '';
    final safeOrient = caps.orientations.contains(orientation)
        ? orientation
        : caps.orientations.first;
    final safeColor = caps.colorModes.contains(colorMode)
        ? colorMode
        : caps.colorModes.first;
    final safeDuplex =
        caps.duplexModes.contains(duplex) ? duplex : caps.duplexModes.first;
    final safeQuality = caps.qualityModes.contains(quality)
        ? quality
        : (caps.qualityModes.isNotEmpty ? caps.qualityModes.last : 'normal');
    final safeScaling = caps.scalingModes.contains(scaling)
        ? scaling
        : caps.scalingModes.first;
    final safeNup = caps.supportsPagesPerSheet.contains(pagesPerSheet)
        ? pagesPerSheet
        : 1;
    final safeCopies = copies.clamp(1, caps.maxCopies < 1 ? 1 : caps.maxCopies);

    return PrintSettings(
      copies: safeCopies,
      paperSize: safePaper,
      mediaType: safeMedia,
      paperSource: safeTray,
      borderless: caps.supportsBorderless ? borderless : false,
      marginMm: marginMm.clamp(0.0, 25.0),
      renderDpi: renderDpi,
      orientation: safeOrient,
      pageRange: pageRange,
      colorMode: safeColor,
      quality: safeQuality,
      scaling: safeScaling,
      duplex: safeDuplex,
      pagesPerSheet: safeNup,
    );
  }

  Map<String, String> toFormFields() => {
        'copies': copies.toString(),
        'paper_size': paperSize,
        if (mediaType.trim().isNotEmpty) 'media_type': mediaType.trim(),
        if (paperSource.trim().isNotEmpty) 'paper_source': paperSource.trim(),
        'borderless': borderless ? 'true' : 'false',
        if (marginMm > 0) 'margin_mm': marginMm.toStringAsFixed(1),
        if (renderDpi != null) 'render_dpi': renderDpi.toString(),
        'orientation': orientation,
        if (pageRange.trim().isNotEmpty) 'page_range': pageRange.trim(),
        'color_mode': colorMode,
        'quality': quality,
        'scaling': scaling,
        'duplex': duplex,
        'pages_per_sheet': pagesPerSheet.toString(),
      };

  Map<String, dynamic> toJson() => {
        'copies': copies,
        'paper_size': paperSize,
        'media_type': mediaType,
        'paper_source': paperSource,
        'borderless': borderless,
        'margin_mm': marginMm,
        if (renderDpi != null) 'render_dpi': renderDpi,
        'orientation': orientation,
        'page_range': pageRange,
        'color_mode': colorMode,
        'quality': quality,
        'scaling': scaling,
        'duplex': duplex,
        'pages_per_sheet': pagesPerSheet,
      };

  factory PrintSettings.fromJson(Map<String, dynamic> json) => PrintSettings(
        copies: (json['copies'] as num?)?.toInt() ?? 1,
        paperSize: (json['paper_size'] ?? 'A4').toString(),
        mediaType: (json['media_type'] ?? '').toString(),
        paperSource: (json['paper_source'] ?? '').toString(),
        borderless: json['borderless'] == true,
        marginMm: (json['margin_mm'] as num?)?.toDouble() ?? 0.0,
        renderDpi: (json['render_dpi'] as num?)?.toInt(),
        orientation: (json['orientation'] ?? 'portrait').toString(),
        pageRange: (json['page_range'] ?? '').toString(),
        colorMode: (json['color_mode'] ?? 'monochrome').toString(),
        quality: (json['quality'] ?? 'normal').toString(),
        scaling: (json['scaling'] ?? 'fit').toString(),
        duplex: (json['duplex'] ?? 'none').toString(),
        pagesPerSheet: (json['pages_per_sheet'] as num?)?.toInt() ?? 1,
      );

  String summary() {
    final parts = <String>[
      paperSize,
      if (mediaType.isNotEmpty) mediaType,
      orientation == 'landscape' ? 'Landscape' : 'Portrait',
      if (colorMode == 'monochrome') 'B&W' else 'Color',
      if (quality == 'photo') 'Photo 600 DPI',
      if (borderless) 'Borderless',
      if (copies > 1) '$copies copies',
      if (pagesPerSheet > 1) '$pagesPerSheet-up',
      if (duplex != 'none') 'Duplex',
    ];
    return parts.join(' • ');
  }
}
