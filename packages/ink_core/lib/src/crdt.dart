import 'dart:typed_data';
import 'codec.dart';
import 'stroke.dart';

typedef PageId = StrokeId;

/// Operation identity: per-replica sequence number (1-based, gap-free).
class OpId {
  final String replica;
  final int seq;
  const OpId(this.replica, this.seq);
  @override
  bool operator ==(Object o) => o is OpId && o.replica == replica && o.seq == seq;
  @override
  int get hashCode => Object.hash(replica, seq);
  @override
  String toString() => '$replica#$seq';
}

/// Layer properties (last-writer-wins per layer).
class LayerProps {
  final String name;
  final bool visible, locked;
  final double opacity; // 0..1
  const LayerProps(this.name, {this.visible = true, this.locked = false, this.opacity = 1.0});
  @override
  bool operator ==(Object o) =>
      o is LayerProps &&
      o.name == name &&
      o.visible == visible &&
      o.locked == locked &&
      (o.opacity - opacity).abs() < 1 / 255;
  @override
  int get hashCode => Object.hash(name, visible, locked, (opacity * 255).round());
  @override
  String toString() => 'Layer($name,v=$visible,l=$locked,o=$opacity)';
}

/// Fractional position keys for page ordering: lexicographic lists of
/// 16-bit digits; a shorter prefix sorts first. Always room between two keys.
const int _kBase = 65536;

int compareKeys(List<int> a, List<int> b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  return a.length.compareTo(b.length);
}

List<int> keyBetween(List<int>? a, List<int>? b) {
  final lo = a ?? const <int>[];
  if (b != null && compareKeys(lo, b) >= 0) {
    throw ArgumentError('keyBetween requires a < b');
  }
  final out = <int>[];
  var tight = b != null;
  for (var i = 0;; i++) {
    final ai = i < lo.length ? lo[i] : 0;
    final bi = (tight && i < b!.length) ? b[i] : _kBase;
    if (bi - ai > 1) {
      out.add((ai + bi) ~/ 2);
      return out;
    }
    out.add(ai);
    if (bi > ai) tight = false;
  }
}

/// What sits under a page's ink. Sizes are in document units (the page's
/// annotation coordinate space), independent of the PDF's own point size.
class PageBg {
  /// 0 = blank/template, 1 = PDF page.
  final int kind;
  final String template; // for kind 0: 'blank' | 'grid' | ...
  final String blobHash; // for kind 1: sha256 of the PDF file
  final int pdfPage; // 0-based index inside the PDF
  final double width, height;
  const PageBg.template(this.template, {this.width = 1200, this.height = 1600})
      : kind = 0,
        blobHash = '',
        pdfPage = 0;
  const PageBg.pdf(this.blobHash, this.pdfPage, {required this.width, required this.height})
      : kind = 1,
        template = '';
  @override
  bool operator ==(Object o) =>
      o is PageBg &&
      o.kind == kind &&
      o.template == template &&
      o.blobHash == blobHash &&
      o.pdfPage == pdfPage &&
      (o.width - width).abs() < 0.01 &&
      (o.height - height).abs() < 0.01;
  @override
  int get hashCode => Object.hash(kind, template, blobHash, pdfPage);
  @override
  String toString() => kind == 1 ? 'PDF($blobHash#$pdfPage ${width}x$height)' : 'Paper($template)';
}

/// An audio recording linked to the strokes written while it ran.
/// [startedAtMs] is wall-clock time (ms since epoch) of the first audio sample;
/// strokes carry the same clock in `Stroke.startedAtMs`, which is what links them.
class Recording {
  final StrokeId id;
  final String blobHash; // sha256 of the audio file
  final int startedAtMs, durationMs;
  final String title;
  const Recording(this.id, this.blobHash, this.startedAtMs, this.durationMs, this.title);
}

class AudioBookmark {
  final StrokeId id, recording;
  final int atMs; // offset inside the recording
  final String label;
  const AudioBookmark(this.id, this.recording, this.atMs, this.label);
}

// New kinds are only ever appended: the index is part of the wire format.
enum OpKind {
  addStroke,
  eraseStroke,
  addPage,
  deletePage,
  movePage,
  setLayer,
  setPageBg,
  addRecording,
  deleteRecording,
  addBookmark,
  deleteBookmark
}

class InkOp {
  final OpId id;
  final int lamport;
  final OpKind kind;
  final PageId? page;
  final Stroke? stroke;
  final StrokeId? target;
  final List<int>? key;
  final int layerId;
  final LayerProps? layer;
  final PageBg? bg;
  final Recording? rec;
  final AudioBookmark? bookmark;
  const InkOp._(this.id, this.lamport, this.kind,
      {this.page,
      this.stroke,
      this.target,
      this.key,
      this.layerId = 0,
      this.layer,
      this.bg,
      this.rec,
      this.bookmark});

  void write(ByteWriter w) {
    w.str(id.replica);
    w.varU(id.seq);
    w.varU(lamport);
    w.u8(kind.index);
    void pid(PageId p) {
      w.varU(p.lamport);
      w.str(p.replica);
    }

    void k(List<int> key) {
      w.varU(key.length);
      for (final d in key) {
        w.varU(d);
      }
    }

    switch (kind) {
      case OpKind.addStroke:
        pid(page!);
        writeStroke(w, stroke!);
      case OpKind.eraseStroke:
        pid(page!);
        pid(target!);
      case OpKind.addPage:
      case OpKind.movePage:
        pid(page!);
        k(key!);
      case OpKind.deletePage:
        pid(page!);
      case OpKind.setLayer:
        w.varU(layerId);
        w.str(layer!.name);
        w.u8((layer!.visible ? 1 : 0) | (layer!.locked ? 2 : 0));
        w.u8((layer!.opacity.clamp(0.0, 1.0) * 255).round());
      case OpKind.setPageBg:
        pid(page!);
        w.u8(bg!.kind);
        w.str(bg!.template);
        w.str(bg!.blobHash);
        w.varU(bg!.pdfPage);
        w.f32(bg!.width);
        w.f32(bg!.height);
      case OpKind.addRecording:
        pid(rec!.id);
        w.str(rec!.blobHash);
        w.varU(rec!.startedAtMs);
        w.varU(rec!.durationMs);
        w.str(rec!.title);
      case OpKind.deleteRecording:
      case OpKind.deleteBookmark:
        pid(target!);
      case OpKind.addBookmark:
        pid(bookmark!.id);
        pid(bookmark!.recording);
        w.varU(bookmark!.atMs);
        w.str(bookmark!.label);
    }
  }

  static InkOp read(ByteReader r) {
    final id = OpId(r.str(), r.varU());
    final lam = r.varU();
    final kind = OpKind.values[r.u8()];
    PageId pid() => StrokeId(r.varU(), r.str());
    List<int> key() => [for (var n = r.varU(), i = 0; i < n; i++) r.varU()];
    switch (kind) {
      case OpKind.addStroke:
        final p = pid();
        return InkOp._(id, lam, kind, page: p, stroke: readStroke(r));
      case OpKind.eraseStroke:
        final p = pid();
        return InkOp._(id, lam, kind, page: p, target: pid());
      case OpKind.addPage:
      case OpKind.movePage:
        final p = pid();
        return InkOp._(id, lam, kind, page: p, key: key());
      case OpKind.deletePage:
        return InkOp._(id, lam, kind, page: pid());
      case OpKind.setLayer:
        final lid = r.varU();
        final name = r.str();
        final f = r.u8();
        final o = r.u8() / 255.0;
        return InkOp._(id, lam, kind,
            layerId: lid,
            layer: LayerProps(name, visible: f & 1 != 0, locked: f & 2 != 0, opacity: o));
      case OpKind.setPageBg:
        final p = pid();
        final k = r.u8();
        final tpl = r.str();
        final hash = r.str();
        final pg = r.varU();
        final w = r.f32(), h = r.f32();
        return InkOp._(id, lam, kind,
            page: p,
            bg: k == 1
                ? PageBg.pdf(hash, pg, width: w, height: h)
                : PageBg.template(tpl, width: w, height: h));
      case OpKind.addRecording:
        final rid = pid();
        return InkOp._(id, lam, kind, rec: Recording(rid, r.str(), r.varU(), r.varU(), r.str()));
      case OpKind.deleteRecording:
      case OpKind.deleteBookmark:
        return InkOp._(id, lam, kind, target: pid());
      case OpKind.addBookmark:
        final bid = pid();
        final recId = pid();
        return InkOp._(id, lam, kind, bookmark: AudioBookmark(bid, recId, r.varU(), r.str()));
    }
  }
}

class _PageState {
  List<int> key;
  StrokeId keyStamp; // (lamport, replica) of the op that set key
  bool deleted = false;
  bool exists = false;
  PageBg? bg;
  StrokeId bgStamp = const StrokeId(0, '');
  _PageState(this.key, this.keyStamp);
}

/// Operation-based CRDT for an ink document.
/// - strokes: 2P-set per page (erase commutes with add via tombstones)
/// - pages: set of pages ordered by LWW fractional keys; deletion is a tombstone
/// - layers: LWW register per layer id
/// Delivery is idempotent, per-replica gap-buffered, and order-insensitive
/// across replicas.
class InkDocument {
  final String replica;
  int _lamport = 0;
  int _seq = 0;
  final Map<String, int> _applied = {};
  final Map<OpId, InkOp> _pending = {};
  final Map<String, List<InkOp>> _log = {};
  final Map<PageId, Map<StrokeId, Stroke>> _strokes = {};
  final Map<PageId, _PageState> _pages = {};
  final Set<StrokeId> _tombstones = {};
  final Map<int, (LayerProps, StrokeId)> _layers = {};
  final Map<StrokeId, Recording> _recordings = {};
  final Map<StrokeId, AudioBookmark> _bookmarks = {};
  final Set<StrokeId> _audioTombstones = {};

  InkDocument(this.replica);

  int get lamport => _lamport;

  StrokeId nextStrokeId() => StrokeId(++_lamport, replica);

  // ---- queries ----
  /// Visible pages in order.
  List<PageId> get pages {
    final l = _pages.entries.where((e) => e.value.exists && !e.value.deleted).toList()
      ..sort((a, b) {
        final c = compareKeys(a.value.key, b.value.key);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    return [for (final e in l) e.key];
  }

  List<Stroke> strokes(PageId page) {
    final m = _strokes[page];
    if (m == null) return const [];
    return m.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  }

  bool hasStroke(PageId page, StrokeId id) => _strokes[page]?.containsKey(id) ?? false;
  LayerProps? layer(int id) => _layers[id]?.$1;

  // ---- local edits ----
  /// The stroke is canonicalised through the wire quantisation so the
  /// originating replica holds exactly the bytes every peer will receive.
  InkOp addStroke(PageId page, Stroke s) =>
      _local(OpKind.addStroke, page: page, stroke: _canon(s));

  static Stroke _canon(Stroke s) {
    final w = ByteWriter();
    writeStroke(w, s);
    return readStroke(ByteReader(w.toBytes()));
  }
  InkOp eraseStroke(PageId page, StrokeId id) =>
      _local(OpKind.eraseStroke, page: page, target: id);

  /// Inserts a new page at [index] (default: end) among visible pages.
  InkOp addPage({int? index}) {
    final vis = pages;
    final i = (index ?? vis.length).clamp(0, vis.length);
    final key = _keyAt(vis, i);
    return _local(OpKind.addPage, page: nextStrokeId(), key: key);
  }

  InkOp deletePage(PageId page) => _local(OpKind.deletePage, page: page);

  /// Moves [page] so that it ends up at [toIndex] in the visible order.
  InkOp movePage(PageId page, int toIndex) {
    final vis = pages.where((p) => p != page).toList();
    final i = toIndex.clamp(0, vis.length);
    return _local(OpKind.movePage, page: page, key: _keyAt(vis, i));
  }

  /// Sets what lies beneath a page's ink (template paper or a PDF page).
  InkOp setPageBackground(PageId page, PageBg bg) =>
      _local(OpKind.setPageBg, page: page, bg: _canonBg(bg));

  static PageBg _canonBg(PageBg b) => b.kind == 1
      ? PageBg.pdf(b.blobHash, b.pdfPage, width: _f32(b.width), height: _f32(b.height))
      : PageBg.template(b.template, width: _f32(b.width), height: _f32(b.height));
  static double _f32(double v) => (ByteData(4)..setFloat32(0, v)).getFloat32(0);

  PageBg? pageBackground(PageId page) => _pages[page]?.bg;

  // ---- audio ----
  InkOp addRecording(Recording r) => _local(OpKind.addRecording, rec: r);
  InkOp deleteRecording(StrokeId id) => _local(OpKind.deleteRecording, target: id);
  InkOp addBookmark(AudioBookmark b) => _local(OpKind.addBookmark, bookmark: b);
  InkOp deleteBookmark(StrokeId id) => _local(OpKind.deleteBookmark, target: id);

  List<Recording> get recordings =>
      _recordings.values.toList()..sort((a, b) => a.startedAtMs != b.startedAtMs ? a.startedAtMs.compareTo(b.startedAtMs) : a.id.compareTo(b.id));

  List<AudioBookmark> bookmarksOf(StrokeId recording) =>
      _bookmarks.values.where((b) => b.recording == recording).toList()
        ..sort((a, b) => a.atMs.compareTo(b.atMs));

  /// Every blob (PDF or audio) this notebook needs on disk.
  Set<String> get blobRefs => {...pdfBlobs, for (final r in _recordings.values) r.blobHash};

  /// All PDF blob hashes referenced by visible or hidden pages.
  Set<String> get pdfBlobs => {
        for (final p in _pages.values)
          if (p.bg != null && p.bg!.kind == 1) p.bg!.blobHash
      };

  InkOp setLayer(int layerId, LayerProps props) => _local(OpKind.setLayer,
      layerId: layerId,
      layer: LayerProps(props.name,
          visible: props.visible,
          locked: props.locked,
          opacity: (props.opacity.clamp(0.0, 1.0) * 255).round() / 255.0));

  List<int> _keyAt(List<PageId> vis, int i) {
    final before = i > 0 ? _pages[vis[i - 1]]!.key : null;
    final after = i < vis.length ? _pages[vis[i]]!.key : null;
    // Equal keys can exist after concurrent edits; fall back to appending
    // after `before` only when order is degenerate.
    if (before != null && after != null && compareKeys(before, after) >= 0) {
      return keyBetween(before, null);
    }
    return keyBetween(before, after);
  }

  InkOp _local(OpKind kind,
      {PageId? page, Stroke? stroke, StrokeId? target, List<int>? key, int layerId = 0, LayerProps? layer, PageBg? bg, Recording? rec, AudioBookmark? bookmark}) {
    final op = InkOp._(OpId(replica, ++_seq), ++_lamport, kind,
        page: page, stroke: stroke, target: target, key: key, layerId: layerId, layer: layer, bg: bg, rec: rec, bookmark: bookmark);
    _log.putIfAbsent(replica, () => []).add(op);
    _applied[replica] = op.id.seq;
    _effect(op);
    return op;
  }

  /// Replaces strokes (e.g. after a lasso move/scale/recolour) as erase+add
  /// of fresh ids. Returns the ops for broadcast.
  List<InkOp> replaceStrokes(PageId page, List<StrokeId> remove, List<Stroke> add) =>
      [for (final r in remove) eraseStroke(page, r), for (final s in add) addStroke(page, s)];

  // ---- effects ----
  void _effect(InkOp op) {
    if (op.lamport > _lamport) _lamport = op.lamport;
    final stamp = StrokeId(op.lamport, op.id.replica);
    switch (op.kind) {
      case OpKind.addStroke:
        final s = op.stroke!;
        if (s.id.lamport > _lamport) _lamport = s.id.lamport;
        if (_tombstones.contains(s.id)) return;
        (_strokes[op.page!] ??= {})[s.id] = s;
      case OpKind.eraseStroke:
        _tombstones.add(op.target!);
        _strokes[op.page!]?.remove(op.target);
      case OpKind.addPage:
        if (op.page!.lamport > _lamport) _lamport = op.page!.lamport;
        _setKey(op.page!, op.key!, stamp, create: true);
      case OpKind.movePage:
        _setKey(op.page!, op.key!, stamp, create: false);
      case OpKind.deletePage:
        (_pages[op.page!] ??= _PageState(const [], const StrokeId(0, ''))).deleted = true;
      case OpKind.setPageBg:
        final p = _pages[op.page!] ??= _PageState(const [], const StrokeId(0, ''));
        if (p.bgStamp.compareTo(stamp) < 0) {
          p.bg = op.bg;
          p.bgStamp = stamp;
        }
      case OpKind.addRecording:
        if (!_audioTombstones.contains(op.rec!.id)) _recordings[op.rec!.id] = op.rec!;
      case OpKind.deleteRecording:
        _audioTombstones.add(op.target!);
        _recordings.remove(op.target);
        _bookmarks.removeWhere((_, b) => b.recording == op.target);
      case OpKind.addBookmark:
        final b = op.bookmark!;
        if (!_audioTombstones.contains(b.id) && !_audioTombstones.contains(b.recording)) _bookmarks[b.id] = b;
      case OpKind.deleteBookmark:
        _audioTombstones.add(op.target!);
        _bookmarks.remove(op.target);
      case OpKind.setLayer:
        final cur = _layers[op.layerId];
        if (cur == null || cur.$2.compareTo(stamp) < 0) {
          _layers[op.layerId] = (op.layer!, stamp);
        }
    }
  }

  void _setKey(PageId id, List<int> key, StrokeId stamp, {required bool create}) {
    final p = _pages[id] ??= _PageState(const [], const StrokeId(0, ''));
    if (create) p.exists = true;
    if (p.keyStamp.compareTo(stamp) < 0) {
      p.key = key;
      p.keyStamp = stamp;
    }
  }

  // ---- delivery ----
  bool apply(InkOp op) {
    final have = _applied[op.id.replica] ?? 0;
    if (op.id.seq <= have) return false;
    if (op.id.seq > have + 1) {
      _pending[op.id] = op;
      return false;
    }
    _deliver(op);
    var next = OpId(op.id.replica, op.id.seq + 1);
    while (_pending.containsKey(next)) {
      _deliver(_pending.remove(next)!);
      next = OpId(next.replica, next.seq + 1);
    }
    return true;
  }

  void _deliver(InkOp op) {
    _log.putIfAbsent(op.id.replica, () => []).add(op);
    _applied[op.id.replica] = op.id.seq;
    // Replaying our own history (e.g. loaded from disk) must resume numbering.
    if (op.id.replica == replica && op.id.seq > _seq) _seq = op.id.seq;
    _effect(op);
  }

  Map<String, int> get stateVector => Map.unmodifiable(_applied);

  /// Ops buffered because an earlier op from the same replica is missing.
  bool get hasGaps => _pending.isNotEmpty;

  List<InkOp> opsSince(Map<String, int> peer) {
    final out = <InkOp>[];
    _log.forEach((rep, ops) {
      final from = peer[rep] ?? 0;
      if (from < ops.length) out.addAll(ops.sublist(from));
    });
    return out;
  }

  /// Canonical visible-state digest (equal on all converged replicas).
  String fingerprint() {
    final b = StringBuffer();
    for (final p in pages) {
      b.write('P$p[');
      for (final s in strokes(p)) {
        b.write('${s.id},');
      }
      b.write('];');
    }
    for (final p in pages) {
      final bg = _pages[p]!.bg;
      if (bg != null) b.write('B$p=$bg;');
    }
    for (final r in recordings) {
      b.write('R${r.id}=${r.blobHash}@${r.startedAtMs}+${r.durationMs};');
      for (final m in bookmarksOf(r.id)) {
        b.write('M${m.id}@${m.atMs}:${m.label};');
      }
    }
    for (final k in (_layers.keys.toList()..sort())) {
      b.write('L$k=${_layers[k]!.$1};');
    }
    return b.toString();
  }

  static Uint8List encodeOps(List<InkOp> ops) {
    final w = ByteWriter()..varU(ops.length);
    for (final o in ops) {
      o.write(w);
    }
    return w.toBytes();
  }

  static List<InkOp> decodeOps(Uint8List bytes) {
    final r = ByteReader(bytes);
    final n = r.varU();
    return [for (var i = 0; i < n; i++) InkOp.read(r)];
  }
}
