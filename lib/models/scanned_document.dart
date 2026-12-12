import 'dart:convert';
import 'package:intl/intl.dart';

class ScannedDocument {
  const ScannedDocument({
    this.id,
    required this.title,
    required this.filePath,
    this.thumbnailPath,
    required this.fileSizeBytes,
    required this.pageCount,
    this.isLocked = false,
    this.ocrText = '',
    this.pageSize = 'A4',
    required this.createdAt,
    required this.updatedAt,
    this.pageImagePaths = const [],
  });

  final int? id;
  final String title;
  final String filePath;
  final String? thumbnailPath;
  final int fileSizeBytes;
  final int pageCount;
  final bool isLocked;
  final String ocrText;
  final String pageSize;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<String> pageImagePaths;

  String get formattedSize {
    if (fileSizeBytes < 1024) return '$fileSizeBytes B';
    final kb = fileSizeBytes / 1024.0;
    if (kb < 1024) return '${kb.round()} KB';
    final mb = kb / 1024.0;
    return '${mb.toStringAsFixed(1)} MB';
  }

  String get formattedDate {
    return DateFormat('dd MMM yyyy, h:mm a').format(updatedAt);
  }

  String get searchDateString {
    return DateFormat('dd MMM yyyy dd-MM-yyyy yyyy-MM-dd').format(updatedAt);
  }

  ScannedDocument copyWith({
    int? id,
    String? title,
    String? filePath,
    String? thumbnailPath,
    int? fileSizeBytes,
    int? pageCount,
    bool? isLocked,
    String? ocrText,
    String? pageSize,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<String>? pageImagePaths,
  }) {
    return ScannedDocument(
      id: id ?? this.id,
      title: title ?? this.title,
      filePath: filePath ?? this.filePath,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      pageCount: pageCount ?? this.pageCount,
      isLocked: isLocked ?? this.isLocked,
      ocrText: ocrText ?? this.ocrText,
      pageSize: pageSize ?? this.pageSize,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      pageImagePaths: pageImagePaths ?? this.pageImagePaths,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'title': title,
      'file_path': filePath,
      'thumbnail_path': thumbnailPath,
      'file_size_bytes': fileSizeBytes,
      'page_count': pageCount,
      'is_locked': isLocked ? 1 : 0,
      'ocr_text': ocrText,
      'page_size': pageSize,
      'created_at': createdAt.millisecondsSinceEpoch,
      'updated_at': updatedAt.millisecondsSinceEpoch,
      'search_date': searchDateString,
      'page_image_paths': jsonEncode(pageImagePaths),
    };
  }

  factory ScannedDocument.fromMap(Map<String, dynamic> map) {
    List<String> parsedPages = const [];
    final rawPages = map['page_image_paths'] as String?;
    if (rawPages != null && rawPages.isNotEmpty) {
      try {
        parsedPages = (jsonDecode(rawPages) as List<dynamic>)
            .map((e) => e.toString())
            .toList();
      } catch (_) {}
    }

    return ScannedDocument(
      id: map['id'] as int?,
      title: (map['title'] as String?) ?? 'Untitled',
      filePath: (map['file_path'] as String?) ?? '',
      thumbnailPath: map['thumbnail_path'] as String?,
      fileSizeBytes: (map['file_size_bytes'] as int?) ?? 0,
      pageCount: (map['page_count'] as int?) ?? 1,
      isLocked: ((map['is_locked'] as int?) ?? 0) == 1,
      ocrText: (map['ocr_text'] as String?) ?? '',
      pageSize: (map['page_size'] as String?) ?? 'A4',
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (map['created_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (map['updated_at'] as int?) ?? DateTime.now().millisecondsSinceEpoch,
      ),
      pageImagePaths: parsedPages,
    );
  }
}
