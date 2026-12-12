import 'dart:io';
import 'dart:ui';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;

enum OcrScriptMode {
  both('English + Hindi (Auto)'),
  latin('English / Latin'),
  devanagari('Hindi / Devanagari');

  const OcrScriptMode(this.label);
  final String label;
}

class OcrTextBlockBox {
  const OcrTextBlockBox({
    required this.text,
    required this.boundingBox,
  });

  final String text;
  final Rect boundingBox;
}

class OcrResult {
  const OcrResult({
    required this.fullText,
    required this.imageWidth,
    required this.imageHeight,
    required this.blocks,
  });

  final String fullText;
  final double imageWidth;
  final double imageHeight;
  final List<OcrTextBlockBox> blocks;
}

class OcrService {
  OcrService._internal();
  static final OcrService instance = OcrService._internal();

  /// Runs offline on-device ML Kit Text Recognition v2 (Latin + Devanagari).
  Future<OcrResult> recognizeImage({
    required String imagePath,
    OcrScriptMode scriptMode = OcrScriptMode.both,
  }) async {
    final fileBytes = await File(imagePath).readAsBytes();
    final decoded = img.decodeImage(fileBytes);
    final imgW = (decoded?.width ?? 1000).toDouble();
    final imgH = (decoded?.height ?? 1400).toDouble();

    final inputImage = InputImage.fromFilePath(imagePath);

    if (scriptMode == OcrScriptMode.latin) {
      return _runSingleScript(
        inputImage,
        TextRecognitionScript.latin,
        imgW,
        imgH,
      );
    }

    if (scriptMode == OcrScriptMode.devanagari) {
      return _runSingleScript(
        inputImage,
        TextRecognitionScript.devanagari,
        imgW,
        imgH,
      );
    }

    // Dual offline recognition: run Devanagari (which recognizes both Devanagari
    // and embedded ASCII/Latin) and Latin, choosing best coverage or merging.
    final latinRes = await _runSingleScript(
      inputImage,
      TextRecognitionScript.latin,
      imgW,
      imgH,
    );
    final devaRes = await _runSingleScript(
      inputImage,
      TextRecognitionScript.devanagari,
      imgW,
      imgH,
    );

    final hasDevanagariChars =
        RegExp(r'[\u0900-\u097F]').hasMatch(devaRes.fullText);

    if (hasDevanagariChars) {
      // Combine any unique non-overlapping Latin blocks if needed
      return OcrResult(
        fullText: devaRes.fullText.trim().isNotEmpty
            ? devaRes.fullText
            : latinRes.fullText,
        imageWidth: imgW,
        imageHeight: imgH,
        blocks: devaRes.blocks.isNotEmpty ? devaRes.blocks : latinRes.blocks,
      );
    }

    return latinRes.fullText.trim().isNotEmpty ? latinRes : devaRes;
  }

  Future<OcrResult> _runSingleScript(
    InputImage inputImage,
    TextRecognitionScript script,
    double imgW,
    double imgH,
  ) async {
    final recognizer = TextRecognizer(script: script);
    try {
      final recognized = await recognizer.processImage(inputImage);
      final blocks = recognized.blocks
          .map(
            (b) => OcrTextBlockBox(
              text: b.text,
              boundingBox: b.boundingBox,
            ),
          )
          .toList();
      return OcrResult(
        fullText: recognized.text,
        imageWidth: imgW,
        imageHeight: imgH,
        blocks: blocks,
      );
    } finally {
      await recognizer.close();
    }
  }
}
