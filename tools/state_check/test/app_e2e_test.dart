import 'dart:io';
import 'dart:typed_data';
import 'package:ink_core/ink_core.dart';
import '../../../apps/inksync/lib/state/app_state.dart';
import '../../../apps/inksync/lib/state/ink_controller.dart';
import 'harness.dart';

Stroke stroke(InkController c, double x) => Stroke(c.doc.nextStrokeId(), 1, const StrokeStyle(),
    [for (var i = 0; i < 20; i++) StrokePoint(x + i, i * 0.3, t: i * 8)]);

Future<void> until(bool Function() f, {int ms = 4000}) async {
  final sw = Stopwatch()..start();
  while (!f()) {
    if (sw.elapsedMilliseconds > ms) throw StateError('timeout');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<void> t2(String n, Future<void> Function() b) async {
  try {
    await b();
    test(n, () {});
  } catch (e, st) {
    test(n, () => throw StateError('$e\n${st.toString().split('\n').take(5).join('\n')}'));
  }
}

Future<void> main() async {
  final tmp = await Directory.systemTemp.createTemp('inksync_e2e');
  await t2('notebook edits survive an app restart', () async {
    final dir = Directory('${tmp.path}/a');
    var app = await AppState.create(dir);
    final f = app.createFolder('University');
    final id = app.createNotebook('Physics', template: 'grid', inFolder: f);
    app.setTags(id, ['Physics']);
    var c = app.open(id);
    for (var i = 0; i < 5; i++) {
      c.commitStroke(stroke(c, i * 30.0));
    }
    c.addPage();
    c.commitStroke(stroke(c, 0));
    app.close(id);
    await app.flush();
    // second launch from disk
    app = await AppState.create(dir);
    final nb = app.library.notebook(id)!;
    expect(nb.title == 'Physics' && nb.template == 'grid' && nb.folder == f && nb.tags.first == 'Physics');
    expect(nb.pages == 2, 'pages=${nb.pages}');
    c = app.open(id);
    expect(c.pageCount == 2);
    c.goToPage(0);
    expect(c.strokes.length == 5, 'strokes=${c.strokes.length}');
    // editing after reload must still sync-numbered correctly
    c.commitStroke(stroke(c, 500));
    await app.flush();
    app = await AppState.create(dir);
    final c2 = app.open(id)..goToPage(0);
    expect(c2.strokes.length == 6);
  });
  await t2('undo/redo and erase produce ops that persist and replay', () async {
    final dir = Directory('${tmp.path}/b');
    var app = await AppState.create(dir);
    final id = app.createNotebook('U');
    var c = app.open(id);
    final s1 = stroke(c, 0), s2 = stroke(c, 100);
    c.commitStroke(s1);
    c.commitStroke(s2);
    c.undo();
    expect(c.strokes.length == 1);
    c.redo();
    expect(c.strokes.length == 2);
    c.eraseAt(const Vec2(5, 1), 6, precision: false);
    c.endEraseGesture();
    expect(c.strokes.length == 1);
    c.undo();
    expect(c.strokes.length == 2, 'undo erase');
    await app.flush();
    app = await AppState.create(dir);
    c = app.open(id);
    expect(c.strokes.length == 2, 'after reload ${c.strokes.length}');
  });
  await t2('two AppStates sync library + strokes over LAN, live', () async {
    final pc = await AppState.create(Directory('${tmp.path}/pc'));
    final tab = await AppState.create(Directory('${tmp.path}/tab'));
    // same pairing code on both (user types PC's code on the tablet)
    final tab2 = await AppState.create(Directory('${tmp.path}/tab2'));
    expect(tab2.pairingCode != pc.pairingCode);
    await File('${tmp.path}/tab/pairing_code').writeAsString(pc.pairingCode);
    final tabP = await AppState.create(Directory('${tmp.path}/tab'));
    expect(tabP.pairingCode == pc.pairingCode && tab.replica == tabP.replica);

    await pc.startSync(host: true, deviceName: 'DESKTOP-TAB7');
    tabP.connectManually('127.0.0.1', pc.serverPort!);
    await until(() => tabP.syncConnected && pc.syncConnected);

    final id = tabP.createNotebook('Lecture 04');
    final c = tabP.open(id);
    await until(() => pc.library.notebook(id) != null);
    final pcC = pc.open(id);
    for (var i = 0; i < 10; i++) {
      c.commitStroke(stroke(c, i * 25.0));
    }
    await until(() => pcC.strokes.length == 10);
    // PC writes back
    pcC.commitStroke(stroke(pcC, 900));
    await until(() => c.strokes.length == 11);
    pc.rename(id, 'Lecture 04 - Final');
    await until(() => tabP.library.notebook(id)!.title == 'Lecture 04 - Final');
    expect(c.doc.fingerprint() == pcC.doc.fingerprint());
    await tabP.flush();
    await pc.flush();
    // PC restart: everything the tablet drew is on the PC's disk
    final pc2 = await AppState.create(Directory('${tmp.path}/pc'));
    final r = pc2.open(id);
    expect(r.strokes.length == 11, 'pc disk strokes=${r.strokes.length}');
    await tabP.stopSync();
    await pc.stopSync();
  });
  await t2('PDF import: pages, backgrounds and the file sync to the other device', () async {
    final pc = await AppState.create(Directory('${tmp.path}/pdfpc'));
    await File('${tmp.path}/pdftab').create(recursive: true).then((f) => f.delete());
    await Directory('${tmp.path}/pdftab').create(recursive: true);
    await File('${tmp.path}/pdftab/pairing_code').writeAsString(pc.pairingCode);
    final tab = await AppState.create(Directory('${tmp.path}/pdftab'));
    final pdf = File('${tmp.path}/Physics Vol 2.pdf');
    final bytes = List<int>.generate(700 * 1024, (i) => (i * 31 + i ~/ 7) & 0xFF);
    await pdf.writeAsBytes(bytes);
    const dims = [PdfPageDims(595, 842), PdfPageDims(842, 595), PdfPageDims(612, 792)];
    await pc.startSync(host: true);
    tab.connectManually('127.0.0.1', pc.serverPort!);
    await until(() => tab.syncConnected && pc.syncConnected);
    final id = await pc.importPdf(pdf, dims);
    expect(pc.library.notebook(id)!.title == 'Physics Vol 2' && pc.library.notebook(id)!.pages == 3);
    final c = pc.open(id);
    expect(c.pageCount == 3 && c.background!.kind == 1);
    near(c.pageHeight, 1200 * 842 / 595, 0.01);
    expect(c.doc.layer(0)!.name.contains('PDF'));
    await until(() => tab.library.notebook(id) != null);
    final tc = tab.open(id);
    await until(() => tc.pageCount == 3);
    final hash = tc.background!.blobHash;
    await until(() => File('${tmp.path}/pdftab/blobs/$hash').existsSync(), ms: 8000);
    expect(File('${tmp.path}/pdftab/blobs/$hash').lengthSync() == bytes.length);
    tc.goToPage(1);
    near(tc.pageWidth, 1200, 1e-6);
    near(tc.pageHeight, 1200 * 595 / 842, 0.01);
    expect(tc.background!.pdfPage == 1);
    // annotate on the tablet; PC sees it on the right PDF page
    tc.goToPage(2);
    tc.commitStroke(stroke(tc, 40));
    await until(() => (c..goToPage(2)).strokes.length == 1);
    await tab.flush();
    await pc.flush();
    // restart the tablet: pdf pages + ink come back from disk
    final tab2 = await AppState.create(Directory('${tmp.path}/pdftab'));
    final rc = tab2.open(id)..goToPage(2);
    expect(rc.strokes.length == 1 && rc.background!.pdfPage == 2 && await tab2.blobs.has(hash));
    await tab.stopSync();
    await pc.stopSync();
  });
  await t2('layers: lock blocks drawing and erasing, hide/opacity sync to the other device', () async {
    final pc = await AppState.create(Directory('${tmp.path}/lpc'));
    await Directory('${tmp.path}/ltab').create(recursive: true);
    await File('${tmp.path}/ltab/pairing_code').writeAsString(pc.pairingCode);
    final tab = await AppState.create(Directory('${tmp.path}/ltab'));
    await pc.startSync(host: true);
    tab.connectManually('127.0.0.1', pc.serverPort!);
    await until(() => tab.syncConnected && pc.syncConnected);
    final id = pc.createNotebook('Layers');
    final c = pc.open(id);
    await until(() => tab.library.notebook(id) != null);
    final tc = tab.open(id);
    c.commitStroke(stroke(c, 0));
    expect(c.strokes.length == 1);
    // lock the ink layer on the PC
    c.setLayerProps(InkController.inkLayer, const LayerProps('Ink / Handwriting', locked: true));
    c.commitStroke(stroke(c, 50));
    expect(c.strokes.length == 1, 'locked layer must reject new strokes');
    expect(!c.eraseAt(const Vec2(5, 1), 8, precision: false) && c.strokes.length == 1, 'locked layer must reject erase');
    // the tablet sees the lock and is equally blocked
    await until(() => tc.layerProps(1).locked);
    tc.commitStroke(stroke(tc, 90));
    expect(tc.strokes.length == 1 && !tc.canDraw);
    // unlock + opacity + hide on the tablet, PC follows
    tc.setLayerProps(1, const LayerProps('Ink / Handwriting', opacity: 0.4));
    await until(() => !c.layerProps(1).locked && (c.layerProps(1).opacity - 0.4).abs() < 0.01);
    expect(c.canDraw);
    c.commitStroke(stroke(c, 200));
    await until(() => tc.strokes.length == 2);
    tc.setLayerProps(1, const LayerProps('Ink / Handwriting', visible: false));
    await until(() => !c.layerProps(1).visible);
    expect(!c.canDraw);
    await tab.stopSync();
    await pc.stopSync();
  });
  await t2('audio: recording syncs with its file; tapping ink seeks; bookmarks; gc', () async {
    final pc = await AppState.create(Directory('${tmp.path}/apc'));
    await Directory('${tmp.path}/atab').create(recursive: true);
    await File('${tmp.path}/atab/pairing_code').writeAsString(pc.pairingCode);
    final tab = await AppState.create(Directory('${tmp.path}/atab'));
    await pc.startSync(host: true);
    tab.connectManually('127.0.0.1', pc.serverPort!);
    await until(() => tab.syncConnected && pc.syncConnected);
    final id = tab.createNotebook('Lecture');
    final tc = tab.open(id);
    await until(() => pc.library.notebook(id) != null);
    final pcc = pc.open(id);
    // tablet records; the stroke is written 12.5 s into the recording
    const t0 = 1700000000000;
    final session = tab.beginRecording(id, nowMs: t0);
    final s = Stroke(tc.doc.nextStrokeId(), 1, const StrokeStyle(),
        [for (var i = 0; i < 40; i++) StrokePoint(100 + i * 5.0, 200, t: i * 25)],
        startedAtMs: t0 + 12500);
    tc.commitStroke(s);
    session.bookmark('Key formula', nowMs: t0 + 12000);
    final audio = Uint8List.fromList(List.generate(400 * 1024, (i) => (i * 7 + i ~/ 13) & 0xFF));
    final rec = await tab.finishRecording(id, session, audio, title: 'Lecture 04', durationMs: 45000);
    expect(rec.durationMs == 45000);
    // PC receives recording, bookmark and (verified) audio file
    await until(() => pcc.recordings.length == 1);
    await until(() => File('${tmp.path}/apc/blobs/${rec.blobHash}').existsSync(), ms: 8000);
    expect(File('${tmp.path}/apc/blobs/${rec.blobHash}').lengthSync() == audio.length);
    expect(pc.hub.notebook(id).bookmarksOf(rec.id).single.atMs == 12000);
    // tapping the last third of the word on the PC seeks to when it was written
    final seek = pcc.seekForTap(pcc.recordings.single, const Vec2(100 + 30 * 5.0, 203));
    expect(seek == 12500 + 30 * 25, 'seek=$seek');
    expect(pcc.seekForTap(pcc.recordings.single, const Vec2(100, 900)) == null);
    // delete recording -> bookmarks gone, file collected
    pc.deleteRecording(id, rec.id);
    await until(() => tc.recordings.isEmpty);
    expect(await pc.collectGarbage() == 1 && !File('${tmp.path}/apc/blobs/${rec.blobHash}').existsSync());
    expect(await pc.collectGarbage() == 0);
    // survives restart
    await tab.flush();
    await pc.flush();
    await tab.stopSync();
    await pc.stopSync();
  });
  await tmp.delete(recursive: true);
  exit(finish());
}
