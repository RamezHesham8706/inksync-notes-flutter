import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:ink_core/ink_core.dart';
import 'harness.dart';

List<StrokePoint> line(int n, {double dx = 1, double noise = 0, int seed = 1}) {
  final r = math.Random(seed);
  return [
    for (var i = 0; i < n; i++)
      StrokePoint(i * dx, (r.nextDouble() - 0.5) * noise,
          pressure: 0.5, t: i * 8)
  ];
}

Stroke mk(InkDocument d, List<StrokePoint> pts, {int layer = 1}) =>
    Stroke(d.nextStrokeId(), layer, const StrokeStyle(), pts);

void main() {
  print('geometry');
  test('pointInPolygon square', () {
    final sq = [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)];
    expect(pointInPolygon(Vec2(5, 5), sq));
    expect(!pointInPolygon(Vec2(15, 5), sq));
  });
  test('distPointSegment', () {
    near(distPointSegment(Vec2(5, 3), Vec2(0, 0), Vec2(10, 0)), 3, 1e-9);
    near(distPointSegment(Vec2(-4, 3), Vec2(0, 0), Vec2(10, 0)), 5, 1e-9);
  });

  print('one-euro filter');
  test('reduces jitter variance', () {
    final raw = line(200, noise: 2.0);
    final f = OneEuroFilter.fromSmoothing(0.85);
    double varOf(List<double> v) {
      final m = v.reduce((a, b) => a + b) / v.length;
      return v.map((x) => (x - m) * (x - m)).reduce((a, b) => a + b) / v.length;
    }
    final ys = [for (final p in raw) f.filter(p.y, p.t)];
    expect(varOf(ys.sublist(20)) < varOf(raw.map((p) => p.y).toList().sublist(20)) * 0.3,
        'jitter not reduced enough');
  });
  test('tracks fast motion with small lag', () {
    final f = OneEuroFilter.fromSmoothing(0.85);
    double last = 0;
    for (var i = 0; i < 100; i++) {
      last = f.filter(i * 10.0, i * 8);
    }
    expect((990 - last).abs() < 60, 'lag too large: ${990 - last}');
  });
  test('identity when smoothing 0 is responsive', () {
    final f = OneEuroFilter.fromSmoothing(0);
    var last = 0.0;
    for (var i = 0; i < 50; i++) {
      last = f.filter(i * 1.0, i * 8);
    }
    expect((49 - last).abs() < 3);
  });

  print('spline');
  test('catmullRom passes through control points', () {
    final pts = [
      StrokePoint(0, 0, t: 0), StrokePoint(10, 5, t: 10),
      StrokePoint(20, 0, t: 20), StrokePoint(30, 8, t: 30)
    ];
    final out = catmullRom(pts, step: 0.5);
    for (final c in pts) {
      expect(out.any((o) => (o.x - c.x).abs() < 1e-6 && (o.y - c.y).abs() < 1e-6),
          'missing control $c');
    }
  });
  test('catmullRom spacing bounded and no NaN', () {
    final pts = [for (var i = 0; i < 30; i++) StrokePoint(i * 3.0, math.sin(i / 3) * 10, t: i * 8)];
    final out = catmullRom(pts, step: 0.5);
    for (var i = 1; i < out.length; i++) {
      expect(!out[i].x.isNaN && !out[i].y.isNaN);
      expect(out[i].pos.distanceTo(out[i - 1].pos) < 1.2, 'gap too large');
    }
  });
  test('catmullRom handles duplicate points', () {
    final pts = [StrokePoint(0, 0), StrokePoint(0, 0), StrokePoint(5, 5), StrokePoint(5, 5), StrokePoint(9, 1)];
    final out = catmullRom(pts);
    expect(out.every((p) => p.x.isFinite && p.y.isFinite));
  });

  print('outline');
  test('outline closed, finite, wider with pressure', () {
    StrokeStyle s = const StrokeStyle(pen: PenType.fountain, widthMm: 1);
    List<StrokePoint> mkp(double pr) => [
          for (var i = 0; i < 40; i++) StrokePoint(i * 1.0, 0, pressure: pr, t: i * 8)
        ];
    final lo = buildOutline(mkp(0.1), s), hi = buildOutline(mkp(1.0), s);
    expect(lo.polygon.every((p) => p.x.isFinite && p.y.isFinite));
    double h(StrokeOutline o) {
      var r = Rect2.empty;
      for (final p in o.polygon) {
        r = r.expandToInclude(p);
      }
      return r.height;
    }
    expect(h(hi) > h(lo) * 2, 'pressure should widen: ${h(lo)} vs ${h(hi)}');
  });
  test('ballpoint constant width, caps round', () {
    final s = const StrokeStyle(pen: PenType.ballpoint, widthMm: 2);
    final pts = [for (var i = 0; i < 20; i++) StrokePoint(i * 1.0, 0, pressure: i / 20, t: i * 8)];
    final o = buildOutline(pts, s);
    var r = Rect2.empty;
    for (final p in o.polygon) {
      r = r.expandToInclude(p);
    }
    near(r.height, 2, 0.05);
    near(r.left, -1, 0.05);
    near(r.right, 20, 0.05);
  });
  test('single point yields dot', () {
    final o = buildOutline([StrokePoint(3, 3, pressure: 1, t: 0)], const StrokeStyle(widthMm: 2));
    expect(o.polygon.length >= 8);
  });
  test('pencil widens with tilt', () {
    const s = StrokeStyle(pen: PenType.pencil, widthMm: 1);
    expect(widthAt(s, const StrokePoint(0, 0, tilt: 1.2)) > widthAt(s, const StrokePoint(0, 0, tilt: 0)) * 2);
  });

  print('stroke builder');
  test('builder produces smooth stroke and prediction ahead', () {
    final b = StrokeBuilder(const StrokeStyle());
    for (final p in line(60, dx: 2, noise: 1.0)) {
      b.add(p);
    }
    final pred = b.predict();
    expect(pred.length == 2 && pred.first.x > b.filtered.last.x);
    final s = b.finish(StrokeId(1, 'a'), 1);
    expect(s.points.length > 60);
  });
  test('builder tolerates equal timestamps', () {
    final b = StrokeBuilder(const StrokeStyle());
    for (var i = 0; i < 10; i++) {
      b.add(StrokePoint(i.toDouble(), 0, t: 5));
    }
    expect(b.filtered.every((p) => p.x.isFinite));
  });

  test('curves stay smooth: no kinks on a gentle sine (turning angle bounded)', () {
    double maxTurn(Stroke st) {
      var m = 0.0;
      final p = st.points;
      for (var i = 2; i < p.length; i++) {
        final a = p[i - 1].pos - p[i - 2].pos, b = p[i].pos - p[i - 1].pos;
        if (a.length < 1e-9 || b.length < 1e-9) continue;
        final c = (a.dot(b) / (a.length * b.length)).clamp(-1.0, 1.0);
        m = math.max(m, math.acos(c));
      }
      return m;
    }
    for (final speedMs in [4, 8, 16]) {
      final b = StrokeBuilder(const StrokeStyle());
      for (var i = 0; i <= 200; i++) {
        b.add(StrokePoint(100 + 3.5 * i, 300 + 25 * math.sin(i / 200 * 3 * 6.283), pressure: 0.6, t: i * speedMs));
      }
      final s = b.finish(StrokeId(1, 'x'), 1);
      expect(maxTurn(s) < 0.015, 'kink at $speedMs ms/sample: ${maxTurn(s)} rad');
      // and it must still follow the input closely
      var worst = 0.0;
      for (final q in s.points) {
        final truth = 300 + 25 * math.sin((q.x - 100) / 3.5 / 200 * 3 * 6.283);
        worst = math.max(worst, (q.y - truth).abs());
      }
      expect(worst < 6.0, 'drifted ${worst}u at $speedMs ms/sample');
    }
  });

  print('rtree');
  test('matches brute force under random insert/remove', () {
    final r = math.Random(42);
    final tree = RTree<int>();
    final rects = <int, Rect2>{};
    for (var i = 0; i < 3000; i++) {
      final x = r.nextDouble() * 1000, y = r.nextDouble() * 1000;
      final rc = Rect2(x, y, x + r.nextDouble() * 20, y + r.nextDouble() * 20);
      rects[i] = rc;
      tree.insert(rc, i);
    }
    for (var i = 0; i < 3000; i += 3) {
      expect(tree.remove(rects[i]!, i));
      rects.remove(i);
    }
    expect(tree.size == rects.length, 'size ${tree.size} vs ${rects.length}');
    for (var q = 0; q < 200; q++) {
      final x = r.nextDouble() * 1000, y = r.nextDouble() * 1000;
      final qr = Rect2(x, y, x + 80, y + 80);
      final got = tree.search(qr).toSet();
      final want = {for (final e in rects.entries) if (e.value.intersects(qr)) e.key};
      expect(got.length == want.length && got.containsAll(want), 'query $q mismatch');
    }
    // remove everything
    for (final e in rects.entries.toList()) {
      expect(tree.remove(e.value, e.key));
    }
    expect(tree.size == 0 && tree.search(Rect2(-1e9, -1e9, 1e9, 1e9)).isEmpty);
  });
  test('remove of missing returns false', () {
    final t = RTree<int>()..insert(Rect2(0, 0, 1, 1), 1);
    expect(!t.remove(Rect2(0, 0, 1, 1), 99));
  });
  test('50k strokes query fast', () {
    final r = math.Random(7);
    final tree = RTree<int>();
    for (var i = 0; i < 50000; i++) {
      final x = r.nextDouble() * 5000, y = r.nextDouble() * 5000;
      tree.insert(Rect2(x, y, x + 5, y + 5), i);
    }
    final sw = Stopwatch()..start();
    var hits = 0;
    for (var i = 0; i < 1000; i++) {
      hits += tree.search(Rect2(i * 4.0, i * 4.0, i * 4.0 + 20, i * 4.0 + 20)).length;
    }
    sw.stop();
    print('       1000 queries on 50k: ${sw.elapsedMilliseconds}ms ($hits hits)');
    expect(sw.elapsedMilliseconds < 500, 'too slow');
  });

  print('codec');
  test('stroke roundtrip within quantisation', () {
    final d = InkDocument('a');
    final s = Stroke(d.nextStrokeId(), 2,
        const StrokeStyle(pen: PenType.brush, colorArgb: 0xFF112233, widthMm: 1.2, tiltEnabled: false),
        [for (var i = 0; i < 100; i++) StrokePoint(i * 1.37, math.sin(i / 7) * 33, pressure: (i % 10) / 10, tilt: 0.3, azimuth: -1.0, t: i * 8)],
        startedAtMs: 123456);
    final w = ByteWriter();
    writeStroke(w, s);
    final bytes = w.toBytes();
    final r = readStroke(ByteReader(bytes));
    expect(r.id == s.id && r.layer == 2 && r.startedAtMs == 123456);
    expect(r.style.pen == PenType.brush && r.style.colorArgb == 0xFF112233 && !r.style.tiltEnabled && r.style.pressureEnabled);
    expect(r.points.length == 100);
    for (var i = 0; i < 100; i++) {
      near(r.points[i].x, s.points[i].x, 1 / 64, 'x$i');
      near(r.points[i].y, s.points[i].y, 1 / 64, 'y$i');
      near(r.points[i].pressure, s.points[i].pressure, 1 / 255);
      expect(r.points[i].t == s.points[i].t);
    }
    print('       100-pt stroke = ${bytes.length} bytes');
  });
  test('varint edge cases', () {
    final w = ByteWriter();
    for (final v in [0, 1, 127, 128, 16383, 16384, 1 << 40]) {
      w.varU(v);
    }
    for (final v in [0, -1, 1, -64, 64, -100000, 100000]) {
      w.varS(v);
    }
    final r = ByteReader(w.toBytes());
    for (final v in [0, 1, 127, 128, 16383, 16384, 1 << 40]) {
      expect(r.varU() == v);
    }
    for (final v in [0, -1, 1, -64, 64, -100000, 100000]) {
      expect(r.varS() == v, 'varS $v');
    }
  });
  test('truncated input throws FormatException', () {
    final d = InkDocument('a');
    final op = d.addStroke(d.addPage().page!, mk(d, line(10)));
    final bytes = InkDocument.encodeOps([op]);
    var threw = false;
    try {
      InkDocument.decodeOps(bytes.sublist(0, bytes.length - 5));
    } on FormatException {
      threw = true;
    }
    expect(threw);
  });

  print('crdt');
  void sync(List<InkDocument> docs, math.Random rnd) {
    for (var round = 0; round < 2; round++) {
      for (var i = 0; i < docs.length; i++) {
        for (var j = 0; j < docs.length; j++) {
          if (i == j) continue;
          final ops = docs[i].opsSince(docs[j].stateVector)..shuffle(rnd);
          for (final o in ops) {
            docs[j].apply(o);
          }
        }
      }
    }
  }

  test('concurrent stroke edits converge (random, shuffled, duplicated)', () {
    final rnd = math.Random(3);
    final docs = [InkDocument('A'), InkDocument('B'), InkDocument('C')];
    final page = docs[0].addPage().page!;
    for (final o in docs[0].opsSince({})) {
      docs[1].apply(o);
      docs[2].apply(o);
    }
    for (var step = 0; step < 150; step++) {
      final i = rnd.nextInt(3);
      final d = docs[i];
      if (rnd.nextDouble() < 0.75 || d.strokes(page).isEmpty) {
        d.addStroke(page, mk(d, line(5)));
      } else {
        final ss = d.strokes(page);
        d.eraseStroke(page, ss[rnd.nextInt(ss.length)].id);
      }
      if (rnd.nextDouble() < 0.2) {
        final j = rnd.nextInt(3);
        if (j != i) {
          final ops = docs[i].opsSince(docs[j].stateVector)..shuffle(rnd);
          for (final o in [...ops, ...ops.take(3)]) {
            docs[j].apply(o);
          }
        }
      }
    }
    sync(docs, rnd);
    final f0 = docs[0].fingerprint();
    expect(f0 == docs[1].fingerprint() && f0 == docs[2].fingerprint(), 'diverged');
    expect(docs[0].strokes(page).isNotEmpty);
  });
  test('erase arriving before add (gap buffer) still removes', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final pg = a.addPage();
    final add = a.addStroke(pg.page!, mk(a, line(4)));
    final er = a.eraseStroke(pg.page!, add.stroke!.id);
    expect(!b.apply(er));
    expect(!b.apply(add));
    expect(b.apply(pg));
    expect(b.strokes(pg.page!).isEmpty && b.pages.length == 1);
  });
  test('duplicate ops idempotent; wire roundtrip of all op kinds', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final p1 = a.addPage().page!;
    a.addPage();
    for (var i = 0; i < 5; i++) {
      a.addStroke(p1, mk(a, line(6)));
    }
    a.movePage(p1, 1);
    a.setLayer(2, const LayerProps('Ink', opacity: 0.5, locked: true));
    a.deletePage(a.pages.last);
    final dec = InkDocument.decodeOps(InkDocument.encodeOps(a.opsSince({})));
    for (final o in [...dec, ...dec]) {
      b.apply(o);
    }
    expect(b.fingerprint() == a.fingerprint(), 'roundtrip mismatch');
    expect(b.layer(2) == const LayerProps('Ink', opacity: 0.5, locked: true));
  });
  test('lamport ids give deterministic z-order', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final pg = a.addPage();
    b.apply(pg);
    final o1 = a.addStroke(pg.page!, mk(a, line(3)));
    final o2 = b.addStroke(pg.page!, mk(b, line(3)));
    a.apply(o2);
    b.apply(o1);
    expect(a.strokes(pg.page!).map((s) => s.id.toString()).join() ==
        b.strokes(pg.page!).map((s) => s.id.toString()).join());
  });
  test('fractional keys: always room, order preserved', () {
    var lo = keyBetween(null, null);
    final hi = keyBetween(lo, null);
    // 2000 inserts squeezed between the same neighbours
    var cur = hi;
    for (var i = 0; i < 2000; i++) {
      final k = keyBetween(lo, cur);
      expect(compareKeys(lo, k) < 0 && compareKeys(k, cur) < 0, 'order broke at $i');
      cur = k;
    }
    // ...and the other direction
    lo = keyBetween(null, null);
    var c2 = lo;
    for (var i = 0; i < 2000; i++) {
      final k = keyBetween(null, c2);
      expect(compareKeys(k, c2) < 0);
      c2 = k;
    }
    print('       key length after 2000 squeezes: ${cur.length}');
  });
  test('pages: concurrent inserts converge; insert at index; move; delete', () {
    final rnd = math.Random(11);
    final docs = [InkDocument('A'), InkDocument('B'), InkDocument('C')];
    for (var n = 0; n < 4; n++) {
      docs[0].addPage();
    }
    sync(docs, rnd);
    for (var step = 0; step < 120; step++) {
      final d = docs[rnd.nextInt(3)];
      final vis = d.pages;
      final r = rnd.nextDouble();
      if (r < 0.45 || vis.length < 3) {
        d.addPage(index: rnd.nextInt(vis.length + 1));
      } else if (r < 0.8) {
        d.movePage(vis[rnd.nextInt(vis.length)], rnd.nextInt(vis.length));
      } else {
        d.deletePage(vis[rnd.nextInt(vis.length)]);
      }
      if (rnd.nextDouble() < 0.15) sync(docs, rnd);
    }
    sync(docs, rnd);
    final f = docs[0].fingerprint();
    expect(f == docs[1].fingerprint() && f == docs[2].fingerprint(), 'page order diverged');
    final pg = docs[0].pages;
    expect(pg.toSet().length == pg.length);
  });
  test('addPage index and movePage place pages exactly', () {
    final d = InkDocument('A');
    final p0 = d.addPage().page!;
    final p1 = d.addPage().page!;
    final p2 = d.addPage(index: 0).page!;
    expect(d.pages.join(',') == [p2, p0, p1].join(','));
    d.movePage(p1, 0);
    expect(d.pages.join(',') == [p1, p2, p0].join(','));
    d.movePage(p1, 2);
    expect(d.pages.join(',') == [p2, p0, p1].join(','));
    d.deletePage(p0);
    expect(d.pages.join(',') == [p2, p1].join(','));
  });
  test('concurrent moves resolve by LWW, deleted page hidden but strokes kept', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final ps = [for (var i = 0; i < 3; i++) a.addPage()];
    for (final o in ps) {
      b.apply(o);
    }
    final pg = ps[0].page!;
    final s = b.addStroke(pg, mk(b, line(3)));
    a.movePage(pg, 2);
    b.movePage(pg, 1);
    for (final o in a.opsSince(b.stateVector)) {
      b.apply(o);
    }
    for (final o in b.opsSince(a.stateVector)) {
      a.apply(o);
    }
    expect(a.fingerprint() == b.fingerprint());
    a.deletePage(pg);
    for (final o in a.opsSince(b.stateVector)) {
      b.apply(o);
    }
    expect(!b.pages.contains(pg) && b.hasStroke(pg, s.stroke!.id), 'undo-delete data lost');
  });
  test('layer LWW converges', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final x = a.setLayer(1, const LayerProps('Ink', opacity: .3));
    final y = b.setLayer(1, const LayerProps('Ink', opacity: .9, locked: true));
    a.apply(y);
    b.apply(x);
    expect(a.layer(1) == b.layer(1));
  });
  test('replaceStrokes (lasso move) keeps one visible copy and converges', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final pg = a.addPage();
    b.apply(pg);
    final s = mk(a, line(6));
    a.addStroke(pg.page!, s);
    final moved = transformStroke(s, Affine2.translate(10, 5), a.nextStrokeId());
    a.replaceStrokes(pg.page!, [s.id], [moved]);
    for (final o in a.opsSince(b.stateVector)) {
      b.apply(o);
    }
    expect(b.strokes(pg.page!).length == 1);
    near(b.strokes(pg.page!).first.points.first.x, 10, 1e-9);
  });
  test('affine scale/rotate', () {
    final m = Affine2.scaleAbout(Vec2(10, 10), 2, 2);
    expect(m.apply(Vec2(10, 10)) == Vec2(10, 10));
    near(m.apply(Vec2(11, 10)).x, 12, 1e-9);
    near(m.scaleFactor, 2, 1e-9);
    final r = Affine2.rotateAbout(Vec2(0, 0), math.pi / 2).apply(Vec2(1, 0));
    near(r.x, 0, 1e-9);
    near(r.y, 1, 1e-9);
  });

  print('sha256 + page background');
  test('sha256 known vectors', () {
    expect(sha256Hex([]) == 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855');
    expect(sha256Hex('abc'.codeUnits) == 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad');
    expect(sha256Hex(List.filled(1000000, 0x61)) == 'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0');
  });
  test('sha256 boundary lengths + chunked streaming match', () {
    const want = {
      0: 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      1: '6e340b9cffb37a989ca544e6bb780a2c78901d3fb33738768511a30617afa01d',
      55: '463eb28e72f82e0a96c0a4cc53690c571281131f672aa229e0d45ae59b598b59',
      56: 'da2ae4d6b36748f2a318f23e7ab1dfdf45acdc9d049bd80e59de82a60895f562',
      57: '2fe741af801cc238602ac0ec6a7b0c3a8a87c7fc7d7f02a3fe03d1c12eac4d8f',
      63: '29af2686fd53374a36b0846694cc342177e428d1647515f078784d69cdb9e488',
      64: 'fdeab9acf3710362bd2658cdc9a29e8f9c757fcf9811603a8c447cd1d9151108',
      65: '4bfd2c8b6f1eec7a2afeb48b934ee4b2694182027e6d0fc075074f2fabb31781',
      119: 'da18797ed7c3a777f0847f429724a2d8cd5138e6ed2895c3fa1a6d39d18f7ec6',
      120: 'f52b23db1fbb6ded89ef42a23ce0c8922c45f25c50b568a93bf1c075420bbb7c',
      121: '335a461692b30bba1d647cc71604e88e676c90e4c22455d0b8c83f4bd7c8ac9b',
      1000: '4e4c294b331f7a2099a379bec34b9f9fc03dc46ab465d998f4d683da53487e6d',
      100003: '635e9a7d2f64ce04a46b1503cbe287b8721795f215f4b8cf24b256908acaab1a',
    };
    want.forEach((n, h) {
      final data = [for (var i = 0; i < n; i++) i % 251];
      expect(sha256Hex(data) == h, 'len $n');
      final s = Sha256();
      for (var i = 0; i < n; i += 37) {
        s.add(data.sublist(i, i + 37 > n ? n : i + 37));
      }
      expect(s.close() == h, 'chunked len $n');
    });
  });
  test('page background: LWW, wire roundtrip, pdfBlobs, convergence', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final pg = a.addPage().page!;
    b.apply(a.opsSince({}).first);
    const h = 'abc123';
    a.setPageBackground(pg, const PageBg.pdf(h, 4, width: 1200, height: 1553.3));
    final o2 = b.setPageBackground(pg, const PageBg.template('grid'));
    for (final o in a.opsSince(b.stateVector)) {
      b.apply(o);
    }
    a.apply(o2);
    expect(a.fingerprint() == b.fingerprint(), 'bg diverged');
    final dec = InkDocument.decodeOps(InkDocument.encodeOps(a.opsSince({})));
    final c = InkDocument('C');
    for (final o in dec) {
      c.apply(o);
    }
    expect(c.fingerprint() == a.fingerprint());
    expect(a.pageBackground(pg) == c.pageBackground(pg));
    expect(a.pdfBlobs.length <= 1);
  });
  test('pdfBlobs lists referenced hashes', () {
    final d = InkDocument('A');
    final p1 = d.addPage().page!, p2 = d.addPage().page!;
    d.setPageBackground(p1, const PageBg.pdf('h1', 0, width: 1200, height: 1600));
    d.setPageBackground(p2, const PageBg.pdf('h1', 1, width: 1200, height: 1600));
    expect(d.pdfBlobs.length == 1 && d.pdfBlobs.first == 'h1');
    expect(d.pageBackground(p2)!.pdfPage == 1);
  });

  print('export');
  Stroke sine(int n, int layer, {StrokeStyle st = const StrokeStyle()}) {
    final b = StrokeBuilder(st);
    for (var i = 0; i <= 120; i++) {
      b.add(StrokePoint(100 + 5.0 * i, 200.0 + n * 60 + 20 * math.sin(i / 10), pressure: 0.6, t: i * 8));
    }
    return b.finish(StrokeId(n + 1, 'e'), layer);
  }

  final exLayers = {1: const LayerProps('Ink'), 2: const LayerProps('Notes', opacity: 0.5)};
  ExportPage exPage({String tpl = 'grid', PageRaster? raster}) => ExportPage(
      1200, 1600,
      [
        sine(0, 1),
        sine(1, 2),
        sine(2, 1, st: const StrokeStyle(tool: ToolKind.highlighter, pen: PenType.ballpoint, widthMm: 6, colorArgb: 0xFFFFEB3B)),
      ],
      template: tpl,
      raster: raster);

  test('pdf structure: header, xref offsets, page count, trailer', () {
    final bytes = exportPdf([exPage(), exPage(tpl: 'planner'), exPage(tpl: 'dotted')], exLayers, title: 'Lecture 04');
    final text = latin1.decode(bytes);
    expect(text.startsWith('%PDF-1.5') && text.trimRight().endsWith('%%EOF'));
    expect(RegExp(r'/Count 3').hasMatch(text));
    final sx = int.parse(RegExp(r'startxref\n(\d+)').firstMatch(text)!.group(1)!);
    expect(text.substring(sx).startsWith('xref'), 'startxref must point at xref');
    final entries = RegExp(r'(\d{10}) 00000 n ').allMatches(text).toList();
    expect(entries.length >= 10);
    for (var i = 0; i < entries.length; i++) {
      final off = int.parse(entries[i].group(1)!);
      expect(text.substring(off).startsWith('${i + 1} 0 obj'), 'xref entry ${i + 1} wrong');
    }
  });
  test('pdf title: ascii literal vs utf-16 for Arabic', () {
    expect(latin1.decode(exportPdf([exPage()], exLayers, title: 'A (b)')).contains('/Title (A \\(b\\))'));
    expect(latin1.decode(exportPdf([exPage()], exLayers, title: 'محاضرة')).contains('/Title <FEFF'));
  });
  test('hidden layer is excluded; highlighter uses multiply + alpha', () {
    final shown = exportSvg(exPage(), exLayers);
    final hidden = exportSvg(exPage(), {...exLayers, 2: const LayerProps('Notes', visible: false)});
    expect(RegExp('<path ').allMatches(shown).length == 3 && RegExp('<path ').allMatches(hidden).length == 2);
    expect(shown.contains('mix-blend-mode:multiply') && shown.contains('fill-opacity="0.35"') && shown.contains('fill-opacity="0.5"'));
    final pdf = latin1.decode(exportPdf([exPage()], exLayers));
    expect(pdf.contains('/BM /Multiply') && pdf.contains('/ca 0.35'));
  });
  test('svg is well-formed XML (tag stack) and escapes text', () {
    final svg = exportSvg(exPage(tpl: 'planner'), exLayers);
    final stack = <String>[];
    for (final m in RegExp(r'<(/?)([a-zA-Z]+)[^>]*?(/?)>').allMatches(svg)) {
      final closing = m.group(1) == '/', selfClose = m.group(3) == '/';
      if (selfClose) continue;
      if (closing) {
        expect(stack.isNotEmpty && stack.removeLast() == m.group(2), 'mismatched </${m.group(2)}>');
      } else {
        stack.add(m.group(2)!);
      }
    }
    expect(stack.isEmpty, 'unclosed: $stack');
    expect(svg.contains('>Mon</text>') && !svg.contains('NaN') && !svg.contains('Infinity'));
  });
  test('png encoder: signature, chunk CRCs, pixels roundtrip via zlib', () {
    final w = 7, h = 5;
    final px = Uint8List.fromList([for (var i = 0; i < w * h * 4; i++) (i * 13) & 0xFF]);
    final png = encodePng(w, h, px);
    expect(png.sublist(0, 8).join(',') == '137,80,78,71,13,10,26,10');
    var p = 8;
    final idat = BytesBuilder();
    var sawEnd = false;
    while (p < png.length) {
      final len = ByteData.sublistView(png, p, p + 4).getUint32(0);
      final type = latin1.decode(png.sublist(p + 4, p + 8));
      final data = png.sublist(p + 8, p + 8 + len);
      final crc = ByteData.sublistView(png, p + 8 + len, p + 12 + len).getUint32(0);
      expect(crc32(png.sublist(p + 4, p + 8 + len)) == crc, 'bad crc in $type');
      if (type == 'IDAT') idat.add(data);
      if (type == 'IEND') sawEnd = true;
      p += 12 + len;
    }
    expect(sawEnd);
    final raw = ZLibCodec().decode(idat.toBytes());
    expect(raw.length == h * (1 + w * 4));
    for (var y = 0; y < h; y++) {
      expect(raw[y * (1 + w * 4)] == 0);
      for (var i = 0; i < w * 4; i++) {
        expect(raw[y * (1 + w * 4) + 1 + i] == px[y * w * 4 + i], 'pixel mismatch');
      }
    }
  });
  test('crc32 known vector', () => expect(crc32('123456789'.codeUnits) == 0xCBF43926));
  test('raster page embeds image object; paper skipped under raster', () {
    final r = PageRaster(4, 4, Uint8List(4 * 4 * 4)..fillRange(0, 64, 255));
    final pdf = latin1.decode(exportPdf([exPage(raster: r)], exLayers));
    expect(pdf.contains('/Subtype /Image') && pdf.contains('/XObject << /Im0'));
    final svg = exportSvg(exPage(raster: r), exLayers);
    expect(svg.contains('data:image/png;base64,') && !svg.contains('<line '));
  });
  test('export of an empty page and 100-page document works', () {
    final empty = ExportPage(1200, 1600, const []);
    expect(exportPdf([empty], const {}).length > 300);
    final sw = Stopwatch()..start();
    final big = exportPdf([for (var i = 0; i < 100; i++) exPage(tpl: i.isEven ? 'grid' : 'blank')], exLayers);
    print('       100-page PDF: ${(big.length / 1024).round()} KB in ${sw.elapsedMilliseconds}ms');
    expect(sw.elapsedMilliseconds < 20000);
  });

  print('audio sync');
  Stroke timed(int n, int startedAt, {double x = 0, double y = 0, int pts = 30}) => Stroke(
      StrokeId(n, 'a'), 1, const StrokeStyle(),
      [for (var i = 0; i < pts; i++) StrokePoint(x + i * 4.0, y, t: i * 20)],
      startedAtMs: startedAt);

  test('recording + bookmark ops: wire roundtrip, convergence, delete cascades', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final rid = a.nextStrokeId();
    final r = Recording(rid, 'f' * 64, 1700000000000, 45000, 'Lecture 04');
    a.addRecording(r);
    a.addBookmark(AudioBookmark(a.nextStrokeId(), rid, 12000, 'Key formula'));
    a.addBookmark(AudioBookmark(a.nextStrokeId(), rid, 3000, 'Intro'));
    final dec = InkDocument.decodeOps(InkDocument.encodeOps(a.opsSince({})));
    for (final o in dec) {
      b.apply(o);
    }
    expect(a.fingerprint() == b.fingerprint());
    expect(b.recordings.single.title == 'Lecture 04' && b.recordings.single.durationMs == 45000);
    expect(b.bookmarksOf(rid).map((m) => m.atMs).join(',') == '3000,12000', 'bookmarks sorted by time');
    expect(b.blobRefs.contains('f' * 64));
    a.deleteRecording(rid);
    for (final o in a.opsSince(b.stateVector)) {
      b.apply(o);
    }
    expect(b.recordings.isEmpty && b.bookmarksOf(rid).isEmpty && !b.blobRefs.contains('f' * 64));
    expect(a.fingerprint() == b.fingerprint());
  });
  test('bookmark arriving before its recording, and delete-before-add, converge', () {
    final a = InkDocument('A'), b = InkDocument('B');
    final rid = a.nextStrokeId();
    final o1 = a.addRecording(Recording(rid, 'a' * 64, 1000, 5000, 'x'));
    final o2 = a.addBookmark(AudioBookmark(a.nextStrokeId(), rid, 100, 'm'));
    final o3 = a.deleteRecording(rid);
    b.apply(o3);
    b.apply(o2);
    b.apply(o1);
    expect(b.recordings.isEmpty && b.bookmarksOf(rid).isEmpty && a.fingerprint() == b.fingerprint());
  });
  test('timeline: seek time = when the stroke started, clamped; unrecorded -> null', () {
    final tl = AudioTimeline(Recording(StrokeId(1, 'a'), 'h', 10000, 60000, 't'));
    expect(tl.seekFor(timed(1, 10000 + 12500)) == 12500);
    expect(tl.seekFor(timed(2, 10000 - 300, pts: 30)) == 0, 'started just before: clamp to 0 (stroke overlaps)');
    expect(tl.seekFor(timed(3, 10000 - 5000)) == null, 'ended before recording began');
    expect(tl.seekFor(timed(4, 10000 + 70000)) == null, 'after recording ended');
    expect(tl.seekFor(timed(5, 0)) == null, 'no timestamp -> not linked');
  });
  test('timeline: tap a point inside a long stroke seeks to when that part was written', () {
    final tl = AudioTimeline(Recording(StrokeId(1, 'a'), 'h', 0, 100000, 't'));
    final s = timed(1, 5000, x: 0, y: 0, pts: 50); // point i written at 5000 + i*20ms
    expect(tl.seekForPoint(s, const Vec2(40, 3)) == 5000 + 10 * 20);
    expect(tl.seekForPoint(s, const Vec2(196, 0)) == 5000 + 49 * 20);
  });
  test('timeline: replay states and progress follow the audio position', () {
    final tl = AudioTimeline(Recording(StrokeId(1, 'a'), 'h', 1000, 60000, 't'));
    final s = timed(1, 1000 + 10000, pts: 11); // written 11000..11200 wall
    expect(tl.replayState(s, 5000) == StrokeReplay.upcoming);
    expect(tl.replayState(s, 10100) == StrokeReplay.writing);
    expect(tl.replayState(s, 12000) == StrokeReplay.written);
    expect(tl.replayState(timed(2, 5), 100) == StrokeReplay.unrelated);
    expect(tl.progress(s, 9000) == 0 && tl.progress(s, 10100) > 0.4 && tl.progress(s, 10100) < 0.6 && tl.progress(s, 20000) == 1);
  });
  test('strokeAtPoint picks the topmost stroke near the tap', () {
    final under = timed(1, 1, y: 100), over = timed(2, 2, y: 104);
    expect(strokeAtPoint([under, over], const Vec2(20, 102), 6)!.id == over.id);
    expect(strokeAtPoint([under, over], const Vec2(20, 300), 6) == null);
    expect(strokeAtPoint([under, over], const Vec2(20, 112), 6) == null, 'just outside the radius');
    expect(strokeAtPoint([under, over], const Vec2(20, 109), 6)?.id == over.id, 'inside the radius');
  });

  print('shapes');
  List<Vec2> circle(double r, {int n = 60, double jitter = 0, int seed = 5}) {
    final rn = math.Random(seed);
    return [
      for (var i = 0; i <= n; i++)
        Vec2(100 + (r + (rn.nextDouble() - .5) * jitter) * math.cos(2 * math.pi * i / n * 0.985),
            100 + (r + (rn.nextDouble() - .5) * jitter) * math.sin(2 * math.pi * i / n * 0.985))
    ];
  }
  test('rough circle -> ellipse', () {
    expect(recognizeShape(circle(50, jitter: 4)).kind == ShapeKind.ellipse);
  });
  test('wobbly line -> line snapped to 15deg', () {
    final rn = math.Random(2);
    final pts = [for (var i = 0; i < 40; i++) Vec2(i * 5.0, i * 5.0 * 0.27 + (rn.nextDouble() - .5) * 2)];
    final r = recognizeShape(pts);
    expect(r.kind == ShapeKind.line);
    final a = math.atan2(r.points[1].y - r.points[0].y, r.points[1].x - r.points[0].x);
    near(a, math.pi / 12, 1e-9);
  });
  List<Vec2> poly(List<Vec2> c, {int per = 12}) => [
        for (var i = 0; i < c.length; i++)
          for (var k = 0; k < per; k++)
            Vec2.lerp(c[i], c[(i + 1) % c.length], k / per)
      ]..add(c.first + Vec2(1, 1));
  test('rough rectangle -> rectangle', () {
    final r = recognizeShape(poly([Vec2(0, 0), Vec2(120, 3), Vec2(122, 80), Vec2(2, 78)]));
    expect(r.kind == ShapeKind.rectangle, 'got ${r.kind}');
  });
  test('triangle -> triangle', () {
    expect(recognizeShape(poly([Vec2(0, 0), Vec2(100, 10), Vec2(40, 90)])).kind == ShapeKind.triangle);
  });
  test('scribble -> none', () {
    final rn = math.Random(9);
    final pts = [for (var i = 0; i < 80; i++) Vec2(rn.nextDouble() * 100, rn.nextDouble() * 100)];
    expect(recognizeShape(pts).kind == ShapeKind.none);
  });

  print('edit tools');
  test('eraser hit and precision split', () {
    final d = InkDocument('A');
    final s = mk(d, [for (var i = 0; i <= 100; i++) StrokePoint(i.toDouble(), 0, t: i * 8)]);
    expect(strokeHitsCircle(s, Vec2(50, 2), 3));
    expect(!strokeHitsCircle(s, Vec2(50, 20), 3));
    final pieces = erasePrecision(s, Vec2(50, 0), 5);
    expect(pieces.length == 2);
    expect(pieces[0].last.x < 45.5 && pieces[1].first.x > 54.5);
  });
  test('precision eraser fast swipe between samples cannot tunnel', () {
    final d = InkDocument('A');
    final s = mk(d, [StrokePoint(0, 0, t: 0), StrokePoint(100, 0, t: 8), StrokePoint(200, 0, t: 16)]);
    final pieces = erasePrecision(s, Vec2(50, 1), 3);
    expect(pieces.length == 1 && pieces.first.first.x == 100 && pieces.first.length == 2,
        'sampled gap must be cut, got ${pieces.length} pieces');
  });
  test('lasso selects mostly-inside strokes', () {
    final d = InkDocument('A');
    final inside = mk(d, [for (var i = 0; i < 10; i++) StrokePoint(10.0 + i, 10, t: i)]);
    final outside = mk(d, [for (var i = 0; i < 10; i++) StrokePoint(200.0 + i, 10, t: i)]);
    final sel = lassoSelect([inside, outside], [Vec2(0, 0), Vec2(50, 0), Vec2(50, 50), Vec2(0, 50)]);
    expect(sel.length == 1 && sel.first.id == inside.id);
  });

  exit(finish());
}
