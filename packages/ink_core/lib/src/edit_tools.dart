import 'dart:math' as math;
import 'geometry.dart';
import 'stroke.dart';

/// True if the eraser circle touches the stroke's centre-line (+half width).
bool strokeHitsCircle(Stroke s, Vec2 c, double radius) {
  final w = s.style.widthMm / 2;
  final pts = s.points;
  if (pts.isEmpty) return false;
  if (pts.length == 1) return pts.first.pos.distanceTo(c) <= radius + w;
  for (var i = 1; i < pts.length; i++) {
    if (distPointSegment(c, pts[i - 1].pos, pts[i].pos) <= radius + w) return true;
  }
  return false;
}

/// Precision eraser: returns the remaining pieces of [s] after cutting out
/// every point within [radius] of [c]. Pieces shorter than 2 points are
/// dropped. Segment interiors are tested so fast swipes cannot tunnel.
List<List<StrokePoint>> erasePrecision(Stroke s, Vec2 c, double radius) {
  final pieces = <List<StrokePoint>>[];
  var cur = <StrokePoint>[];
  void flush() {
    if (cur.length >= 2) pieces.add(cur);
    cur = <StrokePoint>[];
  }

  final pts = s.points;
  for (var i = 0; i < pts.length; i++) {
    final p = pts[i];
    final hitPoint = p.pos.distanceTo(c) <= radius;
    if (hitPoint) {
      flush();
      continue;
    }
    if (i > 0 && cur.isNotEmpty &&
        distPointSegment(c, pts[i - 1].pos, p.pos) <= radius) {
      flush(); // segment crosses eraser between two kept points
    }
    cur.add(p);
  }
  flush();
  return pieces;
}

/// Lasso: strokes with at least [fraction] of their points inside [polygon].
List<Stroke> lassoSelect(List<Stroke> strokes, List<Vec2> polygon,
    {double fraction = 0.6}) {
  if (polygon.length < 3) return const [];
  final out = <Stroke>[];
  for (final s in strokes) {
    if (s.points.isEmpty) continue;
    var inside = 0;
    for (final p in s.points) {
      if (pointInPolygon(p.pos, polygon)) inside++;
    }
    if (inside / s.points.length >= fraction) out.add(s);
  }
  return out;
}

/// 2D affine transform [a c tx; b d ty] for lasso move/scale/rotate.
class Affine2 {
  final double a, b, c, d, tx, ty;
  const Affine2(this.a, this.b, this.c, this.d, this.tx, this.ty);
  static const identity = Affine2(1, 0, 0, 1, 0, 0);
  factory Affine2.translate(double x, double y) => Affine2(1, 0, 0, 1, x, y);
  factory Affine2.scaleAbout(Vec2 o, double sx, double sy) =>
      Affine2(sx, 0, 0, sy, o.x - sx * o.x, o.y - sy * o.y);
  factory Affine2.rotateAbout(Vec2 o, double rad) {
    final cs = math.cos(rad), sn = math.sin(rad);
    return Affine2(cs, sn, -sn, cs, o.x - cs * o.x + sn * o.y, o.y - sn * o.x - cs * o.y);
  }
  Vec2 apply(Vec2 p) => Vec2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty);

  /// Uniform-scale factor (sqrt|det|), used to scale stroke width.
  double get scaleFactor => math.sqrt((a * d - b * c).abs());
}

/// Returns a copy of [s] under [m] with a new id; width scales with the
/// transform so a resized stroke keeps its look.
Stroke transformStroke(Stroke s, Affine2 m, StrokeId newId) {
  final st = s.style;
  return Stroke(
      newId,
      s.layer,
      StrokeStyle(
          tool: st.tool,
          pen: st.pen,
          colorArgb: st.colorArgb,
          widthMm: st.widthMm * m.scaleFactor,
          pressureEnabled: st.pressureEnabled,
          tiltEnabled: st.tiltEnabled,
          smoothing: st.smoothing),
      [
        for (final p in s.points)
          () {
            final q = m.apply(p.pos);
            return StrokePoint(q.x, q.y,
                pressure: p.pressure, tilt: p.tilt, azimuth: p.azimuth, t: p.t);
          }()
      ],
      startedAtMs: s.startedAtMs);
}
