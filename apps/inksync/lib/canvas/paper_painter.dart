import 'package:flutter/material.dart';
import 'package:ink_core/ink_core.dart';

/// Draws the built-in paper templates. The geometry comes from ink_core's
/// `paperShapes`, the same source the SVG/PDF exporters use, so exported
/// pages always match what you saw on screen.
class PaperPainter extends CustomPainter {
  final String template;
  const PaperPainter(this.template);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = const Color(0xFF000000 | kPaperLine)
      ..strokeWidth = 1;
    final strong = Paint()
      ..color = const Color(0xFF000000 | kPaperStrong)
      ..strokeWidth = 1.5;
    final dot = Paint()..color = const Color(0xFF000000 | kPaperDot);
    for (final s in paperShapes(template, size.width, size.height)) {
      switch (s.kind) {
        case PaperShapeKind.line:
          canvas.drawLine(Offset(s.x1, s.y1), Offset(s.x2, s.y2), s.strong ? strong : line);
        case PaperShapeKind.dot:
          canvas.drawCircle(Offset(s.x1, s.y1), s.size, dot);
        case PaperShapeKind.text:
          (TextPainter(
            text: TextSpan(
                text: s.text,
                style: TextStyle(color: const Color(0xFF000000 | kPaperText), fontSize: s.size, fontWeight: FontWeight.w600)),
            textDirection: TextDirection.ltr,
          )..layout())
              .paint(canvas, Offset(s.x1, s.y1));
      }
    }
  }

  @override
  bool shouldRepaint(PaperPainter old) => old.template != template;
}
