import 'package:flutter_test/flutter_test.dart';
import 'package:your_scanner/models/scan_page.dart';
import 'package:your_scanner/models/scanned_document.dart';
import 'package:your_scanner/services/kb_compressor_service.dart';

void main() {
  test('ScannedDocument serializes and formats size cleanly', () {
    final now = DateTime(2026, 12, 11, 14, 30);
    final doc = ScannedDocument(
      id: 7,
      title: 'Passport_Scan',
      filePath: '/data/user/0/com.yourscanner.app/files/docs/pass.pdf',
      fileSizeBytes: 98 * 1024,
      pageCount: 2,
      isLocked: true,
      ocrText: 'REPUBLIC OF INDIA',
      createdAt: now,
      updatedAt: now,
      pageImagePaths: const ['/tmp/p1.jpg', '/tmp/p2.jpg'],
    );

    final map = doc.toMap();
    final roundTrip = ScannedDocument.fromMap(map);

    expect(roundTrip.id, 7);
    expect(roundTrip.title, 'Passport_Scan');
    expect(roundTrip.isLocked, isTrue);
    expect(roundTrip.formattedSize, '98 KB');
    expect(roundTrip.pageImagePaths.length, 2);
  });

  test('NormalizedPoint clamps out-of-bounds drags into [0, 1]', () {
    final pt = const NormalizedPoint(-0.2, 1.4).clamp();
    expect(pt.dx, 0.0);
    expect(pt.dy, 1.0);
  });

  test('KbCompressorService provides clear sharpness labels', () {
    expect(
      KbCompressorService.estimateQualityLabel(200, 1),
      'Ultra-crisp print quality',
    );
    expect(
      KbCompressorService.estimateQualityLabel(100, 1),
      'High text sharpness',
    );
    expect(
      KbCompressorService.estimateQualityLabel(20, 1),
      'Compact exam-ready text',
    );
  });
}
