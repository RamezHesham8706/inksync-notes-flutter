import 'dart:math' as math;
import 'crdt.dart';
import 'geometry.dart';
import 'stroke.dart';
import 'stroke_mesh.dart';

/// Maps between handwriting and a recording. Both use the wall clock:
/// a stroke began at `stroke.startedAtMs`, and each point is `t` ms later.
class AudioTimeline {
  final Recording rec;
  const AudioTimeline(this.rec);

  int get endMs => rec.startedAtMs + rec.durationMs;

  /// Wall-clock time a stroke began / finished.
  static int strokeStart(Stroke s) => s.startedAtMs;
  static int strokeEnd(Stroke s) => s.startedAtMs + (s.points.isEmpty ? 0 : s.points.last.t);

  /// Does this stroke fall inside the recording?
  bool covers(Stroke s) => s.startedAtMs > 0 && strokeEnd(s) >= rec.startedAtMs && strokeStart(s) <= endMs;

  /// Audio position (ms) to seek to when a stroke is tapped: the moment it
  /// started, clamped into the recording. Null if the stroke was not recorded.
  int? seekFor(Stroke s) => covers(s) ? (strokeStart(s) - rec.startedAtMs).clamp(0, rec.durationMs) : null;

  /// Like [seekFor] but for the exact tapped point of the stroke, so tapping
  /// the end of a long word jumps to when that part was written.
  int? seekForPoint(Stroke s, Vec2 tap) {
    if (!covers(s) || s.points.isEmpty) return null;
    var best = s.points.first, bestD = double.infinity;
    for (final p in s.points) {
      final d = p.pos.distanceTo(tap);
      if (d < bestD) {
        bestD = d;
        best = p;
      }
    }
    return (strokeStart(s) + best.t - rec.startedAtMs).clamp(0, rec.durationMs);
  }

  /// Wall-clock instant for an audio position (to drive replay).
  int wallAt(int audioMs) => rec.startedAtMs + audioMs;

  /// Replay state of a stroke at audio position [audioMs].
  StrokeReplay replayState(Stroke s, int audioMs) {
    if (!covers(s)) return StrokeReplay.unrelated;
    final now = wallAt(audioMs);
    if (strokeEnd(s) <= now) return StrokeReplay.written;
    if (strokeStart(s) <= now) return StrokeReplay.writing;
    return StrokeReplay.upcoming;
  }

  /// Fraction (0..1) of a stroke's points already written at [audioMs].
  double progress(Stroke s, int audioMs) {
    if (s.points.isEmpty) return 1;
    final now = wallAt(audioMs) - strokeStart(s);
    if (now <= 0) return 0;
    var n = 0;
    for (final p in s.points) {
      if (p.t <= now) n++;
    }
    return n / s.points.length;
  }
}

enum StrokeReplay { unrelated, written, writing, upcoming }

/// Topmost stroke whose body is within [radius] of [p] (later strokes win).
Stroke? strokeAtPoint(List<Stroke> strokes, Vec2 p, double radius) {
  Stroke? hit;
  var bestD = double.infinity;
  for (final s in strokes.reversed) {
    final w = s.style.widthMm * kMmToDoc / 2;
    final pts = s.points;
    double d = double.infinity;
    if (pts.length == 1) {
      d = pts.first.pos.distanceTo(p);
    } else {
      for (var i = 1; i < pts.length; i++) {
        d = math.min(d, distPointSegment(p, pts[i - 1].pos, pts[i].pos));
      }
    }
    d -= w;
    if (d <= radius && d < bestD) {
      bestD = d;
      hit = s;
    }
  }
  return hit;
}
