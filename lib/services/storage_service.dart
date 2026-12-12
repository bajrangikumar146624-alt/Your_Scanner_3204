import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

class StorageService {
  StorageService._internal();
  static final StorageService instance = StorageService._internal();

  static const MethodChannel _channel =
      MethodChannel('com.yourscanner.app/storage');

  Future<Directory> _ensureSubDir(String name) async {
    final appDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(appDir.path, name));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> get docsDir => _ensureSubDir('docs');
  Future<Directory> get pagesDir => _ensureSubDir('pages');
  Future<Directory> get thumbsDir => _ensureSubDir('thumbs');
  Future<Directory> get signaturesDir => _ensureSubDir('signatures');

  Future<Directory> get tempDir async {
    final base = await getTemporaryDirectory();
    final dir = Directory(p.join(base.path, 'your_scanner_cache'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  String sanitizeFileName(String name) {
    final cleaned = name.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    return cleaned.isEmpty ? 'Scan_${DateTime.now().millisecondsSinceEpoch}' : cleaned;
  }

  Future<String> writeDocumentBytes(
    Uint8List bytes,
    String fileName, {
    String extension = 'pdf',
  }) async {
    final dir = await docsDir;
    final safe = sanitizeFileName(fileName);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final fullPath = p.join(dir.path, '${safe}_$stamp.$extension');
    await File(fullPath).writeAsBytes(bytes, flush: true);
    return fullPath;
  }

  Future<String> writeTempBytes(
    Uint8List bytes,
    String prefix, {
    String extension = 'jpg',
  }) async {
    final dir = await tempDir;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final fullPath = p.join(dir.path, '${prefix}_$stamp.$extension');
    await File(fullPath).writeAsBytes(bytes, flush: true);
    return fullPath;
  }

  Future<String> writePageBytes(
    Uint8List bytes,
    String pageId, {
    String suffix = 'proc',
    String extension = 'jpg',
  }) async {
    final dir = await pagesDir;
    final fullPath = p.join(dir.path, '${pageId}_$suffix.$extension');
    await File(fullPath).writeAsBytes(bytes, flush: true);
    return fullPath;
  }

  Future<String> writeThumbnailBytes(Uint8List bytes, String id) async {
    final dir = await thumbsDir;
    final fullPath = p.join(dir.path, 'thumb_$id.jpg');
    await File(fullPath).writeAsBytes(bytes, flush: true);
    return fullPath;
  }

  Future<String> writeSignatureBytes(Uint8List pngBytes) async {
    final dir = await signaturesDir;
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final fullPath = p.join(dir.path, 'sig_$stamp.png');
    await File(fullPath).writeAsBytes(pngBytes, flush: true);
    return fullPath;
  }

  Future<List<File>> listSavedSignatures() async {
    final dir = await signaturesDir;
    if (!await dir.exists()) return [];
    final files = <File>[];
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.toLowerCase().endsWith('.png')) {
        files.add(entity);
      }
    }
    files.sort(
      (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
    );
    return files;
  }

  Future<void> deleteSignature(String path) async {
    final f = File(path);
    if (await f.exists()) {
      await f.delete();
    }
  }

  /// Saves a file directly to public Downloads/YourScanner via Android MediaStore
  /// on Android 10-15 (scoped storage) or external Downloads on Android 7-9.
  Future<String> saveToDownloadsYourScanner({
    required String sourcePath,
    required String fileName,
    String mimeType = 'application/pdf',
  }) async {
    if (Platform.isAndroid) {
      final result = await _channel.invokeMethod<String>('saveToDownloads', {
        'sourcePath': sourcePath,
        'fileName': fileName,
        'mimeType': mimeType,
      });
      return result ?? 'Downloads/YourScanner/$fileName';
    }
    final downloads = await getDownloadsDirectory();
    final targetDir = Directory(
      p.join((downloads ?? await docsDir).path, 'YourScanner'),
    );
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    final target = File(p.join(targetDir.path, fileName));
    await File(sourcePath).copy(target.path);
    return target.path;
  }

  Future<void> shareFiles(
    List<String> paths, {
    String? text,
    String? subject,
  }) async {
    final xFiles = paths.map((path) => XFile(path)).toList();
    await SharePlus.instance.share(
      ShareParams(
        files: xFiles,
        text: text,
        subject: subject,
      ),
    );
  }

  Future<void> shareText(String text, {String? subject}) async {
    await SharePlus.instance.share(
      ShareParams(
        text: text,
        subject: subject,
      ),
    );
  }

  Future<int> getCacheSizeBytes() async {
    int total = 0;
    final cache = await tempDir;
    if (await cache.exists()) {
      await for (final entity in cache.list(recursive: true)) {
        if (entity is File) {
          total += await entity.length();
        }
      }
    }
    return total;
  }

  Future<void> clearCache() async {
    final cache = await tempDir;
    if (await cache.exists()) {
      await for (final entity in cache.list(recursive: false)) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }
  }
}
