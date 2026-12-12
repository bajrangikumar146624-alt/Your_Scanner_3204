import 'package:flutter/material.dart';
import 'package:your_scanner/core/theme/app_theme.dart';

/// Custom-painted rounded-square document icon with glowing cyan-emerald laser
/// scan line across the middle (used in Splash Screen and About/Header).
class ScannerBrandIcon extends StatelessWidget {
  const ScannerBrandIcon({super.key, this.size = 104});

  final double size;

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: isDark ? AppColors.cardDark : Colors.white,
        borderRadius: BorderRadius.circular(size * 0.24),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: isDark ? 0.25 : 0.12),
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: CustomPaint(
        painter: _ScannerIconPainter(isDark: isDark),
      ),
    );
  }
}

class _ScannerIconPainter extends CustomPainter {
  _ScannerIconPainter({required this.isDark});
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final docLeft = w * 0.25;
    final docTop = h * 0.17;
    final docRight = w * 0.75;
    final docBottom = h * 0.83;
    final foldSize = w * 0.15;

    final docPath = Path()
      ..moveTo(docLeft + w * 0.05, docTop)
      ..lineTo(docRight - foldSize, docTop)
      ..lineTo(docRight, docTop + foldSize)
      ..lineTo(docRight, docBottom - w * 0.05)
      ..quadraticBezierTo(docRight, docBottom, docRight - w * 0.05, docBottom)
      ..lineTo(docLeft + w * 0.05, docBottom)
      ..quadraticBezierTo(docLeft, docBottom, docLeft, docBottom - w * 0.05)
      ..lineTo(docLeft, docTop + w * 0.05)
      ..quadraticBezierTo(docLeft, docTop, docLeft + w * 0.05, docTop)
      ..close();

    final fillPaint = Paint()
      ..color = isDark ? const Color(0xFF232834) : Colors.white
      ..style = PaintingStyle.fill;
    canvas.drawPath(docPath, fillPaint);

    final strokePaint = Paint()
      ..color = isDark ? AppColors.primaryDark : AppColors.primary
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.028
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(docPath, strokePaint);

    // Folded corner triangle
    final foldPath = Path()
      ..moveTo(docRight - foldSize, docTop)
      ..lineTo(docRight - foldSize, docTop + foldSize)
      ..lineTo(docRight, docTop + foldSize)
      ..close();
    canvas.drawPath(
      foldPath,
      Paint()
        ..color = (isDark ? AppColors.primaryDark : AppColors.primary)
            .withValues(alpha: 0.16),
    );
    canvas.drawPath(foldPath, strokePaint..strokeWidth = w * 0.02);

    // Subtle document text lines
    final linePaint = Paint()
      ..color = (isDark ? AppColors.primaryDark : AppColors.primary)
          .withValues(alpha: 0.25)
      ..strokeCap = StrokeCap.round
      ..strokeWidth = w * 0.032;

    canvas.drawLine(
      Offset(docLeft + w * 0.09, h * 0.34),
      Offset(docLeft + w * 0.28, h * 0.34),
      linePaint,
    );
    canvas.drawLine(
      Offset(docLeft + w * 0.09, h * 0.42),
      Offset(docRight - w * 0.09, h * 0.42),
      linePaint,
    );
    canvas.drawLine(
      Offset(docLeft + w * 0.09, h * 0.59),
      Offset(docRight - w * 0.09, h * 0.59),
      linePaint,
    );
    canvas.drawLine(
      Offset(docLeft + w * 0.09, h * 0.68),
      Offset(docRight - w * 0.16, h * 0.68),
      linePaint,
    );

    // Glowing cyan-emerald laser scan line across middle
    final laserY = h * 0.50;
    final glowRect = Rect.fromLTRB(w * 0.11, laserY - h * 0.07, w * 0.89, laserY + h * 0.07);
    final glowPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          AppColors.laserCyan.withValues(alpha: 0.0),
          AppColors.emeraldDot.withValues(alpha: 0.40),
          AppColors.laserCyan.withValues(alpha: 0.0),
        ],
      ).createShader(glowRect);
    canvas.drawRect(glowRect, glowPaint);

    final laserRRect = RRect.fromRectAndRadius(
      Rect.fromLTRB(w * 0.12, laserY - h * 0.018, w * 0.88, laserY + h * 0.018),
      Radius.circular(h * 0.02),
    );
    final laserPaint = Paint()
      ..shader = const LinearGradient(
        colors: [AppColors.laserCyan, AppColors.emeraldDot],
      ).createShader(laserRRect.outerRect);
    canvas.drawRRect(laserRRect, laserPaint);
  }

  @override
  bool shouldRepaint(covariant _ScannerIconPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

class OfflinePrivacyBadge extends StatelessWidget {
  const OfflinePrivacyBadge({
    super.key,
    this.compact = false,
    this.showCheck = true,
  });

  final bool compact;
  final bool showCheck;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 12,
        vertical: compact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: context.mintBg,
        borderRadius: BorderRadius.circular(28),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showCheck) ...[
            Icon(
              Icons.check_rounded,
              size: compact ? 13 : 15,
              color: context.mintText,
            ),
            const SizedBox(width: 4),
          ],
          Text(
            'Offline & Private',
            style: TextStyle(
              color: context.mintText,
              fontSize: compact ? 11 : 12.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.1,
            ),
          ),
        ],
      ),
    );
  }
}
