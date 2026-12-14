import 'package:flutter/foundation.dart';
import 'package:ink_core/ink_core.dart';

enum ActiveTool { pen, highlighter, eraserStroke, eraserPrecision, lasso }

class _Action {
  final PageId page;
  final List<Stroke> added; // strokes this action added
  final List<Stroke> removed; // strokes this action removed
  _Action(this.page, this.added, this.removed);
}

/// Owns the document, tool state and undo/redo. Undo is expressed as new
/// CRDT ops (never rewinding history), so it syncs like any other edit.
class InkController extends ChangeNotifier {
  final InkDocument doc;

  /// Receives every locally produced op (persist + broadcast to peers).
  final void Function(List<InkOp> ops)? onOps;

  InkController(this.doc, {this.onOps}) {
    if (doc.pages.isEmpty) {
      final before = doc.stateVector;
      doc.addPage();
      doc.setLayer(1, const LayerProps('Ink / Handwriting'));
      _emit(before);
    }
    _page = doc.pages.first;
    _reindex();
  }

  /// Emits all ops created since [before] (a snapshot of the state vector).
  void _emit(Map<String, int> before) {
    final cb = onOps;
    if (cb == null) return;
    final ops = doc.opsSince(before);
    if (ops.isNotEmpty) cb(ops);
  }

  // ---- audio ----
  List<Recording> get recordings => doc.recordings;

  /// Audio position to jump to when the user taps the page at [p] (document
  /// coordinates) during playback of [rec]; null if nothing recorded is there.
  int? seekForTap(Recording rec, Vec2 p, {double radius = 14}) {
    final hit = strokeAtPoint(strokes, p, radius);
    return hit == null ? null : AudioTimeline(rec).seekForPoint(hit, p);
  }

  // ---- layers ----
  static const int baseLayer = 0, inkLayer = 1;

  LayerProps layerProps(int id) =>
      doc.layer(id) ?? LayerProps(id == baseLayer ? 'Base PDF / Template' : 'Ink / Handwriting');

  /// Changes name/visibility/lock/opacity of a layer (syncs like any edit).
  void setLayerProps(int id, LayerProps p) {
    final before = doc.stateVector;
    doc.setLayer(id, p);
    _emit(before);
    notifyListeners();
  }

  /// Writing is blocked while the ink layer is locked or hidden.
  bool get canDraw => layerProps(inkLayer).visible && !layerProps(inkLayer).locked;

  /// Call after remote ops were applied to [doc] by the sync layer.
  void remoteChanged() {
    if (!doc.pages.contains(_page) && doc.pages.isNotEmpty) _page = doc.pages.first;
    _reindex();
    notifyListeners();
  }

  late PageId _page;
  PageId get page => _page;

  ActiveTool tool = ActiveTool.pen;
  StrokeStyle penStyle = const StrokeStyle(pen: PenType.fountain, widthMm: 0.5);
  StrokeStyle highlighterStyle = const StrokeStyle(
      tool: ToolKind.highlighter,
      pen: PenType.ballpoint,
      colorArgb: 0xFFFFEB3B,
      widthMm: 6,
      pressureEnabled: false);

  final List<_Action> _undo = [], _redo = [];
  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// Spatial index of the current page for erasing/lasso.
  final RTree<StrokeId> _index = RTree<StrokeId>();
  final Map<StrokeId, Stroke> _byId = {};
  List<Stroke> _cache = const [];
  bool _dirty = true;

  List<Stroke> get strokes {
    if (_dirty) {
      _cache = doc.strokes(_page);
      _dirty = false;
    }
    return _cache;
  }

  void _reindex() {
    _index.clear();
    _byId.clear();
    for (final s in doc.strokes(_page)) {
      _index.insert(s.bounds, s.id);
      _byId[s.id] = s;
    }
    _dirty = true;
  }

  void setTool(ActiveTool t) {
    tool = t;
    notifyListeners();
  }

  void setPenStyle(StrokeStyle s) {
    penStyle = s;
    notifyListeners();
  }

  StrokeStyle get activeStyle =>
      tool == ActiveTool.highlighter ? highlighterStyle : penStyle;

  // ---- committing ----
  void commitStroke(Stroke s) {
    if (!canDraw) return;
    final before = doc.stateVector;
    final op = doc.addStroke(_page, s);
    _emit(before);
    final stored = op.stroke!;
    _push(_Action(_page, [stored], const []));
    _reindex();
    notifyListeners();
  }

  /// Eraser at [c] (document coords). Returns true if anything changed.
  bool eraseAt(Vec2 c, double radius, {required bool precision, List<Stroke>? batchRemoved, List<Stroke>? batchAdded}) {
    final hits = _index.search(Rect2(c.x - radius, c.y - radius, c.x + radius, c.y + radius));
    final before = doc.stateVector;
    var changed = false;
    for (final id in hits) {
      final s = _byId[id];
      if (s == null || !strokeHitsCircle(s, c, radius)) continue;
      final lp = doc.layer(s.layer);
      if (lp != null && (lp.locked || !lp.visible)) continue; // locked/hidden layers are untouchable
      doc.eraseStroke(_page, id);
      (batchRemoved ?? _pendingRemoved).add(s);
      changed = true;
      if (precision) {
        for (final piece in erasePrecision(s, c, radius)) {
          final ns = Stroke(doc.nextStrokeId(), s.layer, s.style, piece, startedAtMs: s.startedAtMs);
          final stored = doc.addStroke(_page, ns).stroke!;
          (batchAdded ?? _pendingAdded).add(stored);
        }
      }
    }
    if (changed) {
      _emit(before);
      _reindex();
      notifyListeners();
    }
    return changed;
  }

  final List<Stroke> _pendingRemoved = [], _pendingAdded = [];

  /// Call when the eraser gesture ends: one undo step per gesture.
  void endEraseGesture() {
    if (_pendingRemoved.isEmpty && _pendingAdded.isEmpty) return;
    // Pieces created then erased again within one gesture must not be undone.
    final addedAlive = _pendingAdded.where((s) => doc.hasStroke(_page, s.id)).toList();
    final removedOriginal = _pendingRemoved
        .where((s) => !_pendingAdded.any((a) => a.id == s.id))
        .toList();
    _push(_Action(_page, addedAlive, removedOriginal));
    _pendingRemoved.clear();
    _pendingAdded.clear();
    notifyListeners();
  }

  // ---- undo / redo ----
  void _push(_Action a) {
    _undo.add(a);
    _redo.clear();
  }

  void undo() {
    if (_undo.isEmpty) return;
    final a = _undo.removeLast();
    final before = doc.stateVector;
    final inverse = _apply(a, reverse: true);
    _emit(before);
    _redo.add(inverse);
    _reindex();
    notifyListeners();
  }

  void redo() {
    if (_redo.isEmpty) return;
    final a = _redo.removeLast();
    final before = doc.stateVector;
    final inverse = _apply(a, reverse: false);
    _emit(before);
    _undo.add(inverse);
    _reindex();
    notifyListeners();
  }

  /// Performs the inverse of [a]: erase what it added, re-add what it
  /// removed under fresh ids (tombstoned ids can never come back).
  _Action _apply(_Action a, {required bool reverse}) {
    for (final s in a.added) {
      doc.eraseStroke(a.page, s.id);
    }
    final revived = <Stroke>[];
    for (final s in a.removed) {
      final ns = Stroke(doc.nextStrokeId(), s.layer, s.style, s.points, startedAtMs: s.startedAtMs);
      revived.add(doc.addStroke(a.page, ns).stroke!);
    }
    return _Action(a.page, revived, a.added);
  }

  // ---- pages ----
  void addPage() {
    final before = doc.stateVector;
    _page = doc.addPage(index: doc.pages.indexOf(_page) + 1).page!;
    _emit(before);
    _undo.clear();
    _redo.clear();
    _reindex();
    notifyListeners();
  }

  void goToPage(int i) {
    final p = doc.pages;
    if (i < 0 || i >= p.length) return;
    _page = p[i];
    _undo.clear();
    _redo.clear();
    _reindex();
    notifyListeners();
  }

  /// What lies under the current page (template paper or a PDF page).
  PageBg? get background => doc.pageBackground(_page);
  double get pageWidth => background?.width ?? 1200;
  double get pageHeight => background?.height ?? 1600;

  int get pageIndex => doc.pages.indexOf(_page);
  int get pageCount => doc.pages.length;
}
