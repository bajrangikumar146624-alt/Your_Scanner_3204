import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';

/// Screen 15: PDF Inspector, Metadata Editor & Page Organizer.
class PdfMetadataScreen extends StatefulWidget {
  const PdfMetadataScreen({super.key, this.initialDocument});

  final ScannedDocument? initialDocument;

  @override
  State<PdfMetadataScreen> createState() => _PdfMetadataScreenState();
}

class _PdfMetadataScreenState extends State<PdfMetadataScreen> {
  String? _pdfPath;
  ScannedDocument? _linkedDoc;
  PdfMetadataInfo? _info;
  bool _loading = false;
  bool _saving = false;

  final TextEditingController _titleCtrl = TextEditingController();
  final TextEditingController _authorCtrl = TextEditingController();
  final TextEditingController _subjectCtrl = TextEditingController();
  final TextEditingController _keywordsCtrl = TextEditingController();

  final List<int> _activePages = [];
  final Map<int, int> _rotations = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialDocument != null) {
      _linkedDoc = widget.initialDocument;
      _loadPdf(widget.initialDocument!.filePath);
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    _authorCtrl.dispose();
    _subjectCtrl.dispose();
    _keywordsCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickPdf() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (res == null || res.files.isEmpty || res.files.first.path == null) return;
    _linkedDoc = null;
    await _loadPdf(res.files.first.path!);
  }

  Future<void> _loadPdf(String path) async {
    setState(() {
      _pdfPath = path;
      _loading = true;
    });
    try {
      final info = await PdfToolkitService.inspectPdfInfo(pdfPath: path);
      if (!mounted) return;
      setState(() {
        _info = info;
        _titleCtrl.text = info.title;
        _authorCtrl.text = info.author;
        _subjectCtrl.text = info.subject;
        _keywordsCtrl.text = info.keywords;
        _activePages
          ..clear()
          ..addAll(List.generate(info.pageCount, (i) => i + 1));
        _rotations.clear();
        _loading = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not inspect PDF: $e')),
        );
      }
    }
  }

  Future<void> _saveChanges() async {
    if (_pdfPath == null || _activePages.isEmpty) return;
    setState(() => _saving = true);
    try {
      final bytes = await PdfToolkitService.updatePdfMetadataAndPages(
        pdfPath: _pdfPath!,
        title: _titleCtrl.text.trim(),
        author: _authorCtrl.text.trim(),
        subject: _subjectCtrl.text.trim(),
        keywords: _keywordsCtrl.text.trim(),
        keepOneBasedPages: _activePages,
        pageQuarterTurns: _rotations,
      );

      if (_linkedDoc != null) {
        await File(_linkedDoc!.filePath).writeAsBytes(bytes, flush: true);
        final updated = _linkedDoc!.copyWith(
          title: _titleCtrl.text.trim().isNotEmpty
              ? _titleCtrl.text.trim()
              : _linkedDoc!.title,
          fileSizeBytes: bytes.length,
          pageCount: _activePages.length,
          updatedAt: DateTime.now(),
        );
        await DatabaseHelper.instance.updateDocument(updated);
      } else {
        final name = _titleCtrl.text.trim().isNotEmpty
            ? _titleCtrl.text.trim()
            : 'Edited_${DateTime.now().millisecondsSinceEpoch}';
        final saved = await StorageService.instance.writeDocumentBytes(
          bytes,
          name,
        );
        await StorageService.instance.saveToDownloadsYourScanner(
          sourcePath: saved,
          fileName: '${StorageService.instance.sanitizeFileName(name)}.pdf',
        );
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PDF metadata & page changes saved.')),
      );
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Save failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _formatDims(Size ptSize) {
    final mmW = (ptSize.width / 2.83465).round();
    final mmH = (ptSize.height / 2.83465).round();
    return '$mmW × $mmH mm';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PDF Inspector & Metadata'),
        actions: [
          TextButton(
            onPressed: _pickPdf,
            child: Text(_pdfPath == null ? 'Pick PDF' : 'Change'),
          ),
        ],
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _info == null
                ? Center(
                    child: FilledButton.icon(
                      onPressed: _pickPdf,
                      icon: const Icon(Icons.picture_as_pdf_rounded),
                      label: const Text('Select PDF to Inspect'),
                    ),
                  )
                : Column(
                    children: [
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.all(16),
                          children: [
                            // Summary Specs Card
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: context.mintBg,
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceAround,
                                children: [
                                  _SpecTile(
                                    label: 'Pages',
                                    value: '${_activePages.length}',
                                    color: context.mintText,
                                  ),
                                  _SpecTile(
                                    label: 'File Size',
                                    value:
                                        '${(_info!.fileSizeBytes / 1024).toStringAsFixed(1)} KB',
                                    color: context.mintText,
                                  ),
                                  _SpecTile(
                                    label: 'Page 1 Size',
                                    value: _info!.pageSizesPt.isNotEmpty
                                        ? _formatDims(_info!.pageSizesPt.first)
                                        : '--',
                                    color: context.mintText,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 16),

                            // Metadata Fields Card
                            Card(
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'PDF Properties',
                                      style: TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w700,
                                        color: context.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    TextField(
                                      controller: _titleCtrl,
                                      decoration: const InputDecoration(
                                          labelText: 'Title'),
                                    ),
                                    const SizedBox(height: 10),
                                    TextField(
                                      controller: _authorCtrl,
                                      decoration: const InputDecoration(
                                          labelText: 'Author'),
                                    ),
                                    const SizedBox(height: 10),
                                    TextField(
                                      controller: _subjectCtrl,
                                      decoration: const InputDecoration(
                                          labelText: 'Subject'),
                                    ),
                                    const SizedBox(height: 10),
                                    TextField(
                                      controller: _keywordsCtrl,
                                      decoration: const InputDecoration(
                                          labelText: 'Keywords'),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 16),

                            // Page Rotation & Removal Organizer
                            Text(
                              'Organize & Rotate Pages (${_activePages.length})',
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                color: context.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            ..._activePages.map((pNum) {
                              final turns = _rotations[pNum] ?? 0;
                              final ptSz = (pNum - 1 < _info!.pageSizesPt.length)
                                  ? _info!.pageSizesPt[pNum - 1]
                                  : const Size(595, 842);
                              return Card(
                                margin: const EdgeInsets.only(bottom: 8),
                                child: ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor: context.primarySoft,
                                    child: Text(
                                      '$pNum',
                                      style: TextStyle(
                                        color: context.accentColor,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                  title: Text('Page $pNum'),
                                  subtitle: Text(
                                    '${_formatDims(ptSz)} • Rotated ${turns * 90}°',
                                  ),
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        tooltip: 'Rotate 90°',
                                        icon: const Icon(
                                            Icons.rotate_right_rounded),
                                        onPressed: () {
                                          setState(() {
                                            _rotations[pNum] =
                                                ((_rotations[pNum] ?? 0) + 1) %
                                                    4;
                                          });
                                        },
                                      ),
                                      if (_activePages.length > 1)
                                        IconButton(
                                          tooltip: 'Remove Page',
                                          icon: const Icon(
                                            Icons.delete_outline_rounded,
                                            color: AppColors.danger,
                                          ),
                                          onPressed: () {
                                            setState(() =>
                                                _activePages.remove(pNum));
                                          },
                                        ),
                                    ],
                                  ),
                                ),
                              );
                            }),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: _saving ? null : _saveChanges,
                            child: _saving
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text('Save PDF Changes'),
                          ),
                        ),
                      ),
                    ],
                  ),
      ),
    );
  }
}

class _SpecTile extends StatelessWidget {
  const _SpecTile({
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
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            color: color.withValues(alpha: 0.85),
          ),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );
  }
}
