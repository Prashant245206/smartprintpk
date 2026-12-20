class PaperSizeInfo {
  final String name;
  final int id;
  final double? widthMm;
  final double? heightMm;

  const PaperSizeInfo({
    required this.name,
    required this.id,
    this.widthMm,
    this.heightMm,
  });

  factory PaperSizeInfo.fromJson(Map<String, dynamic> json) => PaperSizeInfo(
        name: (json['name'] ?? 'A4').toString(),
        id: (json['id'] as num?)?.toInt() ?? 9,
        widthMm: (json['width_mm'] as num?)?.toDouble(),
        heightMm: (json['height_mm'] as num?)?.toDouble(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'id': id,
        'width_mm': widthMm,
        'height_mm': heightMm,
      };
}

class MediaTypeInfo {
  final String name;
  final int id;

  const MediaTypeInfo({required this.name, required this.id});

  factory MediaTypeInfo.fromJson(Map<String, dynamic> json) => MediaTypeInfo(
        name: (json['name'] ?? 'Plain Paper').toString(),
        id: (json['id'] as num?)?.toInt() ?? 1,
      );

  Map<String, dynamic> toJson() => {'name': name, 'id': id};
}

class PaperSourceInfo {
  final String name;
  final int id;

  const PaperSourceInfo({required this.name, required this.id});

  factory PaperSourceInfo.fromJson(Map<String, dynamic> json) => PaperSourceInfo(
        name: (json['name'] ?? 'Auto Select').toString(),
        id: (json['id'] as num?)?.toInt() ?? 7,
      );

  Map<String, dynamic> toJson() => {'name': name, 'id': id};
}

class PrinterCapabilities {
  final List<PaperSizeInfo> paperSizes;
  final List<MediaTypeInfo> mediaTypes;
  final List<PaperSourceInfo> paperSources;
  final List<String> orientations;
  final int maxCopies;
  final bool supportsDuplex;
  final List<String> duplexModes;
  final bool supportsColor;
  final List<String> colorModes;
  final bool supportsBorderless;
  final List<int> resolutionsDpi;
  final List<String> qualityModes;
  final List<int> supportsPagesPerSheet;
  final List<String> scalingModes;
  final String? driverNotes;

  const PrinterCapabilities({
    this.paperSizes = const [
      PaperSizeInfo(name: 'A4', id: 9, widthMm: 210, heightMm: 297),
      PaperSizeInfo(name: 'A5', id: 11, widthMm: 148, heightMm: 210),
      PaperSizeInfo(name: 'Letter', id: 1, widthMm: 215.9, heightMm: 279.4),
    ],
    this.mediaTypes = const [],
    this.paperSources = const [],
    this.orientations = const ['portrait', 'landscape'],
    this.maxCopies = 99,
    this.supportsDuplex = false,
    this.duplexModes = const ['none'],
    this.supportsColor = false,
    this.colorModes = const ['monochrome'],
    this.supportsBorderless = true,
    this.resolutionsDpi = const [],
    this.qualityModes = const ['draft', 'normal', 'high', 'photo'],
    this.supportsPagesPerSheet = const [1, 2, 4],
    this.scalingModes = const ['fit', 'fill', 'actual'],
    this.driverNotes,
  });

  int get maxDpi =>
      resolutionsDpi.isEmpty ? 0 : resolutionsDpi.reduce((a, b) => a > b ? a : b);

  factory PrinterCapabilities.fromJson(Map<String, dynamic> json) =>
      PrinterCapabilities(
        paperSizes: ((json['paper_sizes'] as List?) ?? [])
            .map((e) => PaperSizeInfo.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        mediaTypes: ((json['media_types'] as List?) ?? [])
            .map((e) => MediaTypeInfo.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        paperSources: ((json['paper_sources'] as List?) ?? [])
            .map((e) => PaperSourceInfo.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
        orientations: ((json['orientations'] as List?) ?? ['portrait', 'landscape'])
            .map((e) => e.toString())
            .toList(),
        maxCopies: (json['max_copies'] as num?)?.toInt() ?? 1,
        supportsDuplex: json['supports_duplex'] == true,
        duplexModes: ((json['duplex_modes'] as List?) ?? ['none'])
            .map((e) => e.toString())
            .toList(),
        supportsColor: json['supports_color'] == true,
        colorModes: ((json['color_modes'] as List?) ?? ['monochrome'])
            .map((e) => e.toString())
            .toList(),
        supportsBorderless: json['supports_borderless'] != false,
        resolutionsDpi: ((json['resolutions_dpi'] as List?) ?? [])
            .map((e) => (e as num).toInt())
            .toList(),
        qualityModes: ((json['quality_modes'] as List?) ?? ['draft', 'normal', 'high'])
            .map((e) => e.toString())
            .toList(),
        supportsPagesPerSheet:
            ((json['supports_pages_per_sheet'] as List?) ?? [1, 2, 4])
                .map((e) => (e as num).toInt())
                .toList(),
        scalingModes: ((json['scaling_modes'] as List?) ?? ['fit', 'fill', 'actual'])
            .map((e) => e.toString())
            .toList(),
        driverNotes: json['driver_notes']?.toString(),
      );

  Map<String, dynamic> toJson() => {
        'paper_sizes': paperSizes.map((e) => e.toJson()).toList(),
        'media_types': mediaTypes.map((e) => e.toJson()).toList(),
        'paper_sources': paperSources.map((e) => e.toJson()).toList(),
        'orientations': orientations,
        'max_copies': maxCopies,
        'supports_duplex': supportsDuplex,
        'duplex_modes': duplexModes,
        'supports_color': supportsColor,
        'color_modes': colorModes,
        'supports_borderless': supportsBorderless,
        'resolutions_dpi': resolutionsDpi,
        'quality_modes': qualityModes,
        'supports_pages_per_sheet': supportsPagesPerSheet,
        'scaling_modes': scalingModes,
        'driver_notes': driverNotes,
      };
}

class PrinterInfo {
  final String name;
  final String driverName;
  final String portName;
  final bool isDefault;
  final bool isPreferredM1005;
  final bool isConnected;
  final String statusText;
  final PrinterCapabilities capabilities;

  const PrinterInfo({
    required this.name,
    this.driverName = '',
    this.portName = '',
    this.isDefault = false,
    this.isPreferredM1005 = false,
    this.isConnected = false,
    this.statusText = 'Unknown',
    this.capabilities = const PrinterCapabilities(),
  });

  factory PrinterInfo.fromJson(Map<String, dynamic> json) => PrinterInfo(
        name: (json['name'] ?? '').toString(),
        driverName: (json['driver_name'] ?? '').toString(),
        portName: (json['port_name'] ?? '').toString(),
        isDefault: json['is_default'] == true,
        isPreferredM1005: json['is_preferred_m1005'] == true,
        isConnected: json['is_connected'] == true,
        statusText: (json['status_text'] ?? 'Unknown').toString(),
        capabilities: json['capabilities'] is Map
            ? PrinterCapabilities.fromJson(
                Map<String, dynamic>.from(json['capabilities']))
            : const PrinterCapabilities(),
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'driver_name': driverName,
        'port_name': portName,
        'is_default': isDefault,
        'is_preferred_m1005': isPreferredM1005,
        'is_connected': isConnected,
        'status_text': statusText,
        'capabilities': capabilities.toJson(),
      };
}
