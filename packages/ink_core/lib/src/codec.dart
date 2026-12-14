import 'dart:convert';
import 'dart:typed_data';
import 'stroke.dart';

/// Compact binary writer (LEB128 varints + zig-zag).
class ByteWriter {
  final BytesBuilder _b = BytesBuilder(copy: false);
  void u8(int v) => _b.addByte(v & 0xFF);
  void varU(int v) {
    if (v < 0) throw ArgumentError('varU negative: $v');
    while (v >= 0x80) {
      _b.addByte((v & 0x7F) | 0x80);
      v >>= 7;
    }
    _b.addByte(v);
  }

  void varS(int v) => varU(v >= 0 ? v << 1 : ((-v) << 1) - 1);
  void f32(double v) {
    final d = ByteData(4)..setFloat32(0, v, Endian.little);
    _b.add(d.buffer.asUint8List());
  }

  void str(String s) {
    final bytes = utf8.encode(s);
    varU(bytes.length);
    _b.add(bytes);
  }

  Uint8List toBytes() => _b.toBytes();
}

class ByteReader {
  final Uint8List _d;
  int _p = 0;
  ByteReader(this._d);
  bool get atEnd => _p >= _d.length;
  int get remaining => _d.length - _p;
  int u8() {
    if (_p >= _d.length) throw const FormatException('unexpected end');
    return _d[_p++];
  }

  int varU() {
    var shift = 0, r = 0;
    while (true) {
      final b = u8();
      r |= (b & 0x7F) << shift;
      if (b & 0x80 == 0) return r;
      shift += 7;
      if (shift > 56) throw const FormatException('varint too long');
    }
  }

  int varS() {
    final u = varU();
    return (u & 1) == 0 ? u >> 1 : -((u + 1) >> 1);
  }

  double f32() {
    if (_p + 4 > _d.length) throw const FormatException('unexpected end');
    final v = ByteData.sublistView(_d, _p, _p + 4).getFloat32(0, Endian.little);
    _p += 4;
    return v;
  }

  String str() {
    final n = varU();
    if (_p + n > _d.length) throw const FormatException('unexpected end');
    final s = utf8.decode(_d.sublist(_p, _p + n));
    _p += n;
    return s;
  }
}

/// Quantised, delta-coded stroke encoding. Positions keep 1/64 unit
/// precision; pressure 8-bit; tilt/azimuth 1/256 rad steps (0..pi, -pi..pi).
const double kPosScale = 64.0;

void writeStroke(ByteWriter w, Stroke s) {
  w.varU(s.id.lamport);
  w.str(s.id.replica);
  w.varU(s.layer);
  final st = s.style;
  w.u8(st.tool.index);
  w.u8(st.pen.index);
  w.varU(st.colorArgb);
  w.f32(st.widthMm);
  w.u8((st.pressureEnabled ? 1 : 0) | (st.tiltEnabled ? 2 : 0));
  w.u8((st.smoothing.clamp(0.0, 1.0) * 255).round());
  w.varU(s.startedAtMs);
  w.varU(s.points.length);
  var px = 0, py = 0, pt = 0;
  for (final p in s.points) {
    final qx = (p.x * kPosScale).round(), qy = (p.y * kPosScale).round();
    w.varS(qx - px);
    w.varS(qy - py);
    w.varU(p.t - pt < 0 ? 0 : p.t - pt);
    w.u8((p.pressure.clamp(0.0, 1.0) * 255).round());
    w.u8((p.tilt.clamp(0.0, 1.5707963) / 1.5707963 * 255).round());
    w.u8(((p.azimuth + 3.14159265) / 6.2831853 * 255).clamp(0, 255).round());
    px = qx;
    py = qy;
    pt = p.t < pt ? pt : p.t;
  }
}

Stroke readStroke(ByteReader r) {
  final lamport = r.varU();
  final replica = r.str();
  final layer = r.varU();
  final tool = ToolKind.values[r.u8()];
  final pen = PenType.values[r.u8()];
  final color = r.varU();
  final width = r.f32();
  final flags = r.u8();
  final smooth = r.u8() / 255.0;
  final started = r.varU();
  final n = r.varU();
  final pts = <StrokePoint>[];
  var px = 0, py = 0, pt = 0;
  for (var i = 0; i < n; i++) {
    px += r.varS();
    py += r.varS();
    pt += r.varU();
    final pr = r.u8() / 255.0;
    final tilt = r.u8() / 255.0 * 1.5707963;
    final az = r.u8() / 255.0 * 6.2831853 - 3.14159265;
    pts.add(StrokePoint(px / kPosScale, py / kPosScale,
        pressure: pr, tilt: tilt, azimuth: az, t: pt));
  }
  return Stroke(
      StrokeId(lamport, replica),
      layer,
      StrokeStyle(
          tool: tool,
          pen: pen,
          colorArgb: color,
          widthMm: width,
          pressureEnabled: flags & 1 != 0,
          tiltEnabled: flags & 2 != 0,
          smoothing: smooth),
      pts,
      startedAtMs: started);
}
