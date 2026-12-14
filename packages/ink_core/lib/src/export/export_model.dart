import 'dart:typed_data';
import '../crdt.dart';
import '../geometry.dart';
import '../shape_recognizer.dart';
import '../stroke.dart';
import '../stroke_mesh.dart';

/// A pre-rendered page background (e.g. a PDF page rasterised by PDFium).
class PageRaster {
  final int width, height;
  final Uint8List rgba;
  const PageRaster(this.width, this.height, this.rgba);
}

class ExportPage {
  final double width, height; // annotation space
  final String template; // paper template when there is no raster
  final PageRaster? raster;
  final List<Stroke> strokes;
  const ExportPage(this.width, this.height, this.strokes, {this.template = 'blank', this.raster});
}

/// Strokes that should appear, in paint order (layer, then creation order),
/// honouring layer visibility. Returns (stroke, effective opacity 0..1).
List<(Stroke, double)> visibleStrokes(ExportPage p, Map<int, LayerProps> layers) {
  final list = <(Stroke, double)>[];
  final sorted = [...p.strokes]..sort((a, b) {
      final c = a.layer.compareTo(b.layer);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  for (final s in sorted) {
    final lp = layers[s.layer];
    if (lp != null && !lp.visible) continue;
    if (s.style.tool == ToolKind.eraser || s.points.isEmpty) continue;
    final hl = s.style.tool == ToolKind.highlighter;
    list.add((s, (lp?.opacity ?? 1.0) * (hl ? 0.35 : 1.0)));
  }
  return list;
}

/// Closed outline polygon for a stroke, with sub-visible points removed so
/// exports stay small.
List<Vec2> exportOutline(Stroke s) {
  final poly = buildOutline(s.points, s.style, mmToDoc: kMmToDoc).polygon;
  if (poly.length < 12) return poly;
  final closed = [...poly, poly.first];
  final simp = douglasPeucker(closed, 0.04);
  return simp.sublist(0, simp.length - 1);
}
