import 'dart:math' as math;
import 'geometry.dart';
import 'stroke.dart';

/// Document units are logical pixels at 100% zoom; 1 mm is about 6 units.
const double kMmToDoc = 6.0;

/// Result of stroke tessellation: a single closed outline polygon (for fill)
/// plus per-point widths. Outline is left side forward, round cap at the end,
/// right side back, round cap at the start.
class StrokeOutline {
  final List<Vec2> polygon;
  final List<double> widths;
  const StrokeOutline(this.polygon, this.widths);
}

/// Width in mm for a point under the style's pen model.
double widthAt(StrokeStyle s, StrokePoint p, {double velocity = 0}) {
  final w0 = s.widthMm;
  final pr = s.pressureEnabled ? p.pressure.clamp(0.0, 1.0) : 0.5;
  switch (s.pen) {
    case PenType.ballpoint:
      return w0;
    case PenType.fountain:
      final v = 1.0 / (1.0 + velocity * 0.0008); // faster -> thinner
      return w0 * (0.4 + 1.2 * pr) * (0.75 + 0.25 * v);
    case PenType.calligraphy:
      return w0 * (0.6 + 0.8 * pr);
    case PenType.brush:
      return w0 * (0.2 + 1.8 * math.pow(pr, 1.3).toDouble());
    case PenType.pencil:
      final tilt = s.tiltEnabled ? (p.tilt / (math.pi / 2)).clamp(0.0, 1.0) : 0.0;
      return w0 * (0.6 + 0.8 * pr) * (1.0 + 2.0 * tilt);
  }
}

/// Builds the outline for already smoothed/resampled points.
/// [mmToDoc] converts millimetres to document units.
StrokeOutline buildOutline(List<StrokePoint> pts, StrokeStyle style,
    {double mmToDoc = 1.0, int capSegments = 8}) {
  if (pts.isEmpty) return const StrokeOutline([], []);
  final widths = <double>[];
  for (var i = 0; i < pts.length; i++) {
    double v = 0;
    if (i > 0) {
      final dt = math.max(pts[i].t - pts[i - 1].t, 1);
      v = pts[i].pos.distanceTo(pts[i - 1].pos) / dt * 1000.0;
    }
    widths.add(widthAt(style, pts[i], velocity: v) * mmToDoc);
  }
  // Smooth widths to avoid jitter.
  for (var pass = 0; pass < 2; pass++) {
    for (var i = 1; i < widths.length - 1; i++) {
      widths[i] = (widths[i - 1] + 2 * widths[i] + widths[i + 1]) / 4;
    }
  }
  if (pts.length == 1) {
    final r = widths[0] / 2;
    final poly = <Vec2>[];
    final n = capSegments * 2;
    for (var i = 0; i < n; i++) {
      final a = 2 * math.pi * i / n;
      poly.add(Vec2(pts[0].x + r * math.cos(a), pts[0].y + r * math.sin(a)));
    }
    return StrokeOutline(poly, widths);
  }
  final left = <Vec2>[];
  final right = <Vec2>[];
  final nibAngle = math.pi / 4;
  final nib = Vec2(math.cos(nibAngle), math.sin(nibAngle));
  for (var i = 0; i < pts.length; i++) {
    final a = pts[math.max(i - 1, 0)].pos;
    final b = pts[math.min(i + 1, pts.length - 1)].pos;
    var tan = (b - a).normalized();
    if (tan == Vec2.zero) tan = const Vec2(1, 0);
    final nrm = tan.perp;
    var half = widths[i] / 2;
    var off = nrm * half;
    if (style.pen == PenType.calligraphy) {
      // Flat ribbon nib: width depends on angle between stroke and nib.
      final k = (0.15 + 0.85 * nrm.dot(nib).abs());
      half = widths[i] / 2 * k + widths[i] * 0.05;
      off = nrm * half;
    }
    left.add(pts[i].pos + off);
    right.add(pts[i].pos - off);
  }
  final poly = <Vec2>[...left];
  // Half-circle cap sweeping clockwise (decreasing angle) from [from] around
  // [center]; passes through the outward direction of the stroke end.
  void cap(Vec2 center, Vec2 from, double r) {
    final a0 = math.atan2(from.y - center.y, from.x - center.x);
    for (var i = 1; i < capSegments; i++) {
      final a = a0 - math.pi * i / capSegments;
      poly.add(Vec2(center.x + r * math.cos(a), center.y + r * math.sin(a)));
    }
  }

  cap(pts.last.pos, left.last, (left.last - right.last).length / 2);
  poly.addAll(right.reversed);
  cap(pts.first.pos, right.first, (left.first - right.first).length / 2);
  return StrokeOutline(poly, widths);
}
