import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// The myIpo logo mark (an M rising into an arrow), without its background.
///
/// Uses the same geometry as the splash badge in
/// `android/app/src/main/res/drawable/splash_logo.xml`.
class AppLogoMark extends StatelessWidget {
  const AppLogoMark({super.key});

  @override
  Widget build(BuildContext context) => const CustomPaint(
    painter: _LogoMarkPainter(),
    child: SizedBox.expand(),
  );
}

class _LogoMarkPainter extends CustomPainter {
  const _LogoMarkPainter();

  static const double _viewport = 108;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / _viewport, size.height / _viewport);

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = AppTheme.heroInk;

    final risingM = Path()
      ..moveTo(28, 74)
      ..lineTo(28, 40)
      ..lineTo(49, 59)
      ..lineTo(70, 33);
    final arrowHead = Path()
      ..moveTo(59, 33)
      ..lineTo(73, 31)
      ..lineTo(75, 45);
    canvas.drawPath(risingM, stroke);
    canvas.drawPath(arrowHead, stroke);

    stroke.color = AppTheme.lime;
    canvas.drawLine(const Offset(75, 74), const Offset(75, 54), stroke);
    canvas.drawCircle(
      const Offset(49, 74),
      4.5,
      Paint()..color = AppTheme.lime,
    );
  }

  @override
  bool shouldRepaint(_LogoMarkPainter oldDelegate) => false;
}
