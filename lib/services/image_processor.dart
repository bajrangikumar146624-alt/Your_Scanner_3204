import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:your_scanner/models/scan_page.dart';

class ImageProcessor {
  ImageProcessor._();

  static const int maxProcessingEdge = 2400;

  /// Downscales raw 50MP/108MP camera or gallery images to max 2400px on longest
  /// edge inside a background Isolate to prevent OOM on 3GB/4GB RAM devices.
  static Future<Uint8List> prepareWorkingImage(String sourcePath) async {
    final rawBytes = await File(sourcePath).readAsBytes();
    return Isolate.run(() => _prepareWorkingImageSync(rawBytes));
  }

  static Uint8List _prepareWorkingImageSync(Uint8List rawBytes) {
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) {
      throw Exception('Unsupported or corrupted image file.');
    }
    final baked = img.bakeOrientation(decoded);
    final longest = math.max(baked.width, baked.height);
    final resized = longest > maxProcessingEdge
        ? (baked.width >= baked.height
            ? img.copyResize(
                baked,
                width: maxProcessingEdge,
                interpolation: img.Interpolation.linear,
              )
            : img.copyResize(
                baked,
                height: maxProcessingEdge,
                interpolation: img.Interpolation.linear,
              ))
        : baked;

    return Uint8List.fromList(img.encodeJpg(resized, quality: 92));
  }

  /// Generates a lightweight 200x280 JPEG thumbnail in a background Isolate.
  static Future<Uint8List> generateThumbnail(Uint8List imageBytes) async {
    return Isolate.run(() {
      final decoded = img.decodeImage(imageBytes);
      if (decoded == null) return imageBytes;
      final thumb = img.copyResizeCropSquare(decoded, size: 220);
      final portrait = img.copyResize(
        decoded,
        width: decoded.width >= decoded.height ? 200 : null,
        height: decoded.height > decoded.width ? 280 : null,
        interpolation: img.Interpolation.linear,
      );
      final target = portrait.width > 0 && portrait.height > 0 ? portrait : thumb;
      return Uint8List.fromList(img.encodeJpg(target, quality: 80));
    });
  }

  /// Applies perspective warp (if custom corners), rotation, optional finger
  /// erasure mask inpainting, and selected commercial-grade CV filter inside
  /// a background Isolate.
  static Future<Uint8List> processPage({
    required String originalPath,
    required ScanFilterType filter,
    required int rotationTurns,
    required List<NormalizedPoint> corners,
    required bool applyPerspectiveWarp,
    required List<BrushStroke> fingerStrokes,
    bool autoCleanBorderFingers = false,
  }) async {
    final rawBytes = await File(originalPath).readAsBytes();
    final cornerList = corners.map((c) => [c.dx, c.dy]).toList();
    final strokeList = fingerStrokes
        .map(
          (s) => {
            'radius': s.normalizedRadius,
            'points': s.points.map((p) => [p.dx, p.dy]).toList(),
          },
        )
        .toList();

    return Isolate.run(
      () => _processPageSync(
        rawBytes: rawBytes,
        filterIndex: filter.index,
        rotationTurns: rotationTurns,
        corners: cornerList,
        applyPerspectiveWarp: applyPerspectiveWarp,
        strokes: strokeList,
        autoCleanBorderFingers: autoCleanBorderFingers ||
            filter == ScanFilterType.eraseFinger,
      ),
    );
  }

  static Uint8List _processPageSync({
    required Uint8List rawBytes,
    required int filterIndex,
    required int rotationTurns,
    required List<List<double>> corners,
    required bool applyPerspectiveWarp,
    required List<Map<String, dynamic>> strokes,
    required bool autoCleanBorderFingers,
  }) {
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) {
      throw Exception('Failed to decode image.');
    }

    var working = img.bakeOrientation(decoded);

    // 1. Smart memory cap
    final longest = math.max(working.width, working.height);
    if (longest > maxProcessingEdge) {
      working = working.width >= working.height
          ? img.copyResize(working, width: maxProcessingEdge)
          : img.copyResize(working, height: maxProcessingEdge);
    }

    // 2. 4-point projective homography perspective deskew
    if (applyPerspectiveWarp && corners.length == 4) {
      working = _perspectiveWarp(working, corners);
    }

    // 3. Rotation (0, 90, 180, 270)
    final turns = ((rotationTurns % 4) + 4) % 4;
    if (turns != 0) {
      working = img.copyRotate(working, angle: turns * 90);
    }

    // 4. Finger & stain removal (manual brush + auto edge skin detection)
    final filter = ScanFilterType.values[filterIndex];
    if (strokes.isNotEmpty || autoCleanBorderFingers) {
      working = _inpaintFingers(
        working,
        strokes: strokes,
        autoBorderDetect: autoCleanBorderFingers,
      );
    }

    // 5. Apply selected CV filter
    switch (filter) {
      case ScanFilterType.magicColor:
        working = _applyMagicColor(working);
        break;
      case ScanFilterType.removeShadow:
        working = _applyIlluminationNormalization(working, stretchWhite: false);
        break;
      case ScanFilterType.eraseFinger:
        working = _applyMagicColor(working);
        break;
      case ScanFilterType.bwCrisp:
        working = _applyBwCrispAdaptive(working);
        break;
      case ScanFilterType.original:
        break;
    }

    return Uint8List.fromList(img.encodeJpg(working, quality: 92));
  }

  /// Extracts a transparent PNG signature from a photo of a handwritten
  /// signature on paper (or drawn image) by normalizing illumination and
  /// stripping paper background pixels to alpha = 0.
  static Future<Uint8List> extractTransparentSignature(String sourcePath) async {
    final bytes = await File(sourcePath).readAsBytes();
    return Isolate.run(() {
      final decoded = img.decodeImage(bytes);
      if (decoded == null) {
        throw Exception('Could not decode signature image.');
      }
      var working = img.bakeOrientation(decoded);
      if (math.max(working.width, working.height) > 1200) {
        working = working.width >= working.height
            ? img.copyResize(working, width: 1200)
            : img.copyResize(working, height: 1200);
      }

      // Normalize paper illumination first so uneven paper shadow disappears
      final normalized =
          _applyIlluminationNormalization(working, stretchWhite: true);

      final w = normalized.width;
      final h = normalized.height;
      final out = img.Image(width: w, height: h, numChannels: 4);

      int minX = w, minY = h, maxX = -1, maxY = -1;

      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final p = normalized.getPixel(x, y);
          final r = p.r.toDouble();
          final g = p.g.toDouble();
          final b = p.b.toDouble();
          final lum = 0.299 * r + 0.587 * g + 0.114 * b;

          // Paper threshold: >= 205 is paper background -> transparent
          if (lum >= 205) {
            out.setPixelRgba(x, y, 0, 0, 0, 0);
          } else {
            // Smooth anti-aliased alpha ramp between lum 120..205
            final alpha = ((205.0 - lum) / 85.0 * 255.0).clamp(0.0, 255.0).round();
            // Deepen ink color while preserving blue/black pen hue
            final ir = (r * 0.65).clamp(0.0, 255.0).round();
            final ig = (g * 0.65).clamp(0.0, 255.0).round();
            final ib = (b * 0.72).clamp(0.0, 255.0).round();
            out.setPixelRgba(x, y, ir, ig, ib, alpha);

            if (alpha > 40) {
              if (x < minX) minX = x;
              if (y < minY) minY = y;
              if (x > maxX) maxX = x;
              if (y > maxY) maxY = y;
            }
          }
        }
      }

      if (maxX > minX && maxY > minY) {
        final pad = 12;
        final cx = math.max(0, minX - pad);
        final cy = math.max(0, minY - pad);
        final cw = math.min(w - cx, (maxX - minX) + pad * 2);
        final ch = math.min(h - cy, (maxY - minY) + pad * 2);
        final cropped = img.copyCrop(out, x: cx, y: cy, width: cw, height: ch);
        return Uint8List.fromList(img.encodePng(cropped));
      }

      return Uint8List.fromList(img.encodePng(out));
    });
  }

  /// Fast morphological dilation + Gaussian blur background illumination map
  /// estimation. Divides luminance by illumination map to erase shadows cleanly.
  static img.Image _applyIlluminationNormalization(
    img.Image src, {
    required bool stretchWhite,
  }) {
    final w = src.width;
    final h = src.height;

    // Work on an 1/8th scale map for fast O(N) morphological closing
    final mapW = math.max(32, (w / 8).round());
    final mapH = math.max(32, (h / 8).round());
    final small = img.copyResize(
      src,
      width: mapW,
      height: mapH,
      interpolation: img.Interpolation.average,
    );

    final smallLum = Float32List(mapW * mapH);
    for (int y = 0; y < mapH; y++) {
      for (int x = 0; x < mapW; x++) {
        final px = small.getPixel(x, y);
        smallLum[y * mapW + x] =
            0.299 * px.r + 0.587 * px.g + 0.114 * px.b;
      }
    }

    // Separable morphological dilation (max filter) erases dark text strokes
    // and leaves only the smooth paper lighting/shadow surface.
    final radius = math.max(4, (math.min(mapW, mapH) * 0.045).round());
    final dilated = _separableMaxFilter(smallLum, mapW, mapH, radius);

    // Smooth the background map with Gaussian blur
    final bgImg = img.Image(width: mapW, height: mapH, numChannels: 1);
    for (int y = 0; y < mapH; y++) {
      for (int x = 0; x < mapW; x++) {
        final v = dilated[y * mapW + x].clamp(1.0, 255.0).round();
        bgImg.setPixelR(x, y, v);
      }
    }
    final blurredBg = img.gaussianBlur(bgImg, radius: 6);

    final out = img.Image(width: w, height: h, numChannels: 3);
    final sxScale = (mapW - 1) / math.max(1, w - 1);
    final syScale = (mapH - 1) / math.max(1, h - 1);

    for (int y = 0; y < h; y++) {
      final fy = y * syScale;
      final y0 = fy.floor().clamp(0, mapH - 1);
      final y1 = math.min(mapH - 1, y0 + 1);
      final wy = fy - y0;

      for (int x = 0; x < w; x++) {
        final fx = x * sxScale;
        final x0 = fx.floor().clamp(0, mapW - 1);
        final x1 = math.min(mapW - 1, x0 + 1);
        final wx = fx - x0;

        final b00 = blurredBg.getPixel(x0, y0).r.toDouble();
        final b10 = blurredBg.getPixel(x1, y0).r.toDouble();
        final b01 = blurredBg.getPixel(x0, y1).r.toDouble();
        final b11 = blurredBg.getPixel(x1, y1).r.toDouble();

        final bgVal = math.max(
          28.0,
          (b00 * (1 - wx) + b10 * wx) * (1 - wy) +
              (b01 * (1 - wx) + b11 * wx) * wy,
        );

        final p = src.getPixel(x, y);
        // Divide luminance channel by estimated illumination map
        final scale = 250.0 / bgVal;
        double nr = p.r * scale;
        double ng = p.g * scale;
        double nb = p.b * scale;

        if (stretchWhite) {
          // Gently push near-white paper values to pure #FFFFFF
          final lum = 0.299 * nr + 0.587 * ng + 0.114 * nb;
          if (lum > 218.0) {
            final t = ((lum - 218.0) / 37.0).clamp(0.0, 1.0);
            nr = nr + (255.0 - nr) * t;
            ng = ng + (255.0 - ng) * t;
            nb = nb + (255.0 - nb) * t;
          }
        }

        out.setPixelRgb(
          x,
          y,
          nr.clamp(0.0, 255.0).round(),
          ng.clamp(0.0, 255.0).round(),
          nb.clamp(0.0, 255.0).round(),
        );
      }
    }

    return out;
  }

  /// Magic Color: Illumination normalization + white-point stretch + vivid
  /// ink/stamp saturation + mild S-curve contrast for commercial-grade scans.
  static img.Image _applyMagicColor(img.Image src) {
    final norm = _applyIlluminationNormalization(src, stretchWhite: true);
    final w = norm.width;
    final h = norm.height;

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final p = norm.getPixel(x, y);
        double r = p.r.toDouble();
        double g = p.g.toDouble();
        double b = p.b.toDouble();

        final lum = 0.299 * r + 0.587 * g + 0.114 * b;
        // Boost contrast of dark/colored text while locking white background
        if (lum < 232.0) {
          // Darken mid-tones slightly for crisp readability
          final factor = lum < 140.0 ? 0.86 : (0.86 + 0.14 * ((lum - 140.0) / 92.0));
          r *= factor;
          g *= factor;
          b *= factor;

          // Boost chroma saturation by 22% so blue ink & red stamps stay vivid
          final newLum = 0.299 * r + 0.587 * g + 0.114 * b;
          r = newLum + (r - newLum) * 1.22;
          g = newLum + (g - newLum) * 1.22;
          b = newLum + (b - newLum) * 1.22;
        } else {
          r = 255;
          g = 255;
          b = 255;
        }

        norm.setPixelRgb(
          x,
          y,
          r.clamp(0.0, 255.0).round(),
          g.clamp(0.0, 255.0).round(),
          b.clamp(0.0, 255.0).round(),
        );
      }
    }
    return norm;
  }

  /// B&W Crisp: Illumination normalization + fast integral-image adaptive
  /// thresholding (Bradley-Roth method) for razor-sharp xerox-style text.
  static img.Image _applyBwCrispAdaptive(img.Image src) {
    final norm = _applyIlluminationNormalization(src, stretchWhite: true);
    final w = norm.width;
    final h = norm.height;

    final gray = Uint8List(w * h);
    final integral = Int64List((w + 1) * (h + 1));

    for (int y = 0; y < h; y++) {
      int rowSum = 0;
      final rowOffset = (y + 1) * (w + 1);
      final prevRowOffset = y * (w + 1);
      for (int x = 0; x < w; x++) {
        final p = norm.getPixel(x, y);
        final lum = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round().clamp(0, 255);
        gray[y * w + x] = lum;
        rowSum += lum;
        integral[rowOffset + x + 1] = integral[prevRowOffset + x + 1] + rowSum;
      }
    }

    final radius = math.max(12, (math.min(w, h) * 0.025).round());
    const thresholdBias = 0.13;
    final out = img.Image(width: w, height: h, numChannels: 3);

    for (int y = 0; y < h; y++) {
      final y1 = math.max(0, y - radius);
      final y2 = math.min(h - 1, y + radius);
      for (int x = 0; x < w; x++) {
        final x1 = math.max(0, x - radius);
        final x2 = math.min(w - 1, x + radius);

        final count = (x2 - x1 + 1) * (y2 - y1 + 1);
        final sum = integral[(y2 + 1) * (w + 1) + (x2 + 1)] -
            integral[y1 * (w + 1) + (x2 + 1)] -
            integral[(y2 + 1) * (w + 1) + x1] +
            integral[y1 * (w + 1) + x1];

        final localMean = sum / count;
        final val = gray[y * w + x];

        // Soft anti-aliased binary transition around adaptive threshold
        final cutoff = math.min(220.0, localMean * (1.0 - thresholdBias));
        int bw;
        if (val < cutoff - 14) {
          bw = 12;
        } else if (val > cutoff + 10) {
          bw = 255;
        } else {
          final t = ((val - (cutoff - 14)) / 24.0).clamp(0.0, 1.0);
          bw = (12 + t * 243).round();
        }
        out.setPixelRgb(x, y, bw, bw, bw);
      }
    }

    return out;
  }

  /// Erases fingers holding document edges using brush strokes + optional
  /// border skin-hue segmentation, then performs neighbor paper-patch inpainting.
  static img.Image _inpaintFingers(
    img.Image src, {
    required List<Map<String, dynamic>> strokes,
    required bool autoBorderDetect,
  }) {
    final w = src.width;
    final h = src.height;
    final mask = Uint8List(w * h);
    bool hasMask = false;

    // 1. Paint user finger-erase strokes onto binary mask
    for (final stroke in strokes) {
      final normR = (stroke['radius'] as num).toDouble();
      final rPx = math.max(6, (normR * math.min(w, h)).round());
      final rSq = rPx * rPx;
      final points = (stroke['points'] as List<dynamic>);
      for (final pt in points) {
        final coords = pt as List<dynamic>;
        final cx = ((coords[0] as num).toDouble() * w).round();
        final cy = ((coords[1] as num).toDouble() * h).round();
        final x0 = math.max(0, cx - rPx);
        final x1 = math.min(w - 1, cx + rPx);
        final y0 = math.max(0, cy - rPx);
        final y1 = math.min(h - 1, cy + rPx);
        for (int y = y0; y <= y1; y++) {
          final dy = y - cy;
          for (int x = x0; x <= x1; x++) {
            final dx = x - cx;
            if (dx * dx + dy * dy <= rSq) {
              mask[y * w + x] = 1;
              hasMask = true;
            }
          }
        }
      }
    }

    // 2. Auto-detect fingers/thumbs on outer 14% page borders using skin-tone rule
    if (autoBorderDetect) {
      final marginX = (w * 0.14).round();
      final marginY = (h * 0.12).round();
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final nearEdge = x < marginX ||
              x >= w - marginX ||
              y < marginY ||
              y >= h - marginY;
          if (!nearEdge) continue;

          final p = src.getPixel(x, y);
          final r = p.r.toInt();
          final g = p.g.toInt();
          final b = p.b.toInt();
          final maxC = math.max(r, math.max(g, b));
          final minC = math.min(r, math.min(g, b));

          // Peer-reviewed RGB skin classifier for fingers touching document edge
          final isSkin = r > 90 &&
              g > 40 &&
              b > 20 &&
              (maxC - minC) > 18 &&
              (r - g).abs() > 14 &&
              r > g &&
              r > b;
          if (isSkin) {
            mask[y * w + x] = 1;
            hasMask = true;
          }
        }
      }
      if (hasMask) {
        // Dilate detected border skin mask slightly by 6px to catch finger edges
        _dilateMask(mask, w, h, 6);
      }
    }

    if (!hasMask) return src;

    // 3. Inpaint masked pixels outward-in by sampling unmasked local paper ring
    final out = src.clone();
    final stepOffsets = <List<int>>[];
    const sampleRadii = [8, 18, 34, 56, 84];
    for (final rad in sampleRadii) {
      for (int a = 0; a < 12; a++) {
        final theta = a * (math.pi * 2 / 12);
        stepOffsets.add([
          (math.cos(theta) * rad).round(),
          (math.sin(theta) * rad).round(),
        ]);
      }
    }

    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (mask[y * w + x] == 0) continue;

        int sumR = 0, sumG = 0, sumB = 0, count = 0;
        for (final off in stepOffsets) {
          final sx = x + off[0];
          final sy = y + off[1];
          if (sx < 0 || sx >= w || sy < 0 || sy >= h) continue;
          if (mask[sy * w + sx] == 0) {
            final sp = src.getPixel(sx, sy);
            // Weight lighter paper pixels to avoid dragging nearby text into patch
            final lum = sp.r * 0.3 + sp.g * 0.59 + sp.b * 0.11;
            if (lum > 140 || count == 0) {
              sumR += sp.r.toInt();
              sumG += sp.g.toInt();
              sumB += sp.b.toInt();
              count++;
              if (count >= 6) break;
            }
          }
        }

        if (count > 0) {
          out.setPixelRgb(
            x,
            y,
            (sumR / count).round(),
            (sumG / count).round(),
            (sumB / count).round(),
          );
        } else {
          out.setPixelRgb(x, y, 248, 248, 248);
        }
      }
    }

    return out;
  }

  static void _dilateMask(Uint8List mask, int w, int h, int radius) {
    final copy = Uint8List.fromList(mask);
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        if (copy[y * w + x] == 1) continue;
        bool hit = false;
        for (int dy = -radius; dy <= radius && !hit; dy += 2) {
          final ny = y + dy;
          if (ny < 0 || ny >= h) continue;
          for (int dx = -radius; dx <= radius; dx += 2) {
            final nx = x + dx;
            if (nx >= 0 && nx < w && copy[ny * w + nx] == 1) {
              hit = true;
              break;
            }
          }
        }
        if (hit) mask[y * w + x] = 1;
      }
    }
  }

  static Float32List _separableMaxFilter(
    Float32List data,
    int w,
    int h,
    int radius,
  ) {
    final temp = Float32List(w * h);
    final out = Float32List(w * h);

    for (int y = 0; y < h; y++) {
      final row = y * w;
      for (int x = 0; x < w; x++) {
        double maxV = 0;
        final x0 = math.max(0, x - radius);
        final x1 = math.min(w - 1, x + radius);
        for (int kx = x0; kx <= x1; kx++) {
          final v = data[row + kx];
          if (v > maxV) maxV = v;
        }
        temp[row + x] = maxV;
      }
    }

    for (int y = 0; y < h; y++) {
      final y0 = math.max(0, y - radius);
      final y1 = math.min(h - 1, y + radius);
      for (int x = 0; x < w; x++) {
        double maxV = 0;
        for (int ky = y0; ky <= y1; ky++) {
          final v = temp[ky * w + x];
          if (v > maxV) maxV = v;
        }
        out[y * w + x] = maxV;
      }
    }
    return out;
  }

  /// 4-point projective homography warp with bilinear interpolation.
  static img.Image _perspectiveWarp(
    img.Image src,
    List<List<double>> normCorners,
  ) {
    final sw = src.width.toDouble();
    final sh = src.height.toDouble();

    final tlx = normCorners[0][0] * sw;
    final tly = normCorners[0][1] * sh;
    final trx = normCorners[1][0] * sw;
    final try_ = normCorners[1][1] * sh;
    final brx = normCorners[2][0] * sw;
    final bry = normCorners[2][1] * sh;
    final blx = normCorners[3][0] * sw;
    final bly = normCorners[3][1] * sh;

    final topW = math.sqrt(math.pow(trx - tlx, 2) + math.pow(try_ - tly, 2));
    final botW = math.sqrt(math.pow(brx - blx, 2) + math.pow(bry - bly, 2));
    final leftH = math.sqrt(math.pow(blx - tlx, 2) + math.pow(bly - tly, 2));
    final rightH = math.sqrt(math.pow(brx - trx, 2) + math.pow(bry - try_, 2));

    int dstW = math.max(64, math.max(topW, botW).round());
    int dstH = math.max(64, math.max(leftH, rightH).round());

    final maxDim = math.max(dstW, dstH);
    if (maxDim > maxProcessingEdge) {
      final s = maxProcessingEdge / maxDim;
      dstW = (dstW * s).round();
      dstH = (dstH * s).round();
    }

    // Solve homography mapping destination rectangle -> source quad
    final h = _computeHomography(
      dstPts: [
        [0.0, 0.0],
        [dstW.toDouble(), 0.0],
        [dstW.toDouble(), dstH.toDouble()],
        [0.0, dstH.toDouble()],
      ],
      srcPts: [
        [tlx, tly],
        [trx, try_],
        [brx, bry],
        [blx, bly],
      ],
    );

    final out = img.Image(width: dstW, height: dstH, numChannels: 3);
    final maxSx = src.width - 1;
    final maxSy = src.height - 1;

    for (int y = 0; y < dstH; y++) {
      for (int x = 0; x < dstW; x++) {
        final denom = h[6] * x + h[7] * y + 1.0;
        if (denom.abs() < 1e-6) continue;
        final sx = ((h[0] * x + h[1] * y + h[2]) / denom).clamp(0.0, maxSx.toDouble());
        final sy = ((h[3] * x + h[4] * y + h[5]) / denom).clamp(0.0, maxSy.toDouble());

        final x0 = sx.floor();
        final y0 = sy.floor();
        final x1 = math.min(maxSx, x0 + 1);
        final y1 = math.min(maxSy, y0 + 1);
        final wx = sx - x0;
        final wy = sy - y0;

        final p00 = src.getPixel(x0, y0);
        final p10 = src.getPixel(x1, y0);
        final p01 = src.getPixel(x0, y1);
        final p11 = src.getPixel(x1, y1);

        final r = ((p00.r * (1 - wx) + p10.r * wx) * (1 - wy) +
                (p01.r * (1 - wx) + p11.r * wx) * wy)
            .round();
        final g = ((p00.g * (1 - wx) + p10.g * wx) * (1 - wy) +
                (p01.g * (1 - wx) + p11.g * wx) * wy)
            .round();
        final b = ((p00.b * (1 - wx) + p10.b * wx) * (1 - wy) +
                (p01.b * (1 - wx) + p11.b * wx) * wy)
            .round();

        out.setPixelRgb(x, y, r, g, b);
      }
    }

    return out;
  }

  static List<double> _computeHomography({
    required List<List<double>> dstPts,
    required List<List<double>> srcPts,
  }) {
    final a = List.generate(8, (_) => List<double>.filled(9, 0.0));
    for (int i = 0; i < 4; i++) {
      final x = dstPts[i][0];
      final y = dstPts[i][1];
      final u = srcPts[i][0];
      final v = srcPts[i][1];

      final r1 = i * 2;
      a[r1][0] = x;
      a[r1][1] = y;
      a[r1][2] = 1;
      a[r1][6] = -u * x;
      a[r1][7] = -u * y;
      a[r1][8] = u;

      final r2 = i * 2 + 1;
      a[r2][3] = x;
      a[r2][4] = y;
      a[r2][5] = 1;
      a[r2][6] = -v * x;
      a[r2][7] = -v * y;
      a[r2][8] = v;
    }

    // Gaussian elimination with partial pivoting
    for (int col = 0; col < 8; col++) {
      int pivot = col;
      for (int row = col + 1; row < 8; row++) {
        if (a[row][col].abs() > a[pivot][col].abs()) {
          pivot = row;
        }
      }
      final tmp = a[col];
      a[col] = a[pivot];
      a[pivot] = tmp;

      final div = a[col][col];
      if (div.abs() < 1e-10) continue;
      for (int j = col; j <= 8; j++) {
        a[col][j] /= div;
      }

      for (int row = 0; row < 8; row++) {
        if (row == col) continue;
        final factor = a[row][col];
        for (int j = col; j <= 8; j++) {
          a[row][j] -= factor * a[col][j];
        }
      }
    }

    return [for (int i = 0; i < 8; i++) a[i][8]];
  }
}
