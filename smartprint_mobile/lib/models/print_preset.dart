import 'print_settings.dart';

class PrintPreset {
  final String id;
  final String name;
  final PrintSettings settings;

  const PrintPreset({
    required this.id,
    required this.name,
    required this.settings,
  });

  factory PrintPreset.fromJson(Map<String, dynamic> json) => PrintPreset(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? 'Preset').toString(),
        settings: PrintSettings.fromJson(
            Map<String, dynamic>.from(json['settings'] as Map)),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'settings': settings.toJson(),
      };
}
