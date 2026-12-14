import 'dart:convert';
import 'package:ink_core/ink_core.dart';
import 'text_norm.dart';

/// One last-writer-wins field of one entity.
class LibEntry {
  final String entity; // 'nb:<id>' | 'fo:<id>'
  final String field;
  final String json; // JSON-encoded value
  final int lamport;
  final String replica;
  const LibEntry(this.entity, this.field, this.json, this.lamport, this.replica);
  bool newerThan(LibEntry o) =>
      lamport != o.lamport ? lamport > o.lamport : replica.compareTo(o.replica) > 0;
  Object? get value => jsonDecode(json);

  void write(ByteWriter w) {
    w.str(entity);
    w.str(field);
    w.str(json);
    w.varU(lamport);
    w.str(replica);
  }

  static LibEntry read(ByteReader r) =>
      LibEntry(r.str(), r.str(), r.str(), r.varU(), r.str());
}

class NotebookMeta {
  final String id, title, template, cover;
  final String? folder;
  final List<String> tags;
  final bool starred;
  final int? trashedAtMs;
  final int createdMs, modifiedMs, pages;
  const NotebookMeta(this.id, this.title, this.folder, this.tags, this.starred,
      this.trashedAtMs, this.template, this.cover, this.createdMs, this.modifiedMs, this.pages);
}

class FolderMeta {
  final String id, name;
  final String? parent;
  const FolderMeta(this.id, this.name, this.parent);
}

/// Library metadata as a per-field LWW map: concurrent edits to *different*
/// fields (rename on tablet, star on PC) both survive.
class LibraryDoc {
  final String replica;
  int _lamport = 0;
  final Map<String, Map<String, LibEntry>> _m = {};
  LibraryDoc(this.replica);

  // ---- raw ----
  LibEntry set(String entity, String field, Object? value) {
    final e = LibEntry(entity, field, jsonEncode(value), ++_lamport, replica);
    (_m[entity] ??= {})[field] = e;
    return e;
  }

  /// Merges remote entries; returns the ones that changed local state.
  List<LibEntry> merge(Iterable<LibEntry> es) {
    final won = <LibEntry>[];
    for (final e in es) {
      if (e.lamport > _lamport) _lamport = e.lamport;
      final cur = _m[e.entity]?[e.field];
      if (cur == null || e.newerThan(cur)) {
        (_m[e.entity] ??= {})[e.field] = e;
        won.add(e);
      }
    }
    return won;
  }

  List<LibEntry> snapshot() => [for (final f in _m.values) ...f.values];

  Object? _get(String entity, String field) => _m[entity]?[field]?.value;

  // ---- notebooks ----
  String createNotebook(String title,
      {String? folder, String template = 'blank', String cover = 'navy', int? nowMs}) {
    final id = '$replica-${_lamport + 1}';
    final en = 'nb:$id';
    set(en, 'title', title);
    set(en, 'folder', folder);
    set(en, 'tags', <String>[]);
    set(en, 'starred', false);
    set(en, 'template', template);
    set(en, 'cover', cover);
    set(en, 'created', nowMs ?? DateTime.now().millisecondsSinceEpoch);
    return id;
  }

  List<LibEntry> rename(String id, String title) => [set('nb:$id', 'title', title)];
  List<LibEntry> star(String id, bool v) => [set('nb:$id', 'starred', v)];
  List<LibEntry> setTags(String id, List<String> tags) =>
      [set('nb:$id', 'tags', (tags.toSet().toList()..sort()))];
  List<LibEntry> moveNotebook(String id, String? folder) => [set('nb:$id', 'folder', folder)];
  List<LibEntry> trash(String id, {int? nowMs}) =>
      [set('nb:$id', 'trashed', nowMs ?? DateTime.now().millisecondsSinceEpoch)];
  List<LibEntry> restore(String id) => [set('nb:$id', 'trashed', null)];
  /// Records last-edit time and page count (shown on cards, used for Recent).
  List<LibEntry> touch(String id, int nowMs, int pages) =>
      [set('nb:$id', 'modified', nowMs), set('nb:$id', 'pages', pages)];
  List<LibEntry> deleteForever(String id) => [set('nb:$id', 'deleted', true)];

  NotebookMeta? notebook(String id) {
    final en = 'nb:$id';
    final f = _m[en];
    if (f == null || !f.containsKey('created') || _get(en, 'deleted') == true) return null;
    var folder = _get(en, 'folder') as String?;
    if (folder != null && !_folderAlive(folder)) folder = null;
    return NotebookMeta(
        id,
        (_get(en, 'title') as String?) ?? '',
        folder,
        [for (final t in (_get(en, 'tags') as List? ?? const [])) t as String],
        _get(en, 'starred') == true,
        _get(en, 'trashed') as int?,
        (_get(en, 'template') as String?) ?? 'blank',
        (_get(en, 'cover') as String?) ?? 'navy',
        (_get(en, 'created') as int?) ?? 0,
        (_get(en, 'modified') as int?) ?? (_get(en, 'created') as int?) ?? 0,
        (_get(en, 'pages') as int?) ?? 1);
  }

  List<NotebookMeta> notebooks({bool trashed = false}) {
    final out = <NotebookMeta>[];
    for (final k in _m.keys) {
      if (!k.startsWith('nb:')) continue;
      final nb = notebook(k.substring(3));
      if (nb == null) continue;
      if ((nb.trashedAtMs != null) == trashed) out.add(nb);
    }
    out.sort((a, b) => b.modifiedMs.compareTo(a.modifiedMs));
    return out;
  }

  // ---- folders ----
  String createFolder(String name, {String? parent}) {
    final id = '$replica-${_lamport + 1}';
    set('fo:$id', 'name', name);
    set('fo:$id', 'parent', parent);
    return id;
  }

  List<LibEntry> renameFolder(String id, String name) => [set('fo:$id', 'name', name)];

  bool _folderAlive(String id) {
    final f = _m['fo:$id'];
    return f != null && f.containsKey('name') && _get('fo:$id', 'deleted') != true;
  }

  /// Parent with cycle/deleted-parent protection (concurrent moves can form
  /// a cycle; any folder on a cycle is shown at root so nothing is lost).
  String? parentOf(String id) {
    final p = _get('fo:$id', 'parent') as String?;
    if (p == null || !_folderAlive(p)) return null;
    var cur = p;
    final seen = <String>{id};
    while (true) {
      if (!seen.add(cur)) return null; // cycle
      final n = _get('fo:$cur', 'parent') as String?;
      if (n == null || !_folderAlive(n)) return p;
      cur = n;
    }
  }

  bool isDescendant(String folder, String ancestor) {
    var cur = parentOf(folder);
    final seen = <String>{};
    while (cur != null && seen.add(cur)) {
      if (cur == ancestor) return true;
      cur = parentOf(cur);
    }
    return false;
  }

  List<LibEntry> moveFolder(String id, String? parent) {
    if (parent != null && (parent == id || isDescendant(parent, id))) {
      throw ArgumentError('cannot move a folder into itself or its descendant');
    }
    return [set('fo:$id', 'parent', parent)];
  }

  /// Deleting a folder re-parents its children to the folder's parent.
  List<LibEntry> deleteFolder(String id) {
    final up = parentOf(id);
    final out = <LibEntry>[];
    for (final f in folders()) {
      if (f.parent == id) out.add(set('fo:${f.id}', 'parent', up));
    }
    for (final n in notebooks() + notebooks(trashed: true)) {
      if (n.folder == id) out.add(set('nb:${n.id}', 'folder', up));
    }
    out.add(set('fo:$id', 'deleted', true));
    return out;
  }

  List<FolderMeta> folders() {
    final out = <FolderMeta>[];
    for (final k in _m.keys) {
      if (!k.startsWith('fo:')) continue;
      final id = k.substring(3);
      if (!_folderAlive(id)) continue;
      out.add(FolderMeta(id, (_get(k, 'name') as String?) ?? '', parentOf(id)));
    }
    out.sort((a, b) => normalizeText(a.name).compareTo(normalizeText(b.name)));
    return out;
  }

  List<FolderMeta> childFolders(String? parent) =>
      folders().where((f) => f.parent == parent).toList();

  List<NotebookMeta> notebooksIn(String? folder) =>
      notebooks().where((n) => n.folder == folder).toList();

  /// Notebooks in [folder] and all its descendants.
  int countRecursive(String folder) {
    var n = notebooksIn(folder).length;
    for (final c in childFolders(folder)) {
      n += countRecursive(c.id);
    }
    return n;
  }

  List<String> allTags() {
    final s = <String>{};
    for (final n in notebooks()) {
      s.addAll(n.tags);
    }
    return s.toList()..sort();
  }

  /// Title/tag search. Every query token must match (prefix or substring).
  List<NotebookMeta> search(String query) {
    final toks = normalizeText(query).split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    if (toks.isEmpty) return const [];
    final out = <NotebookMeta>[];
    for (final n in notebooks()) {
      final hay = normalizeText('${n.title} ${n.tags.join(' ')}');
      if (toks.every(hay.contains)) out.add(n);
    }
    return out;
  }

  // ---- wire ----
  static List<int> encodeEntries(List<LibEntry> es) {
    final w = ByteWriter()..varU(es.length);
    for (final e in es) {
      e.write(w);
    }
    return w.toBytes();
  }

  static List<LibEntry> decodeEntries(ByteReader r) =>
      [for (var n = r.varU(), i = 0; i < n; i++) LibEntry.read(r)];
}
