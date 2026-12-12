import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/kb_compressor_service.dart';
import 'package:your_scanner/services/storage_service.dart';

/// Screen 5: Dedicated "Compress to KB" Screen.
class CompressKbScreen extends StatefulWidget {
  const CompressKbScreen({super.key, this.initialDocument});

  final ScannedDocument? initialDocument;

  @override
  State<CompressKbScreen> createState() => _CompressKbScreenState();
}

class _CompressKbScreenState extends State<CompressKbScreen> {
  String? _filePath;
  String? _fileName;
  int _originalBytes = 0;
  int _pageCount = 1;
  bool _isPdfInput = true;
  bool _outputAsPdf = true;

  int _targetKb = 100;
  late final TextEditingController _kbController;
  bool _compressing = false;

  @override
  void initState() {
    super.initState();
    _kbController = TextEditingController(text: '$_targetKb');
    if (widget.initialDocument != null) {
      _loadFromScannedDoc(widget.initialDocument!);
    }
  }

  @override
  void dispose() {
    _kbController.dispose();
    super.dispose();
  }

  void _loadFromScannedDoc(ScannedDocument doc) {
    setState(() {
      _filePath = doc.filePath;
      _fileName = '${doc.title}.pdf';
      _originalBytes = doc.fileSizeBytes;
      _pageCount = doc.pageCount;
      _isPdfInput = true;
      _outputAsPdf = true;
    });
  }

  Future<void> _pickFile() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.folder_open_rounded),
              title: const Text('Pick PDF or Image from Device'),
              onTap: () => Navigator.pop(ctx, 'device'),
            ),
            ListTile(
              leading: const Icon(Icons.history_rounded),
              title: const Text('Choose from Recent Scans'),
              onTap: () => Navigator.pop(ctx, 'recent'),
            ),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;

    if (choice == 'recent') {
      final docs = await DatabaseHelper.instance.getDocuments(limit: 20);
      if (!mounted) return;
      final selected = await showModalBottomSheet<ScannedDocument>(
        context: context,
        builder: (ctx) => SafeArea(
          child: docs.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('No recent documents found.'),
                )
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: docs.length,
                  itemBuilder: (_, i) => ListTile(
                    leading: const Icon(Icons.picture_as_pdf_rounded),
                    title: Text(docs[i].title),
                    subtitle: Text(docs[i].formattedSize),
                    onTap: () => Navigator.pop(ctx, docs[i]),
                  ),
                ),
        ),
      );
      if (selected != null) _loadFromScannedDoc(selected);
      return;
    }

    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png'],
    );
    if (picked == null || picked.files.isEmpty) return;
    final file = picked.files.first;
    if (file.path == null) return;

    final path = file.path!;
    final len = file.size > 0 ? file.size : await File(path).length();
    final isPdf = path.toLowerCase().endsWith('.pdf');

    setState(() {
      _filePath = path;
      _fileName = file.name;
      _originalBytes = len;
      _pageCount = 1;
      _isPdfInput = isPdf;
      _outputAsPdf = isPdf;
    });
  }

  void _setTargetKb(int kb) {
    final clamped = kb.clamp(10, 2000);
    setState(() {
      _targetKb = clamped;
      _kbController.text = '$clamped';
    });
  }

  Future<void> _compressAndSave() async {
    if (_filePath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a PDF or image first.')),
      );
      return;
    }

    setState(() => _compressing = true);
    try {
      final result = await KbCompressorService.compressFileToKb(
        filePath: _filePath!,
        targetKb: _targetKb,
        outputAsPdf: _outputAsPdf,
      );

      final baseTitle =
          '${p.basenameWithoutExtension(_fileName ?? 'Compressed')}_${_targetKb}KB';
      final ext = result.isPdf ? 'pdf' : 'jpg';
      final savedPath = await StorageService.instance.writeDocumentBytes(
        result.bytes,
        baseTitle,
        extension: ext,
      );

      final safeName = '${StorageService.instance.sanitizeFileName(baseTitle)}.$ext';
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: savedPath,
        fileName: safeName,
        mimeType: result.isPdf ? 'application/pdf' : 'image/jpeg',
      );

      ScannedDocument? savedDoc;
      if (result.isPdf) {
        String? thumbPath;
        try {
          final pdfDoc = await pdfx.PdfDocument.openData(result.bytes);
          if (pdfDoc.pagesCount > 0) {
            final firstPage = await pdfDoc.getPage(1);
            final rendered = await firstPage.render(
              width: 200,
              height: 280,
              format: pdfx.PdfPageImageFormat.jpeg,
              quality: 80,
              backgroundColor: '#FFFFFF',
            );
            await firstPage.close();
            if (rendered != null) {
              thumbPath = await StorageService.instance.writeThumbnailBytes(
                rendered.bytes,
                '${DateTime.now().millisecondsSinceEpoch}',
              );
            }
          }
          await pdfDoc.close();
        } catch (_) {}

        final now = DateTime.now();
        final doc = ScannedDocument(
          title: baseTitle,
          filePath: savedPath,
          thumbnailPath: thumbPath,
          fileSizeBytes: result.sizeBytes,
          pageCount: result.pageCount,
          createdAt: now,
          updatedAt: now,
        );
        final id = await DatabaseHelper.instance.insertDocument(doc);
        savedDoc = doc.copyWith(id: id);
      }

      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Compression Complete'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Final size: ${(result.sizeKb).toStringAsFixed(1)} KB (Target ≤ $_targetKb KB)',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                'Saved to Downloads/YourScanner/$safeName\nQuality: Q=${result.qualityUsed} • Scale ${(result.scaleUsed * 100).round()}%',
                style: TextStyle(color: context.textSecondary, fontSize: 13),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                StorageService.instance.shareFiles([savedPath], subject: safeName);
              },
              child: const Text('Share'),
            ),
            if (savedDoc != null)
              FilledButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => PdfViewerScreen(document: savedDoc!),
                    ),
                  );
                },
                child: const Text('Open PDF'),
              )
            else
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Done'),
              ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Compression failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _compressing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final originalKb = _originalBytes / 1024.0;
    final reductionPct = originalKb > 0
        ? (((originalKb - _targetKb) / originalKb) * 100).clamp(0.0, 99.0)
        : 0.0;

    return Scaffold(
      appBar: AppBar(title: const Text('Compress to KB')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // Selected File Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: context.primarySoft,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              _isPdfInput
                                  ? Icons.picture_as_pdf_rounded
                                  : Icons.image_rounded,
                              color: context.accentColor,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _fileName ?? 'No file selected',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                    color: context.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _filePath == null
                                      ? 'Pick any PDF or image to compress'
                                      : '${originalKb.toStringAsFixed(1)} KB • $_pageCount ${_pageCount == 1 ? 'page' : 'pages'}',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: context.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          OutlinedButton(
                            onPressed: _pickFile,
                            child: Text(
                                _filePath == null ? 'Pick File' : 'Change File'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Choose Target Size Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Choose Target Size (KB)',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _PresetChip(
                                label: '20 KB (Exam Ready)',
                                selected: _targetKb == 20,
                                onTap: () => _setTargetKb(20),
                              ),
                              _PresetChip(
                                label: '50 KB',
                                selected: _targetKb == 50,
                                onTap: () => _setTargetKb(50),
                              ),
                              _PresetChip(
                                label: '100 KB (Recommended)',
                                selected: _targetKb == 100,
                                onTap: () => _setTargetKb(100),
                              ),
                              _PresetChip(
                                label: '200 KB',
                                selected: _targetKb == 200,
                                onTap: () => _setTargetKb(200),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            children: [
                              Expanded(
                                child: Slider(
                                  value: _targetKb.toDouble().clamp(10, 2000),
                                  min: 10,
                                  max: 2000,
                                  divisions: 199,
                                  label: '$_targetKb KB',
                                  onChanged: (v) => _setTargetKb(v.round()),
                                ),
                              ),
                              SizedBox(
                                width: 92,
                                child: TextField(
                                  controller: _kbController,
                                  keyboardType: TextInputType.number,
                                  textAlign: TextAlign.center,
                                  decoration: const InputDecoration(
                                    suffixText: 'KB',
                                    contentPadding: EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 10,
                                    ),
                                  ),
                                  onChanged: (val) {
                                    final parsed = int.tryParse(val);
                                    if (parsed != null && parsed >= 10) {
                                      setState(() {
                                        _targetKb = math.min(2000, parsed);
                                      });
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                          if (!_isPdfInput && _filePath != null) ...[
                            const SizedBox(height: 8),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              title: const Text('Save Output as PDF'),
                              subtitle: const Text(
                                'Turn off to save as compressed JPEG',
                              ),
                              value: _outputAsPdf,
                              onChanged: (v) => setState(() => _outputAsPdf = v),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Estimated Output Preview Card (Mint Green)
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: context.mintBg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: context.mintText.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(Icons.verified_rounded,
                                color: context.mintText, size: 20),
                            const SizedBox(width: 8),
                            Text(
                              'Estimated Output Preview',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: context.mintText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            _StatColumn(
                              label: 'Target Cap',
                              value: '≤ $_targetKb KB',
                              color: context.mintText,
                            ),
                            _StatColumn(
                              label: 'Reduction',
                              value: _originalBytes == 0
                                  ? '--'
                                  : '${reductionPct.toStringAsFixed(0)}%',
                              color: context.mintText,
                            ),
                            _StatColumn(
                              label: 'Quality',
                              value: _targetKb >= 100
                                  ? 'High'
                                  : (_targetKb >= 40 ? 'Balanced' : 'Compact'),
                              color: context.mintText,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Uses 7-step binary search with a 95% safety cap so your file never exceeds government or exam portal limits.',
                          style: TextStyle(
                            fontSize: 12,
                            color: context.mintText.withValues(alpha: 0.9),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _compressing ? null : _compressAndSave,
                  child: _compressing
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Compress & Save'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PresetChip extends StatelessWidget {
  const _PresetChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      selectedColor: context.accentColor,
      labelStyle: TextStyle(
        color: selected ? Colors.white : context.textPrimary,
        fontWeight: FontWeight.w600,
        fontSize: 12.5,
      ),
      onSelected: (_) => onTap(),
    );
  }
}

class _StatColumn extends StatelessWidget {
  const _StatColumn({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: color.withValues(alpha: 0.8),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );
  }
}
