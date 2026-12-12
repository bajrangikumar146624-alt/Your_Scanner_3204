import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/screens/signature_vault_screen.dart';
import 'package:your_scanner/services/image_processor.dart';
import 'package:your_scanner/services/storage_service.dart';
import 'package:your_scanner/widgets/permission_primer_sheet.dart';

/// Transparent E-Signature Tool modal:
/// 1. Draw signature directly on screen (with Blue / Black / Royal ink colors)
/// 2. Capture or pick a photo of a handwritten signature on paper ->
///    automatically removes paper background into a clean transparent PNG stamp.
class SignaturePadSheet extends StatefulWidget {
  const SignaturePadSheet({super.key});

  static Future<String?> show(BuildContext context) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const SignaturePadSheet(),
    );
  }

  @override
  State<SignaturePadSheet> createState() => _SignaturePadSheetState();
}

class _SignaturePadSheetState extends State<SignaturePadSheet> {
  final List<List<Offset>> _strokes = [];
  List<Offset> _currentStroke = [];
  Color _inkColor = const Color(0xFF0F2C7B);
  double _strokeWidth = 3.4;
  bool _isProcessing = false;
  Size _canvasSize = const Size(320, 180);

  void _clear() {
    setState(() {
      _strokes.clear();
      _currentStroke = [];
    });
  }

  Future<void> _saveDrawnSignature() async {
    if (_strokes.isEmpty) return;
    setState(() => _isProcessing = true);
    try {
      const targetW = 720.0;
      final aspect = _canvasSize.height / _canvasSize.width.clamp(1.0, 4000.0);
      final targetH = (targetW * aspect).clamp(240.0, 600.0);

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final scaleX = targetW / _canvasSize.width;
      final scaleY = targetH / _canvasSize.height;

      final paint = Paint()
        ..color = _inkColor
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke
        ..strokeWidth = _strokeWidth * scaleX;

      for (final stroke in _strokes) {
        if (stroke.length == 1) {
          canvas.drawCircle(
            Offset(stroke.first.dx * scaleX, stroke.first.dy * scaleY),
            paint.strokeWidth / 2,
            Paint()..color = _inkColor,
          );
          continue;
        }
        final path = Path()
          ..moveTo(stroke.first.dx * scaleX, stroke.first.dy * scaleY);
        for (int i = 1; i < stroke.length; i++) {
          path.lineTo(stroke[i].dx * scaleX, stroke[i].dy * scaleY);
        }
        canvas.drawPath(path, paint);
      }

      final picture = recorder.endRecording();
      final img = await picture.toImage(targetW.round(), targetH.round());
      final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();

      if (byteData == null) {
        throw Exception('Could not render signature PNG.');
      }
      final pngBytes = Uint8List.view(byteData.buffer);
      final savedPath =
          await StorageService.instance.writeSignatureBytes(pngBytes);
      if (mounted) Navigator.pop(context, savedPath);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save signature: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _scanPaperSignature(ImageSource source) async {
    if (source == ImageSource.camera) {
      final ok = await PermissionPrimerSheet.ensureCameraPermission(context);
      if (!ok) return;
    } else {
      final ok =
          await PermissionPrimerSheet.ensurePhotoOrStoragePermission(context);
      if (!ok) return;
    }

    final picker = ImagePicker();
    final picked = await picker.pickImage(source: source, imageQuality: 95);
    if (picked == null) return;

    setState(() => _isProcessing = true);
    try {
      final transparentPng =
          await ImageProcessor.extractTransparentSignature(picked.path);
      final savedPath =
          await StorageService.instance.writeSignatureBytes(transparentPng);
      if (mounted) Navigator.pop(context, savedPath);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Signature cleanup failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: context.borderColor,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Text(
                  'Transparent E-Signature',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: context.textPrimary,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () async {
                    final picked = await Navigator.of(context).push<String>(
                      MaterialPageRoute(
                        builder: (_) =>
                            const SignatureVaultScreen(pickerMode: true),
                      ),
                    );
                    if (picked != null && context.mounted) {
                      Navigator.pop(context, picked);
                    }
                  },
                  icon: const Icon(Icons.collections_bookmark_outlined, size: 17),
                  label: const Text('Vault'),
                ),
                TextButton(
                  onPressed: _strokes.isEmpty ? null : _clear,
                  child: const Text('Clear'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Draw below or scan a photo of your signature on paper — background is automatically removed.',
              style: TextStyle(fontSize: 12.5, color: context.textSecondary),
            ),
            const SizedBox(height: 12),
            // Ink colors & stroke weight
            Row(
              children: [
                for (final color in const [
                  Color(0xFF0F2C7B),
                  Color(0xFF111827),
                  Color(0xFF1A47B8),
                ])
                  GestureDetector(
                    onTap: () => setState(() => _inkColor = color),
                    child: Container(
                      width: 28,
                      height: 28,
                      margin: const EdgeInsets.only(right: 10),
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _inkColor == color
                              ? context.accentColor
                              : Colors.transparent,
                          width: 2.5,
                        ),
                      ),
                      child: _inkColor == color
                          ? const Icon(Icons.check,
                              size: 15, color: Colors.white)
                          : null,
                    ),
                  ),
                const Spacer(),
                SegmentedButton<double>(
                  segments: const [
                    ButtonSegment(value: 2.4, label: Text('Fine')),
                    ButtonSegment(value: 3.8, label: Text('Bold')),
                  ],
                  selected: {_strokeWidth < 3.0 ? 2.4 : 3.8},
                  onSelectionChanged: (s) =>
                      setState(() => _strokeWidth = s.first),
                ),
              ],
            ),
            const SizedBox(height: 12),
            // Signature drawing canvas
            LayoutBuilder(
              builder: (context, constraints) {
                final size = Size(constraints.maxWidth, 190);
                _canvasSize = size;
                return Container(
                  height: 190,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: context.borderColor, width: 1.5),
                  ),
                  child: Stack(
                    children: [
                      if (_strokes.isEmpty && _currentStroke.isEmpty)
                        Center(
                          child: Text(
                            'Sign here',
                            style: TextStyle(
                              color: Colors.grey.shade400,
                              fontSize: 18,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      Positioned(
                        left: 20,
                        right: 20,
                        bottom: 42,
                        child: Container(
                          height: 1,
                          color: Colors.grey.shade200,
                        ),
                      ),
                      GestureDetector(
                        onPanStart: (details) {
                          setState(() {
                            _currentStroke = [details.localPosition];
                            _strokes.add(_currentStroke);
                          });
                        },
                        onPanUpdate: (details) {
                          final pos = Offset(
                            details.localPosition.dx.clamp(0.0, size.width),
                            details.localPosition.dy.clamp(0.0, size.height),
                          );
                          setState(() {
                            _currentStroke.add(pos);
                          });
                        },
                        onPanEnd: (_) => _currentStroke = [],
                        child: CustomPaint(
                          size: size,
                          painter: _SignaturePadPainter(
                            strokes: _strokes,
                            color: _inkColor,
                            strokeWidth: _strokeWidth,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isProcessing
                        ? null
                        : () => _scanPaperSignature(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt_outlined, size: 18),
                    label: const Text('Scan Paper'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _isProcessing
                        ? null
                        : () => _scanPaperSignature(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_outlined, size: 18),
                    label: const Text('From Photo'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed:
                  (_isProcessing || _strokes.isEmpty) ? null : _saveDrawnSignature,
              child: _isProcessing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text('Use Drawn Signature'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SignaturePadPainter extends CustomPainter {
  _SignaturePadPainter({
    required this.strokes,
    required this.color,
    required this.strokeWidth,
  });

  final List<List<Offset>> strokes;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;

    for (final stroke in strokes) {
      if (stroke.isEmpty) continue;
      if (stroke.length == 1) {
        canvas.drawCircle(
          stroke.first,
          strokeWidth / 2,
          Paint()..color = color,
        );
        continue;
      }
      final path = Path()..moveTo(stroke.first.dx, stroke.first.dy);
      for (int i = 1; i < stroke.length; i++) {
        path.lineTo(stroke[i].dx, stroke[i].dy);
      }
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _SignaturePadPainter oldDelegate) => true;
}
