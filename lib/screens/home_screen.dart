import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:your_scanner/core/database/database_helper.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/screens/all_documents_screen.dart';
import 'package:your_scanner/screens/camera_scan_screen.dart';
import 'package:your_scanner/screens/compress_kb_screen.dart';
import 'package:your_scanner/screens/id_card_maker_screen.dart';
import 'package:your_scanner/screens/image_to_pdf_screen.dart';
import 'package:your_scanner/screens/merge_split_screen.dart';
import 'package:your_scanner/screens/offline_ocr_screen.dart';
import 'package:your_scanner/screens/pdf_metadata_screen.dart';
import 'package:your_scanner/screens/pdf_viewer_screen.dart';
import 'package:your_scanner/screens/pdf_watermark_screen.dart';
import 'package:your_scanner/screens/post_scan_editor_screen.dart';
import 'package:your_scanner/screens/settings_screen.dart';
import 'package:your_scanner/screens/signature_vault_screen.dart';
import 'package:your_scanner/services/pdf_toolkit_service.dart';
import 'package:your_scanner/services/preferences_service.dart';
import 'package:your_scanner/services/scanner_service.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/brand_logo.dart';
import 'package:your_scanner/widgets/permission_primer_sheet.dart';

/// Screen 2: Flagship Home Screen.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final TextEditingController _searchController = TextEditingController();
  List<ScannedDocument> _documents = [];
  bool _loading = true;
  bool _busyImporting = false;

  @override
  void initState() {
    super.initState();
    _loadDocuments();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadDocuments() async {
    final query = _searchController.text.trim();
    final docs = query.isNotEmpty
        ? await DatabaseHelper.instance.searchDocuments(query)
        : await DatabaseHelper.instance.getDocuments(limit: 15);
    if (mounted) {
      setState(() {
        _documents = docs;
        _loading = false;
      });
    }
  }

  Future<void> _openCameraScanner() async {
    setState(() => _busyImporting = true);
    try {
      final defaultFilter = PreferencesService.instance.current.defaultFilter;
      final pages = await ScannerService.instance.scanWithMlKit(
        pageLimit: 25,
        allowGalleryImport: true,
        defaultFilter: defaultFilter,
      );
      if (!mounted) return;
      setState(() => _busyImporting = false);
      if (pages.isEmpty) return;

      final title = 'Scan_${DateFormat('ddMMMyyyy').format(DateTime.now())}';
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PostScanEditorScreen(
            initialPages: pages,
            initialTitle: title,
          ),
        ),
      );
      _loadDocuments();
    } catch (_) {
      if (mounted) setState(() => _busyImporting = false);
      // Graceful fallback to built-in camera only if Google ML Kit Scanner is unavailable
      if (!mounted) return;
      final ok = await PermissionPrimerSheet.ensureCameraPermission(context);
      if (!ok || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const CameraScanScreen()),
      );
      _loadDocuments();
    }
  }

  Future<void> _importFromGallery() async {
    final ok =
        await PermissionPrimerSheet.ensurePhotoOrStoragePermission(context);
    if (!ok || !mounted) return;

    final picker = ImagePicker();
    final picked = await picker.pickMultiImage(imageQuality: 95);
    if (picked.isEmpty || !mounted) return;

    setState(() => _busyImporting = true);
    try {
      final defaultFilter = PreferencesService.instance.current.defaultFilter;
      final pages = <ScanPageModel>[];
      for (final file in picked) {
        final page = await ScannerService.instance.ingestCapturedImage(
          sourcePath: file.path,
          filter: defaultFilter,
          autoDetectCorners: true,
        );
        pages.add(page);
      }
      if (!mounted) return;
      final title = 'Scan_${DateFormat('ddMMMyyyy').format(DateTime.now())}';
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PostScanEditorScreen(
            initialPages: pages,
            initialTitle: title,
          ),
        ),
      );
      _loadDocuments();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to import images: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyImporting = false);
    }
  }

  Future<void> _handleMenuAction(
    ScannedDocument doc,
    String action,
  ) async {
    switch (action) {
      case 'open':
        await Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => PdfViewerScreen(document: doc)),
        );
        _loadDocuments();
        break;
      case 'share':
        if (await File(doc.filePath).exists()) {
          await StorageService.instance.shareFiles(
            [doc.filePath],
            subject: doc.title,
          );
        }
        break;
      case 'rename':
        await _renameDocument(doc);
        break;
      case 'compress':
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => CompressKbScreen(initialDocument: doc),
          ),
        );
        _loadDocuments();
        break;
      case 'ocr':
        String? imagePath;
        if (doc.pageImagePaths.isNotEmpty &&
            await File(doc.pageImagePaths.first).exists()) {
          imagePath = doc.pageImagePaths.first;
        } else if (await File(doc.filePath).exists()) {
          final imgs = await PdfToolkitService.exportPdfToHighResImages(
            pdfPath: doc.filePath,
            titlePrefix: doc.title,
            saveToPublicDownloads: false,
          );
          if (imgs.isNotEmpty) imagePath = imgs.first;
        }
        if (!mounted) return;
        await Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => OfflineOcrScreen(
              initialImagePath: imagePath,
              linkedDocument: doc,
            ),
          ),
        );
        _loadDocuments();
        break;
      case 'lock':
        await _togglePasswordLock(doc);
        break;
      case 'delete':
        await _deleteDocument(doc);
        break;
    }
  }

  Future<void> _renameDocument(ScannedDocument doc) async {
    final controller = TextEditingController(text: doc.title);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Rename Document'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Document name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (newName == null || newName.isEmpty) return;

    await DatabaseHelper.instance.updateDocument(
      doc.copyWith(title: newName, updatedAt: DateTime.now()),
    );
    _loadDocuments();
  }

  Future<void> _togglePasswordLock(ScannedDocument doc) async {
    final passController = TextEditingController();
    final isUnlocking = doc.isLocked;
    final password = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(isUnlocking ? 'Unlock PDF' : 'Lock PDF (AES-256)'),
        content: TextField(
          controller: passController,
          obscureText: true,
          autofocus: true,
          decoration: InputDecoration(
            hintText: isUnlocking
                ? 'Enter current PDF password'
                : 'Set a strong password',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, passController.text),
            child: Text(isUnlocking ? 'Unlock' : 'Lock PDF'),
          ),
        ],
      ),
    );
    passController.dispose();
    if (password == null || password.isEmpty) return;

    try {
      final updatedBytes = isUnlocking
          ? await PdfToolkitService.unlockPdf(
              pdfPath: doc.filePath,
              password: password,
            )
          : await PdfToolkitService.lockPdfAes256(
              pdfPath: doc.filePath,
              password: password,
            );
      await File(doc.filePath).writeAsBytes(updatedBytes, flush: true);
      await DatabaseHelper.instance.updateDocument(
        doc.copyWith(
          isLocked: !isUnlocking,
          fileSizeBytes: updatedBytes.length,
          updatedAt: DateTime.now(),
        ),
      );
      _loadDocuments();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              isUnlocking
                  ? 'Password removed cleanly.'
                  : 'Encrypted with AES-256.',
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed: $e')),
        );
      }
    }
  }

  Future<void> _deleteDocument(ScannedDocument doc) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Document?'),
        content: Text('Remove "${doc.title}" from your device?'),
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
    if (confirm != true) return;

    if (doc.id != null) {
      await DatabaseHelper.instance.deleteDocument(doc.id!);
    }
    try {
      if (await File(doc.filePath).exists()) await File(doc.filePath).delete();
      if (doc.thumbnailPath != null &&
          await File(doc.thumbnailPath!).exists()) {
        await File(doc.thumbnailPath!).delete();
      }
    } catch (_) {}
    _loadDocuments();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            RefreshIndicator(
              onRefresh: _loadDocuments,
              child: CustomScrollView(
                slivers: [
                  // Compact Single-Row Top Header
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                      child: Row(
                        children: [
                          Text(
                            'YOUR SCANNER',
                            style: TextStyle(
                              fontSize: 19,
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 5),
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: AppColors.emeraldDot,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Flexible(
                            child: OfflinePrivacyBadge(compact: true),
                          ),
                          const Spacer(),
                          Material(
                            color: context.cardColor,
                            shape: CircleBorder(
                              side: BorderSide(color: context.borderColor),
                            ),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () async {
                                await Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => const SettingsScreen(),
                                  ),
                                );
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(9),
                                child: Icon(
                                  Icons.settings_outlined,
                                  size: 20,
                                  color: context.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Quick Tools 2x2 Grid
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    sliver: SliverGrid.count(
                      crossAxisCount: 2,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                      childAspectRatio: 1.48,
                      children: [
                        _QuickToolCard(
                          icon: Icons.compress_rounded,
                          iconColor: const Color(0xFF1A47B8),
                          title: 'Compress to KB',
                          subtitle: 'Reduce to 20KB, 50KB, 100KB',
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const CompressKbScreen(),
                              ),
                            );
                            _loadDocuments();
                          },
                        ),
                        _QuickToolCard(
                          icon: Icons.badge_outlined,
                          iconColor: const Color(0xFF0E9F6E),
                          title: 'ID Card Maker',
                          subtitle: 'Aadhaar, PAN & 2-Sided Cards',
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const IdCardMakerScreen(),
                              ),
                            );
                            _loadDocuments();
                          },
                        ),
                        _QuickToolCard(
                          icon: Icons.call_split_rounded,
                          iconColor: const Color(0xFF7C3AED),
                          title: 'Merge & Split',
                          subtitle: 'Combine or extract pages',
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const MergeSplitScreen(),
                              ),
                            );
                            _loadDocuments();
                          },
                        ),
                        _QuickToolCard(
                          icon: Icons.document_scanner_outlined,
                          iconColor: const Color(0xFFD97706),
                          title: 'Offline OCR',
                          subtitle: 'Extract text (no internet)',
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const OfflineOcrScreen(),
                              ),
                            );
                            _loadDocuments();
                          },
                        ),
                      ],
                    ),
                  ),

                  // Extended Material 3 Toolkit Pill Strip
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: 52,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        children: [
                          _MiniToolkitButton(
                            icon: Icons.photo_library_outlined,
                            label: 'Image to PDF',
                            onTap: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const ImageToPdfScreen(),
                                ),
                              );
                              _loadDocuments();
                            },
                          ),
                          const SizedBox(width: 8),
                          _MiniToolkitButton(
                            icon: Icons.branding_watermark_outlined,
                            label: 'Watermark',
                            onTap: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const PdfWatermarkScreen(),
                                ),
                              );
                              _loadDocuments();
                            },
                          ),
                          const SizedBox(width: 8),
                          _MiniToolkitButton(
                            icon: Icons.draw_outlined,
                            label: 'Signature Vault',
                            onTap: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const SignatureVaultScreen(),
                                ),
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                          _MiniToolkitButton(
                            icon: Icons.info_outline_rounded,
                            label: 'PDF Inspector',
                            onTap: () async {
                              await Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => const PdfMetadataScreen(),
                                ),
                              );
                              _loadDocuments();
                            },
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Recent Documents Header + View All + Search Bar directly below
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Text(
                                'Recent Documents',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: context.textPrimary,
                                ),
                              ),
                              const Spacer(),
                              TextButton(
                                onPressed: () async {
                                  await Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (_) =>
                                          const AllDocumentsScreen(),
                                    ),
                                  );
                                  _loadDocuments();
                                },
                                child: Text(
                                  'View All',
                                  style: TextStyle(
                                    color: context.accentColor,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          TextField(
                            controller: _searchController,
                            onChanged: (_) => _loadDocuments(),
                            decoration: InputDecoration(
                              hintText: 'Search documents...',
                              prefixIcon: Icon(
                                Icons.search_rounded,
                                color: context.textSecondary,
                              ),
                              suffixIcon: _searchController.text.isNotEmpty
                                  ? IconButton(
                                      icon: const Icon(Icons.close_rounded),
                                      onPressed: () {
                                        _searchController.clear();
                                        _loadDocuments();
                                      },
                                    )
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),

                  // Document List
                  if (_loading)
                    const SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.all(40),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    )
                  else if (_documents.isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 32, 24, 120),
                        child: Container(
                          padding: const EdgeInsets.all(24),
                          decoration: BoxDecoration(
                            color: context.cardColor,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: context.borderColor),
                          ),
                          child: Column(
                            children: [
                              Icon(
                                Icons.folder_copy_outlined,
                                size: 42,
                                color: context.textSecondary,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                _searchController.text.isEmpty
                                    ? 'No scanned documents yet'
                                    : 'No matching documents',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                  color: context.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Tap "Scan Document" below to capture crystal-clear PDFs completely offline.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: context.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 116),
                      sliver: SliverList.separated(
                        itemCount: _documents.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 10),
                        itemBuilder: (context, index) {
                          final doc = _documents[index];
                          return _DocumentCard(
                            doc: doc,
                            onTap: () => _handleMenuAction(doc, 'open'),
                            onMenuSelected: (action) =>
                                _handleMenuAction(doc, action),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),

            // Busy import overlay
            if (_busyImporting)
              Container(
                color: Colors.black38,
                child: const Center(
                  child: Card(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(),
                          SizedBox(height: 14),
                          Text('Enhancing imported pages offline...'),
                        ],
                      ),
                    ),
                  ),
                ),
              ),

            // Fixed Bottom Floating Dock
            Positioned(
              left: 16,
              right: 16,
              bottom: 14,
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: context.cardColor,
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(color: context.borderColor),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 20,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Expanded(
                      flex: 6,
                      child: FilledButton.icon(
                        onPressed: _openCameraScanner,
                        icon: const Icon(Icons.camera_alt_rounded, size: 19),
                        label: const Text('Scan Document'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 5,
                      child: OutlinedButton.icon(
                        onPressed: _importFromGallery,
                        icon: const Icon(Icons.photo_library_outlined, size: 19),
                        label: const Text('Import Gallery'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniToolkitButton extends StatelessWidget {
  const _MiniToolkitButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: context.borderColor),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: context.accentColor),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: context.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuickToolCard extends StatelessWidget {
  const _QuickToolCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.borderColor),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 20, color: iconColor),
              ),
              const Spacer(),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: context.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.2,
                  color: context.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DocumentCard extends StatelessWidget {
  const _DocumentCard({
    required this.doc,
    required this.onTap,
    required this.onMenuSelected,
  });

  final ScannedDocument doc;
  final VoidCallback onTap;
  final ValueChanged<String> onMenuSelected;

  @override
  Widget build(BuildContext context) {
    final thumbExists =
        doc.thumbnailPath != null && File(doc.thumbnailPath!).existsSync();

    return Material(
      color: context.cardColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.borderColor),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 52,
                  height: 66,
                  color: context.pillGray,
                  child: thumbExists
                      ? Image.file(
                          File(doc.thumbnailPath!),
                          fit: BoxFit.cover,
                          cacheWidth: 160,
                        )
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
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            doc.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary,
                            ),
                          ),
                        ),
                        if (doc.isLocked)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: Icon(
                              Icons.lock_rounded,
                              size: 15,
                              color: context.accentColor,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    Text(
                      doc.formattedDate,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: context.pillGray,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            doc.formattedSize,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: context.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${doc.pageCount} ${doc.pageCount == 1 ? 'page' : 'pages'}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: context.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                icon: Icon(Icons.more_vert_rounded, color: context.textSecondary),
                onSelected: onMenuSelected,
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'open', child: Text('Open')),
                  const PopupMenuItem(value: 'share', child: Text('Share')),
                  const PopupMenuItem(value: 'rename', child: Text('Rename')),
                  const PopupMenuItem(
                    value: 'compress',
                    child: Text('Compress to KB'),
                  ),
                  const PopupMenuItem(
                    value: 'ocr',
                    child: Text('Extract Text'),
                  ),
                  PopupMenuItem(
                    value: 'lock',
                    child: Text(
                      doc.isLocked ? 'Unlock PDF' : 'Password Lock',
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'delete',
                    child: Text(
                      'Delete',
                      style: TextStyle(color: AppColors.danger),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
