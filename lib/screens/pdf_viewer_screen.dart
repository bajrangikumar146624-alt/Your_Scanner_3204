import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart' as pdfx;
import 'package:syncfusion_flutter_pdf/pdf.dart' as sf;
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/pdf_metadata_screen.dart';
import 'package:your_scanner/screens/pdf_watermark_screen.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/storage_service.dart';

/// Screen 9: High-Speed PDF Viewer & Security Tools (Pinch-to-Zoom, Scrubber,
/// AES-256 Lock/Unlock, PDF to High-Res Images).
class PdfViewerScreen extends StatefulWidget {
  const PdfViewerScreen({super.key, required this.document});

  final ScannedDocument document;

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  late ScannedDocument _doc;
  pdfx.PdfControllerPinch? _pdfController;
  int _currentPage = 1;
  int _totalPages = 1;
  String? _activePassword;
  bool _loading = true;
  bool _busyAction = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _doc = widget.document;
    _totalPages = _doc.pageCount;
    _openDocument();
  }

  Future<void> _openDocument({String? password}) async {
    setState(() {
      _loading = true;
      _loadError = null;
    });

    try {
      if (password != null && password.isNotEmpty) {
        final rawBytes = await File(_doc.filePath).readAsBytes();
        final unlockedBytes = await Isolate.run(() {
          final sfDoc = sf.PdfDocument(inputBytes: rawBytes, password: password);
          sfDoc.security.userPassword = '';
          sfDoc.security.ownerPassword = '';
          final out = Uint8List.fromList(sfDoc.saveSync());
          sfDoc.dispose();
          return out;
        });
        _pdfController?.dispose();
        _pdfController = pdfx.PdfControllerPinch(
          document: pdfx.PdfDocument.openData(unlockedBytes),
        );
        _activePassword = password;
      } else {
        _pdfController?.dispose();
        _pdfController = pdfx.PdfControllerPinch(
          document: pdfx.PdfDocument.openFile(_doc.filePath),
        );
      }

      if (mounted) setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'PDF may be password protected or unreadable.';
      });
    }
  }

  Future<void> _promptPasswordToView() async {
    final ctrl = TextEditingController();
    final pass = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Enter PDF Password'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Password'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: const Text('Open'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (pass != null && pass.isNotEmpty) {
      await _openDocument(password: pass);
    }
  }

  Future<void> _toggleAes256Lock() async {
    final ctrl = TextEditingController();
    final isUnlocking = _doc.isLocked;
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isUnlocking ? 'Unlock PDF' : 'Encrypt PDF (AES-256)'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(
            hintText: isUnlocking
                ? 'Enter current PDF password'
                : 'Enter new password',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text),
            child: Text(isUnlocking ? 'Remove Lock' : 'Lock PDF'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (password == null || password.isEmpty) return;

    setState(() => _busyAction = true);
    try {
      final updatedBytes = isUnlocking
          ? await PdfToolkitService.unlockPdf(
              pdfPath: _doc.filePath,
              password: password,
            )
          : await PdfToolkitService.lockPdfAes256(
              pdfPath: _doc.filePath,
              password: password,
            );

      await File(_doc.filePath).writeAsBytes(updatedBytes, flush: true);
      final updated = _doc.copyWith(
        isLocked: !isUnlocking,
        fileSizeBytes: updatedBytes.length,
        updatedAt: DateTime.now(),
      );
      await DatabaseHelper.instance.updateDocument(updated);
      setState(() => _doc = updated);

      await _openDocument(password: isUnlocking ? null : password);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isUnlocking
                  ? 'Password protection removed.'
                  : 'Protected with AES-256 encryption.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Security update failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  Future<void> _exportHighResImages() async {
    setState(() => _busyAction = true);
    try {
      final paths = await PdfToolkitService.exportPdfToHighResImages(
        pdfPath: _doc.filePath,
        titlePrefix: _doc.title,
        password: _activePassword,
        saveToPublicDownloads: true,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Exported ${paths.length} high-res JPEGs to Downloads/YourScanner',
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Image export failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  @override
  void dispose() {
    _pdfController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_doc.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            tooltip: _doc.isLocked ? 'Unlock PDF' : 'AES-256 Password Lock',
            icon: Icon(
              _doc.isLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
            ),
            onPressed: _busyAction ? null : _toggleAes256Lock,
          ),
          IconButton(
            tooltip: 'Export High-Res Images',
            icon: const Icon(Icons.collections_outlined),
            onPressed: _busyAction ? null : _exportHighResImages,
          ),
          IconButton(
            tooltip: 'Share PDF',
            icon: const Icon(Icons.share_outlined),
            onPressed: () => StorageService.instance.shareFiles(
              [_doc.filePath],
              subject: _doc.title,
            ),
          ),
          PopupMenuButton<String>(
            onSelected: (action) async {
              if (action == 'watermark') {
                await Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => PdfWatermarkScreen(initialDocument: _doc),
                  ),
                );
              } else if (action == 'metadata') {
                final changed = await Navigator.of(context).push<bool>(
                  MaterialPageRoute(
                    builder: (_) => PdfMetadataScreen(initialDocument: _doc),
                  ),
                );
                if (changed == true && mounted) {
                  final refreshed =
                      await DatabaseHelper.instance.getDocumentById(_doc.id ?? -1);
                  if (refreshed != null && mounted) {
                    setState(() => _doc = refreshed);
                  }
                  await _openDocument(password: _activePassword);
                }
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'watermark',
                child: Text('Watermark & Page Numbers'),
              ),
              PopupMenuItem(
                value: 'metadata',
                child: Text('PDF Inspector & Metadata'),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  if (_loading)
                    const Center(child: CircularProgressIndicator())
                  else if (_loadError != null)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.lock_outline_rounded, size: 48),
                            const SizedBox(height: 12),
                            Text(_loadError!, textAlign: TextAlign.center),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: _promptPasswordToView,
                              child: const Text('Unlock with Password'),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_pdfController != null)
                    pdfx.PdfViewPinch(
                      controller: _pdfController!,
                      onDocumentLoaded: (document) {
                        if (mounted) {
                          setState(() => _totalPages = document.pagesCount);
                        }
                      },
                      onDocumentError: (err) {
                        if (mounted) {
                          setState(() {
                            _loadError =
                                'Encrypted PDF — tap below to enter password.';
                          });
                        }
                      },
                      onPageChanged: (page) {
                        if (mounted) setState(() => _currentPage = page);
                      },
                    ),
                  if (_busyAction)
                    Container(
                      color: Colors.black26,
                      child: const Center(child: CircularProgressIndicator()),
                    ),
                ],
              ),
            ),

            // Page Scrubber Bar
            Container(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              decoration: BoxDecoration(
                color: context.cardColor,
                border: Border(top: BorderSide(color: context.borderColor)),
              ),
              child: Row(
                children: [
                  Text(
                    'Page $_currentPage / $_totalPages',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: context.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _totalPages > 1
                        ? Slider(
                            value: _currentPage
                                .toDouble()
                                .clamp(1, _totalPages.toDouble()),
                            min: 1,
                            max: _totalPages.toDouble(),
                            divisions: _totalPages - 1,
                            onChanged: (v) {
                              final target = v.round();
                              _pdfController?.jumpToPage(target);
                            },
                          )
                        : const SizedBox.shrink(),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: context.pillGray,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      _doc.formattedSize,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: context.textPrimary,
                      ),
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
