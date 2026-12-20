class DocumentItem {
  final String id;
  final String name;
  final String path;
  final String extension; // pdf, jpg, jpeg, png, docx, txt
  final int sizeBytes;
  final DateTime addedAt;
  final bool isFavorite;

  const DocumentItem({
    required this.id,
    required this.name,
    required this.path,
    required this.extension,
    required this.sizeBytes,
    required this.addedAt,
    this.isFavorite = false,
  });

  bool get isPdf => extension.toLowerCase() == 'pdf';
  bool get isImage =>
      const {'jpg', 'jpeg', 'png'}.contains(extension.toLowerCase());
  bool get isDocx => extension.toLowerCase() == 'docx';
  bool get isText => extension.toLowerCase() == 'txt';

  String get formattedSize {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  DocumentItem copyWith({
    String? name,
    String? path,
    bool? isFavorite,
  }) =>
      DocumentItem(
        id: id,
        name: name ?? this.name,
        path: path ?? this.path,
        extension: extension,
        sizeBytes: sizeBytes,
        addedAt: addedAt,
        isFavorite: isFavorite ?? this.isFavorite,
      );

  factory DocumentItem.fromJson(Map<String, dynamic> json) => DocumentItem(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? 'document').toString(),
        path: (json['path'] ?? '').toString(),
        extension: (json['extension'] ?? 'pdf').toString(),
        sizeBytes: (json['size_bytes'] as num?)?.toInt() ?? 0,
        addedAt: DateTime.tryParse((json['added_at'] ?? '').toString()) ??
            DateTime.now(),
        isFavorite: json['is_favorite'] == true,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'path': path,
        'extension': extension,
        'size_bytes': sizeBytes,
        'added_at': addedAt.toIso8601String(),
        'is_favorite': isFavorite,
      };
}
