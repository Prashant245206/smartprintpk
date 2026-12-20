class PrintJob {
  final String id;
  final String filename;
  final String fileType;
  final int fileSizeBytes;
  final String printerName;
  final String? mediaType;
  final String? paperSource;
  final bool borderless;
  final int? renderDpi;
  final String status;
  final bool uploadCompleted;
  final bool acceptedByWindows;
  final bool submittedToSpooler;
  final bool physicalCompletionVerified;
  final String verificationLevel;
  final int? spoolerJobId;
  final int? totalPages;
  final int pagesSent;
  final String? errorMessage;
  final String statusMessage;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? completedAt;
  final String? cachedLocalPath;
  final Map<String, dynamic>? settingsSnapshot;

  const PrintJob({
    required this.id,
    required this.filename,
    required this.fileType,
    required this.fileSizeBytes,
    required this.printerName,
    this.mediaType,
    this.paperSource,
    this.borderless = false,
    this.renderDpi,
    required this.status,
    this.uploadCompleted = true,
    this.acceptedByWindows = false,
    this.submittedToSpooler = false,
    this.physicalCompletionVerified = false,
    this.verificationLevel = 'none',
    this.spoolerJobId,
    this.totalPages,
    this.pagesSent = 0,
    this.errorMessage,
    this.statusMessage = '',
    required this.createdAt,
    required this.updatedAt,
    this.completedAt,
    this.cachedLocalPath,
    this.settingsSnapshot,
  });

  bool get isQueuedOffline => status == 'queued_offline';

  bool get isActive => const {
        'queued_offline',
        'uploaded',
        'accepted',
        'spooling',
        'submitted_to_spooler',
        'printing',
      }.contains(status);

  bool get isFailed => status == 'failed';
  bool get isCompleted => status == 'completed';
  bool get isCancelled => status == 'cancelled';

  String get displayStatus {
    switch (status) {
      case 'queued_offline':
        return 'Waiting for PC';
      case 'uploaded':
        return 'Upload Completed';
      case 'accepted':
        return 'Accepted by Windows';
      case 'spooling':
        return 'Rendering & Spooling';
      case 'submitted_to_spooler':
        return 'Submitted to Spooler';
      case 'printing':
        return 'Printing';
      case 'completed':
        return physicalCompletionVerified
            ? 'Completed (Verified)'
            : 'Spooler Cleared';
      case 'cancelled':
        return 'Cancelled';
      case 'failed':
        return 'Failed';
      default:
        return status;
    }
  }

  PrintJob copyWith({
    String? cachedLocalPath,
    Map<String, dynamic>? settingsSnapshot,
  }) =>
      PrintJob(
        id: id,
        filename: filename,
        fileType: fileType,
        fileSizeBytes: fileSizeBytes,
        printerName: printerName,
        mediaType: mediaType,
        paperSource: paperSource,
        borderless: borderless,
        renderDpi: renderDpi,
        status: status,
        uploadCompleted: uploadCompleted,
        acceptedByWindows: acceptedByWindows,
        submittedToSpooler: submittedToSpooler,
        physicalCompletionVerified: physicalCompletionVerified,
        verificationLevel: verificationLevel,
        spoolerJobId: spoolerJobId,
        totalPages: totalPages,
        pagesSent: pagesSent,
        errorMessage: errorMessage,
        statusMessage: statusMessage,
        createdAt: createdAt,
        updatedAt: updatedAt,
        completedAt: completedAt,
        cachedLocalPath: cachedLocalPath ?? this.cachedLocalPath,
        settingsSnapshot: settingsSnapshot ?? this.settingsSnapshot,
      );

  factory PrintJob.fromJson(Map<String, dynamic> json) {
    DateTime parseTs(dynamic v) {
      if (v is num) {
        return DateTime.fromMillisecondsSinceEpoch((v * 1000).round());
      }
      if (v is String) {
        return DateTime.tryParse(v) ?? DateTime.now();
      }
      return DateTime.now();
    }

    return PrintJob(
      id: (json['id'] ?? '').toString(),
      filename: (json['filename'] ?? 'document.pdf').toString(),
      fileType: (json['file_type'] ?? 'pdf').toString(),
      fileSizeBytes: (json['file_size_bytes'] as num?)?.toInt() ?? 0,
      printerName: (json['printer_name'] ?? '').toString(),
      mediaType: json['media_type']?.toString(),
      paperSource: json['paper_source']?.toString(),
      borderless: json['borderless'] == true,
      renderDpi: (json['render_dpi'] as num?)?.toInt(),
      status: (json['status'] ?? 'accepted').toString(),
      uploadCompleted: json['upload_completed'] == true,
      acceptedByWindows: json['accepted_by_windows'] == true,
      submittedToSpooler: json['submitted_to_spooler'] == true,
      physicalCompletionVerified: json['physical_completion_verified'] == true,
      verificationLevel: (json['verification_level'] ?? 'none').toString(),
      spoolerJobId: (json['spooler_job_id'] as num?)?.toInt(),
      totalPages: (json['total_pages'] as num?)?.toInt(),
      pagesSent: (json['pages_sent'] as num?)?.toInt() ?? 0,
      errorMessage: json['error_message']?.toString(),
      statusMessage: (json['status_message'] ?? '').toString(),
      createdAt: parseTs(json['created_at']),
      updatedAt: parseTs(json['updated_at']),
      completedAt:
          json['completed_at'] != null ? parseTs(json['completed_at']) : null,
      cachedLocalPath: json['cached_local_path']?.toString(),
      settingsSnapshot: json['settings_snapshot'] is Map
          ? Map<String, dynamic>.from(json['settings_snapshot'])
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'filename': filename,
        'file_type': fileType,
        'file_size_bytes': fileSizeBytes,
        'printer_name': printerName,
        if (mediaType != null) 'media_type': mediaType,
        if (paperSource != null) 'paper_source': paperSource,
        'borderless': borderless,
        if (renderDpi != null) 'render_dpi': renderDpi,
        'status': status,
        'upload_completed': uploadCompleted,
        'accepted_by_windows': acceptedByWindows,
        'submitted_to_spooler': submittedToSpooler,
        'physical_completion_verified': physicalCompletionVerified,
        'verification_level': verificationLevel,
        'spooler_job_id': spoolerJobId,
        'total_pages': totalPages,
        'pages_sent': pagesSent,
        'error_message': errorMessage,
        'status_message': statusMessage,
        'created_at': createdAt.millisecondsSinceEpoch / 1000.0,
        'updated_at': updatedAt.millisecondsSinceEpoch / 1000.0,
        if (completedAt != null)
          'completed_at': completedAt!.millisecondsSinceEpoch / 1000.0,
        if (cachedLocalPath != null) 'cached_local_path': cachedLocalPath,
        if (settingsSnapshot != null) 'settings_snapshot': settingsSnapshot,
      };
}
