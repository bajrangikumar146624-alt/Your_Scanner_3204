import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/image_processor.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/permission_primer_sheet.dart';

/// Screen 6: ID Card Maker Screen (Aadhaar, PAN, Voter ID, Driving Licence).
/// ISO/IEC 7810 ID-1 (85.6mm x 53.98mm) aspect ratio, Stacked vs Side-by-Side,
/// border frame toggle, optional Self Attested + date stamp, PDF or JPEG (<50KB/100KB).
class IdCardMakerScreen extends StatefulWidget {
  const IdCardMakerScreen({super.key, this.initialFrontPath});

  final String? initialFrontPath;

  @override
  State<IdCardMakerScreen> createState() => _IdCardMakerScreenState();
}

class _IdCardMakerScreenState extends State<IdCardMakerScreen> {
  static const double _id1AspectRatio = 85.6 / 53.98; // ~1.5858

  String? _frontPath;
  String? _backPath;
  IdCardLayout _layout = IdCardLayout.stacked;
  bool _showBorder = true;
  bool _selfAttested = false;
  bool _asPdf = true;
  int? _targetKb; // null, 100, or 50
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _frontPath = widget.initialFrontPath;
  }

  Future<void> _pickCardSide(bool isFront) async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_rounded),
              title: const Text('Capture Card Photo'),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Import from Gallery'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null || !mounted) return;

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

    // Auto-crop center/bounds to ISO/IEC 7810 ID-1 ratio + clean illumination
    final rawBytes = await ImageProcessor.prepareWorkingImage(picked.path);
    final croppedBytes = await Isolate.run(() {
      final decoded = img.decodeImage(rawBytes);
      if (decoded == null) return rawBytes;
      final w = decoded.width;
      final h = decoded.height;
      int cropW = w;
      int cropH = (w / _id1AspectRatio).round();
      if (cropH > h) {
        cropH = h;
        cropW = (h * _id1AspectRatio).round();
      }
      final x = ((w - cropW) / 2).round();
      final y = ((h - cropH) / 2).round();
      final cropped = img.copyCrop(decoded, x: x, y: y, width: cropW, height: cropH);
      return Uint8List.fromList(img.encodeJpg(cropped, quality: 92));
    });

    final sideTag = isFront ? 'id_front' : 'id_back';
    final tempPath =
        await StorageService.instance.writeTempBytes(croppedBytes, sideTag);
    final cleanedBytes = await ImageProcessor.processPage(
      originalPath: tempPath,
      filter: ScanFilterType.removeShadow,
      rotationTurns: 0,
      corners: const [
        NormalizedPoint(0, 0),
        NormalizedPoint(1, 0),
        NormalizedPoint(1, 1),
        NormalizedPoint(0, 1),
      ],
      applyPerspectiveWarp: false,
      fingerStrokes: const [],
    );
    final finalPath =
        await StorageService.instance.writeTempBytes(cleanedBytes, '${sideTag}_clean');

    if (mounted) {
      setState(() {
        if (isFront) {
          _frontPath = finalPath;
        } else {
          _backPath = finalPath;
        }
      });
    }
  }

  Future<void> _exportIdCard() async {
    if (_frontPath == null && _backPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least the Front side of the ID card.')),
      );
      return;
    }

    setState(() => _exporting = true);
    try {
      final bytes = await PdfToolkitService.buildIdCardOutput(
        frontPath: _frontPath,
        backPath: _backPath,
        layout: _layout,
        showBorder: _showBorder,
        selfAttested: _selfAttested,
        asPdf: _asPdf,
        targetKb: _targetKb,
      );

      final title = 'ID_Card_${DateFormat('ddMMMyyyy').format(DateTime.now())}';
      final ext = _asPdf ? 'pdf' : 'jpg';
      final savedPath = await StorageService.instance.writeDocumentBytes(
        bytes,
        title,
        extension: ext,
      );

      final safeName = '${StorageService.instance.sanitizeFileName(title)}.$ext';
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: savedPath,
        fileName: safeName,
        mimeType: _asPdf ? 'application/pdf' : 'image/jpeg',
      );

      if (_asPdf) {
        String? thumbPath;
        if (_frontPath != null) {
          final frontBytes = await File(_frontPath!).readAsBytes();
          final thumbBytes = await ImageProcessor.generateThumbnail(frontBytes);
          thumbPath = await StorageService.instance.writeThumbnailBytes(
            thumbBytes,
            '${DateTime.now().millisecondsSinceEpoch}',
          );
        }
        final now = DateTime.now();
        final doc = ScannedDocument(
          title: title,
          filePath: savedPath,
          thumbnailPath: thumbPath,
          fileSizeBytes: bytes.length,
          pageCount: 1,
          createdAt: now,
          updatedAt: now,
        );
        final id = await DatabaseHelper.instance.insertDocument(doc);
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved (${doc.formattedSize}) to Downloads/YourScanner')),
        );
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => PdfViewerScreen(document: doc.copyWith(id: id)),
          ),
        );
      } else {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Saved JPEG (${(bytes.length / 1024).toStringAsFixed(1)} KB) to Downloads/YourScanner/$safeName',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dateStr = DateFormat('dd MMM yyyy').format(DateTime.now());

    return Scaffold(
      appBar: AppBar(title: const Text('ID Card Maker')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // Printable A4 Canvas Preview
                  Center(
                    child: Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxWidth: 360),
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: context.borderColor),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.06),
                            blurRadius: 16,
                            offset: const Offset(0, 6),
                          ),
                        ],
                      ),
                      child: AspectRatio(
                        aspectRatio: 1 / 1.38,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              'A4 Printable Canvas • ISO/IEC 7810 ID-1',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.grey.shade600,
                              ),
                            ),
                            const SizedBox(height: 16),
                            if (_layout == IdCardLayout.stacked) ...[
                              _IdDropZone(
                                label: 'Front Side',
                                imagePath: _frontPath,
                                showBorder: _showBorder,
                                onTap: () => _pickCardSide(true),
                              ),
                              const SizedBox(height: 14),
                              _IdDropZone(
                                label: 'Back Side',
                                imagePath: _backPath,
                                showBorder: _showBorder,
                                onTap: () => _pickCardSide(false),
                              ),
                            ] else
                              Row(
                                children: [
                                  Expanded(
                                    child: _IdDropZone(
                                      label: 'Front',
                                      imagePath: _frontPath,
                                      showBorder: _showBorder,
                                      onTap: () => _pickCardSide(true),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: _IdDropZone(
                                      label: 'Back',
                                      imagePath: _backPath,
                                      showBorder: _showBorder,
                                      onTap: () => _pickCardSide(false),
                                    ),
                                  ),
                                ],
                              ),
                            if (_selfAttested) ...[
                              const SizedBox(height: 14),
                              Text(
                                'SELF ATTESTED  •  $dateStr',
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.primary,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),

                  // Options Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Layout & Stamp Options',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 10),
                          SegmentedButton<IdCardLayout>(
                            segments: const [
                              ButtonSegment(
                                value: IdCardLayout.stacked,
                                label: Text('Stacked'),
                                icon: Icon(Icons.view_agenda_outlined, size: 17),
                              ),
                              ButtonSegment(
                                value: IdCardLayout.sideBySide,
                                label: Text('Side-by-Side'),
                                icon: Icon(Icons.view_column_outlined, size: 17),
                              ),
                            ],
                            selected: {_layout},
                            onSelectionChanged: (s) =>
                                setState(() => _layout = s.first),
                          ),
                          const SizedBox(height: 8),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Card Border Frame'),
                            value: _showBorder,
                            onChanged: (v) => setState(() => _showBorder = v),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Add "Self Attested" + Date Stamp'),
                            value: _selfAttested,
                            onChanged: (v) => setState(() => _selfAttested = v),
                          ),
                          const Divider(),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              const Text(
                                'Format:',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                              const SizedBox(width: 10),
                              ChoiceChip(
                                label: const Text('A4 PDF'),
                                selected: _asPdf,
                                onSelected: (_) => setState(() => _asPdf = true),
                              ),
                              const SizedBox(width: 8),
                              ChoiceChip(
                                label: const Text('JPEG'),
                                selected: !_asPdf,
                                onSelected: (_) => setState(() => _asPdf = false),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            children: [
                              ChoiceChip(
                                label: const Text('Standard'),
                                selected: _targetKb == null,
                                onSelected: (_) => setState(() => _targetKb = null),
                              ),
                              ChoiceChip(
                                label: const Text('< 100 KB'),
                                selected: _targetKb == 100,
                                onSelected: (_) => setState(() => _targetKb = 100),
                              ),
                              ChoiceChip(
                                label: const Text('< 50 KB'),
                                selected: _targetKb == 50,
                                onSelected: (_) => setState(() => _targetKb = 50),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _exporting ? null : _exportIdCard,
                  icon: _exporting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.save_alt_rounded),
                  label: Text(_asPdf ? 'Export A4 PDF' : 'Export Compressed JPEG'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IdDropZone extends StatelessWidget {
  const _IdDropZone({
    required this.label,
    required this.imagePath,
    required this.showBorder,
    required this.onTap,
  });

  final String label;
  final String? imagePath;
  final bool showBorder;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AspectRatio(
        aspectRatio: 85.6 / 53.98,
        child: Container(
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: showBorder ? Colors.blueGrey.shade300 : Colors.grey.shade300,
              width: showBorder ? 1.5 : 1,
            ),
          ),
          child: imagePath != null && File(imagePath!).existsSync()
              ? ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Image.file(File(imagePath!), fit: BoxFit.cover),
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Text(
                            'Replace',
                            style: TextStyle(color: Colors.white, fontSize: 10),
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.add_a_photo_outlined,
                        color: AppColors.primary.withValues(alpha: 0.75)),
                    const SizedBox(height: 6),
                    Text(
                      'Tap to add $label',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey.shade700,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
