import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// QR viewfinder with optional live camera preview.
/// When [cameraPreview] is omitted, a static illustration is shown.
class ScannerFrame extends StatelessWidget {
  const ScannerFrame({
    super.key,
    this.cameraPreview,
    this.hintText = 'Point the camera at the QR label',
  });

  final Widget? cameraPreview;
  final String hintText;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: SizedBox(
        height: 290,
        width: double.infinity,
        child: ColoredBox(
          color: const Color(0xFF0E1A2F),
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (cameraPreview != null)
                Positioned.fill(child: cameraPreview!)
              else
                const Icon(
                  Icons.qr_code_2_rounded,
                  size: 120,
                  color: Color(0x33FFFFFF),
                ),
              IgnorePointer(
                child: SizedBox(
                  width: 200,
                  height: 200,
                  child: CustomPaint(painter: _CornerPainter()),
                ),
              ),
              IgnorePointer(
                child: Container(
                  width: 180,
                  height: 2,
                  color: TarumtColors.accent,
                ),
              ),
              Positioned(
                bottom: 16,
                left: 12,
                right: 12,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xBB0E1A2F),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 5,
                        horizontal: 8,
                      ),
                      child: Text(
                        hintText,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ),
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

class _CornerPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Colors.white
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const len = 30.0;
    final w = size.width;
    final h = size.height;
    canvas.drawPath(
      Path()
        ..moveTo(0, len)
        ..lineTo(0, 0)
        ..lineTo(len, 0),
      p,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - len, 0)
        ..lineTo(w, 0)
        ..lineTo(w, len),
      p,
    );
    canvas.drawPath(
      Path()
        ..moveTo(0, h - len)
        ..lineTo(0, h)
        ..lineTo(len, h),
      p,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
