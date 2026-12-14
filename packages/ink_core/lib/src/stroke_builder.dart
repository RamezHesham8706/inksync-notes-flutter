import 'dart:math' as math;
import 'geometry.dart';
import 'one_euro_filter.dart';
import 'spline.dart';
import 'stroke.dart';

/// Incremental live-stroke pipeline: raw (incl. historical) samples ->
/// One-Euro filtering -> short-horizon prediction for front-buffer ink.
class StrokeBuilder {
  final StrokeStyle style;
  final OneEuroFilter2D _f;
  final List<StrokePoint> _raw = [];
  final List<StrokePoint> _filtered = [];
  double _pressure = 0;
  StrokeBuilder(this.style)
      : _f = OneEuroFilter2D.fromSmoothing(style.smoothing);

  List<StrokePoint> get filtered => List.unmodifiable(_filtered);
  int get rawCount => _raw.length;

  /// Feed one sample. Samples with non-increasing time are nudged by 1ms so
  /// filters never see dt <= 0.
  StrokePoint add(StrokePoint p) {
    final t = _raw.isEmpty ? p.t : math.max(p.t, _raw.last.t + 1);
    _raw.add(p.copyWith(t: t));
    final (fx, fy) = _f.filter(p.x, p.y, t);
    // Light pressure smoothing (EMA) removes sensor steps.
    _pressure = _filtered.isEmpty ? p.pressure : _pressure + 0.45 * (p.pressure - _pressure);
    final out = StrokePoint(fx, fy,
        pressure: _pressure, tilt: p.tilt, azimuth: p.azimuth, t: t);
    _filtered.add(out);
    return out;
  }

  /// Adds the batched historical samples then the current one, in order.
  void addBatch(List<StrokePoint> samples) {
    for (final s in samples) {
      add(s);
    }
  }

  /// Extrapolates [count] points [stepMs] apart from the latest velocity
  /// (damped). Predicted points are for display only and never stored.
  List<StrokePoint> predict({int count = 2, int stepMs = 8}) {
    if (_filtered.length < 3) return const [];
    final a = _filtered[_filtered.length - 3];
    final b = _filtered[_filtered.length - 2];
    final c = _filtered.last;
    // Weighted velocity over last two intervals.
    Vec2 vel(StrokePoint p, StrokePoint q) {
      final dt = math.max(q.t - p.t, 1).toDouble();
      return Vec2((q.x - p.x) / dt, (q.y - p.y) / dt);
    }

    final v = vel(b, c) * 0.7 + vel(a, b) * 0.3;
    final out = <StrokePoint>[];
    var cur = c.pos;
    var damp = 1.0;
    for (var i = 1; i <= count; i++) {
      damp *= 0.8;
      cur = cur + v * (stepMs * damp);
      out.add(StrokePoint(cur.x, cur.y,
          pressure: c.pressure, tilt: c.tilt, azimuth: c.azimuth, t: c.t + stepMs * i));
    }
    return out;
  }

  /// Finalises: removes micro-jitter, then spline-resamples.
  Stroke finish(StrokeId id, int layer, {int startedAtMs = 0, double step = 0.25}) {
    final pts = _filtered.isEmpty ? <StrokePoint>[] : decimate(_filtered, step * 0.5);
    return Stroke(id, layer, style, catmullRom(pts, step: step),
        startedAtMs: startedAtMs);
  }
}
