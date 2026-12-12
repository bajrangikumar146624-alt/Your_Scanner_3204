import 'dart:ui';

enum ScanFilterType {
  magicColor('Magic Color', 'Whitens paper, preserves vivid ink & stamps'),
  removeShadow('Remove Shadow', 'Strips hand & phone shadows cleanly'),
  eraseFinger('Erase Finger', 'Inpaint & remove fingers holding page edges'),
  bwCrisp('B&W Crisp', 'Adaptive thresholding for xerox-sharp text'),
  original('Original', 'Clean unenhanced document scan');

  const ScanFilterType(this.label, this.description);
  final String label;
  final String description;
}

enum ExportPageSize {
  a4('A4'),
  letter('Letter'),
  legal('Legal'),
  jpeg('JPEG');

  const ExportPageSize(this.label);
  final String label;
}

class NormalizedPoint {
  const NormalizedPoint(this.dx, this.dy);

  final double dx;
  final double dy;

  NormalizedPoint clamp() =>
      NormalizedPoint(dx.clamp(0.0, 1.0), dy.clamp(0.0, 1.0));

  Offset toOffset(Size size) => Offset(dx * size.width, dy * size.height);

  Map<String, double> toJson() => {'x': dx, 'y': dy};

  factory NormalizedPoint.fromJson(Map<String, dynamic> json) =>
      NormalizedPoint(
        (json['x'] as num).toDouble(),
        (json['y'] as num).toDouble(),
      );
}

class BrushStroke {
  const BrushStroke({
    required this.points,
    this.normalizedRadius = 0.035,
  });

  final List<NormalizedPoint> points;
  final double normalizedRadius;
}

class SignaturePlacement {
  const SignaturePlacement({
    required this.pngPath,
    this.x = 0.58,
    this.y = 0.74,
    this.width = 0.28,
    this.height = 0.11,
  });

  final String pngPath;
  final double x;
  final double y;
  final double width;
  final double height;

  SignaturePlacement copyWith({
    String? pngPath,
    double? x,
    double? y,
    double? width,
    double? height,
  }) {
    return SignaturePlacement(
      pngPath: pngPath ?? this.pngPath,
      x: (x ?? this.x).clamp(0.0, 1.0 - (width ?? this.width)),
      y: (y ?? this.y).clamp(0.0, 1.0 - (height ?? this.height)),
      width: (width ?? this.width).clamp(0.10, 0.70),
      height: (height ?? this.height).clamp(0.05, 0.40),
    );
  }
}

class ScanPageModel {
  ScanPageModel({
    required this.id,
    required this.originalPath,
    required this.processedPath,
    this.filter = ScanFilterType.magicColor,
    this.rotationTurns = 0,
    List<NormalizedPoint>? corners,
    this.fingerStrokes = const [],
    this.signature,
    this.needsPerspectiveWarp = false,
  }) : corners = corners ??
            const [
              NormalizedPoint(0.0, 0.0),
              NormalizedPoint(1.0, 0.0),
              NormalizedPoint(1.0, 1.0),
              NormalizedPoint(0.0, 1.0),
            ];

  final String id;
  final String originalPath;
  String processedPath;
  ScanFilterType filter;
  int rotationTurns;
  List<NormalizedPoint> corners; // TL, TR, BR, BL
  List<BrushStroke> fingerStrokes;
  SignaturePlacement? signature;
  bool needsPerspectiveWarp;

  bool get hasCustomCrop {
    const eps = 0.015;
    return (corners[0].dx - 0.0).abs() > eps ||
        (corners[0].dy - 0.0).abs() > eps ||
        (corners[1].dx - 1.0).abs() > eps ||
        (corners[1].dy - 0.0).abs() > eps ||
        (corners[2].dx - 1.0).abs() > eps ||
        (corners[2].dy - 1.0).abs() > eps ||
        (corners[3].dx - 0.0).abs() > eps ||
        (corners[3].dy - 1.0).abs() > eps;
  }

  ScanPageModel copyWith({
    String? id,
    String? originalPath,
    String? processedPath,
    ScanFilterType? filter,
    int? rotationTurns,
    List<NormalizedPoint>? corners,
    List<BrushStroke>? fingerStrokes,
    SignaturePlacement? signature,
    bool clearSignature = false,
    bool? needsPerspectiveWarp,
  }) {
    return ScanPageModel(
      id: id ?? this.id,
      originalPath: originalPath ?? this.originalPath,
      processedPath: processedPath ?? this.processedPath,
      filter: filter ?? this.filter,
      rotationTurns: rotationTurns ?? this.rotationTurns,
      corners: corners ?? List<NormalizedPoint>.from(this.corners),
      fingerStrokes:
          fingerStrokes ?? List<BrushStroke>.from(this.fingerStrokes),
      signature: clearSignature ? null : (signature ?? this.signature),
      needsPerspectiveWarp:
          needsPerspectiveWarp ?? this.needsPerspectiveWarp,
    );
  }
}
