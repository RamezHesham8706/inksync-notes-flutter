import 'dart:math' as math;

class Vec2 {
  final double x, y;
  const Vec2(this.x, this.y);
  static const zero = Vec2(0, 0);
  Vec2 operator +(Vec2 o) => Vec2(x + o.x, y + o.y);
  Vec2 operator -(Vec2 o) => Vec2(x - o.x, y - o.y);
  Vec2 operator *(double s) => Vec2(x * s, y * s);
  double get length => math.sqrt(x * x + y * y);
  double dot(Vec2 o) => x * o.x + y * o.y;
  double distanceTo(Vec2 o) => (this - o).length;
  Vec2 normalized() {
    final l = length;
    return l < 1e-12 ? Vec2.zero : Vec2(x / l, y / l);
  }

  /// Rotated +90 degrees (left normal).
  Vec2 get perp => Vec2(-y, x);
  static Vec2 lerp(Vec2 a, Vec2 b, double t) =>
      Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t);
  @override
  bool operator ==(Object o) => o is Vec2 && o.x == x && o.y == y;
  @override
  int get hashCode => Object.hash(x, y);
  @override
  String toString() => 'Vec2($x, $y)';
}

class Rect2 {
  final double left, top, right, bottom;
  const Rect2(this.left, this.top, this.right, this.bottom);
  static const empty = Rect2(double.infinity, double.infinity,
      double.negativeInfinity, double.negativeInfinity);
  bool get isEmpty => left > right || top > bottom;
  double get width => right - left;
  double get height => bottom - top;
  double get area => isEmpty ? 0 : width * height;
  Rect2 expandToInclude(Vec2 p) => Rect2(math.min(left, p.x), math.min(top, p.y),
      math.max(right, p.x), math.max(bottom, p.y));
  Rect2 union(Rect2 o) => Rect2(math.min(left, o.left), math.min(top, o.top),
      math.max(right, o.right), math.max(bottom, o.bottom));
  Rect2 inflate(double d) => Rect2(left - d, top - d, right + d, bottom + d);
  bool intersects(Rect2 o) =>
      left <= o.right && right >= o.left && top <= o.bottom && bottom >= o.top;
  bool contains(Vec2 p) =>
      p.x >= left && p.x <= right && p.y >= top && p.y <= bottom;
  bool containsRect(Rect2 o) =>
      o.left >= left && o.right <= right && o.top >= top && o.bottom <= bottom;
  double enlargementFor(Rect2 o) => union(o).area - area;
  @override
  bool operator ==(Object o) =>
      o is Rect2 &&
      o.left == left &&
      o.top == top &&
      o.right == right &&
      o.bottom == bottom;
  @override
  int get hashCode => Object.hash(left, top, right, bottom);
  @override
  String toString() => 'Rect2($left, $top, $right, $bottom)';
}

/// Distance from point p to segment ab.
double distPointSegment(Vec2 p, Vec2 a, Vec2 b) {
  final ab = b - a;
  final l2 = ab.dot(ab);
  if (l2 < 1e-18) return p.distanceTo(a);
  final t = ((p - a).dot(ab) / l2).clamp(0.0, 1.0);
  return p.distanceTo(a + ab * t);
}

/// Even-odd point-in-polygon ray casting.
bool pointInPolygon(Vec2 p, List<Vec2> poly) {
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.y > p.y) != (b.y > p.y) &&
        p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x) {
      inside = !inside;
    }
  }
  return inside;
}
