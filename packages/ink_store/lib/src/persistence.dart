import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:ink_core/ink_core.dart';
import 'library.dart';

/// Append-only op log: [u32 len][u32 crc][payload]. A torn tail (crash
/// mid-write) is detected by length/CRC, ignored, and truncated on load.
class OpLog {
  final File file;
  OpLog(Directory dir) : file = File('${dir.path}/crdt_oplog.bin');

  Future<void> append(List<InkOp> ops) async {
    if (ops.isEmpty) return;
    await file.parent.create(recursive: true);
    final b = BytesBuilder(copy: false);
    for (final op in ops) {
      final payload = InkDocument.encodeOps([op]);
      final h = ByteData(8)
        ..setUint32(0, payload.length, Endian.little)
        ..setUint32(4, crc32(payload), Endian.little);
      b.add(h.buffer.asUint8List());
      b.add(payload);
    }
    final raf = await file.open(mode: FileMode.append);
    try {
      await raf.writeFrom(b.toBytes());
      await raf.flush();
    } finally {
      await raf.close();
    }
  }

  /// Loads a document, repairing a torn tail. Returns ops-applied count too.
  Future<InkDocument> load(String replica) async {
    final doc = InkDocument(replica);
    if (!await file.exists()) return doc;
    final data = await file.readAsBytes();
    var p = 0, good = 0;
    while (p + 8 <= data.length) {
      final bd = ByteData.sublistView(data, p, p + 8);
      final len = bd.getUint32(0, Endian.little);
      final crc = bd.getUint32(4, Endian.little);
      if (len > (1 << 28) || p + 8 + len > data.length) break;
      final payload = Uint8List.sublistView(data, p + 8, p + 8 + len);
      if (crc32(payload) != crc) break;
      try {
        for (final op in InkDocument.decodeOps(payload)) {
          doc.apply(op);
        }
      } on FormatException {
        break;
      }
      p += 8 + len;
      good = p;
    }
    if (good < data.length) {
      final raf = await file.open(mode: FileMode.append);
      try {
        await raf.truncate(good);
      } finally {
        await raf.close();
      }
    }
    return doc;
  }
}

/// Library metadata persisted atomically (write tmp, rename).
class LibraryStore {
  final File file;
  LibraryStore(Directory dir) : file = File('${dir.path}/library.json');

  Future<void> save(LibraryDoc lib) async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    final data = jsonEncode([
      for (final e in lib.snapshot())
        [e.entity, e.field, e.json, e.lamport, e.replica]
    ]);
    await tmp.writeAsString(data, flush: true);
    await tmp.rename(file.path);
  }

  Future<LibraryDoc> load(String replica) async {
    final lib = LibraryDoc(replica);
    if (!await file.exists()) return lib;
    try {
      final list = jsonDecode(await file.readAsString()) as List;
      lib.merge([
        for (final r in list)
          LibEntry(r[0] as String, r[1] as String, r[2] as String, r[3] as int, r[4] as String)
      ]);
    } on FormatException {
      // corrupt file: start empty rather than crash; peers will re-send state
    }
    return lib;
  }
}
