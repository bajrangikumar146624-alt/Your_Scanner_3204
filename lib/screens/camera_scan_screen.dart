import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:your_scanner/core/theme/app_theme.dart';
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/screens/id_card_maker_screen.dart';
import 'package:your_scanner/screens/post_scan_editor_screen.dart';
import 'package:your_scanner/services/preferences_service.dart';
import 'package:your_scanner/services/scanner_service.dart';

enum CaptureScanMode {
  single('Single Page'),
  batch('Batch (Multi)'),
  idCard('ID Card');

  const CaptureScanMode(this.label);
  final String label;
}

/// Screen 3: Camera Scan Screen with live edge detection polygon, Auto-Capture
/// countdown, Auto-Clean toggle, lifecycle-safe orientation lock, and ML Kit
/// native scanner shortcut.
class CameraScanScreen extends StatefulWidget {
  const CameraScanScreen({super.key, this.appendToExisting = false});

  final bool appendToExisting;

  @override
  State<CameraScanScreen> createState() => _CameraScanScreenState();
}

class _CameraScanScreenState extends State<CameraScanScreen>
    with WidgetsBindingObserver {
  CameraController? _controller;
  List<CameraDescription> _cameras = [];
  bool _initializing = true;
  String? _cameraError;

  bool _isAutoCapture = true;
  bool _flashOn = false;
  bool _showGrid = true;
  bool _autoClean = true;
  bool _capturing = false;
  CaptureScanMode _scanMode = CaptureScanMode.single;

  final List<ScanPageModel> _capturedPages = [];

  List<NormalizedPoint> _detectedQuad = const [
    NormalizedPoint(0.08, 0.12),
    NormalizedPoint(0.92, 0.12),
    NormalizedPoint(0.92, 0.88),
    NormalizedPoint(0.08, 0.88),
  ];
  List<NormalizedPoint>? _lastStableQuad;
  int _stableCount = 0;
  int? _countdownSeconds;
  DateTime _lastFrameAnalyzed = DateTime.fromMillisecondsSinceEpoch(0);
  bool _analyzingFrame = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _initCamera();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      if (controller != null && controller.value.isInitialized) {
        _stopStreamSafe(controller);
        controller.dispose();
        _controller = null;
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_controller == null && mounted) {
        _initCamera();
      }
    }
  }

  Future<void> _stopStreamSafe(CameraController controller) async {
    try {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
    } catch (_) {}
  }

  Future<void> _initCamera() async {
    setState(() {
      _initializing = true;
      _cameraError = null;
    });
    try {
      _cameras = await availableCameras();
      if (_cameras.isEmpty) {
        setState(() {
          _cameraError = 'No camera detected on this device.';
          _initializing = false;
        });
        return;
      }
      final backCam = _cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => _cameras.first,
      );

      final controller = CameraController(
        backCam,
        ResolutionPreset.veryHigh,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await controller.initialize();
      await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
      await controller.setFlashMode(FlashMode.off);

      if (!mounted) {
        await controller.dispose();
        return;
      }

      _controller = controller;
      setState(() => _initializing = false);
      _startEdgeStream();
    } catch (e) {
      if (mounted) {
        setState(() {
          _cameraError = 'Camera unavailable: $e';
          _initializing = false;
        });
      }
    }
  }

  void _startEdgeStream() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isStreamingImages) return;

    controller.startImageStream((CameraImage image) async {
      if (_analyzingFrame || _capturing || !mounted) return;
      final now = DateTime.now();
      if (now.difference(_lastFrameAnalyzed).inMilliseconds < 420) return;
      _lastFrameAnalyzed = now;
      _analyzingFrame = true;

      try {
        if (image.planes.isNotEmpty) {
          final yPlane = image.planes.first;
          final quad = await ScannerService.instance.detectCornersFromLumaPlane(
            yBytes: yPlane.bytes,
            width: image.width,
            height: image.height,
            bytesPerRow: yPlane.bytesPerRow,
          );
          if (!mounted) return;

          setState(() {
            _detectedQuad = quad;
            if (_isAutoCapture && !_capturing) {
              if (_lastStableQuad != null &&
                  ScannerService.areQuadsStable(_lastStableQuad!, quad)) {
                _stableCount++;
                if (_stableCount >= 2 && _stableCount < 4) {
                  _countdownSeconds = 2;
                } else if (_stableCount == 4) {
                  _countdownSeconds = 1;
                } else if (_stableCount >= 5) {
                  _countdownSeconds = null;
                  _stableCount = 0;
                  _captureNow();
                }
              } else {
                _lastStableQuad = quad;
                _stableCount = 0;
                _countdownSeconds = null;
              }
            } else {
              _countdownSeconds = null;
            }
          });
        }
      } catch (_) {
      } finally {
        _analyzingFrame = false;
      }
    });
  }

  Future<void> _toggleFlash() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final next = !_flashOn;
    await controller.setFlashMode(next ? FlashMode.torch : FlashMode.off);
    if (mounted) setState(() => _flashOn = next);
  }

  Future<void> _captureNow() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _capturing) {
      return;
    }

    setState(() {
      _capturing = true;
      _countdownSeconds = null;
    });

    try {
      await _stopStreamSafe(controller);
      final xfile = await controller.takePicture();
      final defaultFilter = _autoClean
          ? PreferencesService.instance.current.defaultFilter
          : ScanFilterType.original;

      final page = await ScannerService.instance.ingestCapturedImage(
        sourcePath: xfile.path,
        filter: defaultFilter,
        autoDetectCorners: true,
      );

      if (!mounted) return;

      if (widget.appendToExisting) {
        Navigator.pop(context, [page]);
        return;
      }

      if (_scanMode == CaptureScanMode.single) {
        await _openEditor([page]);
        return;
      }

      if (_scanMode == CaptureScanMode.idCard) {
        await Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => IdCardMakerScreen(initialFrontPath: page.processedPath),
          ),
        );
        return;
      }

      // Batch (Multi) mode: stack page and resume preview
      setState(() {
        _capturedPages.add(page);
      });
      _startEdgeStream();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Capture failed: $e')),
        );
        _startEdgeStream();
      }
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _launchMlKitNativeScanner() async {
    final controller = _controller;
    if (controller != null) {
      await _stopStreamSafe(controller);
    }
    try {
      final pages = await ScannerService.instance.scanWithMlKit(
        pageLimit: _scanMode == CaptureScanMode.single ? 1 : 25,
        defaultFilter: _autoClean
            ? PreferencesService.instance.current.defaultFilter
            : ScanFilterType.original,
      );
      if (!mounted) return;
      if (pages.isEmpty) {
        _startEdgeStream();
        return;
      }
      if (widget.appendToExisting) {
        Navigator.pop(context, pages);
      } else {
        await _openEditor(pages);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('ML Kit Scanner unavailable: $e')),
        );
        _startEdgeStream();
      }
    }
  }

  Future<void> _openEditor(List<ScanPageModel> pages) async {
    if (pages.isEmpty || !mounted) return;
    final title = 'Scan_${DateFormat('ddMMMyyyy').format(DateTime.now())}';
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => PostScanEditorScreen(
          initialPages: pages,
          initialTitle: title,
        ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final controller = _controller;
    if (controller != null) {
      _stopStreamSafe(controller);
      controller.dispose();
    }
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.portraitDown,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            // Top Overlay Controls
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    onPressed: () => Navigator.pop(context),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: Colors.white12,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Row(
                      children: [
                        _TogglePill(
                          label: 'Auto',
                          selected: _isAutoCapture,
                          onTap: () => setState(() {
                            _isAutoCapture = true;
                            _stableCount = 0;
                          }),
                        ),
                        _TogglePill(
                          label: 'Manual',
                          selected: !_isAutoCapture,
                          onTap: () => setState(() {
                            _isAutoCapture = false;
                            _countdownSeconds = null;
                          }),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    icon: Icon(
                      _flashOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                      color: _flashOn ? Colors.amber : Colors.white,
                    ),
                    onPressed: _toggleFlash,
                  ),
                  IconButton(
                    icon: Icon(
                      _showGrid ? Icons.grid_on_rounded : Icons.grid_off_rounded,
                      color: Colors.white,
                    ),
                    onPressed: () => setState(() => _showGrid = !_showGrid),
                  ),
                ],
              ),
            ),

            // Viewfinder + Live Boundary Polygon
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (_initializing)
                    const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    )
                  else if (_cameraError != null)
                    Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _cameraError!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white70),
                            ),
                            const SizedBox(height: 16),
                            FilledButton.icon(
                              onPressed: _launchMlKitNativeScanner,
                              icon: const Icon(Icons.document_scanner_rounded),
                              label: const Text('Use ML Kit Native Scanner'),
                            ),
                          ],
                        ),
                      ),
                    )
                  else if (_controller != null && _controller!.value.isInitialized)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: CameraPreview(_controller!),
                    ),

                  // Optional Rule-of-thirds alignment grid
                  if (_showGrid)
                    IgnorePointer(
                      child: CustomPaint(painter: _GridPainter()),
                    ),

                  // Live cyan-blue document boundary polygon
                  IgnorePointer(
                    child: CustomPaint(
                      painter: _DocumentPolygonPainter(corners: _detectedQuad),
                    ),
                  ),

                  // Auto-Capture Countdown Pill
                  if (_countdownSeconds != null)
                    Positioned(
                      top: 16,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.primary.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(24),
                          ),
                          child: Text(
                            'Auto-Capture in ${_countdownSeconds}s...',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                    ),

                  // Quick ML Kit Hardware Edge Scanner Pill
                  Positioned(
                    bottom: 14,
                    right: 14,
                    child: ActionChip(
                      backgroundColor: Colors.black54,
                      side: const BorderSide(color: Colors.white24),
                      avatar: const Icon(
                        Icons.auto_awesome_rounded,
                        size: 16,
                        color: AppColors.laserCyan,
                      ),
                      label: const Text(
                        'ML Kit Scan',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      onPressed: _launchMlKitNativeScanner,
                    ),
                  ),
                ],
              ),
            ),

            // Mode Selector: Single Page | Batch (Multi) | ID Card
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: CaptureScanMode.values.map((mode) {
                  final selected = _scanMode == mode;
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(20),
                      onTap: () => setState(() => _scanMode = mode),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? AppColors.primary
                              : Colors.white.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          mode.label,
                          style: TextStyle(
                            color: selected ? Colors.white : Colors.white70,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),

            // Bottom Shutter Dock
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  // Captured stack thumbnail with blue count badge
                  SizedBox(
                    width: 68,
                    child: _capturedPages.isEmpty
                        ? const SizedBox.shrink()
                        : GestureDetector(
                            onTap: () => _openEditor(_capturedPages),
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: Image.file(
                                    File(_capturedPages.last.processedPath),
                                    width: 48,
                                    height: 58,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                                Positioned(
                                  right: 10,
                                  top: -6,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.primary,
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Text(
                                      '${_capturedPages.length}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                  ),

                  // Royal Blue Shutter Button
                  GestureDetector(
                    onTap: _capturing ? null : _captureNow,
                    child: Container(
                      width: 74,
                      height: 74,
                      padding: const EdgeInsets.all(4),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 3),
                      ),
                      child: Container(
                        decoration: const BoxDecoration(
                          color: AppColors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: _capturing
                            ? const Padding(
                                padding: EdgeInsets.all(18),
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2.5,
                                ),
                              )
                            : const Icon(
                                Icons.camera_alt_rounded,
                                color: Colors.white,
                                size: 30,
                              ),
                      ),
                    ),
                  ),

                  // Auto-Clean Toggle
                  SizedBox(
                    width: 72,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () => setState(() => _autoClean = !_autoClean),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.auto_fix_high_rounded,
                              color: _autoClean
                                  ? AppColors.laserCyan
                                  : Colors.white54,
                              size: 22,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Auto-Clean',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: _autoClean
                                    ? AppColors.laserCyan
                                    : Colors.white54,
                              ),
                            ),
                          ],
                        ),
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

class _TogglePill extends StatelessWidget {
  const _TogglePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? Colors.white : Colors.transparent,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.black : Colors.white,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: 0.18)
      ..strokeWidth = 1;
    canvas.drawLine(
      Offset(size.width / 3, 0),
      Offset(size.width / 3, size.height),
      paint,
    );
    canvas.drawLine(
      Offset(size.width * 2 / 3, 0),
      Offset(size.width * 2 / 3, size.height),
      paint,
    );
    canvas.drawLine(
      Offset(0, size.height / 3),
      Offset(size.width, size.height / 3),
      paint,
    );
    canvas.drawLine(
      Offset(0, size.height * 2 / 3),
      Offset(size.width, size.height * 2 / 3),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _DocumentPolygonPainter extends CustomPainter {
  _DocumentPolygonPainter({required this.corners});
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
        ..color = AppColors.laserCyan.withValues(alpha: 0.12)
        ..style = PaintingStyle.fill,
    );

    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.laserCyan
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6,
    );

    for (final pt in pts) {
      canvas.drawCircle(pt, 7, Paint()..color = Colors.white);
      canvas.drawCircle(pt, 5, Paint()..color = AppColors.primary);
    }
  }

  @override
  bool shouldRepaint(covariant _DocumentPolygonPainter oldDelegate) => true;
}
