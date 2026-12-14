import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ink_core/ink_core.dart';
import '../state/ink_controller.dart';

Path outlinePath(List<Vec2> poly) {
  final path = Path();
  if (poly.isEmpty) return path;
  path.moveTo(poly.first.x, poly.first.y);
  for (var i = 1; i < poly.length; i++) {
    path.lineTo(poly[i].x, poly[i].y);
  }
  path.close();
  return path;
}

/// Paints committed strokes. Paths are cached per stroke id so repaints
/// during pan/zoom are cheap.
class PagePainter extends CustomPainter {
  final List<Stroke> strokes;
  final Map<StrokeId, Path> cache;
  final Map<int, LayerProps> layers;

  /// Replay mode: strokes not yet written at the audio position are ghosted.
  final AudioTimeline? timeline;
  final ValueListenable<int>? position;
  PagePainter(this.strokes, this.cache, this.layers, Listenable repaint, {this.timeline, this.position})
      : super(repaint: position == null ? repaint : Listenable.merge([repaint, position]));

  @override
  void paint(Canvas canvas, Size size) {
    for (final s in strokes) {
      final lp = layers[s.layer];
      if (lp != null && !lp.visible) continue;
      final path = cache.putIfAbsent(s.id, () {
        final pts = s.points;
        return outlinePath(buildOutline(pts, s.style, mmToDoc: kMmToDoc).polygon);
      });
      final hl = s.style.tool == ToolKind.highlighter;
      final base = Color(s.style.colorArgb);
      var opacity = (lp?.opacity ?? 1.0) * (hl ? 0.35 : 1.0);
      final tl = timeline;
      if (tl != null && position != null) {
        switch (tl.replayState(s, position!.value)) {
          case StrokeReplay.upcoming:
            opacity *= 0.12;
          case StrokeReplay.writing:
            opacity *= 0.7;
          case StrokeReplay.written:
          case StrokeReplay.unrelated:
            break;
        }
      }
      final paint = Paint()
        ..style = PaintingStyle.fill
        ..isAntiAlias = true
        ..color = base.withValues(alpha: base.a * opacity)
        ..blendMode = hl ? BlendMode.multiply : BlendMode.srcOver;
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(PagePainter old) => true;
}

/// Paints the in-progress stroke plus predicted tail (display only).
class LiveStrokePainter extends CustomPainter {
  final ValueListenable<LiveStroke?> live;
  LiveStrokePainter(this.live) : super(repaint: live);

  @override
  void paint(Canvas canvas, Size size) {
    final l = live.value;
    if (l == null || l.points.isEmpty) return;
    final pts = [...l.points, ...l.predicted];
    final outline = buildOutline(pts, l.style, mmToDoc: kMmToDoc);
    final hl = l.style.tool == ToolKind.highlighter;
    final base = Color(l.style.colorArgb);
    canvas.drawPath(
        outlinePath(outline.polygon),
        Paint()
          ..isAntiAlias = true
          ..color = base.withValues(alpha: base.a * (hl ? 0.35 : 1.0))
          ..blendMode = hl ? BlendMode.multiply : BlendMode.srcOver);
  }

  @override
  bool shouldRepaint(LiveStrokePainter old) => true;
}

class LiveStroke {
  final StrokeStyle style;
  final List<StrokePoint> points;
  final List<StrokePoint> predicted;
  LiveStroke(this.style, this.points, this.predicted);
}
