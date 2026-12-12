import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';

enum _DocFilter { all, locked, hasOcr, large }

enum _DocSort { newest, oldest, largest, smallest, alpha }

/// Screen 11: Document Vault & Batch Organizer (Grid/List, Filters, Sort, Multi-Select Merge/Share/Delete).
class AllDocumentsScreen extends StatefulWidget {
  const AllDocumentsScreen({super.key});

  @override
  State<AllDocumentsScreen> createState() => _AllDocumentsScreenState();
}

class _AllDocumentsScreenState extends State<AllDocumentsScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  List<ScannedDocument> _allDocs = [];
  bool _loading = true;
  bool _gridMode = false;
  _DocFilter _filter = _DocFilter.all;
  _DocSort _sort = _DocSort.newest;
  final Set<int> _selectedIds = {};
  bool _merging = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final query = _searchCtrl.text.trim();
    final docs = query.isNotEmpty
        ? await DatabaseHelper.instance.searchDocuments(query)
        : await DatabaseHelper.instance.getDocuments();
    if (mounted) {
      setState(() {
        _allDocs = docs;
        _loading = false;
      });
    }
  }

  List<ScannedDocument> get _visibleDocs {
    var list = _allDocs.where((d) {
      switch (_filter) {
        case _DocFilter.all:
          return true;
        case _DocFilter.locked:
          return d.isLocked;
        case _DocFilter.hasOcr:
          return d.ocrText.trim().isNotEmpty;
        case _DocFilter.large:
          return d.fileSizeBytes >= 500 * 1024;
      }
    }).toList();

    switch (_sort) {
      case _DocSort.newest:
        list.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        break;
      case _DocSort.oldest:
        list.sort((a, b) => a.updatedAt.compareTo(b.updatedAt));
        break;
      case _DocSort.largest:
        list.sort((a, b) => b.fileSizeBytes.compareTo(a.fileSizeBytes));
        break;
      case _DocSort.smallest:
        list.sort((a, b) => a.fileSizeBytes.compareTo(b.fileSizeBytes));
        break;
      case _DocSort.alpha:
        list.sort(
          (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
        );
        break;
    }
    return list;
  }

  bool get _inSelectionMode => _selectedIds.isNotEmpty;

  void _toggleSelect(ScannedDocument doc) {
    final id = doc.id;
    if (id == null) return;
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _shareSelected() async {
    final paths = _allDocs
        .where((d) => d.id != null && _selectedIds.contains(d.id))
        .map((d) => d.filePath)
        .where((p) => File(p).existsSync())
        .toList();
    if (paths.isEmpty) return;
    await StorageService.instance.shareFiles(paths);
  }

  Future<void> _mergeSelected() async {
    final selectedDocs = _allDocs
        .where((d) => d.id != null && _selectedIds.contains(d.id))
        .toList();
    if (selectedDocs.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select at least 2 PDFs to merge.')),
      );
      return;
    }
    if (selectedDocs.any((d) => d.isLocked)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Unlock password-protected PDFs before batch merging.'),
        ),
      );
      return;
    }

    setState(() => _merging = true);
    try {
      final mergedBytes = await PdfToolkitService.mergePdfs(
        selectedDocs.map((d) => d.filePath).toList(),
      );
      final title = 'VaultMerge_${DateFormat('ddMMMyyyy_HHmm').format(DateTime.now())}';
      final path = await StorageService.instance.writeDocumentBytes(
        mergedBytes,
        title,
      );
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: path,
        fileName: '$title.pdf',
      );
      final totalPages =
          selectedDocs.fold<int>(0, (sum, d) => sum + d.pageCount);
      final now = DateTime.now();
      final mergedDoc = ScannedDocument(
        title: title,
        filePath: path,
        thumbnailPath: selectedDocs.first.thumbnailPath,
        fileSizeBytes: mergedBytes.length,
        pageCount: totalPages,
        createdAt: now,
        updatedAt: now,
      );
      final id = await DatabaseHelper.instance.insertDocument(mergedDoc);
      setState(() => _selectedIds.clear());
      await _load();
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PdfViewerScreen(document: mergedDoc.copyWith(id: id)),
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

  Future<void> _deleteSelected() async {
    final count = _selectedIds.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete $count documents?'),
        content: const Text('This permanently removes selected files from disk.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    for (final doc in _allDocs) {
      if (doc.id != null && _selectedIds.contains(doc.id)) {
        await DatabaseHelper.instance.deleteDocument(doc.id!);
        try {
          if (await File(doc.filePath).exists()) await File(doc.filePath).delete();
          if (doc.thumbnailPath != null &&
              await File(doc.thumbnailPath!).exists()) {
            await File(doc.thumbnailPath!).delete();
          }
        } catch (_) {}
      }
    }
    setState(() => _selectedIds.clear());
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final docs = _visibleDocs;
    final totalBytes = _allDocs.fold<int>(0, (s, d) => s + d.fileSizeBytes);
    final totalMb = (totalBytes / (1024 * 1024)).toStringAsFixed(1);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          _inSelectionMode
              ? '${_selectedIds.length} Selected'
              : 'Document Vault (${_allDocs.length})',
        ),
        leading: _inSelectionMode
            ? IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () => setState(() => _selectedIds.clear()),
              )
            : null,
        actions: [
          if (!_inSelectionMode) ...[
            IconButton(
              tooltip: _gridMode ? 'List View' : 'Grid View',
              icon: Icon(
                _gridMode ? Icons.view_list_rounded : Icons.grid_view_rounded,
              ),
              onPressed: () => setState(() => _gridMode = !_gridMode),
            ),
            PopupMenuButton<_DocSort>(
              tooltip: 'Sort',
              icon: const Icon(Icons.sort_rounded),
              onSelected: (s) => setState(() => _sort = s),
              itemBuilder: (_) => const [
                PopupMenuItem(value: _DocSort.newest, child: Text('Newest First')),
                PopupMenuItem(value: _DocSort.oldest, child: Text('Oldest First')),
                PopupMenuItem(value: _DocSort.largest, child: Text('Largest Size')),
                PopupMenuItem(
                  value: _DocSort.smallest,
                  child: Text('Smallest Size'),
                ),
                PopupMenuItem(value: _DocSort.alpha, child: Text('Name (A–Z)')),
              ],
            ),
          ] else
            TextButton(
              onPressed: () {
                setState(() {
                  if (_selectedIds.length == docs.length) {
                    _selectedIds.clear();
                  } else {
                    for (final d in docs) {
                      if (d.id != null) _selectedIds.add(d.id!);
                    }
                  }
                });
              },
              child: Text(
                _selectedIds.length == docs.length ? 'Deselect All' : 'Select All',
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            // Search & Storage Banner
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _searchCtrl,
                    onChanged: (_) => _load(),
                    decoration: InputDecoration(
                      hintText: 'Search filename, OCR text, or date...',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _searchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () {
                                _searchCtrl.clear();
                                _load();
                              },
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _VaultFilterChip(
                          label: 'All (${_allDocs.length})',
                          selected: _filter == _DocFilter.all,
                          onTap: () => setState(() => _filter = _DocFilter.all),
                        ),
                        const SizedBox(width: 8),
                        _VaultFilterChip(
                          label: 'Locked',
                          selected: _filter == _DocFilter.locked,
                          onTap: () =>
                              setState(() => _filter = _DocFilter.locked),
                        ),
                        const SizedBox(width: 8),
                        _VaultFilterChip(
                          label: 'Has OCR',
                          selected: _filter == _DocFilter.hasOcr,
                          onTap: () =>
                              setState(() => _filter = _DocFilter.hasOcr),
                        ),
                        const SizedBox(width: 8),
                        _VaultFilterChip(
                          label: 'Large (>500 KB)',
                          selected: _filter == _DocFilter.large,
                          onTap: () =>
                              setState(() => _filter = _DocFilter.large),
                        ),
                        const SizedBox(width: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: context.mintBg,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text(
                            '$totalMb MB Local',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: context.mintText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : docs.isEmpty
                      ? Center(
                          child: Text(
                            'No documents match this filter.',
                            style: TextStyle(color: context.textSecondary),
                          ),
                        )
                      : _gridMode
                          ? GridView.builder(
                              padding: const EdgeInsets.all(16),
                              gridDelegate:
                                  const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                childAspectRatio: 0.72,
                                mainAxisSpacing: 12,
                                crossAxisSpacing: 12,
                              ),
                              itemCount: docs.length,
                              itemBuilder: (_, i) => _buildGridCard(docs[i]),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(16),
                              itemCount: docs.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (_, i) => _buildListCard(docs[i]),
                            ),
            ),

            if (_inSelectionMode)
              Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                decoration: BoxDecoration(
                  color: context.cardColor,
                  border: Border(top: BorderSide(color: context.borderColor)),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _shareSelected,
                        icon: const Icon(Icons.share_outlined, size: 18),
                        label: const Text('Share'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _merging ? null : _mergeSelected,
                        icon: const Icon(Icons.merge_type_rounded, size: 18),
                        label: Text(_merging ? 'Merging...' : 'Merge'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      style: IconButton.styleFrom(
                        backgroundColor: AppColors.danger.withValues(alpha: 0.12),
                        foregroundColor: AppColors.danger,
                      ),
                      onPressed: _deleteSelected,
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGridCard(ScannedDocument doc) {
    final selected = doc.id != null && _selectedIds.contains(doc.id);
    final thumbOk =
        doc.thumbnailPath != null && File(doc.thumbnailPath!).existsSync();

    return Material(
      color: context.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected ? context.accentColor : context.borderColor,
          width: selected ? 2.2 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onLongPress: () => _toggleSelect(doc),
        onTap: () {
          if (_inSelectionMode) {
            _toggleSelect(doc);
          } else {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => PdfViewerScreen(document: doc)),
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        color: context.pillGray,
                        child: thumbOk
                            ? Image.file(
                                File(doc.thumbnailPath!),
                                fit: BoxFit.cover,
                              )
                            : Icon(
                                Icons.picture_as_pdf_rounded,
                                size: 40,
                                color: context.accentColor,
                              ),
                      ),
                    ),
                    if (doc.isLocked)
                      Positioned(
                        left: 6,
                        top: 6,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: const BoxDecoration(
                            color: Colors.black54,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.lock_rounded,
                            size: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    if (selected)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: Icon(
                          Icons.check_circle_rounded,
                          color: context.accentColor,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Text(
                doc.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                  color: context.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '${doc.formattedSize} • ${doc.pageCount}p',
                style: TextStyle(fontSize: 11.5, color: context.textSecondary),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildListCard(ScannedDocument doc) {
    final selected = doc.id != null && _selectedIds.contains(doc.id);
    final thumbOk =
        doc.thumbnailPath != null && File(doc.thumbnailPath!).existsSync();

    return Material(
      color: context.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: selected ? context.accentColor : context.borderColor,
          width: selected ? 2 : 1,
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onLongPress: () => _toggleSelect(doc),
        onTap: () {
          if (_inSelectionMode) {
            _toggleSelect(doc);
          } else {
            Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => PdfViewerScreen(document: doc)),
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 48,
                  height: 60,
                  color: context.pillGray,
                  child: thumbOk
                      ? Image.file(File(doc.thumbnailPath!), fit: BoxFit.cover)
                      : Icon(
                          Icons.picture_as_pdf_rounded,
                          color: context.accentColor,
                        ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      doc.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                        color: context.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      doc.formattedDate,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: context.pillGray,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            doc.formattedSize,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (doc.ocrText.trim().isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: context.mintBg,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              'OCR',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: context.mintText,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              if (selected)
                Icon(Icons.check_circle_rounded, color: context.accentColor)
              else if (doc.isLocked)
                Icon(Icons.lock_rounded, size: 18, color: context.accentColor)
              else
                Icon(Icons.chevron_right_rounded, color: context.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

class _VaultFilterChip extends StatelessWidget {
  const _VaultFilterChip({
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
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
      onSelected: (_) => onTap(),
    );
  }
}
