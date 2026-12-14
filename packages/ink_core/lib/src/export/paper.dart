enum PaperShapeKind { line, dot, text }

class PaperShape {
  final PaperShapeKind kind;
  final double x1, y1, x2, y2; // line; dot/text use (x1, y1)
  final bool strong;
  final String text;
  final double size; // dot radius or font size
  const PaperShape.line(this.x1, this.y1, this.x2, this.y2, {this.strong = false})
      : kind = PaperShapeKind.line,
        text = '',
        size = 0;
  const PaperShape.dot(this.x1, this.y1, this.size)
      : kind = PaperShapeKind.dot,
        x2 = 0,
        y2 = 0,
        strong = false,
        text = '';
  const PaperShape.text(this.x1, this.y1, this.text, this.size)
      : kind = PaperShapeKind.text,
        x2 = 0,
        y2 = 0,
        strong = false;
}

const double kPaperStep = 32;

/// Vector description of the built-in paper templates, shared by the on-screen
/// painter and the SVG/PDF exporters so they can never drift apart.
List<PaperShape> paperShapes(String template, double w, double h) {
  const step = kPaperStep;
  final out = <PaperShape>[];
  switch (template) {
    case 'grid':
      for (var x = step; x < w; x += step) {
        out.add(PaperShape.line(x, 0, x, h));
      }
      for (var y = step; y < h; y += step) {
        out.add(PaperShape.line(0, y, w, y));
      }
    case 'dotted':
      for (var x = step; x < w; x += step) {
        for (var y = step; y < h; y += step) {
          out.add(PaperShape.dot(x, y, 1.6));
        }
      }
    case 'cornell':
      for (var y = 80.0; y < h * 0.8; y += step) {
        out.add(PaperShape.line(0, y, w, y));
      }
      out.add(PaperShape.line(w * 0.25, 0, w * 0.25, h * 0.8, strong: true));
      out.add(PaperShape.line(0, h * 0.8, w, h * 0.8, strong: true));
      out.add(PaperShape.line(0, 80, w, 80, strong: true));
    case 'planner':
      const head = 96.0;
      const rows = 7;
      final rowH = (h - head) / rows;
      out.add(PaperShape.line(0, head, w, head, strong: true));
      for (var i = 1; i < rows; i++) {
        out.add(PaperShape.line(0, head + i * rowH, w, head + i * rowH, strong: true));
      }
      out.add(PaperShape.line(w * 0.18, head, w * 0.18, h));
      const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      for (var i = 0; i < rows; i++) {
        out.add(PaperShape.text(16, head + i * rowH + 12, days[i], 18));
      }
  }
  return out;
}

const int kPaperLine = 0xD7DEE8, kPaperStrong = 0xB9C4D3, kPaperDot = 0xB0BBCB, kPaperText = 0x7C8AA0;
