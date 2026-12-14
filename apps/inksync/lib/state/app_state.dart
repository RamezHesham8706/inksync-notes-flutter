import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:ink_core/ink_core.dart';
import 'package:ink_store/ink_store.dart';
import 'ink_controller.dart';

/// A PDF page's size in PDF points (1/72 inch), as reported by the renderer.
class PdfPageDims {
  final double width, height;
  const PdfPageDims(this.width, this.height);
}

/// Origin of an in-progress recording (see [AppState.beginRecording]).
class RecordingSession {
  final StrokeId id;
  final int startedAtMs;
  final List<(int, String)> bookmarks = [];
  RecordingSession(this.id, this.startedAtMs);

  /// Marks "now" (or [atMs] audio offset) with a label.
  void bookmark(String label, {int? nowMs}) =>
      bookmarks.add(((nowMs ?? DateTime.now().millisecondsSinceEpoch) - startedAtMs, label));
}

/// Annotation space width for PDF pages; height follows the page aspect.
const double kPdfDocWidth = 1200;

enum LibraryView { home, all, starred, trash }

/// App-wide state: library, notebook documents, persistence and LAN sync.
class AppState extends ChangeNotifier {
  final Directory root;
  final String replica;
  final String pairingCode;
  final LibraryDoc library;
  final SyncHub hub;
  final LibraryStore _libStore;
  final FileBlobStore blobs;
  final Map<String, InkController> _controllers = {};
  final Map<String, Future<void>> _writeChains = {};
  Timer? _libSaveTimer;

  LibraryView view = LibraryView.home;
  String? folder; // current folder filter (null = all)
  String? tag;
  String query = '';

  LanServer? _server;
  LanClient? _client;
  Timer? _beacon;
  StreamSubscription<dynamic>? _beaconSub;
  String? connectedPeerName;

  AppState._(this.root, this.replica, this.pairingCode, this.library, this.hub, this._libStore, this.blobs);

  static Future<AppState> create(Directory root) async {
    await root.create(recursive: true);
    Future<String> persisted(String name, String Function() make) async {
      final f = File('${root.path}/$name');
      if (await f.exists()) return (await f.readAsString()).trim();
      final v = make();
      await f.writeAsString(v, flush: true);
      return v;
    }

    final r = Random.secure();
    final replica = await persisted('replica_id', () => 'dev-${r.nextInt(1 << 32).toRadixString(36)}${r.nextInt(1 << 20).toRadixString(36)}');
    final code = await persisted('pairing_code', () => (100000 + r.nextInt(900000)).toString());
    final store = LibraryStore(root);
    final lib = await store.load(replica);
    final hub = SyncHub(replica, code);
    hub.library.merge(lib.snapshot());
    final blobs = FileBlobStore(Directory('${root.path}/blobs'));
    hub.blobs = blobs;
    final app = AppState._(root, replica, code, hub.library, hub, store, blobs);
    // Load every notebook's document so sync can serve and merge them.
    for (final nb in [...lib.notebooks(), ...lib.notebooks(trashed: true)]) {
      hub.notebooks[nb.id] = await OpLog(app._dir(nb.id)).load(replica);
    }
    hub.onRemoteOps = app._onRemoteOps;
    hub.onBlobReady = (_) => app.notifyListeners();
    hub.onRemoteLibrary = (_) {
      app._scheduleLibSave();
      app.notifyListeners();
    };
    return app;
  }

  Directory _dir(String id) => Directory('${root.path}/notebooks/$id.inknote');

  // ---- library actions (each persists + broadcasts) ----
  void _libChanged(List<LibEntry> entries) {
    hub.localLibrary(entries);
    _scheduleLibSave();
    notifyListeners();
  }

  void _scheduleLibSave() {
    _libSaveTimer?.cancel();
    _libSaveTimer = Timer(const Duration(milliseconds: 300), () => _libStore.save(library));
  }

  String createNotebook(String title, {String template = 'blank', String cover = 'navy', String? inFolder}) {
    final id = library.createNotebook(title.trim().isEmpty ? 'Untitled' : title.trim(),
        folder: inFolder ?? folder, template: template, cover: cover);
    hub.notebooks[id] = InkDocument(replica);
    // Re-send only entries of the new notebook.
    _libChanged(library.snapshot().where((e) => e.entity == 'nb:$id').toList());
    return id;
  }

  void rename(String id, String title) => _libChanged(library.rename(id, title));
  void star(String id, bool v) => _libChanged(library.star(id, v));
  void setTags(String id, List<String> t) => _libChanged(library.setTags(id, t));
  void moveNotebook(String id, String? f) => _libChanged(library.moveNotebook(id, f));
  void trash(String id) {
    _controllers.remove(id);
    _libChanged(library.trash(id));
  }

  void restore(String id) => _libChanged(library.restore(id));
  Future<void> deleteForever(String id) async {
    _controllers.remove(id);
    _libChanged(library.deleteForever(id));
    hub.notebooks.remove(id);
    final d = _dir(id);
    if (await d.exists()) await d.delete(recursive: true);
  }

  Future<void> emptyTrash() async {
    for (final n in library.notebooks(trashed: true)) {
      await deleteForever(n.id);
    }
  }

  String createFolder(String name, {String? parent}) {
    final id = library.createFolder(name, parent: parent ?? folder);
    _libChanged(library.snapshot().where((e) => e.entity == 'fo:$id').toList());
    return id;
  }

  void renameFolder(String id, String name) => _libChanged(library.renameFolder(id, name));
  void deleteFolder(String id) {
    if (folder == id) folder = null;
    _libChanged(library.deleteFolder(id));
  }

  // ---- navigation state ----
  void setView(LibraryView v) {
    view = v;
    folder = null;
    tag = null;
    query = '';
    notifyListeners();
  }

  void setFolder(String? f) {
    view = LibraryView.all;
    folder = f;
    tag = null;
    notifyListeners();
  }

  void setTag(String? t) {
    view = LibraryView.all;
    tag = t;
    folder = null;
    notifyListeners();
  }

  void setQuery(String q) {
    query = q;
    notifyListeners();
  }

  /// Notebooks to show for the current view/filter/search.
  List<NotebookMeta> visibleNotebooks() {
    if (query.trim().isNotEmpty) return library.search(query);
    switch (view) {
      case LibraryView.trash:
        return library.notebooks(trashed: true);
      case LibraryView.starred:
        return library.notebooks().where((n) => n.starred).toList();
      case LibraryView.home:
      case LibraryView.all:
        var l = library.notebooks();
        if (tag != null) l = l.where((n) => n.tags.contains(tag)).toList();
        if (folder != null) l = l.where((n) => n.folder == folder).toList();
        return l;
    }
  }

  /// Imports a PDF as a new notebook: the file is stored content-addressed,
  /// every PDF page becomes a notebook page whose background is that page.
  /// [pages] comes from the PDF renderer (sizes in points).
  Future<String> importPdf(File pdf, List<PdfPageDims> pages, {String? title}) async {
    if (pages.isEmpty) throw ArgumentError('PDF has no pages');
    final hash = await blobs.put(await pdf.readAsBytes());
    final name = title ?? pdf.uri.pathSegments.last.replaceFirst(RegExp(r'\.pdf$', caseSensitive: false), '');
    final id = createNotebook(name, template: 'pdf', cover: 'red', inFolder: folder);
    final doc = hub.notebook(id);
    final before = doc.stateVector;
    doc.setLayer(0, const LayerProps('Base PDF / Template'));
    doc.setLayer(1, const LayerProps('Ink / Handwriting'));
    for (var i = 0; i < pages.length; i++) {
      final p = pages[i];
      final h = (kPdfDocWidth * p.height / p.width);
      final pg = doc.addPage();
      doc.setPageBackground(pg.page!, PageBg.pdf(hash, i, width: kPdfDocWidth, height: h));
    }
    final ops = doc.opsSince(before);
    _persist(id, ops);
    hub.localOps(id, ops);
    _libChanged(library.touch(id, DateTime.now().millisecondsSinceEpoch, pages.length));
    return id;
  }

  // ---- audio recordings ----
  /// Starts a recording session. The audio itself is captured by the UI layer;
  /// this fixes the wall-clock origin that links strokes to audio positions.
  RecordingSession beginRecording(String notebookId, {int? nowMs}) {
    final doc = hub.notebook(notebookId);
    return RecordingSession(doc.nextStrokeId(), nowMs ?? DateTime.now().millisecondsSinceEpoch);
  }

  /// Stores the audio file and publishes the recording (+ bookmarks) to all devices.
  Future<Recording> finishRecording(String notebookId, RecordingSession s, Uint8List audio,
      {String? title, int? durationMs, int? nowMs}) async {
    final hash = await blobs.put(audio);
    final dur = durationMs ?? ((nowMs ?? DateTime.now().millisecondsSinceEpoch) - s.startedAtMs);
    final doc = hub.notebook(notebookId);
    final before = doc.stateVector;
    final rec = Recording(s.id, hash, s.startedAtMs, dur,
        title ?? 'Recording ${DateTime.fromMillisecondsSinceEpoch(s.startedAtMs).toIso8601String().substring(11, 16)}');
    doc.addRecording(rec);
    for (final m in s.bookmarks) {
      doc.addBookmark(AudioBookmark(doc.nextStrokeId(), s.id, m.$1.clamp(0, dur), m.$2));
    }
    final ops = doc.opsSince(before);
    _persist(notebookId, ops);
    hub.localOps(notebookId, ops);
    notifyListeners();
    return rec;
  }

  void addBookmark(String notebookId, StrokeId recording, int atMs, String label) {
    final doc = hub.notebook(notebookId);
    final before = doc.stateVector;
    doc.addBookmark(AudioBookmark(doc.nextStrokeId(), recording, atMs, label));
    final ops = doc.opsSince(before);
    _persist(notebookId, ops);
    hub.localOps(notebookId, ops);
    notifyListeners();
  }

  void deleteRecording(String notebookId, StrokeId id) {
    final doc = hub.notebook(notebookId);
    final before = doc.stateVector;
    doc.deleteRecording(id);
    final ops = doc.opsSince(before);
    _persist(notebookId, ops);
    hub.localOps(notebookId, ops);
    notifyListeners();
  }

  /// Deletes blob files no notebook references any more (removed recordings,
  /// trashed-forever notebooks). Partial downloads are never touched.
  Future<int> collectGarbage() async {
    final live = <String>{for (final d in hub.notebooks.values) ...d.blobRefs};
    var removed = 0;
    for (final h in await blobs.list()) {
      if (!live.contains(h)) {
        await blobs.delete(h);
        removed++;
      }
    }
    return removed;
  }

  // ---- notebooks / documents ----
  InkController open(String id) {
    return _controllers.putIfAbsent(id, () {
      final doc = hub.notebook(id);
      return InkController(doc, onOps: (ops) {
        _persist(id, ops);
        hub.localOps(id, ops);
        _touch(id, doc.pages.length);
      });
    });
  }

  void close(String id) {
    if (_controllers.containsKey(id)) _touch(id, hub.notebook(id).pages.length, force: true);
  }

  int _lastTouch = 0;
  void _touch(String id, int pages, {bool force = false}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _lastTouch < 5000) return;
    _lastTouch = now;
    _libChanged(library.touch(id, now, pages));
  }

  /// Last disk-write failure (full disk, permissions...). Surface in UI.
  Object? lastPersistError;

  void _persist(String id, List<InkOp> ops) {
    final log = OpLog(_dir(id));
    _writeChains[id] = (_writeChains[id] ?? Future.value()).then((_) async {
      try {
        await log.append(ops);
      } catch (e) {
        lastPersistError = e; // keep the chain alive; later writes still run
        notifyListeners();
      }
    });
  }

  void _onRemoteOps(String id, List<InkOp> fresh) {
    _persist(id, fresh);
    _controllers[id]?.remoteChanged();
    notifyListeners();
  }

  /// Waits for pending disk writes (call before exit/backgrounding).
  Future<void> flush() async {
    _libSaveTimer?.cancel();
    await _libStore.save(library);
    await Future.wait(_writeChains.values);
  }

  // ---- LAN sync ----
  bool get syncConnected => hub.sessionCount > 0;
  bool get syncRunning => _server != null || _client != null;

  /// PC: host + announce. Tablet: listen for the PC beacon and connect.
  Future<void> startSync({required bool host, String deviceName = 'InkSync'}) async {
    if (syncRunning) return;
    if (host) {
      final s = LanServer(hub);
      await s.start();
      _server = s;
      _beacon = LanBeacon.announce(replica: replica, name: deviceName, wsPort: s.port);
    } else {
      _beaconSub = LanBeacon.listen().listen((e) {
        if (_client != null || e.replica == replica) return;
        connectedPeerName = e.name;
        final c = LanClient(hub, Uri.parse('ws://${e.host.address}:${e.port}/'));
        _client = c..start();
        notifyListeners();
      });
    }
    Timer.periodic(const Duration(seconds: 1), (t) {
      if (!syncRunning) t.cancel();
      notifyListeners();
    });
    notifyListeners();
  }

  /// Manual pairing fallback (type the PC's IP and port).
  void connectManually(String host, int port) {
    _client?.stop();
    _client = LanClient(hub, Uri.parse('ws://$host:$port/'))..start();
    notifyListeners();
  }

  int? get serverPort => _server?.port;

  Future<void> stopSync() async {
    _beacon?.cancel();
    await _beaconSub?.cancel();
    await _client?.stop();
    await _server?.stop();
    _beacon = null;
    _beaconSub = null;
    _client = null;
    _server = null;
    notifyListeners();
  }
}
