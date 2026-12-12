import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:image/image.dart' as img;
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:your_scanner/models/scan_page.dart';

class CompressedOutput {
  const CompressedOutput({
    required this.bytes,
    required this.qualityUsed,
    required this.scaleUsed,
    required this.pageCount,
    required this.isPdf,
  });

  final Uint8List bytes;
  final int qualityUsed;
  final double scaleUsed;
  final int pageCount;
  final bool isPdf;

  int get sizeBytes => bytes.length;
  double get sizeKb => sizeBytes / 1024.0;
}

class KbCompressorService {
  KbCompressorService._();

  static const List<double> _scaleSteps = [1.0, 0.85, 0.70, 0.55, 0.40, 0.28];

  static String estimateQualityLabel(int targetKb, int pageCount) {
    final kbPerPage = targetKb / math.max(1, pageCount);
    if (kbPerPage >= 150) return 'Ultra-crisp print quality';
    if (kbPerPage >= 75) return 'High text sharpness';
    if (kbPerPage >= 35) return 'Balanced portal clarity';
    return 'Compact exam-ready text';
  }

  /// Compresses a list of page images (or single JPEG) strictly under
  /// `0.95 * targetKb * 1024` bytes inside a background Isolate using 7-step
  /// binary search over JPEG quality Q in [15, 95] and adaptive scale fallback.
  static Future<CompressedOutput> compressImagesToTargetKb({
    required List<Uint8List> pageImagesBytes,
    required int targetKb,
    required bool asPdf,
    ExportPageSize pageSize = ExportPageSize.a4,
  }) async {
    return Isolate.run(
      () => _compressSync(
        pageImagesBytes: pageImagesBytes,
        targetKb: targetKb,
        asPdf: asPdf,
        pageSizeIndex: pageSize.index,
      ),
    );
  }

  /// Compresses an existing PDF file (from disk) to strictly <= 95% of
  /// `targetKb`. Renders pages via pdfx then executes isolate binary search.
  static Future<CompressedOutput> compressExistingPdfToKb({
    required String pdfPath,
    required int targetKb,
    String? password,
  }) async {
    pdfx.PdfDocument doc;
    if (password != null && password.isNotEmpty) {
      final rawBytes = await File(pdfPath).readAsBytes();
      final decryptedBytes = await Isolate.run(() {
        final sfDoc = PdfDocument(inputBytes: rawBytes, password: password);
        sfDoc.security.userPassword = '';
        sfDoc.security.ownerPassword = '';
        final saved = Uint8List.fromList(sfDoc.saveSync());
        sfDoc.dispose();
        return saved;
      });
      doc = await pdfx.PdfDocument.openData(decryptedBytes);
    } else {
      doc = await pdfx.PdfDocument.openFile(pdfPath);
    }
    final renderedPages = <Uint8List>[];
    try {
      for (int i = 1; i <= doc.pagesCount; i++) {
        final page = await doc.getPage(i);
        try {
          // Cap render dimensions cleanly to stay memory-safe on 3GB/4GB RAM
          final aspect = page.height / math.max(1.0, page.width);
          final targetW = math.min(1800.0, page.width * 2.0);
          final targetH = targetW * aspect;
          final rendered = await page.render(
            width: targetW,
            height: targetH,
            format: pdfx.PdfPageImageFormat.jpeg,
            quality: 92,
            backgroundColor: '#FFFFFF',
          );
          if (rendered != null) {
            renderedPages.add(rendered.bytes);
          }
        } finally {
          await page.close();
        }
      }
    } finally {
      await doc.close();
    }

    if (renderedPages.isEmpty) {
      throw Exception('No pages could be rendered from the selected PDF.');
    }

    return compressImagesToTargetKb(
      pageImagesBytes: renderedPages,
      targetKb: targetKb,
      asPdf: true,
    );
  }

  /// Compresses an existing image or PDF file cleanly to `targetKb`.
  static Future<CompressedOutput> compressFileToKb({
    required String filePath,
    required int targetKb,
    required bool outputAsPdf,
    String? password,
  }) async {
    final lower = filePath.toLowerCase();
    if (lower.endsWith('.pdf')) {
      return compressExistingPdfToKb(
        pdfPath: filePath,
        targetKb: targetKb,
        password: password,
      );
    }
    final bytes = await File(filePath).readAsBytes();
    return compressImagesToTargetKb(
      pageImagesBytes: [bytes],
      targetKb: targetKb,
      asPdf: outputAsPdf,
    );
  }

  static CompressedOutput _compressSync({
    required List<Uint8List> pageImagesBytes,
    required int targetKb,
    required bool asPdf,
    required int pageSizeIndex,
  }) {
    final targetBytes = targetKb * 1024;
    // 95% safety cap so portal uploads never fail due to overhead bytes
    final safetyCap = (targetBytes * 0.95).floor();
    final pageSize = ExportPageSize.values[pageSizeIndex];

    // Decode all pages once inside the Isolate
    final decodedPages = <img.Image>[];
    for (final raw in pageImagesBytes) {
      final decoded = img.decodeImage(raw);
      if (decoded != null) {
        decodedPages.add(img.bakeOrientation(decoded));
      }
    }
    if (decodedPages.isEmpty) {
      throw Exception('No valid image pages provided for compression.');
    }

    final pagesToProcess = asPdf ? decodedPages : [decodedPages.first];

    Uint8List? bestBytes;
    int bestQuality = 15;
    double bestScale = _scaleSteps.last;

    for (final scale in _scaleSteps) {
      final scaledPages = scale == 1.0
          ? pagesToProcess
          : pagesToProcess
              .map(
                (p) => img.copyResize(
                  p,
                  width: math.max(120, (p.width * scale).round()),
                  interpolation: img.Interpolation.linear,
                ),
              )
              .toList();

      // Quick check at Q = 15: if still over cap, step down resolution scale
      final minBytes = _encodeCandidate(
        pages: scaledPages,
        quality: 15,
        asPdf: asPdf,
        pageSize: pageSize,
      );

      if (minBytes.length > safetyCap && scale != _scaleSteps.last) {
        bestBytes = minBytes;
        bestQuality = 15;
        bestScale = scale;
        continue;
      }

      // 7-iteration binary search over Q in [15, 95]
      int low = 15;
      int high = 95;
      Uint8List scaleBest = minBytes;
      int scaleBestQ = 15;

      for (int iter = 0; iter < 7; iter++) {
        if (low > high) break;
        final mid = (low + high) >> 1;
        final candidate = _encodeCandidate(
          pages: scaledPages,
          quality: mid,
          asPdf: asPdf,
          pageSize: pageSize,
        );

        if (candidate.length <= safetyCap) {
          scaleBest = candidate;
          scaleBestQ = mid;
          low = mid + 1;
        } else {
          high = mid - 1;
        }
      }

      bestBytes = scaleBest;
      bestQuality = scaleBestQ;
      bestScale = scale;
      break;
    }

    return CompressedOutput(
      bytes: bestBytes ?? Uint8List(0),
      qualityUsed: bestQuality,
      scaleUsed: bestScale,
      pageCount: pagesToProcess.length,
      isPdf: asPdf,
    );
  }

  static Uint8List _encodeCandidate({
    required List<img.Image> pages,
    required int quality,
    required bool asPdf,
    required ExportPageSize pageSize,
  }) {
    if (!asPdf) {
      return Uint8List.fromList(img.encodeJpg(pages.first, quality: quality));
    }

    final doc = PdfDocument();
    doc.compressionLevel = PdfCompressionLevel.best;
    doc.pageSettings.margins.all = 0;

    switch (pageSize) {
      case ExportPageSize.a4:
      case ExportPageSize.jpeg:
        doc.pageSettings.size = PdfPageSize.a4;
        break;
      case ExportPageSize.letter:
        doc.pageSettings.size = PdfPageSize.letter;
        break;
      case ExportPageSize.legal:
        doc.pageSettings.size = PdfPageSize.legal;
        break;
    }

    for (final pageImg in pages) {
      final jpg = Uint8List.fromList(img.encodeJpg(pageImg, quality: quality));
      final page = doc.pages.add();
      final pageSz = page.getClientSize();
      final imgRatio = pageImg.width / math.max(1, pageImg.height);
      final pageRatio = pageSz.width / math.max(1.0, pageSz.height);

      double drawW, drawH;
      if (imgRatio > pageRatio) {
        drawW = pageSz.width;
        drawH = drawW / imgRatio;
      } else {
        drawH = pageSz.height;
        drawW = drawH * imgRatio;
      }
      final dx = (pageSz.width - drawW) / 2.0;
      final dy = (pageSz.height - drawH) / 2.0;

      final bitmap = PdfBitmap(jpg);
      page.graphics.drawImage(bitmap, Rect.fromLTWH(dx, dy, drawW, drawH));
    }

    final saved = doc.saveSync();
    doc.dispose();
    return Uint8List.fromList(saved);
  }
}
