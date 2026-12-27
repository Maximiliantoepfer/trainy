import 'dart:math' as math;

import 'package:flutter/material.dart';

enum TrainySymbol { home, plan, training, progress, back }

/// Shared, rounded silhouettes for navigation and shortcuts.
class TrainyIcon extends StatelessWidget {
  const TrainyIcon(this.symbol, {super.key, this.filled = false, this.size});

  final TrainySymbol symbol;
  final bool filled;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final theme = IconTheme.of(context);
    final side = size ?? theme.size ?? 24;
    final icon = CustomPaint(
      size: Size.square(side),
      painter: _SymbolPainter(
        symbol,
        theme.color ?? Theme.of(context).colorScheme.onSurface,
        filled,
      ),
    );
    if (symbol == TrainySymbol.back &&
        Directionality.of(context) == TextDirection.rtl) {
      return Transform.flip(flipX: true, child: icon);
    }
    return icon;
  }
}

class _SymbolPainter extends CustomPainter {
  const _SymbolPainter(this.symbol, this.color, this.filled);

  final TrainySymbol symbol;
  final Color color;
  final bool filled;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 24, size.height / 24);
    final line =
        Paint()
          ..color = color
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round
          ..style = PaintingStyle.stroke;
    final solid = Paint()..color = color;

    void capsule(Rect rect, double radius) {
      final shape = RRect.fromRectAndRadius(rect, Radius.circular(radius));
      if (filled) canvas.drawRRect(shape, solid);
      canvas.drawRRect(shape, line);
    }

    switch (symbol) {
      case TrainySymbol.back:
        canvas.drawPath(
          Path()
            ..moveTo(15.5, 4.5)
            ..lineTo(9, 10.4)
            ..quadraticBezierTo(7.3, 12, 9, 13.6)
            ..lineTo(15.5, 19.5),
          line..strokeWidth = 2.6,
        );
      case TrainySymbol.home:
        final house =
            Path()
              ..moveTo(3, 10.8)
              ..quadraticBezierTo(3, 9.1, 4.4, 8)
              ..lineTo(9.8, 3.6)
              ..quadraticBezierTo(12, 1.8, 14.2, 3.6)
              ..lineTo(19.6, 8)
              ..quadraticBezierTo(21, 9.1, 21, 10.8)
              ..lineTo(21, 17)
              ..quadraticBezierTo(21, 21, 17, 21)
              ..lineTo(15, 21)
              ..lineTo(15, 16.3)
              ..arcToPoint(
                const Offset(9, 16.3),
                radius: const Radius.circular(3),
                clockwise: false,
              )
              ..lineTo(9, 21)
              ..lineTo(7, 21)
              ..quadraticBezierTo(3, 21, 3, 17)
              ..close();
        if (filled) canvas.drawPath(house, solid);
        canvas.drawPath(house, line);
      case TrainySymbol.plan:
        final frame = RRect.fromRectAndRadius(
          const Rect.fromLTRB(3, 4.5, 21, 21),
          const Radius.circular(4.5),
        );
        canvas.drawRRect(frame, line);
        for (final x in [8.0, 16.0]) {
          canvas.drawLine(Offset(x, 2.5), Offset(x, 6), line);
        }
        canvas.drawLine(const Offset(3, 9.5), const Offset(21, 9.5), line);
        if (filled) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              const Rect.fromLTRB(3, 4.5, 21, 10),
              const Radius.circular(3),
            ),
            solid,
          );
        }
        canvas.drawPath(
          Path()
            ..moveTo(8.7, 15.1)
            ..lineTo(11, 17.3)
            ..lineTo(15.6, 13),
          line,
        );
      case TrainySymbol.training:
        canvas.translate(12, 12);
        canvas.rotate(-math.pi / 4);
        line.strokeWidth = 1.85;
        canvas.drawLine(const Offset(-4, 0), const Offset(4, 0), line);
        for (final side in [-1.0, 1.0]) {
          capsule(
            Rect.fromCenter(
              center: Offset(side * 6.3, 0),
              width: 4.4,
              height: 13,
            ),
            2.2,
          );
          canvas.drawLine(
            Offset(side * 11.6, -2.7),
            Offset(side * 11.6, 2.7),
            line,
          );
        }
      case TrainySymbol.progress:
        for (var i = 0; i < 3; i++) {
          final left = 2.75 + 7 * i;
          capsule(Rect.fromLTRB(left, 13 - i * 5, left + 4.5, 21), 2.25);
        }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SymbolPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.filled != filled ||
      oldDelegate.symbol != symbol;
}
