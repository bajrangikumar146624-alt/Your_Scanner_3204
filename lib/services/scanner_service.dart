import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:google_mlkit_document_scanner/google_mlkit_document_scanner.dart';
import 'package:image/image.dart' as img;
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/services/image_processor.dart';
import 'package:your_scanner/services/storage_service.dart';

class ScannerService {
  ScannerService._internal();
  static final ScannerService instance = ScannerService._internal();

  /// Launches Google ML Kit's hardware-accelerated native Document Scanner UI
  /// (native C++/GPU/NPU edge detection, perspective deskew, multi-page capture).
  Future<List<ScanPageModel>> scanWithMlKit({
    int pageLimit = 25,
    bool allowGalleryImport = true,
    ScanFilterType defaultFilter = ScanFilterType.magicColor,
  }) async {
    final options = DocumentScannerOptions(
      documentFormats: {DocumentFormat.jpeg},
      mode: ScannerMode.full,
      pageLimit: pageLimit,
      isGalleryImport: allowGalleryImport,
    );

    final scanner = DocumentScanner(options: options);
    try {
      final result = await scanner.scanDocument();
      final images = result.images ?? const <String>[];
      if (images.isEmpty) return [];

      final pages = <ScanPageModel>[];
      for (final imagePath in images) {
        final page = await ingestCapturedImage(
          sourcePath: imagePath,
          filter: defaultFilter,
          autoDetectCorners: false, // ML Kit already perspective-cropped
        );
        pages.add(page);
      }
      return pages;
    } finally {
      await scanner.close();
    }
  }

  /// Ingests a raw camera or gallery image: safely downscales to max 2400px in
  /// a background Isolate, detects document corners if needed, and applies the
  /// initial filter.
  Future<ScanPageModel> ingestCapturedImage({
    required String sourcePath,
    required ScanFilterType filter,
    bool autoDetectCorners = true,
  }) async {
    final id = '${DateTime.now().microsecondsSinceEpoch}';
    final workingBytes = await ImageProcessor.prepareWorkingImage(sourcePath);
    final origPath = await StorageService.instance.writePageBytes(
      workingBytes,
      id,
      suffix: 'orig',
    );

    List<NormalizedPoint> corners = const [
      NormalizedPoint(0.0, 0.0),
      NormalizedPoint(1.0, 0.0),
      NormalizedPoint(1.0, 1.0),
      NormalizedPoint(0.0, 1.0),
    ];

    if (autoDetectCorners) {
      corners = await detectDocumentCornersFromBytes(workingBytes);
    }

    final shouldWarp = autoDetectCorners && _isNonTrivialQuad(corners);
    final processedBytes = await ImageProcessor.processPage(
      originalPath: origPath,
      filter: filter,
      rotationTurns: 0,
      corners: corners,
      applyPerspectiveWarp: shouldWarp,
      fingerStrokes: const [],
    );

    final procPath = await StorageService.instance.writePageBytes(
      processedBytes,
      id,
      suffix: 'proc',
    );

    return ScanPageModel(
      id: id,
      originalPath: origPath,
      processedPath: procPath,
      filter: filter,
      corners: corners,
      needsPerspectiveWarp: shouldWarp,
    );
  }

  bool _isNonTrivialQuad(List<NormalizedPoint> corners) {
    const eps = 0.025;
    return (corners[0].dx - 0.0).abs() > eps ||
        (corners[0].dy - 0.0).abs() > eps ||
        (corners[1].dx - 1.0).abs() > eps ||
        (corners[2].dx - 1.0).abs() > eps;
  }

  /// Fast heuristic edge-contour detector running in a background Isolate on a
  /// downscaled frame to detect the 4 corners [TL, TR, BR, BL] of a document.
  Future<List<NormalizedPoint>> detectDocumentCornersFromBytes(
    Uint8List jpegBytes,
  ) async {
    final raw = await Isolate.run(() => _detectQuadSync(jpegBytes));
    return raw.map((p) => NormalizedPoint(p[0], p[1])).toList();
  }

  /// Lightweight frame-analysis corner detector for live camera YUV planes.
  Future<List<NormalizedPoint>> detectCornersFromLumaPlane({
    required Uint8List yBytes,
    required int width,
    required int height,
    required int bytesPerRow,
  }) async {
    final raw = await Isolate.run(
      () => _detectQuadFromLumaPlaneSync(
        yBytes: yBytes,
        width: width,
        height: height,
        bytesPerRow: bytesPerRow,
      ),
    );
    return raw.map((p) => NormalizedPoint(p[0], p[1])).toList();
  }

  static bool areQuadsStable(
    List<NormalizedPoint> a,
    List<NormalizedPoint> b, {
    double threshold = 0.035,
  }) {
    if (a.length != 4 || b.length != 4) return false;
    for (int i = 0; i < 4; i++) {
      final dist = math.sqrt(
        math.pow(a[i].dx - b[i].dx, 2) + math.pow(a[i].dy - b[i].dy, 2),
      );
      if (dist > threshold) return false;
    }
    return true;
  }

  static List<List<double>> _detectQuadSync(Uint8List jpegBytes) {
    final decoded = img.decodeImage(jpegBytes);
    if (decoded == null) {
      return const [
        [0.08, 0.08],
        [0.92, 0.08],
        [0.92, 0.92],
        [0.08, 0.92],
      ];
    }

    const sampleW = 160;
    final sample = img.copyResize(decoded, width: sampleW);
    final w = sample.width;
    final h = sample.height;
    final lum = Uint8List(w * h);

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final p = sample.getPixel(x, y);
        lum[y * w + x] = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round();
      }
    }
    return _findQuadInGrayBuffer(lum, w, h);
  }

  static List<List<double>> _detectQuadFromLumaPlaneSync({
    required Uint8List yBytes,
    required int width,
    required int height,
    required int bytesPerRow,
  }) {
    // Subsample directly to ~120px wide without decoding JPEG
    final step = math.max(1, (width / 120).round());
    final sw = (width / step).floor();
    final sh = (height / step).floor();
    if (sw < 24 || sh < 24) {
      return const [
        [0.08, 0.10],
        [0.92, 0.10],
        [0.92, 0.90],
        [0.08, 0.90],
      ];
    }

    final lum = Uint8List(sw * sh);
    for (int y = 0; y < sh; y++) {
      final srcRow = y * step * bytesPerRow;
      for (int x = 0; x < sw; x++) {
        final idx = srcRow + x * step;
        lum[y * sw + x] = idx < yBytes.length ? yBytes[idx] : 128;
      }
    }
    return _findQuadInGrayBuffer(lum, sw, sh);
  }

  static List<List<double>> _findQuadInGrayBuffer(
    Uint8List lum,
    int w,
    int h,
  ) {
    // Compute Sobel gradient magnitude and find brightest paper contour bounds
    double minX = w * 0.10, maxX = w * 0.90;
    double minY = h * 0.10, maxY = h * 0.90;

    // Sample bright page center luminance to adaptively locate page edges
    int centerSum = 0, centerCount = 0;
    for (int y = (h * 0.35).round(); y < (h * 0.65).round(); y++) {
      for (int x = (w * 0.35).round(); x < (w * 0.65).round(); x++) {
        centerSum += lum[y * w + x];
        centerCount++;
      }
    }
    final centerMean = centerCount > 0 ? centerSum / centerCount : 180.0;
    final edgeThreshold = math.max(28.0, centerMean * 0.18);

    // Search inward along 4 edge bands for strongest document boundary peaks
    int leftBound = (w * 0.08).round();
    int rightBound = (w * 0.92).round();
    int topBound = (h * 0.08).round();
    int bottomBound = (h * 0.92).round();

    // Left edge scan
    for (int x = 2; x < w * 0.35; x++) {
      int edgeHits = 0;
      for (int y = (h * 0.25).round(); y < (h * 0.75).round(); y++) {
        final gx = (lum[y * w + x + 1] - lum[y * w + x - 1]).abs();
        if (gx > edgeThreshold) edgeHits++;
      }
      if (edgeHits > h * 0.18) {
        leftBound = x;
        break;
      }
    }

    // Right edge scan
    for (int x = w - 3; x > w * 0.65; x--) {
      int edgeHits = 0;
      for (int y = (h * 0.25).round(); y < (h * 0.75).round(); y++) {
        final gx = (lum[y * w + x + 1] - lum[y * w + x - 1]).abs();
        if (gx > edgeThreshold) edgeHits++;
      }
      if (edgeHits > h * 0.18) {
        rightBound = x;
        break;
      }
    }

    // Top edge scan
    for (int y = 2; y < h * 0.35; y++) {
      int edgeHits = 0;
      for (int x = (w * 0.25).round(); x < (w * 0.75).round(); x++) {
        final gy = (lum[(y + 1) * w + x] - lum[(y - 1) * w + x]).abs();
        if (gy > edgeThreshold) edgeHits++;
      }
      if (edgeHits > w * 0.18) {
        topBound = y;
        break;
      }
    }

    // Bottom edge scan
    for (int y = h - 3; y > h * 0.65; y--) {
      int edgeHits = 0;
      for (int x = (w * 0.25).round(); x < (w * 0.75).round(); x++) {
        final gy = (lum[(y + 1) * w + x] - lum[(y - 1) * w + x]).abs();
        if (gy > edgeThreshold) edgeHits++;
      }
      if (edgeHits > w * 0.18) {
        bottomBound = y;
        break;
      }
    }

    if (rightBound - leftBound > w * 0.25 &&
        bottomBound - topBound > h * 0.25) {
      minX = leftBound.toDouble();
      maxX = rightBound.toDouble();
      minY = topBound.toDouble();
      maxY = bottomBound.toDouble();
    }

    return [
      [(minX / w).clamp(0.03, 0.45), (minY / h).clamp(0.03, 0.45)],
      [(maxX / w).clamp(0.55, 0.97), (minY / h).clamp(0.03, 0.45)],
      [(maxX / w).clamp(0.55, 0.97), (maxY / h).clamp(0.55, 0.97)],
      [(minX / w).clamp(0.03, 0.45), (maxY / h).clamp(0.55, 0.97)],
    ];
  }

  static Future<bool> fileExists(String path) => File(path).exists();
}
