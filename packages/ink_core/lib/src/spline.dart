import 'dart:math' as math;
import 'geometry.dart';
import 'stroke.dart';

/// Removes points closer than [minDist] to the previous kept point
/// (always keeps first and last).
List<StrokePoint> decimate(List<StrokePoint> pts, double minDist) {
  if (pts.length <= 2) return List.of(pts);
  final out = <StrokePoint>[pts.first];
  for (var i = 1; i < pts.length - 1; i++) {
    if (pts[i].pos.distanceTo(out.last.pos) >= minDist) out.add(pts[i]);
  }
  out.add(pts.last);
  return out;
}

/// Centripetal Catmull-Rom (alpha = 0.5) resampling. No cusps/self-loops on
/// uneven point spacing. Pressure/tilt/time are interpolated linearly in the
/// segment parameter. [step] is the target output spacing in document units.
List<StrokePoint> catmullRom(List<StrokePoint> pts, {double step = 0.25}) {
  final n = pts.length;
  if (n < 3) return List.of(pts);
  final out = <StrokePoint>[pts.first];
  for (var i = 0; i < n - 1; i++) {
    final p0 = pts[math.max(i - 1, 0)];
    final p1 = pts[i];
    final p2 = pts[i + 1];
    final p3 = pts[math.min(i + 2, n - 1)];
    final segLen = p1.pos.distanceTo(p2.pos);
    if (segLen < 1e-9) continue;
    final m = math.max(1, (segLen / step).ceil());
    // Knot spacing for centripetal parameterisation.
    double knot(Vec2 a, Vec2 b) => math.sqrt(math.max(a.distanceTo(b), 1e-9));
    final t0 = 0.0;
    final t1 = t0 + knot(p0.pos, p1.pos);
    final t2 = t1 + knot(p1.pos, p2.pos);
    final t3 = t2 + knot(p2.pos, p3.pos);
    for (var k = 1; k <= m; k++) {
      final u = k / m;
      final t = t1 + (t2 - t1) * u;
      Vec2 lerpT(Vec2 a, Vec2 b, double ta, double tb) =>
          tb - ta < 1e-12 ? a : Vec2.lerp(a, b, (t - ta) / (tb - ta));
      final a1 = lerpT(p0.pos, p1.pos, t0, t1);
      final a2 = lerpT(p1.pos, p2.pos, t1, t2);
      final a3 = lerpT(p2.pos, p3.pos, t2, t3);
      final b1 = lerpT(a1, a2, t0, t2);
      final b2 = lerpT(a2, a3, t1, t3);
      final c = lerpT(b1, b2, t1, t2);
      double mix(double a, double b) => a + (b - a) * u;
      out.add(StrokePoint(c.x, c.y,
          pressure: mix(p1.pressure, p2.pressure),
          tilt: mix(p1.tilt, p2.tilt),
          azimuth: mix(p1.azimuth, p2.azimuth),
          t: (p1.t + (p2.t - p1.t) * u).round()));
    }
  }
  return out;
}
