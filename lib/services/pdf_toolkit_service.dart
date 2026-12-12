import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'package:image/image.dart' as img;
import 'package:intl/intl.dart';
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/services/kb_compressor_service.dart';
import 'package:your_scanner/services/ocr_service.dart';
import 'package:your_scanner/services/storage_service.dart';

enum IdCardLayout { stacked, sideBySide }

enum PhotoGridLayout {
  onePerPage('1 Per Page'),
  twoUp('2-Up Grid'),
  fourUp('4-Up Grid');

  const PhotoGridLayout(this.label);
  final String label;
}

class PdfMetadataInfo {
  const PdfMetadataInfo({
    required this.pageCount,
    required this.fileSizeBytes,
    required this.title,
    required this.author,
    required this.subject,
    required this.keywords,
    required this.pageSizesPt,
    required this.isEncrypted,
  });

  final int pageCount;
  final int fileSizeBytes;
  final String title;
  final String author;
  final String subject;
  final String keywords;
  final List<Size> pageSizesPt;
  final bool isEncrypted;
}

class PdfToolkitService {
  PdfToolkitService._();

  /// Builds a PDF document from processed pages (optionally embedding each
  /// page's transparent E-Signature PNG stamp) inside a background Isolate.
  static Future<Uint8List> buildPdfFromPages({
    required List<ScanPageModel> pages,
    required ExportPageSize pageSize,
    int? targetKb,
  }) async {
    final pageBytesList = <Uint8List>[];
    final sigPayloads = <Map<String, dynamic>?>[];

    for (final page in pages) {
      final pBytes = await File(page.processedPath).readAsBytes();
      pageBytesList.add(pBytes);

      if (page.signature != null && await File(page.signature!.pngPath).exists()) {
        final sBytes = await File(page.signature!.pngPath).readAsBytes();
        sigPayloads.add({
          'bytes': sBytes,
          'x': page.signature!.x,
          'y': page.signature!.y,
          'w': page.signature!.width,
          'h': page.signature!.height,
        });
      } else {
        sigPayloads.add(null);
      }
    }

    // First flatten signatures onto page bytes inside Isolate if needed so
    // exact KB compression & PDF export work uniformly.
    final flattenedPages = await Isolate.run(
      () => _flattenSignaturesSync(pageBytesList, sigPayloads),
    );

    if (targetKb != null && targetKb > 0) {
      final compressed = await KbCompressorService.compressImagesToTargetKb(
        pageImagesBytes: flattenedPages,
        targetKb: targetKb,
        asPdf: pageSize != ExportPageSize.jpeg,
        pageSize: pageSize,
      );
      return compressed.bytes;
    }

    if (pageSize == ExportPageSize.jpeg) {
      return flattenedPages.first;
    }

    return Isolate.run(
      () => _assemblePdfSync(flattenedPages, pageSize.index),
    );
  }

  static List<Uint8List> _flattenSignaturesSync(
    List<Uint8List> pageBytesList,
    List<Map<String, dynamic>?> sigPayloads,
  ) {
    final result = <Uint8List>[];
    for (int i = 0; i < pageBytesList.length; i++) {
      final sig = sigPayloads[i];
      if (sig == null) {
        result.add(pageBytesList[i]);
        continue;
      }

      final base = img.decodeImage(pageBytesList[i]);
      final stamp = img.decodePng(sig['bytes'] as Uint8List);
      if (base == null || stamp == null) {
        result.add(pageBytesList[i]);
        continue;
      }

      final sx = ((sig['x'] as double) * base.width).round();
      final sy = ((sig['y'] as double) * base.height).round();
      final sw = math.max(24, ((sig['w'] as double) * base.width).round());
      final sh = math.max(16, ((sig['h'] as double) * base.height).round());
      final resizedStamp = img.copyResize(stamp, width: sw, height: sh);

      img.compositeImage(
        base,
        resizedStamp,
        dstX: sx.clamp(0, math.max(0, base.width - sw)),
        dstY: sy.clamp(0, math.max(0, base.height - sh)),
      );
      result.add(Uint8List.fromList(img.encodeJpg(base, quality: 92)));
    }
    return result;
  }

  static Uint8List _assemblePdfSync(
    List<Uint8List> pageJpegs,
    int pageSizeIndex,
  ) {
    final pageSize = ExportPageSize.values[pageSizeIndex];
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

    for (final jpg in pageJpegs) {
      final decoded = img.decodeImage(jpg);
      final page = doc.pages.add();
      final sz = page.getClientSize();
      final bitmap = PdfBitmap(jpg);

      if (decoded != null) {
        final imgRatio = decoded.width / math.max(1, decoded.height);
        final pageRatio = sz.width / math.max(1.0, sz.height);
        double drawW, drawH;
        if (imgRatio > pageRatio) {
          drawW = sz.width;
          drawH = drawW / imgRatio;
        } else {
          drawH = sz.height;
          drawW = drawH * imgRatio;
        }
        final dx = (sz.width - drawW) / 2.0;
        final dy = (sz.height - drawH) / 2.0;
        page.graphics.drawImage(bitmap, Rect.fromLTWH(dx, dy, drawW, drawH));
      } else {
        page.graphics.drawImage(bitmap, Rect.fromLTWH(0, 0, sz.width, sz.height));
      }
    }

    final bytes = doc.saveSync();
    doc.dispose();
    return Uint8List.fromList(bytes);
  }

  /// Creates a Searchable PDF by drawing the scanned page image and overlaying
  /// an invisible (alpha 0.0) OCR text layer aligned to recognized block bounds.
  static Future<Uint8List> buildSearchablePdf({
    required Uint8List imageBytes,
    required OcrResult ocrResult,
  }) async {
    final blockMaps = ocrResult.blocks
        .map(
          (b) => {
            'text': b.text,
            'l': b.boundingBox.left,
            't': b.boundingBox.top,
            'w': b.boundingBox.width,
            'h': b.boundingBox.height,
          },
        )
        .toList();

    return Isolate.run(
      () => _buildSearchablePdfSync(
        imageBytes: imageBytes,
        imgW: ocrResult.imageWidth,
        imgH: ocrResult.imageHeight,
        fallbackText: ocrResult.fullText,
        blocks: blockMaps,
      ),
    );
  }

  static Uint8List _buildSearchablePdfSync({
    required Uint8List imageBytes,
    required double imgW,
    required double imgH,
    required String fallbackText,
    required List<Map<String, dynamic>> blocks,
  }) {
    final doc = PdfDocument();
    doc.pageSettings.margins.all = 0;
    doc.pageSettings.size = PdfPageSize.a4;

    final page = doc.pages.add();
    final sz = page.getClientSize();
    final ratio = imgW / math.max(1.0, imgH);
    final pageRatio = sz.width / math.max(1.0, sz.height);

    double drawW, drawH;
    if (ratio > pageRatio) {
      drawW = sz.width;
      drawH = drawW / ratio;
    } else {
      drawH = sz.height;
      drawW = drawH * ratio;
    }
    final dx = (sz.width - drawW) / 2.0;
    final dy = (sz.height - drawH) / 2.0;

    page.graphics.drawImage(
      PdfBitmap(imageBytes),
      Rect.fromLTWH(dx, dy, drawW, drawH),
    );

    // Draw invisible searchable text layer (transparent)
    final state = page.graphics.save();
    page.graphics.setTransparency(0.0);
    final scaleX = drawW / math.max(1.0, imgW);
    final scaleY = drawH / math.max(1.0, imgH);

    if (blocks.isNotEmpty) {
      for (final b in blocks) {
        final bx = dx + (b['l'] as double) * scaleX;
        final by = dy + (b['t'] as double) * scaleY;
        final bw = math.max(12.0, (b['w'] as double) * scaleX);
        final bh = math.max(10.0, (b['h'] as double) * scaleY);
        final text = (b['text'] as String).replaceAll(RegExp(r'[^\x00-\x7F]'), ' ');
        if (text.trim().isEmpty) continue;
        final fontSize = (bh * 0.45).clamp(6.0, 20.0);
        page.graphics.drawString(
          text,
          PdfStandardFont(PdfFontFamily.helvetica, fontSize),
          brush: PdfBrushes.black,
          bounds: Rect.fromLTWH(bx, by, bw, bh),
        );
      }
    } else if (fallbackText.trim().isNotEmpty) {
      final safeText = fallbackText.replaceAll(RegExp(r'[^\x00-\x7F]'), ' ');
      page.graphics.drawString(
        safeText,
        PdfStandardFont(PdfFontFamily.helvetica, 9),
        brush: PdfBrushes.black,
        bounds: Rect.fromLTWH(dx + 12, dy + 12, drawW - 24, drawH - 24),
      );
    }

    page.graphics.restore(state);
    final bytes = doc.saveSync();
    doc.dispose();
    return Uint8List.fromList(bytes);
  }

  /// Merges multiple PDFs in order inside a background Isolate.
  static Future<Uint8List> mergePdfs(List<String> pdfPaths) async {
    final byteList = <Uint8List>[];
    for (final path in pdfPaths) {
      byteList.add(await File(path).readAsBytes());
    }
    return Isolate.run(() => _mergePdfsSync(byteList));
  }

  static Uint8List _mergePdfsSync(List<Uint8List> pdfByteList) {
    final destDoc = PdfDocument();
    destDoc.pageSettings.margins.all = 0;

    for (final bytes in pdfByteList) {
      final srcDoc = PdfDocument(inputBytes: bytes);
      for (int i = 0; i < srcDoc.pages.count; i++) {
        final srcPage = srcDoc.pages[i];
        final template = srcPage.createTemplate();
        destDoc.pageSettings.size = srcPage.size;
        final destPage = destDoc.pages.add();
        destPage.graphics.drawPdfTemplate(
          template,
          Offset.zero,
          destPage.getClientSize(),
        );
      }
      srcDoc.dispose();
    }

    final merged = destDoc.saveSync();
    destDoc.dispose();
    return Uint8List.fromList(merged);
  }

  /// Extracts a selected list of 1-based page numbers into a new PDF in Isolate.
  static Future<Uint8List> extractPages({
    required String pdfPath,
    required List<int> oneBasedPages,
    String? password,
  }) async {
    final bytes = await File(pdfPath).readAsBytes();
    return Isolate.run(
      () => _extractPagesSync(bytes, oneBasedPages, password),
    );
  }

  /// Splits each selected page into its own single-page PDF byte array.
  static Future<List<Uint8List>> splitIntoIndividualPdfs({
    required String pdfPath,
    required List<int> oneBasedPages,
    String? password,
  }) async {
    final bytes = await File(pdfPath).readAsBytes();
    return Isolate.run(() {
      final srcDoc = PdfDocument(inputBytes: bytes, password: password);
      final outputs = <Uint8List>[];
      try {
        for (final pageNum in oneBasedPages) {
          final idx = pageNum - 1;
          if (idx < 0 || idx >= srcDoc.pages.count) continue;
          final singleDoc = PdfDocument();
          singleDoc.pageSettings.margins.all = 0;
          final srcPage = srcDoc.pages[idx];
          singleDoc.pageSettings.size = srcPage.size;
          final destPage = singleDoc.pages.add();
          destPage.graphics.drawPdfTemplate(
            srcPage.createTemplate(),
            Offset.zero,
            destPage.getClientSize(),
          );
          outputs.add(Uint8List.fromList(singleDoc.saveSync()));
          singleDoc.dispose();
        }
      } finally {
        srcDoc.dispose();
      }
      return outputs;
    });
  }

  static Uint8List _extractPagesSync(
    Uint8List bytes,
    List<int> oneBasedPages,
    String? password,
  ) {
    final srcDoc = PdfDocument(inputBytes: bytes, password: password);
    final destDoc = PdfDocument();
    destDoc.pageSettings.margins.all = 0;
    try {
      for (final pageNum in oneBasedPages) {
        final idx = pageNum - 1;
        if (idx < 0 || idx >= srcDoc.pages.count) continue;
        final srcPage = srcDoc.pages[idx];
        destDoc.pageSettings.size = srcPage.size;
        final destPage = destDoc.pages.add();
        destPage.graphics.drawPdfTemplate(
          srcPage.createTemplate(),
          Offset.zero,
          destPage.getClientSize(),
        );
      }
      return Uint8List.fromList(destDoc.saveSync());
    } finally {
      destDoc.dispose();
      srcDoc.dispose();
    }
  }

  /// Encrypts a PDF with AES-256 bit protection.
  static Future<Uint8List> lockPdfAes256({
    required String pdfPath,
    required String password,
  }) async {
    final bytes = await File(pdfPath).readAsBytes();
    return Isolate.run(() {
      final doc = PdfDocument(inputBytes: bytes);
      doc.security.algorithm = PdfEncryptionAlgorithm.aesx256Bit;
      doc.security.userPassword = password;
      doc.security.ownerPassword = '${password}_owner';
      doc.security.permissions.addAll([
        PdfPermissionsFlags.print,
        PdfPermissionsFlags.copyContent,
      ]);
      final out = doc.saveSync();
      doc.dispose();
      return Uint8List.fromList(out);
    });
  }

  /// Decrypts and removes password protection from an AES/RC4 encrypted PDF.
  static Future<Uint8List> unlockPdf({
    required String pdfPath,
    required String password,
  }) async {
    final bytes = await File(pdfPath).readAsBytes();
    return Isolate.run(() {
      final doc = PdfDocument(inputBytes: bytes, password: password);
      doc.security.userPassword = '';
      doc.security.ownerPassword = '';
      doc.security.permissions = PdfPermissionsFlags.defaultFlags;
      final out = doc.saveSync();
      doc.dispose();
      return Uint8List.fromList(out);
    });
  }

  /// Renders every page of a PDF to high-resolution JPEG files and saves them
  /// to app storage (and optionally Downloads/YourScanner).
  static Future<List<String>> exportPdfToHighResImages({
    required String pdfPath,
    required String titlePrefix,
    String? password,
    bool saveToPublicDownloads = true,
  }) async {
    pdfx.PdfDocument doc;
    if (password != null && password.isNotEmpty) {
      final rawBytes = await File(pdfPath).readAsBytes();
      final decrypted = await Isolate.run(() {
        final sfDoc = PdfDocument(inputBytes: rawBytes, password: password);
        sfDoc.security.userPassword = '';
        sfDoc.security.ownerPassword = '';
        final out = Uint8List.fromList(sfDoc.saveSync());
        sfDoc.dispose();
        return out;
      });
      doc = await pdfx.PdfDocument.openData(decrypted);
    } else {
      doc = await pdfx.PdfDocument.openFile(pdfPath);
    }
    final savedPaths = <String>[];
    try {
      for (int i = 1; i <= doc.pagesCount; i++) {
        final page = await doc.getPage(i);
        try {
          final rendered = await page.render(
            width: page.width * 2.2,
            height: page.height * 2.2,
            format: pdfx.PdfPageImageFormat.jpeg,
            quality: 95,
            backgroundColor: '#FFFFFF',
          );
          if (rendered != null) {
            final safeTitle = StorageService.instance.sanitizeFileName(titlePrefix);
            final localPath = await StorageService.instance.writeTempBytes(
              rendered.bytes,
              '${safeTitle}_p$i',
              extension: 'jpg',
            );
            savedPaths.add(localPath);
            if (saveToPublicDownloads) {
              await StorageService.instance.saveToDownloadsYourScanner(
                sourcePath: localPath,
                fileName: '${safeTitle}_page_$i.jpg',
                mimeType: 'image/jpeg',
              );
            }
          }
        } finally {
          await page.close();
        }
      }
    } finally {
      await doc.close();
    }
    return savedPaths;
  }

  /// Builds an ISO/IEC 7810 ID-1 (85.6mm x 53.98mm) A4 printable sheet for
  /// Aadhaar, PAN, Voter ID, or Driving Licence (Stacked or Side-by-Side).
  static Future<Uint8List> buildIdCardOutput({
    required String? frontPath,
    required String? backPath,
    required IdCardLayout layout,
    required bool showBorder,
    required bool selfAttested,
    required bool asPdf,
    int? targetKb,
  }) async {
    final frontBytes =
        frontPath != null ? await File(frontPath).readAsBytes() : null;
    final backBytes =
        backPath != null ? await File(backPath).readAsBytes() : null;
    final dateStr = DateFormat('dd MMM yyyy').format(DateTime.now());

    // Render crisp A4 sheet raster (1240 x 1754 @ 150 DPI) in Isolate so both
    // PDF and compressed JPEG (<50KB / <100KB) outputs look identical.
    final sheetJpg = await Isolate.run(
      () => _renderIdCardSheetSync(
        frontBytes: frontBytes,
        backBytes: backBytes,
        isSideBySide: layout == IdCardLayout.sideBySide,
        showBorder: showBorder,
        selfAttested: selfAttested,
        dateStr: dateStr,
      ),
    );

    if (targetKb != null && targetKb > 0) {
      final compressed = await KbCompressorService.compressImagesToTargetKb(
        pageImagesBytes: [sheetJpg],
        targetKb: targetKb,
        asPdf: asPdf,
        pageSize: ExportPageSize.a4,
      );
      return compressed.bytes;
    }

    if (!asPdf) return sheetJpg;

    return Isolate.run(() => _assembleIdPdfSync(
          frontBytes: frontBytes,
          backBytes: backBytes,
          isSideBySide: layout == IdCardLayout.sideBySide,
          showBorder: showBorder,
          selfAttested: selfAttested,
          dateStr: dateStr,
        ));
  }

  static Uint8List _renderIdCardSheetSync({
    required Uint8List? frontBytes,
    required Uint8List? backBytes,
    required bool isSideBySide,
    required bool showBorder,
    required bool selfAttested,
    required String dateStr,
  }) {
    // 150 DPI A4 canvas: 1240 x 1754 px (210mm x 297mm)
    const sheetW = 1240;
    const sheetH = 1754;
    final sheet = img.Image(width: sheetW, height: sheetH, numChannels: 3);
    img.fill(sheet, color: img.ColorRgb8(255, 255, 255));

    // ISO/IEC 7810 ID-1 (85.6mm x 53.98mm) at 150 DPI = 505 x 319 px
    const cardW = 505;
    const cardH = 319;

    final Rect frontRect;
    final Rect backRect;
    if (isSideBySide) {
      const gap = 46.0;
      final startX = (sheetW - (cardW * 2 + gap)) / 2.0;
      const startY = 260.0;
      frontRect = Rect.fromLTWH(startX, startY, cardW.toDouble(), cardH.toDouble());
      backRect = Rect.fromLTWH(
        startX + cardW + gap,
        startY,
        cardW.toDouble(),
        cardH.toDouble(),
      );
    } else {
      final startX = (sheetW - cardW) / 2.0;
      const startY = 240.0;
      const gap = 64.0;
      frontRect = Rect.fromLTWH(startX, startY, cardW.toDouble(), cardH.toDouble());
      backRect = Rect.fromLTWH(
        startX,
        startY + cardH + gap,
        cardW.toDouble(),
        cardH.toDouble(),
      );
    }

    void drawCard(Uint8List? bytes, Rect rect) {
      if (bytes != null) {
        final decoded = img.decodeImage(bytes);
        if (decoded != null) {
          final baked = img.bakeOrientation(decoded);
          final fitted = img.copyResize(
            baked,
            width: rect.width.round(),
            height: rect.height.round(),
            interpolation: img.Interpolation.linear,
          );
          img.compositeImage(
            sheet,
            fitted,
            dstX: rect.left.round(),
            dstY: rect.top.round(),
          );
        }
      }
      if (showBorder) {
        img.drawRect(
          sheet,
          x1: rect.left.round(),
          y1: rect.top.round(),
          x2: rect.right.round(),
          y2: rect.bottom.round(),
          color: img.ColorRgb8(100, 116, 139),
          thickness: 2,
        );
      }
    }

    drawCard(frontBytes, frontRect);
    drawCard(backBytes, backRect);

    if (selfAttested) {
      final stampY = (isSideBySide ? frontRect.bottom : backRect.bottom) + 34;
      img.drawString(
        sheet,
        'SELF ATTESTED  |  $dateStr',
        font: img.arial24,
        x: frontRect.left.round(),
        y: stampY.round(),
        color: img.ColorRgb8(26, 71, 184),
      );
    }

    return Uint8List.fromList(img.encodeJpg(sheet, quality: 92));
  }

  static Uint8List _assembleIdPdfSync({
    required Uint8List? frontBytes,
    required Uint8List? backBytes,
    required bool isSideBySide,
    required bool showBorder,
    required bool selfAttested,
    required String dateStr,
  }) {
    final doc = PdfDocument();
    doc.pageSettings.margins.all = 0;
    doc.pageSettings.size = PdfPageSize.a4; // 595 x 842 pt
    final page = doc.pages.add();
    final sz = page.getClientSize();

    // ISO/IEC 7810 ID-1 in PDF points (1 mm = 2.83465 pt)
    const cardW = 85.6 * 2.83465; // ~242.65 pt
    const cardH = 53.98 * 2.83465; // ~153.01 pt

    final Rect frontRect;
    final Rect backRect;
    if (isSideBySide) {
      const gap = 22.0;
      final startX = (sz.width - (cardW * 2 + gap)) / 2.0;
      const startY = 120.0;
      frontRect = Rect.fromLTWH(startX, startY, cardW, cardH);
      backRect = Rect.fromLTWH(startX + cardW + gap, startY, cardW, cardH);
    } else {
      final startX = (sz.width - cardW) / 2.0;
      const startY = 110.0;
      const gap = 30.0;
      frontRect = Rect.fromLTWH(startX, startY, cardW, cardH);
      backRect = Rect.fromLTWH(startX, startY + cardH + gap, cardW, cardH);
    }

    void drawCard(Uint8List? bytes, Rect rect) {
      if (bytes != null) {
        page.graphics.drawImage(PdfBitmap(bytes), rect);
      }
      if (showBorder) {
        page.graphics.drawRectangle(
          pen: PdfPen(PdfColor(100, 116, 139), width: 1.0),
          bounds: rect,
        );
      }
    }

    drawCard(frontBytes, frontRect);
    drawCard(backBytes, backRect);

    if (selfAttested) {
      final stampY = (isSideBySide ? frontRect.bottom : backRect.bottom) + 18;
      page.graphics.drawString(
        'SELF ATTESTED  •  $dateStr',
        PdfStandardFont(PdfFontFamily.helvetica, 11, style: PdfFontStyle.bold),
        brush: PdfSolidBrush(PdfColor(26, 71, 184)),
        bounds: Rect.fromLTWH(frontRect.left, stampY, 260, 24),
      );
    }

    final bytes = doc.saveSync();
    doc.dispose();
    return Uint8List.fromList(bytes);
  }

  /// Applies custom diagonal/footer watermark text and optional page numbers
  /// across every page of a PDF inside a background Isolate.
  static Future<Uint8List> applyWatermarkAndPageNumbers({
    required String pdfPath,
    required String watermarkText,
    required double opacity,
    required double angleDegrees,
    required double fontSize,
    required int argbColor,
    required bool addPageNumbers,
    String? password,
  }) async {
    final inputBytes = await File(pdfPath).readAsBytes();
    return Isolate.run(
      () => _applyWatermarkSync(
        inputBytes: inputBytes,
        watermarkText: watermarkText,
        opacity: opacity,
        angleDegrees: angleDegrees,
        fontSize: fontSize,
        argbColor: argbColor,
        addPageNumbers: addPageNumbers,
        password: password,
      ),
    );
  }

  static Uint8List _applyWatermarkSync({
    required Uint8List inputBytes,
    required String watermarkText,
    required double opacity,
    required double angleDegrees,
    required double fontSize,
    required int argbColor,
    required bool addPageNumbers,
    String? password,
  }) {
    final srcDoc = PdfDocument(inputBytes: inputBytes, password: password);
    final destDoc = PdfDocument();
    destDoc.pageSettings.margins.all = 0;

    final r = (argbColor >> 16) & 0xFF;
    final g = (argbColor >> 8) & 0xFF;
    final b = argbColor & 0xFF;
    final brush = PdfSolidBrush(PdfColor(r, g, b));
    final wmFont = PdfStandardFont(
      PdfFontFamily.helvetica,
      fontSize,
      style: PdfFontStyle.bold,
    );
    final numFont = PdfStandardFont(PdfFontFamily.helvetica, 10);
    final total = srcDoc.pages.count;

    try {
      for (int i = 0; i < total; i++) {
        final srcPage = srcDoc.pages[i];
        destDoc.pageSettings.size = srcPage.size;
        final page = destDoc.pages.add();
        final sz = page.getClientSize();

        page.graphics.drawPdfTemplate(
          srcPage.createTemplate(),
          Offset.zero,
          sz,
        );

        if (watermarkText.trim().isNotEmpty) {
          final state = page.graphics.save();
          page.graphics.setTransparency(opacity.clamp(0.05, 0.90));
          page.graphics.translateTransform(sz.width / 2, sz.height / 2);
          page.graphics.rotateTransform(angleDegrees);
          final textSize = wmFont.measureString(watermarkText);
          page.graphics.drawString(
            watermarkText,
            wmFont,
            brush: brush,
            bounds: Rect.fromCenter(
              center: Offset.zero,
              width: math.max(textSize.width + 24, sz.width * 0.8),
              height: textSize.height + 24,
            ),
            format: PdfStringFormat(
              alignment: PdfTextAlignment.center,
              lineAlignment: PdfVerticalAlignment.middle,
            ),
          );
          page.graphics.restore(state);
        }

        if (addPageNumbers) {
          page.graphics.drawString(
            'Page ${i + 1} of $total',
            numFont,
            brush: PdfSolidBrush(PdfColor(95, 99, 104)),
            bounds: Rect.fromLTWH(0, sz.height - 28, sz.width, 20),
            format: PdfStringFormat(alignment: PdfTextAlignment.center),
          );
        }
      }
      return Uint8List.fromList(destDoc.saveSync());
    } finally {
      destDoc.dispose();
      srcDoc.dispose();
    }
  }

  /// Builds an A4 PDF from multiple gallery images using 1-up, 2-up, or 4-up
  /// grid layouts inside a background Isolate.
  static Future<Uint8List> buildGridImagesPdf({
    required List<String> imagePaths,
    required PhotoGridLayout layout,
    required bool addMargins,
    required bool landscape,
    required bool addPageNumbers,
    int? targetKb,
  }) async {
    final byteList = <Uint8List>[];
    for (final path in imagePaths) {
      byteList.add(await File(path).readAsBytes());
    }

    final pageImages = await Isolate.run(
      () => _renderGridPagesSync(
        imageBytesList: byteList,
        layoutIndex: layout.index,
        addMargins: addMargins,
        landscape: landscape,
        addPageNumbers: addPageNumbers,
      ),
    );

    if (targetKb != null && targetKb > 0) {
      final compressed = await KbCompressorService.compressImagesToTargetKb(
        pageImagesBytes: pageImages,
        targetKb: targetKb,
        asPdf: true,
        pageSize: ExportPageSize.a4,
      );
      return compressed.bytes;
    }

    return Isolate.run(
      () => _assembleGridPdfSync(
        pageImages: pageImages,
        landscape: landscape,
        addPageNumbers: addPageNumbers,
      ),
    );
  }

  static List<Uint8List> _renderGridPagesSync({
    required List<Uint8List> imageBytesList,
    required int layoutIndex,
    required bool addMargins,
    required bool landscape,
    required bool addPageNumbers,
  }) {
    final layout = PhotoGridLayout.values[layoutIndex];
    final decoded = <img.Image>[];
    for (final bytes in imageBytesList) {
      final d = img.decodeImage(bytes);
      if (d != null) {
        decoded.add(img.bakeOrientation(d));
      }
    }
    if (decoded.isEmpty) {
      throw Exception('No valid images selected.');
    }

    final perPage = layout == PhotoGridLayout.onePerPage
        ? 1
        : (layout == PhotoGridLayout.twoUp ? 2 : 4);
    final canvasW = landscape ? 1754 : 1240;
    final canvasH = landscape ? 1240 : 1754;
    final margin = addMargins ? 56 : 0;
    final footerReserve = addPageNumbers ? 44 : 0;
    final gap = addMargins ? 28 : 12;

    final renderedSheets = <Uint8List>[];
    for (int i = 0; i < decoded.length; i += perPage) {
      final sheet = img.Image(width: canvasW, height: canvasH, numChannels: 3);
      img.fill(sheet, color: img.ColorRgb8(255, 255, 255));

      final chunk = decoded.sublist(i, math.min(i + perPage, decoded.length));
      final cols = perPage == 4 ? 2 : (perPage == 2 && landscape ? 2 : 1);
      final rows = (perPage / cols).ceil();

      final usableW = canvasW - margin * 2 - gap * (cols - 1);
      final usableH = canvasH - margin * 2 - footerReserve - gap * (rows - 1);
      final cellW = usableW / cols;
      final cellH = usableH / rows;

      for (int j = 0; j < chunk.length; j++) {
        final col = j % cols;
        final row = j ~/ cols;
        final cellX = margin + col * (cellW + gap);
        final cellY = margin + row * (cellH + gap);

        final src = chunk[j];
        final srcRatio = src.width / math.max(1, src.height);
        final cellRatio = cellW / math.max(1.0, cellH);

        int drawW, drawH;
        if (srcRatio > cellRatio) {
          drawW = cellW.round();
          drawH = math.max(1, (drawW / srcRatio).round());
        } else {
          drawH = cellH.round();
          drawW = math.max(1, (drawH * srcRatio).round());
        }
        final dx = (cellX + (cellW - drawW) / 2).round();
        final dy = (cellY + (cellH - drawH) / 2).round();

        final fitted = img.copyResize(
          src,
          width: drawW,
          height: drawH,
          interpolation: img.Interpolation.linear,
        );
        img.compositeImage(sheet, fitted, dstX: dx, dstY: dy);
      }

      renderedSheets.add(Uint8List.fromList(img.encodeJpg(sheet, quality: 90)));
    }
    return renderedSheets;
  }

  static Uint8List _assembleGridPdfSync({
    required List<Uint8List> pageImages,
    required bool landscape,
    required bool addPageNumbers,
  }) {
    final doc = PdfDocument();
    doc.pageSettings.margins.all = 0;
    doc.pageSettings.size = PdfPageSize.a4;
    doc.pageSettings.orientation =
        landscape ? PdfPageOrientation.landscape : PdfPageOrientation.portrait;
    final numFont = PdfStandardFont(PdfFontFamily.helvetica, 10);

    for (int i = 0; i < pageImages.length; i++) {
      final page = doc.pages.add();
      final sz = page.getClientSize();
      page.graphics.drawImage(
        PdfBitmap(pageImages[i]),
        Rect.fromLTWH(0, 0, sz.width, sz.height),
      );
      if (addPageNumbers) {
        page.graphics.drawString(
          'Page ${i + 1} of ${pageImages.length}',
          numFont,
          brush: PdfSolidBrush(PdfColor(95, 99, 104)),
          bounds: Rect.fromLTWH(0, sz.height - 26, sz.width, 18),
          format: PdfStringFormat(alignment: PdfTextAlignment.center),
        );
      }
    }
    final bytes = doc.saveSync();
    doc.dispose();
    return Uint8List.fromList(bytes);
  }

  /// Reads PDF metadata and per-page dimensions inside a background Isolate.
  static Future<PdfMetadataInfo> inspectPdfInfo({
    required String pdfPath,
    String? password,
  }) async {
    final bytes = await File(pdfPath).readAsBytes();
    return Isolate.run(() {
      try {
        final doc = PdfDocument(inputBytes: bytes, password: password);
        final sizes = <Size>[];
        for (int i = 0; i < doc.pages.count; i++) {
          sizes.add(doc.pages[i].size);
        }
        final info = doc.documentInformation;
        final result = PdfMetadataInfo(
          pageCount: doc.pages.count,
          fileSizeBytes: bytes.length,
          title: info.title,
          author: info.author,
          subject: info.subject,
          keywords: info.keywords,
          pageSizesPt: sizes,
          isEncrypted: password != null && password.isNotEmpty,
        );
        doc.dispose();
        return result;
      } catch (e) {
        rethrow;
      }
    });
  }

  /// Updates PDF metadata fields (Title, Author, Subject, Keywords) and optionally
  /// rotates or drops pages inside a background Isolate.
  static Future<Uint8List> updatePdfMetadataAndPages({
    required String pdfPath,
    required String title,
    required String author,
    required String subject,
    required String keywords,
    List<int>? keepOneBasedPages,
    Map<int, int>? pageQuarterTurns,
    String? password,
  }) async {
    final bytes = await File(pdfPath).readAsBytes();
    return Isolate.run(() {
      final srcDoc = PdfDocument(inputBytes: bytes, password: password);
      final destDoc = PdfDocument();
      destDoc.pageSettings.margins.all = 0;

      try {
        final pagesToKeep = keepOneBasedPages ??
            List.generate(srcDoc.pages.count, (i) => i + 1);
        for (final pageNum in pagesToKeep) {
          final idx = pageNum - 1;
          if (idx < 0 || idx >= srcDoc.pages.count) continue;
          final srcPage = srcDoc.pages[idx];
          final turns = (pageQuarterTurns?[pageNum] ?? 0) % 4;
          final swapDims = turns == 1 || turns == 3;
          final targetSize = swapDims
              ? Size(srcPage.size.height, srcPage.size.width)
              : srcPage.size;

          destDoc.pageSettings.size = targetSize;
          final destPage = destDoc.pages.add();
          final template = srcPage.createTemplate();

          if (turns == 0) {
            destPage.graphics.drawPdfTemplate(
              template,
              Offset.zero,
              destPage.getClientSize(),
            );
          } else {
            final state = destPage.graphics.save();
            final sz = destPage.getClientSize();
            destPage.graphics.translateTransform(sz.width / 2, sz.height / 2);
            destPage.graphics.rotateTransform(turns * 90.0);
            destPage.graphics.drawPdfTemplate(
              template,
              Offset(-srcPage.size.width / 2, -srcPage.size.height / 2),
              srcPage.size,
            );
            destPage.graphics.restore(state);
          }
        }

        destDoc.documentInformation.title = title;
        destDoc.documentInformation.author = author;
        destDoc.documentInformation.subject = subject;
        destDoc.documentInformation.keywords = keywords;

        return Uint8List.fromList(destDoc.saveSync());
      } finally {
        destDoc.dispose();
        srcDoc.dispose();
      }
    });
  }
}
