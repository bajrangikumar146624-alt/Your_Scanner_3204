import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/image_processor.dart';
import 'package:your_scanner/services/ocr_service.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/permission_primer_sheet.dart';

/// Screen 8: Offline OCR Screen (Google ML Kit Text Recognition v2: Latin + Devanagari).
class OfflineOcrScreen extends StatefulWidget {
  const OfflineOcrScreen({
    super.key,
    this.initialImagePath,
    this.linkedDocument,
  });

  final String? initialImagePath;
  final ScannedDocument? linkedDocument;

  @override
  State<OfflineOcrScreen> createState() => _OfflineOcrScreenState();
}

class _OfflineOcrScreenState extends State<OfflineOcrScreen> {
  String? _imagePath;
  OcrScriptMode _scriptMode = OcrScriptMode.both;
  OcrResult? _ocrResult;
  final TextEditingController _textController = TextEditingController();
  bool _runningOcr = false;
  bool _exportingPdf = false;

  @override
  void initState() {
    super.initState();
    _imagePath = widget.initialImagePath;
    if (_imagePath != null) {
      _runOcr();
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _pickImage(ImageSource source) async {
    if (source == ImageSource.camera) {
      final ok = await PermissionPrimerSheet.ensureCameraPermission(context);
      if (!ok) return;
    } else {
      final ok =
          await PermissionPrimerSheet.ensurePhotoOrStoragePermission(context);
      if (!ok) return;
    }

    final picker = ImagePicker();
    final picked = await picker.pickImage(source: source, imageQuality: 95);
    if (picked == null) return;

    final prepared = await ImageProcessor.prepareWorkingImage(picked.path);
    final savedTemp =
        await StorageService.instance.writeTempBytes(prepared, 'ocr_src');
    setState(() => _imagePath = savedTemp);
    await _runOcr();
  }

  Future<void> _runOcr() async {
    if (_imagePath == null) return;
    setState(() => _runningOcr = true);
    try {
      final res = await OcrService.instance.recognizeImage(
        imagePath: _imagePath!,
        scriptMode: _scriptMode,
      );
      if (!mounted) return;
      setState(() {
        _ocrResult = res;
        _textController.text = res.fullText;
      });

      if (widget.linkedDocument != null && res.fullText.trim().isNotEmpty) {
        await DatabaseHelper.instance.updateDocument(
          widget.linkedDocument!.copyWith(
            ocrText: res.fullText,
            updatedAt: DateTime.now(),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Offline OCR failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _runningOcr = false);
    }
  }

  Future<void> _copyAll() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Copied extracted text to clipboard.')),
      );
    }
  }

  Future<void> _shareText() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    await StorageService.instance.shareText(
      text,
      subject: 'Extracted Text — YOUR SCANNER',
    );
  }

  Future<void> _saveTxt() async {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    final name = 'OCR_${DateFormat('ddMMMyyyy_HHmm').format(DateTime.now())}';
    final bytes = Uint8List.fromList(utf8.encode(text));
    final localPath = await StorageService.instance.writeTempBytes(
      bytes,
      name,
      extension: 'txt',
    );
    await StorageService.instance.saveToDownloadsYourScanner(
      sourcePath: localPath,
      fileName: '$name.txt',
      mimeType: 'text/plain',
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved Downloads/YourScanner/$name.txt')),
      );
    }
  }

  Future<void> _saveSearchablePdf() async {
    if (_imagePath == null || _ocrResult == null) return;
    setState(() => _exportingPdf = true);
    try {
      final imgBytes = await File(_imagePath!).readAsBytes();
      final editedResult = OcrResult(
        fullText: _textController.text,
        imageWidth: _ocrResult!.imageWidth,
        imageHeight: _ocrResult!.imageHeight,
        blocks: _ocrResult!.blocks,
      );
      final pdfBytes = await PdfToolkitService.buildSearchablePdf(
        imageBytes: imgBytes,
        ocrResult: editedResult,
      );
      final title =
          'Searchable_${DateFormat('ddMMMyyyy_HHmm').format(DateTime.now())}';
      final savedPath = await StorageService.instance.writeDocumentBytes(
        pdfBytes,
        title,
      );
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: savedPath,
        fileName: '$title.pdf',
      );

      final thumbBytes = await ImageProcessor.generateThumbnail(imgBytes);
      final thumbPath = await StorageService.instance.writeThumbnailBytes(
        thumbBytes,
        '${DateTime.now().millisecondsSinceEpoch}',
      );
      final now = DateTime.now();
      final doc = ScannedDocument(
        title: title,
        filePath: savedPath,
        thumbnailPath: thumbPath,
        fileSizeBytes: pdfBytes.length,
        pageCount: 1,
        ocrText: _textController.text,
        createdAt: now,
        updatedAt: now,
        pageImagePaths: [_imagePath!],
      );
      final id = await DatabaseHelper.instance.insertDocument(doc);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Saved Searchable PDF to Downloads/YourScanner/$title.pdf'),
        ),
      );
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PdfViewerScreen(document: doc.copyWith(id: id)),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to export Searchable PDF: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _exportingPdf = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Offline OCR'),
        actions: [
          PopupMenuButton<OcrScriptMode>(
            icon: const Icon(Icons.translate_rounded),
            onSelected: (mode) {
              setState(() => _scriptMode = mode);
              if (_imagePath != null) _runOcr();
            },
            itemBuilder: (_) => OcrScriptMode.values
                .map(
                  (m) => PopupMenuItem(
                    value: m,
                    child: Row(
                      children: [
                        if (_scriptMode == m)
                          Icon(Icons.check, size: 16, color: context.accentColor)
                        else
                          const SizedBox(width: 16),
                        const SizedBox(width: 8),
                        Text(m.label),
                      ],
                    ),
                  ),
                )
                .toList(),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Top Preview with Detected Text Overlay
            Container(
              height: 230,
              margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              decoration: BoxDecoration(
                color: context.cardColor,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.borderColor),
              ),
              child: _imagePath == null
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.document_scanner_outlined,
                              size: 38, color: context.textSecondary),
                          const SizedBox(height: 10),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FilledButton.icon(
                                onPressed: () => _pickImage(ImageSource.camera),
                                icon: const Icon(Icons.camera_alt_rounded,
                                    size: 18),
                                label: const Text('Camera'),
                              ),
                              const SizedBox(width: 10),
                              OutlinedButton.icon(
                                onPressed: () => _pickImage(ImageSource.gallery),
                                icon: const Icon(Icons.photo_library_outlined,
                                    size: 18),
                                label: const Text('Gallery'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    )
                  : ClipRRect(
                      borderRadius: BorderRadius.circular(15),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.file(File(_imagePath!), fit: BoxFit.contain),
                          if (_ocrResult != null)
                            IgnorePointer(
                              child: CustomPaint(
                                painter: _OcrOverlayPainter(result: _ocrResult!),
                              ),
                            ),
                          if (_runningOcr)
                            Container(
                              color: Colors.black38,
                              child: const Center(
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          Positioned(
                            right: 8,
                            bottom: 8,
                            child: ActionChip(
                              label: const Text('Change Image'),
                              onPressed: () => _pickImage(ImageSource.gallery),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),

            // Editable Extracted Text Box
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: TextField(
                  controller: _textController,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  decoration: InputDecoration(
                    hintText: _runningOcr
                        ? 'Recognizing text locally on device...'
                        : 'Extracted text will appear here (100% offline)...',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide: BorderSide(color: context.borderColor),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(16),
                      borderSide:
                          BorderSide(color: context.accentColor, width: 1.5),
                    ),
                  ),
                ),
              ),
            ),

            // Bottom OCR Actions
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _copyAll,
                          icon: const Icon(Icons.copy_rounded, size: 17),
                          label: const Text('Copy All'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _shareText,
                          icon: const Icon(Icons.share_outlined, size: 17),
                          label: const Text('Share Text'),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _saveTxt,
                          icon: const Icon(Icons.description_outlined, size: 17),
                          label: const Text('Save .TXT'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: (_exportingPdf || _imagePath == null)
                          ? null
                          : _saveSearchablePdf,
                      icon: _exportingPdf
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.picture_as_pdf_rounded),
                      label: const Text('Save as Searchable PDF'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OcrOverlayPainter extends CustomPainter {
  _OcrOverlayPainter({required this.result});
  final OcrResult result;

  @override
  void paint(Canvas canvas, Size size) {
    if (result.imageWidth <= 0 || result.imageHeight <= 0) return;
    final scale = math.min(
      size.width / result.imageWidth,
      size.height / result.imageHeight,
    );
    final drawnW = result.imageWidth * scale;
    final drawnH = result.imageHeight * scale;
    final dx = (size.width - drawnW) / 2;
    final dy = (size.height - drawnH) / 2;

    final fillPaint = Paint()
      ..color = AppColors.laserCyan.withValues(alpha: 0.16)
      ..style = PaintingStyle.fill;
    final borderPaint = Paint()
      ..color = AppColors.emeraldDot.withValues(alpha: 0.75)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (final block in result.blocks) {
      final rect = Rect.fromLTWH(
        dx + block.boundingBox.left * scale,
        dy + block.boundingBox.top * scale,
        block.boundingBox.width * scale,
        block.boundingBox.height * scale,
      );
      canvas.drawRect(rect, fillPaint);
      canvas.drawRect(rect, borderPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _OcrOverlayPainter oldDelegate) => true;
}
