import 'dart:math' as math;

/// One-Euro filter (Casiez et al. 2012): adaptive low-pass that removes
/// tremor at low speed while staying responsive at high speed.
class OneEuroFilter {
  final double minCutoff, beta, dCutoff;
  double? _x, _dx;
  int? _tMs;
  OneEuroFilter({this.minCutoff = 1.0, this.beta = 0.007, this.dCutoff = 1.0});

  /// Maps a 0..1 smoothing amount to filter parameters.
  factory OneEuroFilter.fromSmoothing(double s) {
    final k = s.clamp(0.0, 1.0);
    return OneEuroFilter(
        minCutoff: 6.0 - 5.5 * k, beta: 0.08 - 0.07 * k, dCutoff: 1.0);
  }

  static double _alpha(double cutoff, double dt) {
    final tau = 1.0 / (2 * math.pi * cutoff);
    return 1.0 / (1.0 + tau / dt);
  }

  void reset() {
    _x = null;
    _dx = null;
    _tMs = null;
  }

  double filter(double value, int tMs) {
    final px = _x;
    final pt = _tMs;
    if (px == null || pt == null) {
      _x = value;
      _dx = 0;
      _tMs = tMs;
      return value;
    }
    final dt = math.max((tMs - pt) / 1000.0, 1e-3);
    final rawDx = (value - px) / dt;
    final dx = _dx! + _alpha(dCutoff, dt) * (rawDx - _dx!);
    final cutoff = minCutoff + beta * dx.abs();
    final x = px + _alpha(cutoff, dt) * (value - px);
    _x = x;
    _dx = dx;
    _tMs = tMs;
    return x;
  }
}

/// One-Euro filter for 2D points. The cutoff is driven by the *speed* (vector
/// magnitude) and the same smoothing factor is applied to both axes. Filtering
/// axes independently (each with its own speed) bends curves into visible
/// kinks, because X and Y would be smoothed by different amounts.
class OneEuroFilter2D {
  final double minCutoff, beta, dCutoff;
  double? _x, _y;
  double _vx = 0, _vy = 0;
  int? _tMs;
  OneEuroFilter2D({this.minCutoff = 1.0, this.beta = 0.007, this.dCutoff = 1.0});

  factory OneEuroFilter2D.fromSmoothing(double s) {
    final k = s.clamp(0.0, 1.0);
    return OneEuroFilter2D(minCutoff: 6.0 - 5.5 * k, beta: 0.08 - 0.07 * k, dCutoff: 1.0);
  }

  static double _alpha(double cutoff, double dt) {
    final tau = 1.0 / (2 * math.pi * cutoff);
    return 1.0 / (1.0 + tau / dt);
  }

  (double, double) filter(double x, double y, int tMs) {
    final px = _x, py = _y, pt = _tMs;
    if (px == null || py == null || pt == null) {
      _x = x;
      _y = y;
      _tMs = tMs;
      return (x, y);
    }
    final dt = math.max((tMs - pt) / 1000.0, 1e-3);
    final ad = _alpha(dCutoff, dt);
    _vx += ad * ((x - px) / dt - _vx);
    _vy += ad * ((y - py) / dt - _vy);
    final speed = math.sqrt(_vx * _vx + _vy * _vy);
    final a = _alpha(minCutoff + beta * speed, dt);
    final nx = px + a * (x - px), ny = py + a * (y - py);
    _x = nx;
    _y = ny;
    _tMs = tMs;
    return (nx, ny);
  }
}
