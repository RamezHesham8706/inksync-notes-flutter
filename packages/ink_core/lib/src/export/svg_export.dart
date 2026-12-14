import 'dart:convert';
import '../crdt.dart';
import '../stroke.dart';
import 'export_model.dart';
import 'paper.dart';
import 'png.dart';

String _n(double v) {
  final s = v.toStringAsFixed(2);
  return s.contains('.') ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '') : s;
}

String _hex(int rgb) => '#${(rgb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

String _esc(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

/// One page as a standalone SVG document.
String exportSvg(ExportPage p, Map<int, LayerProps> layers) {
  final b = StringBuffer()
    ..write('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" ')
    ..write('width="${_n(p.width)}" height="${_n(p.height)}" viewBox="0 0 ${_n(p.width)} ${_n(p.height)}">')
    ..write('<rect width="${_n(p.width)}" height="${_n(p.height)}" fill="#ffffff"/>');
  final r = p.raster;
  if (r != null) {
    final png = base64Encode(encodePng(r.width, r.height, r.rgba));
    b.write('<image x="0" y="0" width="${_n(p.width)}" height="${_n(p.height)}" '
        'preserveAspectRatio="none" xlink:href="data:image/png;base64,$png"/>');
  } else {
    for (final s in paperShapes(p.template, p.width, p.height)) {
      switch (s.kind) {
        case PaperShapeKind.line:
          b.write('<line x1="${_n(s.x1)}" y1="${_n(s.y1)}" x2="${_n(s.x2)}" y2="${_n(s.y2)}" '
              'stroke="${_hex(s.strong ? kPaperStrong : kPaperLine)}" stroke-width="${s.strong ? 1.5 : 1}"/>');
        case PaperShapeKind.dot:
          b.write('<circle cx="${_n(s.x1)}" cy="${_n(s.y1)}" r="${_n(s.size)}" fill="${_hex(kPaperDot)}"/>');
        case PaperShapeKind.text:
          b.write('<text x="${_n(s.x1)}" y="${_n(s.y1 + s.size * 0.8)}" font-family="Helvetica, Arial, sans-serif" '
              'font-size="${_n(s.size)}" font-weight="600" fill="${_hex(kPaperText)}">${_esc(s.text)}</text>');
      }
    }
  }
  b.write('<g>');
  for (final (s, opacity) in visibleStrokes(p, layers)) {
    final poly = exportOutline(s);
    if (poly.length < 3) continue;
    final d = StringBuffer('M${_n(poly.first.x)} ${_n(poly.first.y)}');
    for (var i = 1; i < poly.length; i++) {
      d.write('L${_n(poly[i].x)} ${_n(poly[i].y)}');
    }
    d.write('Z');
    final hl = s.style.tool == ToolKind.highlighter;
    b.write('<path d="$d" fill="${_hex(s.style.colorArgb)}"');
    if (opacity < 0.999) b.write(' fill-opacity="${_n(opacity)}"');
    if (hl) b.write(' style="mix-blend-mode:multiply"');
    b.write('/>');
  }
  b.write('</g></svg>');
  return b.toString();
}
