class DocumentItem {
  final String id;
  final String name;
  final String path;
  final String extension; // pdf, jpg, jpeg, png, docx, txt
  final int sizeBytes;
  final DateTime addedAt;
  final bool isFavorite;
  final String category; // imported | scanned | aadhaar | photo_studio | collage | pdf_tool

  const DocumentItem({
    required this.id,
    required this.name,
    required this.path,
    required this.extension,
    required this.sizeBytes,
    required this.addedAt,
    this.isFavorite = false,
    this.category = 'imported',
  });

  bool get isPdf => extension.toLowerCase() == 'pdf';
  bool get isImage =>
      const {'jpg', 'jpeg', 'png'}.contains(extension.toLowerCase());
  bool get isDocx => extension.toLowerCase() == 'docx';
  bool get isText => extension.toLowerCase() == 'txt';
  bool get isScanned => category == 'scanned' || name.toLowerCase().startsWith('scan');
  bool get isPhotoStudio =>
      category == 'photo_studio' || name.toLowerCase().contains('passport') || name.toLowerCase().contains('studio');

  String get formattedSize {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String get categoryLabel {
    switch (category) {
      case 'scanned':
        return 'Scan';
      case 'aadhaar':
        return 'ID Card';
      case 'photo_studio':
        return 'Studio';
      case 'collage':
        return 'Collage';
      case 'pdf_tool':
        return 'PDF Tool';
      default:
        return extension.toUpperCase();
    }
  }

  DocumentItem copyWith({
    String? name,
    String? path,
    bool? isFavorite,
    String? category,
  }) =>
      DocumentItem(
        id: id,
        name: name ?? this.name,
        path: path ?? this.path,
        extension: extension,
        sizeBytes: sizeBytes,
        addedAt: addedAt,
        isFavorite: isFavorite ?? this.isFavorite,
        category: category ?? this.category,
      );

  factory DocumentItem.fromJson(Map<String, dynamic> json) {
    final name = (json['name'] ?? 'document').toString();
    final rawCat = json['category']?.toString();
    String inferred = rawCat ?? 'imported';
    if (rawCat == null || rawCat.isEmpty) {
      final low = name.toLowerCase();
      if (low.contains('scan')) {
        inferred = 'scanned';
      } else if (low.contains('aadhaar') || low.contains('id_')) {
        inferred = 'aadhaar';
      } else if (low.contains('passport') || low.contains('studio')) {
        inferred = 'photo_studio';
      } else if (low.contains('collage')) {
        inferred = 'collage';
      }
    }
    return DocumentItem(
      id: (json['id'] ?? '').toString(),
      name: name,
      path: (json['path'] ?? '').toString(),
      extension: (json['extension'] ?? 'pdf').toString(),
      sizeBytes: (json['size_bytes'] as num?)?.toInt() ?? 0,
      addedAt: DateTime.tryParse((json['added_at'] ?? '').toString()) ??
          DateTime.now(),
      isFavorite: json['is_favorite'] == true,
      category: inferred,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'path': path,
        'extension': extension,
        'size_bytes': sizeBytes,
        'added_at': addedAt.toIso8601String(),
        'is_favorite': isFavorite,
        'category': category,
      };
}
