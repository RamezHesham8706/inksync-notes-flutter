import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:ink_core/ink_core.dart';
import 'package:ink_store/ink_store.dart';
import 'harness.dart';

Stroke mk(InkDocument d, {double x = 0}) => Stroke(d.nextStrokeId(), 1, const StrokeStyle(),
    [for (var i = 0; i < 8; i++) StrokePoint(x + i.toDouble(), i * 0.5, t: i * 8)]);

/// In-memory duplex link between two sessions, with optional manual pumping.
class Link {
  final List<Uint8List> toA = [], toB = [];
  late final SyncSession a, b;
  bool cut = false;
  Link(SyncHub ha, SyncHub hb, {Duration flush = const Duration(milliseconds: 1)}) {
    a = SyncSession(ha, (f) {
      if (!cut) toB.add(f);
    }, flushEvery: flush);
    b = SyncSession(hb, (f) {
      if (!cut) toA.add(f);
    }, flushEvery: flush);
  }
  void connect() {
    a.start();
    b.start();
    pump();
  }

  void pump() {
    for (var guard = 0; guard < 1000 && (toA.isNotEmpty || toB.isNotEmpty); guard++) {
      final xa = List.of(toA), xb = List.of(toB);
      toA.clear();
      toB.clear();
      for (final f in xa) {
        a.onFrame(f);
      }
      for (final f in xb) {
        b.onFrame(f);
      }
    }
  }

  void flushAll() {
    a.flush();
    b.flush();
    pump();
  }
}

Future<void> until(bool Function() cond, {int ms = 3000}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsedMilliseconds > ms) throw StateError('timeout waiting for condition');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> main() async {
  print('text normalisation');
  test('arabic normalisation', () {
    expect(normalizeText('إلكترونيات') == normalizeText('الكترونيات'));
    expect(normalizeText('مُحَاضَرَة') == normalizeText('محاضره'));
    expect(normalizeText('Physics') == 'physics');
  });

  print('library');
  test('create, rename, tags, star, search (en + ar)', () {
    final l = LibraryDoc('A');
    final p = l.createNotebook('Engineering Physics', nowMs: 1);
    final q = l.createNotebook('ملاحظات الفيزياء', nowMs: 2);
    l.setTags(p, ['Physics', 'Semester2']);
    l.star(p, true);
    expect(l.search('physics').length == 1);
    expect(l.search('phys sem').length == 1);
    expect(l.search('فيزياء').length == 1 && l.search('فيزياء').first.id == q);
    l.rename(p, 'Quantum');
    expect(l.search('engineering').isEmpty && l.notebook(p)!.starred);
    expect(l.allTags().join(',') == 'Physics,Semester2');
  });
  test('folders nest, move, reject cycles, delete re-parents', () {
    final l = LibraryDoc('A');
    final u = l.createFolder('University');
    final ph = l.createFolder('Physics II', parent: u);
    final deep = l.createFolder('Labs', parent: ph);
    final nb = l.createNotebook('Lab 1', folder: deep);
    expect(l.countRecursive(u) == 1);
    var threw = false;
    try {
      l.moveFolder(u, deep);
    } on ArgumentError {
      threw = true;
    }
    expect(threw, 'cycle must be rejected');
    l.deleteFolder(ph);
    expect(l.childFolders(u).map((f) => f.id).contains(deep));
    expect(l.notebook(nb)!.folder == deep);
    l.deleteFolder(deep);
    expect(l.notebook(nb)!.folder == u);
  });
  test('trash, restore, delete forever', () {
    final l = LibraryDoc('A');
    final n = l.createNotebook('x');
    l.trash(n);
    expect(l.notebooks().isEmpty && l.notebooks(trashed: true).length == 1);
    l.restore(n);
    expect(l.notebooks().length == 1);
    l.trash(n);
    l.deleteForever(n);
    expect(l.notebooks(trashed: true).isEmpty && l.notebook(n) == null);
  });
  test('concurrent field edits both survive; same-field LWW converges', () {
    final a = LibraryDoc('A'), b = LibraryDoc('B');
    final id = a.createNotebook('Old');
    b.merge(a.snapshot());
    final e1 = a.rename(id, 'Renamed on tablet');
    final e2 = b.star(id, true);
    final e3 = b.rename(id, 'Renamed on PC');
    a.merge(e2 + e3);
    b.merge(e1);
    expect(a.notebook(id)!.title == b.notebook(id)!.title);
    expect(a.notebook(id)!.starred && b.notebook(id)!.starred);
  });
  test('concurrent folder moves forming a cycle never lose data', () {
    final a = LibraryDoc('A'), b = LibraryDoc('B');
    final x = a.createFolder('X');
    final y = a.createFolder('Y');
    b.merge(a.snapshot());
    final ea = a.moveFolder(x, y);
    final eb = b.moveFolder(y, x);
    a.merge(eb);
    b.merge(ea);
    expect(a.folders().length == 2 && b.folders().length == 2);
    expect(a.folders().map((f) => '${f.id}>${f.parent}').join() ==
        b.folders().map((f) => '${f.id}>${f.parent}').join());
  });
  test('touch updates recent order and page count', () {
    final l = LibraryDoc('A');
    final a = l.createNotebook('a', nowMs: 10);
    final b = l.createNotebook('b', nowMs: 20);
    expect(l.notebooks().first.id == b);
    l.touch(a, 99, 7);
    expect(l.notebooks().first.id == a && l.notebook(a)!.pages == 7 && l.notebook(a)!.modifiedMs == 99);
  });
  test('library entries wire roundtrip', () {
    final l = LibraryDoc('A');
    l.createNotebook('مرحبا', folder: null);
    final bytes = Uint8List.fromList(LibraryDoc.encodeEntries(l.snapshot()));
    final back = LibraryDoc.decodeEntries(ByteReader(bytes));
    final m = LibraryDoc('B')..merge(back);
    expect(m.notebooks().first.title == 'مرحبا');
  });

  print('persistence');
  final tmp = await Directory.systemTemp.createTemp('inksync_test');
  await test2('oplog append/load, seq resume, torn tail repaired', () async {
    final dir = Directory('${tmp.path}/nb1');
    final log = OpLog(dir);
    final d = InkDocument('A');
    final pg = d.addPage();
    final ops = [pg, for (var i = 0; i < 20; i++) d.addStroke(pg.page!, mk(d, x: i.toDouble()))];
    await log.append(ops);
    // simulate crash mid-write: garbage + partial record at the end
    await log.file.writeAsBytes([...await log.file.readAsBytes(), 9, 0, 0, 0, 1, 2, 3, 4, 5], flush: true);
    final loaded = await log.load('A');
    expect(loaded.fingerprint() == d.fingerprint(), 'state differs after reload');
    // log was truncated back to the last good record
    final len1 = (await log.file.readAsBytes()).length;
    final again = await log.load('A');
    expect(again.fingerprint() == d.fingerprint() && (await log.file.readAsBytes()).length == len1);
    // new local op after reload must continue numbering (no duplicate seq)
    final op = loaded.addStroke(pg.page!, mk(loaded));
    expect(op.id.seq == 22, 'seq=${op.id.seq}');
    await log.append([op]);
    final third = await log.load('A');
    expect(third.strokes(pg.page!).length == 21);
  });
  await test2('corrupted byte mid-file stops at last good record', () async {
    final dir = Directory('${tmp.path}/nb2');
    final log = OpLog(dir);
    final d = InkDocument('A');
    final pg = d.addPage();
    final a1 = d.addStroke(pg.page!, mk(d));
    final a2 = d.addStroke(pg.page!, mk(d, x: 5));
    await log.append([pg]);
    await log.append([a1]);
    final goodLen = (await log.file.readAsBytes()).length;
    await log.append([a2]);
    final bytes = await log.file.readAsBytes();
    bytes[goodLen + 12] ^= 0xFF;
    await log.file.writeAsBytes(bytes);
    final loaded = await log.load('A');
    expect(loaded.strokes(pg.page!).length == 1);
  });
  await test2('library store atomic save/load', () async {
    final store = LibraryStore(Directory('${tmp.path}/lib'));
    final l = LibraryDoc('A');
    final id = l.createNotebook('Saved');
    l.setTags(id, ['x']);
    await store.save(l);
    final l2 = await store.load('A');
    expect(l2.notebook(id)!.title == 'Saved' && l2.notebook(id)!.tags.first == 'x');
    await store.file.writeAsString('not json{{');
    final l3 = await store.load('A');
    expect(l3.notebooks().isEmpty);
  });

  print('sync (in-memory link)');
  test('initial sync of divergent state, both directions', () {
    final ha = SyncHub('A', '1234'), hb = SyncHub('B', '1234');
    final da = ha.notebook('nb1'), db = hb.notebook('nb1');
    final p = da.addPage();
    da.addStroke(p.page!, mk(da));
    final p2 = db.addPage();
    db.addStroke(p2.page!, mk(db));
    ha.library.createNotebook('From A');
    hb.library.createNotebook('From B');
    hb.notebook('only-on-b').addPage();
    Link(ha, hb).connect();
    expect(da.fingerprint() == db.fingerprint());
    expect(da.pages.length == 2);
    expect(ha.notebooks.containsKey('only-on-b') && ha.notebook('only-on-b').pages.length == 1);
    expect(ha.library.notebooks().length == 2 && hb.library.notebooks().length == 2);
  });
  test('live edits stream after handshake; batching coalesces', () {
    final ha = SyncHub('A', 'k'), hb = SyncHub('B', 'k');
    final link = Link(ha, hb)..connect();
    final da = ha.notebook('n'), db = hb.notebook('n');
    final pg = da.addPage();
    final ops = [pg];
    ha.localOps('n', [pg]);
    for (var i = 0; i < 30; i++) {
      final o = da.addStroke(pg.page!, mk(da, x: i.toDouble()));
      ha.localOps('n', [o]);
    }
    final before = link.toB.length;
    link.flushAll();
    expect(before == 0, 'nothing should be sent before the flush');
    expect(db.strokes(pg.page!).length == 30 && da.fingerprint() == db.fingerprint());
    expect(ops.isNotEmpty);
  });
  test('wrong pairing code is rejected and nothing leaks', () {
    final ha = SyncHub('A', 'right'), hb = SyncHub('B', 'wrong');
    final p = ha.notebook('n').addPage();
    ha.notebook('n').addStroke(p.page!, mk(ha.notebook('n')));
    String? why;
    final toB = <Uint8List>[];
    final b = SyncSession(hb, (_) {}, onRejected: (r) => why = r);
    final a = SyncSession(ha, toB.add);
    a.start();
    for (final f in toB) {
      b.onFrame(f);
    }
    expect(why == 'pairing code mismatch' && !b.ready);
    expect(hb.notebooks['n'] == null || hb.notebooks['n']!.pages.isEmpty);
  });
  test('garbage frames never throw', () {
    final hb = SyncHub('B', 'k');
    final b = SyncSession(hb, (_) {});
    final r = math.Random(1);
    for (var i = 0; i < 500; i++) {
      b.onFrame(Uint8List.fromList([for (var j = 0; j < r.nextInt(40); j++) r.nextInt(256)]));
    }
  });
  test('offline edits on both sides merge after reconnect', () {
    final ha = SyncHub('A', 'k'), hb = SyncHub('B', 'k');
    final link = Link(ha, hb)..connect();
    final da = ha.notebook('n');
    final pg = da.addPage();
    ha.localOps('n', [pg]);
    link.flushAll();
    link.cut = true;
    final db = hb.notebook('n');
    for (var i = 0; i < 5; i++) {
      ha.localOps('n', [da.addStroke(pg.page!, mk(da, x: i.toDouble()))]);
      hb.localOps('n', [db.addStroke(pg.page!, mk(db, x: 100.0 + i))]);
    }
    link.flushAll();
    expect(da.fingerprint() != db.fingerprint());
    final link2 = Link(ha, hb)..connect();
    link2.flushAll();
    expect(da.fingerprint() == db.fingerprint() && da.strokes(pg.page!).length == 10);
  });
  test('three devices via PC hub relay (tablet <-> PC <-> phone)', () {
    final t = SyncHub('T', 'k'), pc = SyncHub('PC', 'k'), ph = SyncHub('P', 'k');
    final l1 = Link(t, pc)..connect();
    final l2 = Link(pc, ph)..connect();
    final dt = t.notebook('n');
    final pg = dt.addPage();
    t.localOps('n', [pg]);
    t.localOps('n', [dt.addStroke(pg.page!, mk(dt))]);
    l1.flushAll();
    l2.flushAll();
    l1.flushAll();
    expect(ph.notebook('n').fingerprint() == dt.fingerprint() && ph.notebook('n').strokes(pg.page!).length == 1);
  });

  print('sync (real WebSocket on loopback)');
  await test2('live strokes cross the wire and library syncs', () async {
    final pc = SyncHub('PC', 'secret'), tab = SyncHub('TAB', 'secret');
    final server = LanServer(pc);
    await server.start(address: InternetAddress.loopbackIPv4);
    final client = LanClient(tab, Uri.parse('ws://127.0.0.1:${server.port}/'));
    client.start();
    await until(() => client.connected && pc.sessionCount == 1);
    final dt = tab.notebook('n');
    final pg = dt.addPage();
    tab.localOps('n', [pg]);
    final sw = Stopwatch()..start();
    tab.localOps('n', [dt.addStroke(pg.page!, mk(dt))]);
    await until(() => pc.notebook('n').strokes(pg.page!).length == 1);
    print('       stroke latency over loopback: ${sw.elapsedMilliseconds}ms');
    final id = tab.library.createNotebook('Live');
    tab.localLibrary(tab.library.snapshot());
    await until(() => pc.library.notebook(id) != null);
    await client.stop();
    await server.stop();
  });
  await test2('client reconnects after server restart and catches up', () async {
    final pc = SyncHub('PC', 'k'), tab = SyncHub('TAB', 'k');
    var server = LanServer(pc);
    await server.start(address: InternetAddress.loopbackIPv4);
    final port = server.port;
    final client = LanClient(tab, Uri.parse('ws://127.0.0.1:$port/'), maxBackoff: const Duration(milliseconds: 300));
    client.start();
    await until(() => client.connected);
    final dt = tab.notebook('n');
    final pg = dt.addPage();
    tab.localOps('n', [pg]);
    await server.stop();
    await until(() => !client.connected);
    for (var i = 0; i < 5; i++) {
      tab.localOps('n', [dt.addStroke(pg.page!, mk(dt, x: i.toDouble()))]);
    }
    server = LanServer(pc);
    await server.start(port: port, address: InternetAddress.loopbackIPv4);
    await until(() => pc.notebook('n').strokes(pg.page!).length == 5, ms: 6000);
    expect(pc.notebook('n').fingerprint() == dt.fingerprint());
    await client.stop();
    await server.stop();
  });
  await test2('wrong code over the wire never gets data', () async {
    final pc = SyncHub('PC', 'good'), tab = SyncHub('TAB', 'bad');
    final p = pc.notebook('n').addPage();
    pc.notebook('n').addStroke(p.page!, mk(pc.notebook('n')));
    final server = LanServer(pc);
    await server.start(address: InternetAddress.loopbackIPv4);
    final client = LanClient(tab, Uri.parse('ws://127.0.0.1:${server.port}/'));
    client.start();
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(tab.notebooks['n'] == null || tab.notebooks['n']!.pages.isEmpty);
    await client.stop();
    await server.stop();
  });
  await test2('beacon discovery on loopback', () async {
    final found = Completer<({InternetAddress host, int port, String name, String replica})>();
    final sub = LanBeacon.listen(beaconPort: 48999, bindTo: InternetAddress.loopbackIPv4).listen((e) {
      if (!found.isCompleted) found.complete(e);
    });
    final t = LanBeacon.announce(
        replica: 'PC', name: 'DESKTOP-TAB7', wsPort: 5555, target: InternetAddress.loopbackIPv4, beaconPort: 48999, interval: const Duration(milliseconds: 100));
    final e = await found.future.timeout(const Duration(seconds: 3));
    expect(e.port == 5555 && e.name == 'DESKTOP-TAB7');
    t.cancel();
    await sub.cancel();
  });


  print('blob transfer (PDF files)');
  Uint8List blobBytes(int n, int seed) {
    final r = math.Random(seed);
    return Uint8List.fromList([for (var i = 0; i < n; i++) r.nextInt(256)]);
  }

  Future<void> settle(List<Link> links, bool Function() cond, {int ms = 4000}) async {
    final sw = Stopwatch()..start();
    while (!cond()) {
      if (sw.elapsedMilliseconds > ms) throw StateError('blob transfer timeout');
      for (final l in links) {
        l.pump();
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  void attachPdf(SyncHub h, String nb, String hash, {int pages = 2}) {
    final d = h.notebook(nb);
    final ops = <InkOp>[];
    for (var i = 0; i < pages; i++) {
      final pg = d.addPage();
      ops
        ..add(pg)
        ..add(d.setPageBackground(pg.page!, PageBg.pdf(hash, i, width: 1200, height: 1600)));
    }
    h.localOps(nb, ops);
  }

  await test2('pdf blob streams to peer in chunks and verifies', () async {
    final ha = SyncHub('A', 'k')..blobs = MemoryBlobStore();
    final hb = SyncHub('B', 'k')..blobs = MemoryBlobStore();
    final data = blobBytes(300 * 1024 + 123, 1);
    final hash = await ha.blobs!.put(data);
    final link = Link(ha, hb)..connect();
    String? ready;
    hb.onBlobReady = (h) => ready = h;
    attachPdf(ha, 'n', hash);
    link.flushAll();
    await settle([link], () => ready != null);
    expect(ready == hash);
    final got = await hb.blobs!.read(hash, 0, data.length + 10);
    expect(got.length == data.length && sha256Hex(got) == hash);
    expect(hb.notebook('n').pdfBlobs.contains(hash));
  });
  await test2('corrupted blob is rejected, not stored, not retried in a loop', () async {
    final ha = SyncHub('A', 'k')..blobs = _EvilStore();
    final hb = SyncHub('B', 'k')..blobs = MemoryBlobStore();
    final data = blobBytes(120 * 1024, 2);
    final hash = await ha.blobs!.put(data);
    final link = Link(ha, hb)..connect();
    attachPdf(ha, 'n', hash);
    link.flushAll();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    for (var i = 0; i < 50; i++) {
      link.pump();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(!await hb.blobs!.has(hash), 'corrupt blob must not be accepted');
    expect(await hb.blobs!.partLength(hash) == 0, 'bad part must be discarded');
    final sent = link.toA.length + link.toB.length;
    for (var i = 0; i < 20; i++) {
      link.pump();
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(link.toA.length + link.toB.length == sent, 'must not keep retrying');
  });
  await test2('hostile hashes never touch storage; interrupted download resumes', () async {
    final dir = await Directory.systemTemp.createTemp('inksync_blobs');
    var threw = false;
    try {
      FileBlobStore(dir).file('../../etc/passwd');
    } on ArgumentError {
      threw = true;
    }
    expect(threw, 'path traversal must be rejected');
    final ha = SyncHub('A', 'k')..blobs = MemoryBlobStore();
    final hb = SyncHub('B', 'k')..blobs = FileBlobStore(dir);
    final data = blobBytes(200 * 1024, 3);
    final hash = await ha.blobs!.put(data);
    // B already holds the first 100000 bytes from an interrupted download
    await hb.blobs!.appendPart(hash, Uint8List.sublistView(data, 0, 100000));
    final link = Link(ha, hb)..connect();
    attachPdf(ha, 'n', '../../etc/passwd', pages: 1); // hostile reference
    attachPdf(ha, 'm', hash, pages: 1);
    link.flushAll();
    await settle([link], () => hb.sessionCount == 1);
    await settle([link], () => File('${dir.path}/$hash').existsSync());
    expect(await hb.blobs!.length(hash) == data.length);
    expect(dir.listSync().every((e) => !e.path.contains('passwd')));
    await dir.delete(recursive: true);
  });
  await test2('tablet -> PC -> phone relay delivers the blob', () async {
    final t = SyncHub('T', 'k')..blobs = MemoryBlobStore();
    final pc = SyncHub('PC', 'k')..blobs = MemoryBlobStore();
    final ph = SyncHub('P', 'k')..blobs = MemoryBlobStore();
    final hash = await t.blobs!.put(blobBytes(90 * 1024, 4));
    final l1 = Link(t, pc)..connect();
    final l2 = Link(pc, ph)..connect();
    attachPdf(t, 'n', hash, pages: 1);
    l1.flushAll();
    l2.flushAll();
    await settle([l1, l2], () => false || true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    for (var i = 0; i < 200 && !await ph.blobs!.has(hash); i++) {
      l1.flushAll();
      l2.flushAll();
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    expect(await ph.blobs!.has(hash), 'phone never received the pdf');
  });
  await test2('3 MB pdf over real WebSocket into FileBlobStore', () async {
    final dirA = await Directory.systemTemp.createTemp('ba');
    final dirB = await Directory.systemTemp.createTemp('bb');
    final pc = SyncHub('PC', 's')..blobs = FileBlobStore(dirA);
    final tab = SyncHub('TAB', 's')..blobs = FileBlobStore(dirB);
    final data = blobBytes(3 * 1024 * 1024, 5);
    final hash = await pc.blobs!.put(data);
    final server = LanServer(pc);
    await server.start(address: InternetAddress.loopbackIPv4);
    final client = LanClient(tab, Uri.parse('ws://127.0.0.1:${server.port}/'));
    client.start();
    await until(() => client.connected);
    final sw = Stopwatch()..start();
    attachPdf(pc, 'n', hash, pages: 3);
    await until(() => File('${dirB.path}/$hash').existsSync(), ms: 15000);
    print('       3 MB PDF transferred + verified in ${sw.elapsedMilliseconds}ms');
    expect(sha256Hex(File('${dirB.path}/$hash').readAsBytesSync()) == hash);
    await client.stop();
    await server.stop();
    await dirA.delete(recursive: true);
    await dirB.delete(recursive: true);
  });

  await tmp.delete(recursive: true);
  exit(finish());
}

Future<void> test2(String name, Future<void> Function() body) async {
  try {
    await body();
    test(name, () {});
  } catch (e, st) {
    test(name, () => throw StateError('$e\n${st.toString().split('\n').take(4).join('\n')}'));
  }
}

class _EvilStore extends MemoryBlobStore {
  @override
  Future<Uint8List> read(String h, int o, int n) async {
    final b = Uint8List.fromList(await super.read(h, o, n));
    if (b.isNotEmpty) b[b.length ~/ 2] ^= 0x55;
    return b;
  }
}
