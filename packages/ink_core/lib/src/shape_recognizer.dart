import 'dart:math' as math;
import 'geometry.dart';

enum ShapeKind { line, ellipse, triangle, rectangle, polygon, none }

class ShapeResult {
  final ShapeKind kind;
  final List<Vec2> points; // polyline (closed shapes repeat first point)
  const ShapeResult(this.kind, this.points);
  static const none = ShapeResult(ShapeKind.none, []);
}

List<Vec2> douglasPeucker(List<Vec2> pts, double eps) {
  if (pts.length < 3) return List.of(pts);
  var idx = 0;
  var dmax = 0.0;
  for (var i = 1; i < pts.length - 1; i++) {
    final d = distPointSegment(pts[i], pts.first, pts.last);
    if (d > dmax) {
      dmax = d;
      idx = i;
    }
  }
  if (dmax <= eps) return [pts.first, pts.last];
  final l = douglasPeucker(pts.sublist(0, idx + 1), eps);
  final r = douglasPeucker(pts.sublist(idx), eps);
  return [...l.sublist(0, l.length - 1), ...r];
}

double _pathLength(List<Vec2> p) {
  var l = 0.0;
  for (var i = 1; i < p.length; i++) {
    l += p[i].distanceTo(p[i - 1]);
  }
  return l;
}

/// Snaps an angle (radians) to the nearest multiple of 15 degrees.
double snapAngle15(double a) {
  const q = math.pi / 12;
  return (a / q).round() * q;
}

ShapeResult recognizeShape(List<Vec2> input) {
  if (input.length < 8) return ShapeResult.none;
  var bb = Rect2.empty;
  for (final p in input) {
    bb = bb.expandToInclude(p);
  }
  final diag = math.sqrt(bb.width * bb.width + bb.height * bb.height);
  if (diag < 1e-6) return ShapeResult.none;
  final len = _pathLength(input);
  final closed = input.first.distanceTo(input.last) < 0.18 * len;

  if (!closed) {
    final chord = input.first.distanceTo(input.last);
    var dev = 0.0;
    for (final p in input) {
      dev = math.max(dev, distPointSegment(p, input.first, input.last));
    }
    if (chord / len > 0.9 && dev < 0.05 * chord) {
      final a = input.first, b = input.last;
      final ang = snapAngle15(math.atan2(b.y - a.y, b.x - a.x));
      final l = a.distanceTo(b);
      return ShapeResult(ShapeKind.line,
          [a, Vec2(a.x + l * math.cos(ang), a.y + l * math.sin(ang))]);
    }
    return ShapeResult.none;
  }

  final ring = [...input, input.first];
  final simp = douglasPeucker(ring, 0.06 * diag);
  final corners = simp.length - 1;

  // Ellipse test first for smooth closed curves with many corners.
  final cx = bb.left + bb.width / 2, cy = bb.top + bb.height / 2;
  final a = bb.width / 2, b = bb.height / 2;
  if (a > 1e-6 && b > 1e-6) {
    var err = 0.0;
    for (final p in input) {
      final u = (p.x - cx) / a, v = (p.y - cy) / b;
      err += math.pow(math.sqrt(u * u + v * v) - 1.0, 2).toDouble();
    }
    final rms = math.sqrt(err / input.length);
    if (corners >= 5 && rms < 0.12) {
      const n = 48;
      return ShapeResult(ShapeKind.ellipse, [
        for (var i = 0; i <= n; i++)
          Vec2(cx + a * math.cos(2 * math.pi * i / n),
              cy + b * math.sin(2 * math.pi * i / n))
      ]);
    }
  }
  if (corners == 3) {
    return ShapeResult(ShapeKind.triangle, simp);
  }
  if (corners == 4) {
    // Rectangle if the polygon is roughly right-angled.
    var rightish = true;
    for (var i = 0; i < 4; i++) {
      final p0 = simp[i], p1 = simp[(i + 1) % 4], p2 = simp[(i + 2) % 4];
      final v1 = (p0 - p1).normalized(), v2 = (p2 - p1).normalized();
      if (v1.dot(v2).abs() > 0.35) rightish = false;
    }
    if (rightish) {
      // Axis-aligned unless clearly rotated; snap rotation to 15 degrees.
      final e = simp[1] - simp[0];
      final ang = snapAngle15(math.atan2(e.y, e.x));
      final c = Vec2((simp[0].x + simp[2].x) / 2, (simp[0].y + simp[2].y) / 2);
      final w = ((simp[1] - simp[0]).length + (simp[3] - simp[2]).length) / 2;
      final h = ((simp[2] - simp[1]).length + (simp[0] - simp[3]).length) / 2;
      final ux = Vec2(math.cos(ang), math.sin(ang)), uy = ux.perp;
      final pts = [
        c - ux * (w / 2) - uy * (h / 2),
        c + ux * (w / 2) - uy * (h / 2),
        c + ux * (w / 2) + uy * (h / 2),
        c - ux * (w / 2) + uy * (h / 2),
      ];
      return ShapeResult(ShapeKind.rectangle, [...pts, pts.first]);
    }
    return ShapeResult(ShapeKind.polygon, simp);
  }
  if (corners >= 5 && corners <= 8) return ShapeResult(ShapeKind.polygon, simp);
  return ShapeResult.none;
}
