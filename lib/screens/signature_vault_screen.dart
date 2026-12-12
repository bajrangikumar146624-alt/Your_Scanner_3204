import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/signature_pad_sheet.dart';

/// Screen 14: Signature Library & Stamp Vault.
/// Stores reusable transparent PNG signatures (drawn or paper-scanned).
class SignatureVaultScreen extends StatefulWidget {
  const SignatureVaultScreen({super.key, this.pickerMode = false});

  final bool pickerMode;

  @override
  State<SignatureVaultScreen> createState() => _SignatureVaultScreenState();
}

class _SignatureVaultScreenState extends State<SignatureVaultScreen> {
  List<File> _signatures = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadSignatures();
  }

  Future<void> _loadSignatures() async {
    final files = await StorageService.instance.listSavedSignatures();
    if (mounted) {
      setState(() {
        _signatures = files;
        _loading = false;
      });
    }
  }

  Future<void> _createNew() async {
    final path = await SignaturePadSheet.show(context);
    if (path != null) {
      if (widget.pickerMode && mounted) {
        Navigator.pop(context, path);
        return;
      }
      _loadSignatures();
    }
  }

  Future<void> _deleteSignature(File file) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove Signature?'),
        content: const Text('Delete this transparent signature stamp?'),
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
    if (ok == true) {
      await StorageService.instance.deleteSignature(file.path);
      _loadSignatures();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.pickerMode ? 'Choose Signature' : 'Signature Vault',
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _createNew,
        backgroundColor: context.accentColor,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.draw_rounded),
        label: const Text('New Signature'),
      ),
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _signatures.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(28),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: context.primarySoft,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              Icons.draw_rounded,
                              size: 38,
                              color: context.accentColor,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            'No Saved Signatures Yet',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: context.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Draw your signature or scan one from paper to store reusable transparent PNG stamps 100% offline.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: context.textSecondary),
                          ),
                        ],
                      ),
                    ),
                  )
                : GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      childAspectRatio: 1.28,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                    ),
                    itemCount: _signatures.length,
                    itemBuilder: (_, idx) {
                      final file = _signatures[idx];
                      final mod = file.lastModifiedSync();
                      final label = DateFormat('dd MMM, h:mm a').format(mod);

                      return Material(
                        color: context.cardColor,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                          side: BorderSide(color: context.borderColor),
                        ),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(16),
                          onTap: () {
                            if (widget.pickerMode) {
                              Navigator.pop(context, file.path);
                            } else {
                              StorageService.instance.shareFiles([file.path]);
                            }
                          },
                          child: Column(
                            children: [
                              Expanded(
                                child: Container(
                                  width: double.infinity,
                                  margin: const EdgeInsets.fromLTRB(
                                      10, 10, 10, 4),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: Colors.grey.shade200,
                                    ),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(10),
                                    child: CustomPaint(
                                      painter: _CheckerboardPainter(),
                                      child: Padding(
                                        padding: const EdgeInsets.all(8),
                                        child: Image.file(
                                          file,
                                          fit: BoxFit.contain,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                    10, 2, 4, 6),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: context.textSecondary,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      visualDensity: VisualDensity.compact,
                                      icon: const Icon(
                                        Icons.delete_outline_rounded,
                                        size: 18,
                                        color: AppColors.danger,
                                      ),
                                      onPressed: () => _deleteSignature(file),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
      ),
    );
  }
}

class _CheckerboardPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    const cell = 10.0;
    final light = Paint()..color = const Color(0xFFFAFAFA);
    final dark = Paint()..color = const Color(0xFFECEFF4);

    for (double y = 0; y < size.height; y += cell) {
      for (double x = 0; x < size.width; x += cell) {
        final isEven = ((x ~/ cell) + (y ~/ cell)) % 2 == 0;
        canvas.drawRect(
          Rect.fromLTWH(x, y, cell, cell),
          isEven ? light : dark,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
