import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';

/// Screen 13: Watermark, Stamp & Page Numbering Studio.
class PdfWatermarkScreen extends StatefulWidget {
  const PdfWatermarkScreen({super.key, this.initialDocument});

  final ScannedDocument? initialDocument;

  @override
  State<PdfWatermarkScreen> createState() => _PdfWatermarkScreenState();
}

class _PdfWatermarkScreenState extends State<PdfWatermarkScreen> {
  String? _pdfPath;
  String? _pdfName;
  int _pageCount = 1;

  final TextEditingController _textController =
      TextEditingController(text: 'CONFIDENTIAL');
  double _opacity = 0.25;
  double _angle = -35.0;
  double _fontSize = 44.0;
  Color _color = AppColors.primary;
  bool _addPageNumbers = true;
  bool _applying = false;

  static const _presets = [
    'CONFIDENTIAL',
    'DRAFT',
    'COPY',
    'APPROVED',
    'VERIFIED',
  ];

  static const _palette = [
    AppColors.primary,
    Color(0xFF475569),
    AppColors.danger,
    Color(0xFF0E9F6E),
  ];

  @override
  void initState() {
    super.initState();
    if (widget.initialDocument != null) {
      _pdfPath = widget.initialDocument!.filePath;
      _pdfName = '${widget.initialDocument!.title}.pdf';
      _pageCount = widget.initialDocument!.pageCount;
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    super.dispose();
  }

  Future<void> _pickPdf() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.folder_open_rounded),
              title: const Text('Pick PDF from Device'),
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
      final picked = await showModalBottomSheet<ScannedDocument>(
        context: context,
        builder: (ctx) => SafeArea(
          child: docs.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('No recent documents yet.'),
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
      if (picked != null) {
        setState(() {
          _pdfPath = picked.filePath;
          _pdfName = '${picked.title}.pdf';
          _pageCount = picked.pageCount;
        });
      }
      return;
    }

    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (result == null || result.files.isEmpty) return;
    final f = result.files.first;
    if (f.path == null) return;
    setState(() {
      _pdfPath = f.path;
      _pdfName = f.name;
    });
  }

  Future<void> _applyAndSave() async {
    if (_pdfPath == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a PDF first.')),
      );
      return;
    }

    setState(() => _applying = true);
    try {
      final bytes = await PdfToolkitService.applyWatermarkAndPageNumbers(
        pdfPath: _pdfPath!,
        watermarkText: _textController.text.trim(),
        opacity: _opacity,
        angleDegrees: _angle,
        fontSize: _fontSize,
        // ignore: deprecated_member_use
        argbColor: _color.value,
        addPageNumbers: _addPageNumbers,
      );

      final title =
          '${p.basenameWithoutExtension(_pdfName ?? 'Document')}_Stamped';
      final savedPath = await StorageService.instance.writeDocumentBytes(
        bytes,
        title,
      );
      final safeName = '${StorageService.instance.sanitizeFileName(title)}.pdf';
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: savedPath,
        fileName: safeName,
      );

      final now = DateTime.now();
      final doc = ScannedDocument(
        title: title,
        filePath: savedPath,
        fileSizeBytes: bytes.length,
        pageCount: _pageCount,
        createdAt: now,
        updatedAt: now,
      );
      final id = await DatabaseHelper.instance.insertDocument(doc);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved stamped PDF to Downloads/YourScanner/$safeName')),
      );
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => PdfViewerScreen(document: doc.copyWith(id: id)),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Watermark failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final wmText = _textController.text.trim();

    return Scaffold(
      appBar: AppBar(title: const Text('Watermark & Page Numbers')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // File Selector Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Row(
                        children: [
                          Icon(Icons.picture_as_pdf_rounded,
                              color: context.accentColor),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _pdfName ?? 'No PDF selected',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                          OutlinedButton(
                            onPressed: _pickPdf,
                            child: Text(_pdfPath == null ? 'Pick PDF' : 'Change'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Live A4 Preview Card
                  Center(
                    child: Container(
                      width: 210,
                      height: 280,
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: context.borderColor),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.06),
                            blurRadius: 14,
                            offset: const Offset(0, 5),
                          ),
                        ],
                      ),
                      child: Stack(
                        children: [
                          // Simulated document lines
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                height: 10,
                                width: 100,
                                color: Colors.grey.shade300,
                              ),
                              const SizedBox(height: 12),
                              for (int i = 0; i < 9; i++) ...[
                                Container(
                                  height: 6,
                                  width: i.isEven ? 170 : 140,
                                  color: Colors.grey.shade200,
                                ),
                                const SizedBox(height: 9),
                              ],
                            ],
                          ),
                          // Live Watermark Overlay
                          if (wmText.isNotEmpty)
                            Center(
                              child: Transform.rotate(
                                angle: _angle * math.pi / 180,
                                child: Opacity(
                                  opacity: _opacity,
                                  child: Text(
                                    wmText,
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: (_fontSize * 0.45).clamp(12, 34),
                                      fontWeight: FontWeight.w900,
                                      color: _color,
                                      letterSpacing: 1.5,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          if (_addPageNumbers)
                            Align(
                              alignment: Alignment.bottomCenter,
                              child: Text(
                                'Page 1 of $_pageCount',
                                style: TextStyle(
                                  fontSize: 9.5,
                                  color: Colors.grey.shade700,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Controls Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TextField(
                            controller: _textController,
                            onChanged: (_) => setState(() {}),
                            decoration: const InputDecoration(
                              labelText: 'Watermark Text (optional)',
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: _presets
                                .map(
                                  (p) => ActionChip(
                                    label: Text(p, style: const TextStyle(fontSize: 11.5)),
                                    onPressed: () {
                                      _textController.text = p;
                                      setState(() {});
                                    },
                                  ),
                                )
                                .toList(),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              const Text('Color:',
                                  style: TextStyle(fontWeight: FontWeight.w600)),
                              const SizedBox(width: 12),
                              for (final c in _palette)
                                GestureDetector(
                                  onTap: () => setState(() => _color = c),
                                  child: Container(
                                    width: 28,
                                    height: 28,
                                    margin: const EdgeInsets.only(right: 10),
                                    decoration: BoxDecoration(
                                      color: c,
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: _color == c
                                            ? Colors.black
                                            : Colors.transparent,
                                        width: 2,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text('Opacity: ${(_opacity * 100).round()}%'),
                          Slider(
                            value: _opacity,
                            min: 0.08,
                            max: 0.80,
                            onChanged: (v) => setState(() => _opacity = v),
                          ),
                          Text('Angle: ${_angle.round()}°'),
                          Slider(
                            value: _angle,
                            min: -45,
                            max: 45,
                            onChanged: (v) => setState(() => _angle = v),
                          ),
                          Text('Font Size: ${_fontSize.round()} pt'),
                          Slider(
                            value: _fontSize,
                            min: 20,
                            max: 72,
                            onChanged: (v) => setState(() => _fontSize = v),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Add Bottom Page Numbers'),
                            value: _addPageNumbers,
                            onChanged: (v) =>
                                setState(() => _addPageNumbers = v),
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
                  onPressed: _applying ? null : _applyAndSave,
                  icon: _applying
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.verified_outlined),
                  label: const Text('Apply & Save PDF'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
