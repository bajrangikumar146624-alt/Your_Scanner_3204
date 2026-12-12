import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/camera_scan_screen.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/image_processor.dart';
import 'package:your_scanner/services/kb_compressor_service.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/preferences_service.dart';
import 'package:your_scanner/services/scanner_service.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/signature_pad_sheet.dart';

/// Screen 4: Post-Scan Editor, AI Cleanup, Finger Eraser, E-Signature & Exact KB Export.
class PostScanEditorScreen extends StatefulWidget {
  const PostScanEditorScreen({
    super.key,
    required this.initialPages,
    required this.initialTitle,
  });

  final List<ScanPageModel> initialPages;
  final String initialTitle;

  @override
  State<PostScanEditorScreen> createState() => _PostScanEditorScreenState();
}

class _PostScanEditorScreenState extends State<PostScanEditorScreen> {
  late final PageController _pageController;
  late List<ScanPageModel> _pages;
  late String _title;
  late ExportPageSize _pageSize;

  int _currentIndex = 0;
  int? _targetKb; // null => Original
  bool _isProcessing = false;
  bool _isSaving = false;

  // Interactive modes on canvas
  bool _cropMode = false;
  bool _fingerEraseMode = false;
  bool _compareMode = false;
  double _compareSplit = 0.5;
  int? _activeCropHandle;
  Offset? _loupePos;
  List<NormalizedPoint> _activeBrushPoints = [];

  @override
  void initState() {
    super.initState();
    _pages = List<ScanPageModel>.from(widget.initialPages);
    _title = widget.initialTitle;
    _pageSize = PreferencesService.instance.current.defaultPageSize;
    _pageController = PageController();
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  ScanPageModel get _currentPage => _pages[_currentIndex];

  Future<void> _reprocessCurrentPage({
    bool applyPerspective = false,
  }) async {
    final page = _currentPage;
    setState(() => _isProcessing = true);
    try {
      final bytes = await ImageProcessor.processPage(
        originalPath: page.originalPath,
        filter: page.filter,
        rotationTurns: page.rotationTurns,
        corners: page.corners,
        applyPerspectiveWarp:
            applyPerspective || page.needsPerspectiveWarp || page.hasCustomCrop,
        fingerStrokes: page.fingerStrokes,
      );
      final newPath = await StorageService.instance.writePageBytes(
        bytes,
        page.id,
        suffix: 'proc_${DateTime.now().millisecondsSinceEpoch}',
      );
      if (!mounted) return;
      setState(() {
        page.processedPath = newPath;
        if (applyPerspective) {
          page.needsPerspectiveWarp = true;
        }
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Processing failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _applyFilter(ScanFilterType filter) async {
    if (filter == ScanFilterType.eraseFinger) {
      setState(() {
        _cropMode = false;
        _fingerEraseMode = true;
        _currentPage.filter = filter;
      });
      return;
    }
    setState(() {
      _fingerEraseMode = false;
      _currentPage.filter = filter;
    });
    await _reprocessCurrentPage();
  }

  Future<void> _rotateCurrentPage() async {
    _currentPage.rotationTurns = (_currentPage.rotationTurns + 1) % 4;
    await _reprocessCurrentPage();
  }

  Future<void> _addPageViaMlKit() async {
    setState(() => _isProcessing = true);
    try {
      final filter = PreferencesService.instance.current.defaultFilter;
      final added = await ScannerService.instance.scanWithMlKit(
        pageLimit: 25,
        allowGalleryImport: true,
        defaultFilter: filter,
      );
      if (!mounted) return;
      if (added.isNotEmpty) {
        setState(() {
          _pages.addAll(added);
          _currentIndex = _pages.length - 1;
        });
        _pageController.jumpToPage(_currentIndex);
      }
    } catch (_) {
      if (!mounted) return;
      final added = await Navigator.of(context).push<List<ScanPageModel>>(
        MaterialPageRoute(
          builder: (_) => const CameraScanScreen(appendToExisting: true),
        ),
      );
      if (added != null && added.isNotEmpty && mounted) {
        setState(() {
          _pages.addAll(added);
          _currentIndex = _pages.length - 1;
        });
        _pageController.jumpToPage(_currentIndex);
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _addPagesFromGallery() async {
    final picker = ImagePicker();
    final files = await picker.pickMultiImage(imageQuality: 95);
    if (files.isEmpty || !mounted) return;
    setState(() => _isProcessing = true);
    try {
      final filter = PreferencesService.instance.current.defaultFilter;
      for (final f in files) {
        final p = await ScannerService.instance.ingestCapturedImage(
          sourcePath: f.path,
          filter: filter,
          autoDetectCorners: true,
        );
        _pages.add(p);
      }
      if (mounted) {
        setState(() => _currentIndex = _pages.length - 1);
        _pageController.jumpToPage(_currentIndex);
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _openSignatureTool() async {
    final pngPath = await SignaturePadSheet.show(context);
    if (pngPath == null || !mounted) return;
    setState(() {
      _cropMode = false;
      _fingerEraseMode = false;
      _currentPage.signature = SignaturePlacement(pngPath: pngPath);
    });
  }

  Future<void> _editTitle() async {
    final ctrl = TextEditingController(text: _title);
    final updated = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Document Title'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Enter file name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (updated != null && updated.isNotEmpty) {
      setState(() => _title = updated);
    }
  }

  Future<void> _openReorderModal() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          return SafeArea(
            child: SizedBox(
              height: MediaQuery.of(context).size.height * 0.62,
              child: Column(
                children: [
                  const SizedBox(height: 12),
                  Text(
                    'Reorder or Remove Pages (${_pages.length})',
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ReorderableListView.builder(
                      itemCount: _pages.length,
                      onReorder: (oldIndex, newIndex) {
                        setModalState(() {
                          if (newIndex > oldIndex) newIndex--;
                          final item = _pages.removeAt(oldIndex);
                          _pages.insert(newIndex, item);
                        });
                        setState(() {
                          _currentIndex = _currentIndex.clamp(0, _pages.length - 1);
                        });
                      },
                      itemBuilder: (_, idx) {
                        final p = _pages[idx];
                        return ListTile(
                          key: ValueKey(p.id),
                          leading: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: Image.file(
                              File(p.processedPath),
                              width: 42,
                              height: 54,
                              fit: BoxFit.cover,
                            ),
                          ),
                          title: Text('Page ${idx + 1}'),
                          subtitle: Text(p.filter.label),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (_pages.length > 1)
                                IconButton(
                                  icon: const Icon(Icons.delete_outline,
                                      color: AppColors.danger),
                                  onPressed: () {
                                    setModalState(() => _pages.removeAt(idx));
                                    setState(() {
                                      _currentIndex = _currentIndex.clamp(
                                          0, _pages.length - 1);
                                    });
                                  },
                                ),
                              const Icon(Icons.drag_handle_rounded),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _saveExport() async {
    if (_isSaving || _pages.isEmpty) return;
    setState(() => _isSaving = true);
    try {
      final bytes = await PdfToolkitService.buildPdfFromPages(
        pages: _pages,
        pageSize: _pageSize,
        targetKb: _targetKb,
      );
      final isJpeg = _pageSize == ExportPageSize.jpeg;
      final ext = isJpeg ? 'jpg' : 'pdf';
      final savedPath = await StorageService.instance.writeDocumentBytes(
        bytes,
        _title,
        extension: ext,
      );

      final firstPageBytes = await File(_pages.first.processedPath).readAsBytes();
      final thumbBytes = await ImageProcessor.generateThumbnail(firstPageBytes);
      final thumbPath = await StorageService.instance.writeThumbnailBytes(
        thumbBytes,
        '${DateTime.now().millisecondsSinceEpoch}',
      );

      final safeName = '${StorageService.instance.sanitizeFileName(_title)}.$ext';
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: savedPath,
        fileName: safeName,
        mimeType: isJpeg ? 'image/jpeg' : 'application/pdf',
      );

      if (isJpeg) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved JPEG to Downloads/YourScanner/$safeName')),
        );
        Navigator.of(context).pop();
        return;
      }

      final now = DateTime.now();
      final doc = ScannedDocument(
        title: _title,
        filePath: savedPath,
        thumbnailPath: thumbPath,
        fileSizeBytes: bytes.length,
        pageCount: _pages.length,
        pageSize: _pageSize.label,
        createdAt: now,
        updatedAt: now,
        pageImagePaths: _pages.map((p) => p.processedPath).toList(),
      );
      final insertedId = await DatabaseHelper.instance.insertDocument(doc);
      final savedDoc = doc.copyWith(id: insertedId);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Saved (${savedDoc.formattedSize}) to Downloads/YourScanner',
          ),
        ),
      );
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => PdfViewerScreen(document: savedDoc)),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  String _estimateReadout() {
    if (_targetKb == null) {
      final estKb = (_pages.length * 195);
      return 'Estimated size: ~$estKb KB • Original full crispness';
    }
    final capped = (_targetKb! * 0.94).round();
    final quality = KbCompressorService.estimateQualityLabel(
      _targetKb!,
      _pages.length,
    );
    return 'Estimated size: ~$capped KB • $quality';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.canvasColor,
      body: SafeArea(
        child: Column(
          children: [
            // Top Bar
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 8, 12, 6),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: _editTitle,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    _title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w700,
                                      color: context.textPrimary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.edit_outlined,
                                  size: 15,
                                  color: context.textSecondary,
                                ),
                              ],
                            ),
                            GestureDetector(
                              onTap: _openReorderModal,
                              child: Text(
                                'Page ${_currentIndex + 1} of ${_pages.length} • Reorder',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: context.accentColor,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Floating PDF • A4 selector pill
                  PopupMenuButton<ExportPageSize>(
                    onSelected: (sz) => setState(() => _pageSize = sz),
                    itemBuilder: (_) => ExportPageSize.values
                        .map(
                          (sz) => PopupMenuItem(
                            value: sz,
                            child: Text(
                              sz == ExportPageSize.jpeg
                                  ? 'JPEG Image'
                                  : 'PDF • ${sz.label}',
                            ),
                          ),
                        )
                        .toList(),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: context.primarySoft,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _pageSize == ExportPageSize.jpeg
                                ? 'JPEG'
                                : 'PDF • ${_pageSize.label}',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: context.accentColor,
                            ),
                          ),
                          Icon(
                            Icons.arrow_drop_down_rounded,
                            size: 18,
                            color: context.accentColor,
                          ),
                        ],
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(Icons.check_rounded, color: context.accentColor),
                    onPressed: _isSaving ? null : _saveExport,
                  ),
                ],
              ),
            ),

            // Canvas Toolbar: Crop + Finger Erase + Compare + Sign
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _MiniModeChip(
                      icon: Icons.crop_rounded,
                      label: _cropMode ? 'Apply Crop' : '8-Pt Crop',
                      selected: _cropMode,
                      onTap: () async {
                        if (_cropMode) {
                          setState(() => _cropMode = false);
                          await _reprocessCurrentPage(applyPerspective: true);
                        } else {
                          setState(() {
                            _fingerEraseMode = false;
                            _compareMode = false;
                            _cropMode = true;
                          });
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    _MiniModeChip(
                      icon: Icons.cleaning_services_outlined,
                      label: _fingerEraseMode ? 'Done Erasing' : 'Erase Brush',
                      selected: _fingerEraseMode,
                      onTap: () async {
                        if (_fingerEraseMode) {
                          setState(() => _fingerEraseMode = false);
                          await _reprocessCurrentPage();
                        } else {
                          setState(() {
                            _cropMode = false;
                            _compareMode = false;
                            _fingerEraseMode = true;
                          });
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    _MiniModeChip(
                      icon: Icons.compare_rounded,
                      label: 'Compare',
                      selected: _compareMode,
                      onTap: () {
                        setState(() {
                          _cropMode = false;
                          _fingerEraseMode = false;
                          _compareMode = !_compareMode;
                        });
                      },
                    ),
                    const SizedBox(width: 8),
                    _MiniModeChip(
                      icon: Icons.draw_rounded,
                      label: 'Sign',
                      selected: _currentPage.signature != null,
                      onTap: _openSignatureTool,
                    ),
                    const SizedBox(width: 8),
                    _MiniModeChip(
                      icon: Icons.photo_library_outlined,
                      label: '+ Gallery',
                      selected: false,
                      onTap: _addPagesFromGallery,
                    ),
                  ],
                ),
              ),
            ),

            // High-res Preview Canvas
            Expanded(
              child: Stack(
                children: [
                  PageView.builder(
                    controller: _pageController,
                    physics: (_cropMode || _fingerEraseMode || _compareMode)
                        ? const NeverScrollableScrollPhysics()
                        : const BouncingScrollPhysics(),
                    itemCount: _pages.length,
                    onPageChanged: (idx) => setState(() => _currentIndex = idx),
                    itemBuilder: (context, index) {
                      final page = _pages[index];
                      final displayPath =
                          _cropMode ? page.originalPath : page.processedPath;

                      return Padding(
                        padding: const EdgeInsets.all(14),
                        child: Center(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              if (_compareMode && index == _currentIndex) {
                                return _BeforeAfterSplitView(
                                  originalPath: page.originalPath,
                                  processedPath: page.processedPath,
                                  maxConstraints: constraints,
                                  splitRatio: _compareSplit,
                                  onSplitChanged: (r) =>
                                      setState(() => _compareSplit = r),
                                );
                              }
                              return _InteractivePageCanvas(
                                imagePath: displayPath,
                                maxConstraints: constraints,
                                cropMode: _cropMode && index == _currentIndex,
                                fingerEraseMode:
                                    _fingerEraseMode && index == _currentIndex,
                                page: page,
                                activeBrushPoints: _activeBrushPoints,
                                activeHandle: _activeCropHandle,
                                loupePos: _loupePos,
                                onCropHandleDrag: (handleIdx, normPt, localPos) {
                                  setState(() {
                                    _activeCropHandle = handleIdx;
                                    _loupePos = localPos;
                                    _update8PointCrop(
                                      page.corners,
                                      handleIdx,
                                      normPt,
                                    );
                                  });
                                },
                                onCropHandleEnd: () {
                                  setState(() {
                                    _activeCropHandle = null;
                                    _loupePos = null;
                                  });
                                },
                                onBrushPoint: (pt) {
                                  setState(() {
                                    _activeBrushPoints.add(pt);
                                  });
                                },
                                onBrushEnd: () async {
                                  if (_activeBrushPoints.isNotEmpty) {
                                    page.fingerStrokes = [
                                      ...page.fingerStrokes,
                                      BrushStroke(
                                        points: List<NormalizedPoint>.from(
                                          _activeBrushPoints,
                                        ),
                                      ),
                                    ];
                                    _activeBrushPoints = [];
                                    await _reprocessCurrentPage();
                                  }
                                },
                                onSignatureChanged: (updatedSig) {
                                  setState(() {
                                    page.signature = updatedSig;
                                  });
                                },
                                onSignatureRemoved: () {
                                  setState(() {
                                    page.signature = null;
                                  });
                                },
                              );
                            },
                          ),
                        ),
                      );
                    },
                  ),
                  if (_isProcessing)
                    Container(
                      color: Colors.black26,
                      child: const Center(
                        child: Card(
                          child: Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 16,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                  ),
                                ),
                                SizedBox(width: 12),
                                Text('Applying AI cleanup...'),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Filter Carousel
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: ScanFilterType.values.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, idx) {
                  final filter = ScanFilterType.values[idx];
                  final selected = _currentPage.filter == filter;
                  return ChoiceChip(
                    selected: selected,
                    label: Text(filter.label),
                    selectedColor: context.accentColor,
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : context.textPrimary,
                      fontWeight: FontWeight.w600,
                      fontSize: 12.5,
                    ),
                    onSelected: (_) => _applyFilter(filter),
                  );
                },
              ),
            ),

            const SizedBox(height: 8),

            // Target File Size (KB) Quick Selector
            SizedBox(
              height: 36,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  _KbPresetPill(
                    label: 'Original',
                    selected: _targetKb == null,
                    onTap: () => setState(() => _targetKb = null),
                  ),
                  const SizedBox(width: 6),
                  _KbPresetPill(
                    label: '200 KB',
                    selected: _targetKb == 200,
                    onTap: () => setState(() => _targetKb = 200),
                  ),
                  const SizedBox(width: 6),
                  _KbPresetPill(
                    label: '100 KB',
                    selected: _targetKb == 100,
                    onTap: () => setState(() => _targetKb = 100),
                  ),
                  const SizedBox(width: 6),
                  _KbPresetPill(
                    label: '50 KB',
                    selected: _targetKb == 50,
                    onTap: () => setState(() => _targetKb = 50),
                  ),
                  const SizedBox(width: 6),
                  _KbPresetPill(
                    label: '20 KB (Exam / Portal ready)',
                    selected: _targetKb == 20,
                    onTap: () => setState(() => _targetKb = 20),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
              child: Row(
                children: [
                  Icon(
                    Icons.speed_rounded,
                    size: 14,
                    color: context.mintText,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _estimateReadout(),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: context.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // Bottom Action Bar
            Container(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
              decoration: BoxDecoration(
                color: context.cardColor,
                border: Border(top: BorderSide(color: context.borderColor)),
              ),
              child: Row(
                children: [
                  OutlinedButton.icon(
                    onPressed: _isProcessing ? null : _addPageViaMlKit,
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(Icons.add_a_photo_rounded, size: 18),
                    label: const Text('Add Page'),
                  ),
                  const SizedBox(width: 6),
                  TextButton.icon(
                    onPressed: _isProcessing ? null : _rotateCurrentPage,
                    icon: const Icon(Icons.rotate_right_rounded, size: 19),
                    label: const Text('Rotate'),
                  ),
                  const Spacer(),
                  FilledButton(
                    onPressed: _isSaving ? null : _saveExport,
                    child: _isSaving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : Text(
                            _pageSize == ExportPageSize.jpeg
                                ? 'Save JPEG'
                                : 'Save PDF',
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

  /// Updates 4 corners [TL, TR, BR, BL] using either the 4 corner handles
  /// (indices 0..3) or the 4 edge-midpoint handles (indices 4..7).
  void _update8PointCrop(
    List<NormalizedPoint> corners,
    int handleIdx,
    NormalizedPoint pt,
  ) {
    final c = pt.clamp();
    if (handleIdx < 4) {
      corners[handleIdx] = c;
      return;
    }
    // Edge midpoints: 4=Top, 5=Right, 6=Bottom, 7=Left
    switch (handleIdx) {
      case 4:
        corners[0] = NormalizedPoint(corners[0].dx, c.dy);
        corners[1] = NormalizedPoint(corners[1].dx, c.dy);
        break;
      case 5:
        corners[1] = NormalizedPoint(c.dx, corners[1].dy);
        corners[2] = NormalizedPoint(c.dx, corners[2].dy);
        break;
      case 6:
        corners[2] = NormalizedPoint(corners[2].dx, c.dy);
        corners[3] = NormalizedPoint(corners[3].dx, c.dy);
        break;
      case 7:
        corners[0] = NormalizedPoint(c.dx, corners[0].dy);
        corners[3] = NormalizedPoint(c.dx, corners[3].dy);
        break;
    }
  }
}

class _BeforeAfterSplitView extends StatelessWidget {
  const _BeforeAfterSplitView({
    required this.originalPath,
    required this.processedPath,
    required this.maxConstraints,
    required this.splitRatio,
    required this.onSplitChanged,
  });

  final String originalPath;
  final String processedPath;
  final BoxConstraints maxConstraints;
  final double splitRatio;
  final ValueChanged<double> onSplitChanged;

  @override
  Widget build(BuildContext context) {
    final w = maxConstraints.maxWidth;
    final h = maxConstraints.maxHeight;
    final splitX = (w * splitRatio).clamp(16.0, w - 16.0);

    return GestureDetector(
      onHorizontalDragUpdate: (d) {
        onSplitChanged((d.localPosition.dx / w).clamp(0.05, 0.95));
      },
      child: Container(
        width: w,
        height: h,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.borderColor),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.file(File(processedPath), fit: BoxFit.contain),
              ClipRect(
                clipper: _LeftSplitClipper(width: splitX),
                child: Image.file(File(originalPath), fit: BoxFit.contain),
              ),
              Positioned(
                left: splitX - 1.5,
                top: 0,
                bottom: 0,
                child: Container(width: 3, color: AppColors.laserCyan),
              ),
              Positioned(
                left: splitX - 18,
                top: h / 2 - 18,
                child: Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                  child: const Icon(
                    Icons.compare_arrows_rounded,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
              ),
              Positioned(
                left: 10,
                top: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black54,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'Before',
                    style: TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              ),
              Positioned(
                right: 10,
                top: 10,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'After',
                    style: TextStyle(color: Colors.white, fontSize: 11),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LeftSplitClipper extends CustomClipper<Rect> {
  _LeftSplitClipper({required this.width});
  final double width;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, width, size.height);

  @override
  bool shouldReclip(covariant _LeftSplitClipper oldClipper) =>
      oldClipper.width != width;
}

class _InteractivePageCanvas extends StatelessWidget {
  const _InteractivePageCanvas({
    required this.imagePath,
    required this.maxConstraints,
    required this.cropMode,
    required this.fingerEraseMode,
    required this.page,
    required this.activeBrushPoints,
    required this.activeHandle,
    required this.loupePos,
    required this.onCropHandleDrag,
    required this.onCropHandleEnd,
    required this.onBrushPoint,
    required this.onBrushEnd,
    required this.onSignatureChanged,
    required this.onSignatureRemoved,
  });

  final String imagePath;
  final BoxConstraints maxConstraints;
  final bool cropMode;
  final bool fingerEraseMode;
  final ScanPageModel page;
  final List<NormalizedPoint> activeBrushPoints;
  final int? activeHandle;
  final Offset? loupePos;
  final void Function(int handleIdx, NormalizedPoint normPt, Offset localPos)
      onCropHandleDrag;
  final VoidCallback onCropHandleEnd;
  final ValueChanged<NormalizedPoint> onBrushPoint;
  final VoidCallback onBrushEnd;
  final ValueChanged<SignaturePlacement> onSignatureChanged;
  final VoidCallback onSignatureRemoved;

  @override
  Widget build(BuildContext context) {
    final w = maxConstraints.maxWidth;
    final h = maxConstraints.maxHeight;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: context.borderColor),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.06),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: w,
          height: h,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.file(
                File(imagePath),
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),

              // Signature overlay (drag to move, corner handle to resize)
              if (!cropMode && page.signature != null)
                _DraggableSignatureOverlay(
                  signature: page.signature!,
                  canvasSize: Size(w, h),
                  onChanged: onSignatureChanged,
                  onRemove: onSignatureRemoved,
                ),

              // Finger erase brush painter
              if (fingerEraseMode)
                GestureDetector(
                  onPanStart: (d) => onBrushPoint(
                    NormalizedPoint(d.localPosition.dx / w, d.localPosition.dy / h)
                        .clamp(),
                  ),
                  onPanUpdate: (d) => onBrushPoint(
                    NormalizedPoint(d.localPosition.dx / w, d.localPosition.dy / h)
                        .clamp(),
                  ),
                  onPanEnd: (_) => onBrushEnd(),
                  child: CustomPaint(
                    painter: _BrushMaskPainter(points: activeBrushPoints),
                  ),
                ),

              // 8-Point Interactive Perspective Crop Overlay + Magnifier Loupe
              if (cropMode) ...[
                CustomPaint(
                  painter: _CropQuadPainter(corners: page.corners),
                ),
                ..._build8Handles(Size(w, h)),
                if (activeHandle != null && loupePos != null)
                  Positioned(
                    left: (loupePos!.dx - 44).clamp(8.0, math.max(8.0, w - 96)),
                    top: math.max(8.0, loupePos!.dy - 108),
                    child: IgnorePointer(
                      child: RawMagnifier(
                        decoration: MagnifierDecoration(
                          shape: CircleBorder(
                            side: BorderSide(
                              color: AppColors.primary,
                              width: 2.5,
                            ),
                          ),
                        ),
                        size: const Size(88, 88),
                        magnificationScale: 2.0,
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _build8Handles(Size sz) {
    final c = page.corners;
    final pts = <Offset>[
      c[0].toOffset(sz),
      c[1].toOffset(sz),
      c[2].toOffset(sz),
      c[3].toOffset(sz),
      Offset((c[0].dx + c[1].dx) / 2 * sz.width,
          (c[0].dy + c[1].dy) / 2 * sz.height),
      Offset((c[1].dx + c[2].dx) / 2 * sz.width,
          (c[1].dy + c[2].dy) / 2 * sz.height),
      Offset((c[2].dx + c[3].dx) / 2 * sz.width,
          (c[2].dy + c[3].dy) / 2 * sz.height),
      Offset((c[3].dx + c[0].dx) / 2 * sz.width,
          (c[3].dy + c[0].dy) / 2 * sz.height),
    ];

    return List.generate(8, (idx) {
      final pt = pts[idx];
      final isCorner = idx < 4;
      return Positioned(
        left: pt.dx - 18,
        top: pt.dy - 18,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) {
            final newDx = ((pt.dx + details.delta.dx) / sz.width).clamp(0.0, 1.0);
            final newDy = ((pt.dy + details.delta.dy) / sz.height).clamp(0.0, 1.0);
            onCropHandleDrag(
              idx,
              NormalizedPoint(newDx, newDy),
              Offset(newDx * sz.width, newDy * sz.height),
            );
          },
          onPanEnd: (_) => onCropHandleEnd(),
          child: SizedBox(
            width: 36,
            height: 36,
            child: Center(
              child: Container(
                width: isCorner ? 18 : 14,
                height: isCorner ? 18 : 14,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: isCorner ? BoxShape.circle : BoxShape.rectangle,
                  borderRadius: isCorner ? null : BorderRadius.circular(4),
                  border: Border.all(color: AppColors.primary, width: 2.5),
                ),
              ),
            ),
          ),
        ),
      );
    });
  }
}

class _DraggableSignatureOverlay extends StatelessWidget {
  const _DraggableSignatureOverlay({
    required this.signature,
    required this.canvasSize,
    required this.onChanged,
    required this.onRemove,
  });

  final SignaturePlacement signature;
  final Size canvasSize;
  final ValueChanged<SignaturePlacement> onChanged;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final left = signature.x * canvasSize.width;
    final top = signature.y * canvasSize.height;
    final width = signature.width * canvasSize.width;
    final height = signature.height * canvasSize.height;

    return Positioned(
      left: left,
      top: top,
      width: width,
      height: height,
      child: GestureDetector(
        onPanUpdate: (d) {
          onChanged(
            signature.copyWith(
              x: signature.x + d.delta.dx / canvasSize.width,
              y: signature.y + d.delta.dy / canvasSize.height,
            ),
          );
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Container(
              decoration: BoxDecoration(
                border: Border.all(
                  color: AppColors.primary.withValues(alpha: 0.7),
                  width: 1.2,
                ),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Image.file(
                File(signature.pngPath),
                fit: BoxFit.contain,
              ),
            ),
            Positioned(
              right: -10,
              top: -10,
              child: GestureDetector(
                onTap: onRemove,
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: const BoxDecoration(
                    color: AppColors.danger,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.close, size: 14, color: Colors.white),
                ),
              ),
            ),
            Positioned(
              right: -10,
              bottom: -10,
              child: GestureDetector(
                onPanUpdate: (d) {
                  onChanged(
                    signature.copyWith(
                      width: signature.width + d.delta.dx / canvasSize.width,
                      height: signature.height + d.delta.dy / canvasSize.height,
                    ),
                  );
                },
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: const BoxDecoration(
                    color: AppColors.primary,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.open_in_full_rounded,
                      size: 12, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CropQuadPainter extends CustomPainter {
  _CropQuadPainter({required this.corners});
  final List<NormalizedPoint> corners;

  @override
  void paint(Canvas canvas, Size size) {
    if (corners.length != 4) return;
    final pts = corners.map((c) => c.toOffset(size)).toList();
    final path = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();

    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.laserCyan.withValues(alpha: 0.14)
        ..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2,
    );
  }

  @override
  bool shouldRepaint(covariant _CropQuadPainter oldDelegate) => true;
}

class _BrushMaskPainter extends CustomPainter {
  _BrushMaskPainter({required this.points});
  final List<NormalizedPoint> points;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final paint = Paint()
      ..color = AppColors.laserCyan.withValues(alpha: 0.45)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = math.min(size.width, size.height) * 0.065;

    for (final pt in points) {
      canvas.drawCircle(pt.toOffset(size), paint.strokeWidth / 2, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _BrushMaskPainter oldDelegate) => true;
}

class _MiniModeChip extends StatelessWidget {
  const _MiniModeChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? context.accentColor : context.cardColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? context.accentColor : context.borderColor,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 15,
              color: selected ? Colors.white : context.textPrimary,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : context.textPrimary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _KbPresetPill extends StatelessWidget {
  const _KbPresetPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? context.mintBg : context.cardColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? context.mintText : context.borderColor,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: selected ? context.mintText : context.textPrimary,
          ),
        ),
      ),
    );
  }
}
