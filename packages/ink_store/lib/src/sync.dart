import 'dart:async';
import 'dart:typed_data';
import 'package:ink_core/ink_core.dart';
import 'blob_store.dart';
import 'library.dart';

const int kProtocolVersion = 1;

// Wire order is the protocol: only ever append.
enum _Msg { hello, stateVector, ops, library, blobReq, blobChunk, blobMissing, blobHave }

const int kBlobChunk = 48 * 1024;

/// Everything a device syncs: notebooks (by id) and the library metadata.
class SyncHub {
  final String replica;
  final String pairingCode;
  final Map<String, InkDocument> notebooks = {};
  final LibraryDoc library;
  final List<SyncSession> _sessions = [];

  /// Storage for imported PDFs; null disables blob transfer.
  BlobStore? blobs;

  /// A blob finished downloading and verified (UI can now render it).
  void Function(String hash)? onBlobReady;

  /// Called after remote data changed local state (persist + refresh UI).
  void Function(String notebookId, List<InkOp> fresh)? onRemoteOps;
  void Function(List<LibEntry> changed)? onRemoteLibrary;

  SyncHub(this.replica, this.pairingCode) : library = LibraryDoc(replica);

  InkDocument notebook(String id) => notebooks.putIfAbsent(id, () => InkDocument(replica));

  void attach(SyncSession s) => _sessions.add(s);
  void detach(SyncSession s) => _sessions.remove(s);
  int get sessionCount => _sessions.length;

  /// Call after local edits so they stream to every connected peer.
  void localOps(String notebookId, List<InkOp> ops) {
    for (final s in _sessions) {
      s.enqueueOps(notebookId, ops);
    }
  }

  void localLibrary(List<LibEntry> entries) {
    for (final s in _sessions) {
      s.enqueueLibrary(entries);
    }
  }

  void blobArrived(String hash) {
    onBlobReady?.call(hash);
    for (final s in _sessions) {
      s.scanBlobs();
      s.announceBlob(hash);
    }
  }

  void _relayOps(SyncSession from, String nb, List<InkOp> ops) {
    for (final s in _sessions) {
      if (!identical(s, from)) s.enqueueOps(nb, ops);
    }
  }

  void _relayLibrary(SyncSession from, List<LibEntry> es) {
    for (final s in _sessions) {
      if (!identical(s, from)) s.enqueueLibrary(es);
    }
  }
}

/// Transport-agnostic sync state machine for one peer link.
///
/// Handshake: both sides send HELLO (+pairing code), then for every notebook
/// a state vector (wantReply) and a full library snapshot. A received state
/// vector is answered with the missing ops (and our own vector if asked), so
/// two round trips converge any divergence, including after offline edits.
/// Live edits are batched and flushed every [flushEvery] (50 ms by default).
class SyncSession {
  final SyncHub hub;
  final void Function(Uint8List frame) _send;
  final void Function(String reason)? onRejected;
  final Duration flushEvery;
  bool _peerOk = false;
  bool closed = false;
  String? peerReplica;
  Timer? _timer;
  final Set<String> _inflight = {};
  final Set<String> _failed = {}; // hashes that failed verification this session
  final Map<String, List<InkOp>> _outOps = {};
  final List<LibEntry> _outLib = [];

  SyncSession(this.hub, this._send, {this.flushEvery = const Duration(milliseconds: 50), this.onRejected}) {
    hub.attach(this);
  }

  bool get ready => _peerOk;

  void start() {
    final w = ByteWriter()
      ..u8(_Msg.hello.index)
      ..varU(kProtocolVersion)
      ..str(hub.replica)
      ..str(hub.pairingCode);
    _send(w.toBytes());
    for (final e in hub.notebooks.entries) {
      _sendSv(e.key, e.value, wantReply: true);
    }
    _sendLibrary(hub.library.snapshot());
  }

  void close() {
    closed = true;
    _timer?.cancel();
    hub.detach(this);
  }

  void _sendSv(String nb, InkDocument d, {required bool wantReply}) {
    final sv = d.stateVector;
    final w = ByteWriter()
      ..u8(_Msg.stateVector.index)
      ..str(nb)
      ..u8(wantReply ? 1 : 0)
      ..varU(sv.length);
    sv.forEach((r, s) {
      w
        ..str(r)
        ..varU(s);
    });
    _send(w.toBytes());
  }

  void _sendOps(String nb, List<InkOp> ops) {
    if (ops.isEmpty) return;
    // Chunk so frames stay modest even for a first full sync.
    const maxPerFrame = 400;
    for (var i = 0; i < ops.length; i += maxPerFrame) {
      final chunk = ops.sublist(i, i + maxPerFrame > ops.length ? ops.length : i + maxPerFrame);
      final w = ByteWriter()
        ..u8(_Msg.ops.index)
        ..str(nb);
      final body = InkDocument.encodeOps(chunk);
      w.varU(body.length);
      final b = BytesBuilder(copy: false)..add(w.toBytes())..add(body);
      _send(b.toBytes());
    }
  }

  void _sendLibrary(List<LibEntry> es) {
    if (es.isEmpty) return;
    final w = ByteWriter()..u8(_Msg.library.index);
    final body = LibraryDoc.encodeEntries(es);
    final b = BytesBuilder(copy: false)..add(w.toBytes())..add(body);
    _send(b.toBytes());
  }

  // ---- outbound batching ----
  void enqueueOps(String nb, List<InkOp> ops) {
    if (!_peerOk || closed) return;
    (_outOps[nb] ??= []).addAll(ops);
    _schedule();
  }

  void enqueueLibrary(List<LibEntry> es) {
    if (!_peerOk || closed) return;
    _outLib.addAll(es);
    _schedule();
  }

  void _schedule() {
    _timer ??= Timer(flushEvery, flush);
  }

  /// Sends everything queued now (tests call this directly).
  void flush() {
    _timer?.cancel();
    _timer = null;
    if (closed) return;
    final ops = Map<String, List<InkOp>>.of(_outOps);
    _outOps.clear();
    ops.forEach(_sendOps);
    if (_outLib.isNotEmpty) {
      final es = List<LibEntry>.of(_outLib);
      _outLib.clear();
      _sendLibrary(es);
    }
  }

  // ---- inbound ----
  void onFrame(Uint8List frame) {
    if (closed) return;
    try {
      _handle(frame);
    } on FormatException {
      // malformed frame from a buggy/hostile peer: drop it, keep the link
    } on RangeError {
      // same
    }
  }

  void _handle(Uint8List frame) {
    final r = ByteReader(frame);
    final kind = r.u8();
    if (kind >= _Msg.values.length) return;
    final t = _Msg.values[kind];
    if (t == _Msg.hello) {
      final ver = r.varU();
      final rep = r.str();
      final code = r.str();
      if (ver != kProtocolVersion) {
        onRejected?.call('protocol version $ver != $kProtocolVersion');
        return;
      }
      if (code != hub.pairingCode) {
        onRejected?.call('pairing code mismatch');
        return;
      }
      peerReplica = rep;
      _peerOk = true;
      scanBlobs();
      return;
    }
    if (!_peerOk) return; // ignore everything before a valid hello
    switch (t) {
      case _Msg.stateVector:
        final nb = r.str();
        final wantReply = r.u8() == 1;
        final n = r.varU();
        final sv = <String, int>{for (var i = 0; i < n; i++) r.str(): r.varU()};
        final doc = hub.notebook(nb);
        _sendOps(nb, doc.opsSince(sv));
        if (wantReply) _sendSv(nb, doc, wantReply: false);
      case _Msg.ops:
        final nb = r.str();
        final len = r.varU();
        final body = Uint8List.sublistView(frame, frame.length - r.remaining, frame.length);
        if (body.length != len) throw const FormatException('ops length');
        final ops = InkDocument.decodeOps(body);
        final doc = hub.notebook(nb);
        final before = Map<String, int>.of(doc.stateVector);
        for (final o in ops) {
          doc.apply(o);
        }
        final fresh = doc.opsSince(before);
        if (fresh.isNotEmpty) {
          hub._relayOps(this, nb, fresh);
          hub.onRemoteOps?.call(nb, fresh);
        }
        if (doc.hasGaps) _sendSv(nb, doc, wantReply: false); // ask for what is missing
        if (fresh.isNotEmpty) scanBlobs();
      case _Msg.library:
        final es = LibraryDoc.decodeEntries(r);
        final won = hub.library.merge(es);
        if (won.isNotEmpty) {
          hub._relayLibrary(this, won);
          hub.onRemoteLibrary?.call(won);
        }
      case _Msg.blobReq:
        final h = r.str();
        final off = r.varU();
        _serveBlob(h, off);
      case _Msg.blobChunk:
        final h = r.str();
        final off = r.varU();
        final total = r.varU();
        final n = r.varU();
        if (n > kBlobChunk * 4 || n > r.remaining) throw const FormatException('chunk');
        final data = Uint8List.sublistView(frame, frame.length - r.remaining, frame.length - r.remaining + n);
        _receiveChunk(h, off, total, Uint8List.fromList(data));
      case _Msg.blobMissing:
        _inflight.remove(r.str());
      case _Msg.blobHave:
        // The peer just obtained a blob we may have asked for earlier.
        r.str();
        scanBlobs();
      case _Msg.hello:
        break;
    }
  }

  // ---- blobs (PDF files) ----
  /// Requests every referenced blob we do not have yet.
  void scanBlobs() {
    final store = hub.blobs;
    if (store == null || !_peerOk || closed) return;
    final wanted = <String>{for (final d in hub.notebooks.values) ...d.blobRefs};
    for (final h in wanted) {
      if (!isValidBlobHash(h) || _inflight.contains(h) || _failed.contains(h)) continue;
      _inflight.add(h);
      _startBlob(store, h);
    }
  }

  /// Tells the peer we now hold [hash] so it can retry an earlier request.
  void announceBlob(String hash) {
    if (!_peerOk || closed) return;
    _send((ByteWriter()..u8(_Msg.blobHave.index)..str(hash)).toBytes());
  }

  Future<void> _startBlob(BlobStore store, String h) async {
    try {
      if (await store.has(h)) {
        _inflight.remove(h);
        return;
      }
      _requestBlob(h, await store.partLength(h));
    } catch (_) {
      _inflight.remove(h);
    }
  }

  void _requestBlob(String h, int offset) {
    final w = ByteWriter()
      ..u8(_Msg.blobReq.index)
      ..str(h)
      ..varU(offset);
    _send(w.toBytes());
  }

  Future<void> _serveBlob(String h, int offset) async {
    final store = hub.blobs;
    try {
      if (store == null || !isValidBlobHash(h)) return _sendMissing(h);
      final total = await store.length(h);
      if (total < 0 || offset > total) return _sendMissing(h);
      final n = (total - offset) < kBlobChunk ? total - offset : kBlobChunk;
      final bytes = await store.read(h, offset, n);
      final w = ByteWriter()
        ..u8(_Msg.blobChunk.index)
        ..str(h)
        ..varU(offset)
        ..varU(total)
        ..varU(bytes.length);
      final b = BytesBuilder(copy: false)..add(w.toBytes())..add(bytes);
      if (!closed) _send(b.toBytes());
    } catch (_) {
      _sendMissing(h);
    }
  }

  void _sendMissing(String h) {
    if (closed) return;
    _send((ByteWriter()..u8(_Msg.blobMissing.index)..str(h)).toBytes());
  }

  Future<void> _receiveChunk(String h, int off, int total, Uint8List data) async {
    final store = hub.blobs;
    if (store == null || !_inflight.contains(h) || !isValidBlobHash(h)) return;
    try {
      final have = await store.partLength(h);
      if (off != have) {
        if (off > have) return _requestBlob(h, have); // resync to what we hold
        await store.discardPart(h); // peer restarted from 0: start clean
        return _requestBlob(h, 0);
      }
      if (have + data.length > total) {
        await store.discardPart(h);
        _failed.add(h);
        _inflight.remove(h);
        return;
      }
      await store.appendPart(h, data);
      final now = have + data.length;
      if (now < total) {
        if (data.isEmpty) {
          _inflight.remove(h);
          return;
        }
        _requestBlob(h, now);
        return;
      }
      final ok = await store.finish(h);
      _inflight.remove(h);
      if (ok) {
        hub.blobArrived(h);
      } else {
        _failed.add(h); // corrupted in transit or wrong content: do not loop
      }
    } catch (_) {
      _inflight.remove(h);
    }
  }
}
