import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';

class _MergeItem {
  _MergeItem({required this.id, required this.name, required this.path});
  final String id;
  final String name;
  final String path;
}

/// Screen 7: Merge & Split PDF Screen.
class MergeSplitScreen extends StatefulWidget {
  const MergeSplitScreen({super.key});

  @override
  State<MergeSplitScreen> createState() => _MergeSplitScreenState();
}

class _MergeSplitScreenState extends State<MergeSplitScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  // Merge state
  final List<_MergeItem> _mergeFiles = [];
  bool _merging = false;

  // Split state
  String? _splitPdfPath;
  String? _splitPdfName;
  int _splitPageCount = 0;
  final List<Uint8List?> _pageThumbs = [];
  final Set<int> _selectedPages = {};
  final TextEditingController _rangeController = TextEditingController();
  bool _loadingThumbs = false;
  bool _splitting = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _rangeController.dispose();
    super.dispose();
  }

  Future<void> _addMergeFilesFromDevice() async {
    final result = await FilePicker.platform.pickFiles(
      allowMultiple: true,
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (result == null) return;
    setState(() {
      for (final f in result.files) {
        if (f.path != null) {
          _mergeFiles.add(
            _MergeItem(
              id: '${f.path}_${DateTime.now().microsecondsSinceEpoch}',
              name: f.name,
              path: f.path!,
            ),
          );
        }
      }
    });
  }

  Future<void> _addMergeFromRecent() async {
    final docs = await DatabaseHelper.instance.getDocuments(limit: 25);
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
                  subtitle: Text(
                      '${docs[i].pageCount} pages • ${docs[i].formattedSize}'),
                  onTap: () => Navigator.pop(ctx, docs[i]),
                ),
              ),
      ),
    );
    if (picked != null && await File(picked.filePath).exists()) {
      setState(() {
        _mergeFiles.add(
          _MergeItem(
            id: '${picked.filePath}_${DateTime.now().microsecondsSinceEpoch}',
            name: '${picked.title}.pdf',
            path: picked.filePath,
          ),
        );
      });
    }
  }

  Future<void> _executeMerge() async {
    if (_mergeFiles.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least 2 PDFs to merge.')),
      );
      return;
    }

    setState(() => _merging = true);
    try {
      final mergedBytes = await PdfToolkitService.mergePdfs(
        _mergeFiles.map((e) => e.path).toList(),
      );
      final title = 'Merged_${DateFormat('ddMMMyyyy_HHmm').format(DateTime.now())}';
      final savedPath = await StorageService.instance.writeDocumentBytes(
        mergedBytes,
        title,
        extension: 'pdf',
      );
      final safeName = '$title.pdf';
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: savedPath,
        fileName: safeName,
      );

      final doc = await pdfx.PdfDocument.openData(mergedBytes);
      final totalPages = doc.pagesCount;
      String? thumbPath;
      if (totalPages > 0) {
        final first = await doc.getPage(1);
        final rendered = await first.render(
          width: 200,
          height: 280,
          format: pdfx.PdfPageImageFormat.jpeg,
          backgroundColor: '#FFFFFF',
        );
        await first.close();
        if (rendered != null) {
          thumbPath = await StorageService.instance.writeThumbnailBytes(
            rendered.bytes,
            '${DateTime.now().millisecondsSinceEpoch}',
          );
        }
      }
      await doc.close();

      final now = DateTime.now();
      final dbDoc = ScannedDocument(
        title: title,
        filePath: savedPath,
        thumbnailPath: thumbPath,
        fileSizeBytes: mergedBytes.length,
        pageCount: totalPages,
        createdAt: now,
        updatedAt: now,
      );
      final id = await DatabaseHelper.instance.insertDocument(dbDoc);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Merged $totalPages pages to Downloads/YourScanner')),
      );
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PdfViewerScreen(document: dbDoc.copyWith(id: id)),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Merge failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _merging = false);
    }
  }

  Future<void> _pickSplitPdf() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf'],
    );
    if (result == null || result.files.isEmpty) return;
    final path = result.files.first.path;
    if (path == null) return;

    setState(() {
      _splitPdfPath = path;
      _splitPdfName = result.files.first.name;
      _loadingThumbs = true;
      _pageThumbs.clear();
      _selectedPages.clear();
    });

    try {
      final doc = await pdfx.PdfDocument.openFile(path);
      final count = doc.pagesCount;
      final thumbs = List<Uint8List?>.filled(count, null);
      for (int i = 1; i <= count; i++) {
        final page = await doc.getPage(i);
        final img = await page.render(
          width: 180,
          height: 240,
          format: pdfx.PdfPageImageFormat.jpeg,
          quality: 75,
          backgroundColor: '#FFFFFF',
        );
        await page.close();
        thumbs[i - 1] = img?.bytes;
      }
      await doc.close();

      if (mounted) {
        setState(() {
          _splitPageCount = count;
          _pageThumbs.addAll(thumbs);
          _selectedPages.addAll(List.generate(count, (i) => i + 1));
          _loadingThumbs = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _loadingThumbs = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not load PDF pages: $e')),
        );
      }
    }
  }

  void _selectOddEven(bool odd) {
    setState(() {
      _selectedPages.clear();
      for (int i = 1; i <= _splitPageCount; i++) {
        if ((i % 2 == 1) == odd) _selectedPages.add(i);
      }
    });
  }

  void _applyCustomRange(String input) {
    final pages = <int>{};
    for (final part in input.split(',')) {
      final trimmed = part.trim();
      if (trimmed.contains('-')) {
        final bounds = trimmed.split('-');
        if (bounds.length == 2) {
          final start = int.tryParse(bounds[0].trim());
          final end = int.tryParse(bounds[1].trim());
          if (start != null && end != null) {
            final lo = start < end ? start : end;
            final hi = start > end ? start : end;
            for (int pNum = lo; pNum <= hi; pNum++) {
              if (pNum >= 1 && pNum <= _splitPageCount) pages.add(pNum);
            }
          }
        }
      } else {
        final single = int.tryParse(trimmed);
        if (single != null && single >= 1 && single <= _splitPageCount) {
          pages.add(single);
        }
      }
    }
    if (pages.isNotEmpty) {
      setState(() {
        _selectedPages
          ..clear()
          ..addAll(pages);
      });
    }
  }

  Future<void> _extractToSinglePdf() async {
    if (_splitPdfPath == null || _selectedPages.isEmpty) return;
    setState(() => _splitting = true);
    try {
      final sorted = _selectedPages.toList()..sort();
      final bytes = await PdfToolkitService.extractPages(
        pdfPath: _splitPdfPath!,
        oneBasedPages: sorted,
      );
      final title =
          '${p.basenameWithoutExtension(_splitPdfName ?? 'Split')}_Extracted';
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
      final dbDoc = ScannedDocument(
        title: title,
        filePath: savedPath,
        fileSizeBytes: bytes.length,
        pageCount: sorted.length,
        createdAt: now,
        updatedAt: now,
      );
      final id = await DatabaseHelper.instance.insertDocument(dbDoc);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Extracted ${sorted.length} pages to Downloads/YourScanner/$safeName',
          ),
        ),
      );
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PdfViewerScreen(document: dbDoc.copyWith(id: id)),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Extract failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _splitting = false);
    }
  }

  Future<void> _splitAllIndividual() async {
    if (_splitPdfPath == null || _selectedPages.isEmpty) return;
    setState(() => _splitting = true);
    try {
      final sorted = _selectedPages.toList()..sort();
      final list = await PdfToolkitService.splitIntoIndividualPdfs(
        pdfPath: _splitPdfPath!,
        oneBasedPages: sorted,
      );
      final base = p.basenameWithoutExtension(_splitPdfName ?? 'Page');
      final paths = <String>[];
      for (int i = 0; i < list.length; i++) {
        final pageNum = sorted[i];
        final name = '${base}_p$pageNum';
        final saved = await StorageService.instance.writeDocumentBytes(
          list[i],
          name,
        );
        paths.add(saved);
        await StorageService.instance.saveToDownloadsYourScanner(
          sourcePath: saved,
          fileName: '$name.pdf',
        );
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Split ${paths.length} PDFs to Downloads/YourScanner',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Split failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _splitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Merge & Split PDFs'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(text: 'Merge PDFs'),
            Tab(text: 'Split / Extract'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          // TAB 1: Merge PDFs
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _addMergeFilesFromDevice,
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add PDFs'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _addMergeFromRecent,
                          icon: const Icon(Icons.history_rounded, size: 18),
                          label: const Text('From Recent'),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _mergeFiles.isEmpty
                      ? Center(
                          child: Text(
                            'Add 2 or more PDFs and drag to reorder',
                            style: TextStyle(color: context.textSecondary),
                          ),
                        )
                      : ReorderableListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: _mergeFiles.length,
                          onReorder: (oldIdx, newIdx) {
                            setState(() {
                              if (newIdx > oldIdx) newIdx--;
                              final item = _mergeFiles.removeAt(oldIdx);
                              _mergeFiles.insert(newIdx, item);
                            });
                          },
                          itemBuilder: (_, idx) {
                            final item = _mergeFiles[idx];
                            return Card(
                              key: ValueKey(item.id),
                              margin: const EdgeInsets.only(bottom: 10),
                              child: ListTile(
                                leading: CircleAvatar(
                                  backgroundColor: context.primarySoft,
                                  child: Text(
                                    '${idx + 1}',
                                    style: TextStyle(
                                      color: context.accentColor,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                title: Text(
                                  item.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      icon: const Icon(Icons.close_rounded),
                                      onPressed: () => setState(
                                          () => _mergeFiles.removeAt(idx)),
                                    ),
                                    const Icon(Icons.drag_handle_rounded),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _merging ? null : _executeMerge,
                      child: _merging
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text('Merge ${_mergeFiles.length} PDFs'),
                    ),
                  ),
                ),
              ],
            ),
          ),

          // TAB 2: Split / Extract
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _splitPdfName ?? 'No PDF selected',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: context.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton(
                        onPressed: _pickSplitPdf,
                        child: Text(
                            _splitPdfPath == null ? 'Select PDF' : 'Change'),
                      ),
                    ],
                  ),
                ),
                if (_splitPageCount > 0) ...[
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            ActionChip(
                              label: const Text('All'),
                              onPressed: () => setState(() {
                                _selectedPages.addAll(
                                  List.generate(_splitPageCount, (i) => i + 1),
                                );
                              }),
                            ),
                            const SizedBox(width: 6),
                            ActionChip(
                              label: const Text('Odd'),
                              onPressed: () => _selectOddEven(true),
                            ),
                            const SizedBox(width: 6),
                            ActionChip(
                              label: const Text('Even'),
                              onPressed: () => _selectOddEven(false),
                            ),
                            const SizedBox(width: 6),
                            ActionChip(
                              label: const Text('Clear'),
                              onPressed: () =>
                                  setState(() => _selectedPages.clear()),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _rangeController,
                                decoration: const InputDecoration(
                                  hintText: 'Range e.g. 1-3, 5',
                                  contentPadding: EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 10,
                                  ),
                                ),
                                onSubmitted: _applyCustomRange,
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              onPressed: () =>
                                  _applyCustomRange(_rangeController.text),
                              child: const Text('Select'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                ],
                Expanded(
                  child: _loadingThumbs
                      ? const Center(child: CircularProgressIndicator())
                      : _splitPageCount == 0
                          ? Center(
                              child: Text(
                                'Pick a PDF to visually select pages',
                                style: TextStyle(color: context.textSecondary),
                              ),
                            )
                          : GridView.builder(
                              padding: const EdgeInsets.all(16),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 3,
                                childAspectRatio: 0.72,
                                mainAxisSpacing: 10,
                                crossAxisSpacing: 10,
                              ),
                              itemCount: _splitPageCount,
                              itemBuilder: (_, idx) {
                                final pageNum = idx + 1;
                                final selected =
                                    _selectedPages.contains(pageNum);
                                final thumb = _pageThumbs[idx];

                                return GestureDetector(
                                  onTap: () {
                                    setState(() {
                                      if (selected) {
                                        _selectedPages.remove(pageNum);
                                      } else {
                                        _selectedPages.add(pageNum);
                                      }
                                    });
                                  },
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: context.cardColor,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: selected
                                            ? context.accentColor
                                            : context.borderColor,
                                        width: selected ? 2.2 : 1,
                                      ),
                                    ),
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        if (thumb != null)
                                          ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            child: Image.memory(
                                              thumb,
                                              fit: BoxFit.cover,
                                            ),
                                          ),
                                        Positioned(
                                          top: 4,
                                          right: 4,
                                          child: Icon(
                                            selected
                                                ? Icons.check_circle_rounded
                                                : Icons.radio_button_unchecked,
                                            color: selected
                                                ? context.accentColor
                                                : Colors.grey,
                                          ),
                                        ),
                                        Positioned(
                                          left: 6,
                                          bottom: 4,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.black54,
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              'P$pageNum',
                                              style: const TextStyle(
                                                color: Colors.white,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                ),
                if (_splitPageCount > 0)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _splitting || _selectedPages.isEmpty
                                ? null
                                : _splitAllIndividual,
                            child: const Text('Split Individually'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton(
                            onPressed: _splitting || _selectedPages.isEmpty
                                ? null
                                : _extractToSinglePdf,
                            child: _splitting
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Text('Extract (${_selectedPages.length})'),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
