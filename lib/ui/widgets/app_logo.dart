import 'package:flutter/material.dart';

part 'app_logo.g.dart';

class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: const CustomPaint(painter: _AppLogoPainter()),
  );
}

class _AppLogoPainter extends CustomPainter {
  const _AppLogoPainter();

  static final _tile = Paint()
    ..isAntiAlias = true
    ..shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: _seaColors,
    ).createShader(const Rect.fromLTWH(0, 0, _logoExtent, _logoExtent));
  static final _sail = Paint()
    ..isAntiAlias = true
    ..color = _sailColor;
  static final _wave = Paint()
    ..isAntiAlias = true
    ..color = _waveColor;

  @override
  void paint(Canvas canvas, Size size) {
    final side = size.shortestSide;
    if (side <= 0) return;
    canvas.save();
    canvas.translate((size.width - side) / 2, (size.height - side) / 2);
    canvas.scale(side / _logoExtent);
    canvas.drawPath(_tilePath, _tile);
    canvas.drawPath(_sailPath, _sail);
    canvas.drawPath(_wavePath, _wave);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_AppLogoPainter oldDelegate) => false;
}
