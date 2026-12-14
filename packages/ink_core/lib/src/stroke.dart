import 'geometry.dart';

enum ToolKind { pen, highlighter, eraser }

enum PenType { fountain, ballpoint, calligraphy, brush, pencil }

class StrokePoint {
  final double x, y;

  /// Normalized pressure 0..1.
  final double pressure;

  /// Tilt in radians from vertical (0 = perpendicular), and azimuth.
  final double tilt, azimuth;

  /// Milliseconds since stroke start (monotonic).
  final int t;
  const StrokePoint(this.x, this.y,
      {this.pressure = 0.5, this.tilt = 0, this.azimuth = 0, this.t = 0});
  Vec2 get pos => Vec2(x, y);
  StrokePoint copyWith({double? x, double? y, double? pressure, int? t}) =>
      StrokePoint(x ?? this.x, y ?? this.y,
          pressure: pressure ?? this.pressure,
          tilt: tilt,
          azimuth: azimuth,
          t: t ?? this.t);
}

class StrokeStyle {
  final ToolKind tool;
  final PenType pen;
  final int colorArgb;

  /// Base width in millimetres.
  final double widthMm;
  final bool pressureEnabled, tiltEnabled;

  /// 0..1 smoothing amount.
  final double smoothing;
  const StrokeStyle({
    this.tool = ToolKind.pen,
    this.pen = PenType.fountain,
    this.colorArgb = 0xFF000000,
    this.widthMm = 0.5,
    this.pressureEnabled = true,
    this.tiltEnabled = true,
    this.smoothing = 0.85,
  });
  @override
  bool operator ==(Object o) =>
      o is StrokeStyle &&
      o.tool == tool &&
      o.pen == pen &&
      o.colorArgb == colorArgb &&
      o.widthMm == widthMm &&
      o.pressureEnabled == pressureEnabled &&
      o.tiltEnabled == tiltEnabled &&
      o.smoothing == smoothing;
  @override
  int get hashCode => Object.hash(tool, pen, colorArgb, widthMm,
      pressureEnabled, tiltEnabled, smoothing);
}

/// Globally unique, totally ordered stroke identity (Lamport + replica).
class StrokeId implements Comparable<StrokeId> {
  final int lamport;
  final String replica;
  const StrokeId(this.lamport, this.replica);
  @override
  int compareTo(StrokeId o) {
    final c = lamport.compareTo(o.lamport);
    return c != 0 ? c : replica.compareTo(o.replica);
  }

  @override
  bool operator ==(Object o) =>
      o is StrokeId && o.lamport == lamport && o.replica == replica;
  @override
  int get hashCode => Object.hash(lamport, replica);
  @override
  String toString() => '$lamport@$replica';
}

class Stroke {
  final StrokeId id;
  final int layer;
  final StrokeStyle style;
  final List<StrokePoint> points;

  /// Wall-clock ms when drawing started (audio sync anchor).
  final int startedAtMs;
  const Stroke(this.id, this.layer, this.style, this.points,
      {this.startedAtMs = 0});

  Rect2 get bounds {
    var r = Rect2.empty;
    for (final p in points) {
      r = r.expandToInclude(p.pos);
    }
    return r.inflate(style.widthMm * 2);
  }
}
