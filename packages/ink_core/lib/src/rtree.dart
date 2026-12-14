import 'geometry.dart';

class _Entry<T> {
  Rect2 rect;
  final T? item;
  final _Node<T>? child;
  _Entry.leaf(this.rect, T this.item) : child = null;
  _Entry.branch(_Node<T> c)
      : rect = c.mbr(),
        item = null,
        child = c;
}

class _Node<T> {
  final bool leaf;
  final List<_Entry<T>> entries = [];
  _Node(this.leaf);
  Rect2 mbr() {
    var r = Rect2.empty;
    for (final e in entries) {
      r = r.union(e.rect);
    }
    return r;
  }
}

/// Dynamic R-Tree (Guttman, quadratic split) for stroke bounding boxes.
/// Insert/remove/query are O(log n) on typical data.
class RTree<T> {
  final int maxEntries, minEntries;
  _Node<T> _root = _Node<T>(true);
  int _size = 0;
  RTree({this.maxEntries = 9})
      : minEntries = (maxEntries * 0.4).floor().clamp(1, maxEntries ~/ 2);

  int get size => _size;

  void insert(Rect2 rect, T item) {
    _insertEntry(_Entry<T>.leaf(rect, item), 0);
    _size++;
  }

  // level 0 = leaf level.
  void _insertEntry(_Entry<T> entry, int level) {
    final path = <_Node<T>>[];
    var node = _root;
    var depth = _height() - 1; // leaf has depth 0
    while (depth > level) {
      path.add(node);
      _Entry<T> best = node.entries.first;
      var bestEnl = double.infinity, bestArea = double.infinity;
      for (final e in node.entries) {
        final enl = e.rect.enlargementFor(entry.rect);
        if (enl < bestEnl || (enl == bestEnl && e.rect.area < bestArea)) {
          best = e;
          bestEnl = enl;
          bestArea = e.rect.area;
        }
      }
      node = best.child!;
      depth--;
    }
    node.entries.add(entry);
    _Node<T>? split;
    if (node.entries.length > maxEntries) split = _split(node);
    // Propagate upward.
    var child = node;
    for (var i = path.length - 1; i >= 0; i--) {
      final parent = path[i];
      for (final e in parent.entries) {
        if (identical(e.child, child)) e.rect = child.mbr();
      }
      if (split != null) {
        parent.entries.add(_Entry<T>.branch(split));
        split = parent.entries.length > maxEntries ? _split(parent) : null;
      }
      child = parent;
    }
    if (split != null) {
      final newRoot = _Node<T>(false);
      newRoot.entries.add(_Entry<T>.branch(_root));
      newRoot.entries.add(_Entry<T>.branch(split));
      _root = newRoot;
    }
  }

  int _height() {
    var h = 1;
    var n = _root;
    while (!n.leaf) {
      n = n.entries.first.child!;
      h++;
    }
    return h;
  }

  _Node<T> _split(_Node<T> node) {
    final all = List<_Entry<T>>.of(node.entries);
    // Pick seeds: pair wasting the most area.
    var s1 = 0, s2 = 1;
    var worst = -double.infinity;
    for (var i = 0; i < all.length; i++) {
      for (var j = i + 1; j < all.length; j++) {
        final d = all[i].rect.union(all[j].rect).area -
            all[i].rect.area -
            all[j].rect.area;
        if (d > worst) {
          worst = d;
          s1 = i;
          s2 = j;
        }
      }
    }
    final g1 = <_Entry<T>>[all[s1]];
    final g2 = <_Entry<T>>[all[s2]];
    var r1 = all[s1].rect, r2 = all[s2].rect;
    final rest = <_Entry<T>>[
      for (var i = 0; i < all.length; i++)
        if (i != s1 && i != s2) all[i]
    ];
    while (rest.isNotEmpty) {
      if (g1.length + rest.length == minEntries) {
        g1.addAll(rest);
        break;
      }
      if (g2.length + rest.length == minEntries) {
        g2.addAll(rest);
        break;
      }
      // Pick entry with greatest preference.
      var bi = 0;
      var bd = -1.0;
      for (var i = 0; i < rest.length; i++) {
        final d = (r1.enlargementFor(rest[i].rect) -
                r2.enlargementFor(rest[i].rect))
            .abs();
        if (d > bd) {
          bd = d;
          bi = i;
        }
      }
      final e = rest.removeAt(bi);
      final e1 = r1.enlargementFor(e.rect), e2 = r2.enlargementFor(e.rect);
      final to1 = e1 < e2 ||
          (e1 == e2 && (r1.area < r2.area || (r1.area == r2.area && g1.length <= g2.length)));
      if (to1) {
        g1.add(e);
        r1 = r1.union(e.rect);
      } else {
        g2.add(e);
        r2 = r2.union(e.rect);
      }
    }
    node.entries
      ..clear()
      ..addAll(g1);
    final sibling = _Node<T>(node.leaf)..entries.addAll(g2);
    return sibling;
  }

  /// All items whose rectangle intersects [query].
  List<T> search(Rect2 query) {
    final out = <T>[];
    void walk(_Node<T> n) {
      for (final e in n.entries) {
        if (!e.rect.intersects(query)) continue;
        if (n.leaf) {
          out.add(e.item as T);
        } else {
          walk(e.child!);
        }
      }
    }

    if (_size > 0) walk(_root);
    return out;
  }

  /// Removes the entry equal to [item] whose rect intersects [hint].
  bool remove(Rect2 hint, T item) {
    final orphans = <(_Entry<T>, int)>[]; // entry + level
    bool rec(_Node<T> n, int level) {
      if (n.leaf) {
        for (var i = 0; i < n.entries.length; i++) {
          if (n.entries[i].item == item) {
            n.entries.removeAt(i);
            return true;
          }
        }
        return false;
      }
      for (var i = 0; i < n.entries.length; i++) {
        final e = n.entries[i];
        if (!e.rect.intersects(hint)) continue;
        if (rec(e.child!, level - 1)) {
          if (e.child!.entries.length < minEntries) {
            // Underflow: dissolve child, reinsert its entries later.
            n.entries.removeAt(i);
            for (final oe in e.child!.entries) {
              orphans.add((oe, level - 1));
            }
          } else {
            e.rect = e.child!.mbr();
          }
          return true;
        }
      }
      return false;
    }

    if (_size == 0) return false;
    final h = _height();
    if (!rec(_root, h - 1)) return false;
    _size--;
    for (final (e, lvl) in orphans) {
      _insertEntry(e, lvl);
    }
    // Shrink root.
    while (!_root.leaf && _root.entries.length == 1) {
      _root = _root.entries.first.child!;
    }
    if (_size == 0) _root = _Node<T>(true);
    return true;
  }

  void clear() {
    _root = _Node<T>(true);
    _size = 0;
  }
}
