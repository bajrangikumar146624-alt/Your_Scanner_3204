import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/permission_primer_sheet.dart';

/// Screen 12: Batch Image-to-PDF & Photo Layout Studio (1-Up, 2-Up, 4-Up A4 Grid).
class ImageToPdfScreen extends StatefulWidget {
  const ImageToPdfScreen({super.key});

  @override
  State<ImageToPdfScreen> createState() => _ImageToPdfScreenState();
}

class _ImageToPdfScreenState extends State<ImageToPdfScreen> {
  final List<String> _imagePaths = [];
  PhotoGridLayout _layout = PhotoGridLayout.onePerPage;
  bool _addMargins = true;
  bool _landscape = false;
  bool _addPageNumbers = true;
  int? _targetKb;
  bool _generating = false;

  Future<void> _pickPhotos() async {
    final ok =
        await PermissionPrimerSheet.ensurePhotoOrStoragePermission(context);
    if (!ok || !mounted) return;

    final picker = ImagePicker();
    final picked = await picker.pickMultiImage(imageQuality: 95);
    if (picked.isEmpty) return;

    setState(() {
      _imagePaths.addAll(picked.map((e) => e.path));
    });
  }

  Future<void> _generatePdf() async {
    if (_imagePaths.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Add at least 1 image first.')),
      );
      return;
    }

    setState(() => _generating = true);
    try {
      final bytes = await PdfToolkitService.buildGridImagesPdf(
        imagePaths: _imagePaths,
        layout: _layout,
        addMargins: _addMargins,
        landscape: _landscape,
        addPageNumbers: _addPageNumbers,
        targetKb: _targetKb,
      );

      final title = 'Photos_${DateFormat('ddMMMyyyy_HHmm').format(DateTime.now())}';
      final path = await StorageService.instance.writeDocumentBytes(
        bytes,
        title,
      );
      await StorageService.instance.saveToDownloadsYourScanner(
        sourcePath: path,
        fileName: '$title.pdf',
      );

      final pdfDoc = await pdfx.PdfDocument.openData(bytes);
      final pagesCount = pdfDoc.pagesCount;
      String? thumbPath;
      if (pagesCount > 0) {
        final p1 = await pdfDoc.getPage(1);
        final rendered = await p1.render(
          width: 200,
          height: 280,
          format: pdfx.PdfPageImageFormat.jpeg,
          backgroundColor: '#FFFFFF',
        );
        await p1.close();
        if (rendered != null) {
          thumbPath = await StorageService.instance.writeThumbnailBytes(
            rendered.bytes,
            '${DateTime.now().millisecondsSinceEpoch}',
          );
        }
      }
      await pdfDoc.close();

      final now = DateTime.now();
      final doc = ScannedDocument(
        title: title,
        filePath: path,
        thumbnailPath: thumbPath,
        fileSizeBytes: bytes.length,
        pageCount: pagesCount,
        createdAt: now,
        updatedAt: now,
      );
      final id = await DatabaseHelper.instance.insertDocument(doc);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Created $pagesCount-page PDF (${doc.formattedSize}) in Downloads/YourScanner',
          ),
        ),
      );
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => PdfViewerScreen(document: doc.copyWith(id: id)),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to generate PDF: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _generating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Image to PDF Studio'),
        actions: [
          TextButton.icon(
            onPressed: _pickPhotos,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 19),
            label: const Text('Add Photos'),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // Layout & Options Card
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Page Grid Layout',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: SegmentedButton<PhotoGridLayout>(
                              segments: PhotoGridLayout.values
                                  .map(
                                    (l) => ButtonSegment(
                                      value: l,
                                      label: Text(l.label),
                                    ),
                                  )
                                  .toList(),
                              selected: {_layout},
                              onSelectionChanged: (s) =>
                                  setState(() => _layout = s.first),
                            ),
                          ),
                          const SizedBox(height: 10),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Clean White Margins'),
                            value: _addMargins,
                            onChanged: (v) => setState(() => _addMargins = v),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Landscape Orientation'),
                            value: _landscape,
                            onChanged: (v) => setState(() => _landscape = v),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Add Page Numbers'),
                            value: _addPageNumbers,
                            onChanged: (v) =>
                                setState(() => _addPageNumbers = v),
                          ),
                          const Divider(),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 8,
                            children: [
                              ChoiceChip(
                                label: const Text('Original Quality'),
                                selected: _targetKb == null,
                                onSelected: (_) =>
                                    setState(() => _targetKb = null),
                              ),
                              ChoiceChip(
                                label: const Text('≤ 200 KB'),
                                selected: _targetKb == 200,
                                onSelected: (_) =>
                                    setState(() => _targetKb = 200),
                              ),
                              ChoiceChip(
                                label: const Text('≤ 100 KB'),
                                selected: _targetKb == 100,
                                onSelected: (_) =>
                                    setState(() => _targetKb = 100),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),

                  // Selected Images Reorder List
                  Row(
                    children: [
                      Text(
                        'Selected Photos (${_imagePaths.length})',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: context.textPrimary,
                        ),
                      ),
                      const Spacer(),
                      if (_imagePaths.isNotEmpty)
                        TextButton(
                          onPressed: () => setState(() => _imagePaths.clear()),
                          child: const Text('Clear All'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_imagePaths.isEmpty)
                    InkWell(
                      borderRadius: BorderRadius.circular(16),
                      onTap: _pickPhotos,
                      child: Container(
                        padding: const EdgeInsets.all(28),
                        decoration: BoxDecoration(
                          color: context.cardColor,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: context.borderColor),
                        ),
                        child: Column(
                          children: [
                            Icon(Icons.add_photo_alternate_outlined,
                                size: 42, color: context.accentColor),
                            const SizedBox(height: 10),
                            const Text(
                              'Tap to select photos from gallery',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Arrange multiple images into 1-up, 2-up, or 4-up A4 sheets',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: context.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    ReorderableListView.builder(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: _imagePaths.length,
                      onReorder: (oldIdx, newIdx) {
                        setState(() {
                          if (newIdx > oldIdx) newIdx--;
                          final item = _imagePaths.removeAt(oldIdx);
                          _imagePaths.insert(newIdx, item);
                        });
                      },
                      itemBuilder: (_, idx) {
                        final path = _imagePaths[idx];
                        return Card(
                          key: ValueKey('${path}_$idx'),
                          margin: const EdgeInsets.only(bottom: 8),
                          child: ListTile(
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: Image.file(
                                File(path),
                                width: 46,
                                height: 56,
                                fit: BoxFit.cover,
                                cacheWidth: 150,
                              ),
                            ),
                            title: Text('Image ${idx + 1}'),
                            subtitle: const Text('Drag handle to reorder'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.close_rounded),
                                  onPressed: () => setState(
                                      () => _imagePaths.removeAt(idx)),
                                ),
                                const Icon(Icons.drag_handle_rounded),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _generating ? null : _generatePdf,
                  icon: _generating
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.picture_as_pdf_rounded),
                  label: Text('Create PDF (${_imagePaths.length} Photos)'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
