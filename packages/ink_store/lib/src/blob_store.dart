import 'dart:io';
import 'dart:typed_data';
import 'package:ink_core/ink_core.dart';

final RegExp _hashRe = RegExp(r'^[0-9a-f]{64}$');

/// Peer-supplied hashes become file names: only accept canonical sha256 hex.
bool isValidBlobHash(String h) => _hashRe.hasMatch(h);

/// Content-addressed storage for large immutable files (imported PDFs).
abstract class BlobStore {
  Future<bool> has(String hash);

  /// Size of the complete blob, or -1 if absent.
  Future<int> length(String hash);
  Future<Uint8List> read(String hash, int offset, int len);

  /// Bytes already received for an unfinished download (for resume).
  Future<int> partLength(String hash);
  Future<void> appendPart(String hash, Uint8List bytes);

  /// Verifies the partial against [hash]; promotes it on success, deletes it
  /// on mismatch. Returns whether the blob is now complete and valid.
  Future<bool> finish(String hash);
  Future<void> discardPart(String hash);

  /// Stores [bytes] and returns its sha256.
  Future<String> put(Uint8List bytes);
}

class MemoryBlobStore implements BlobStore {
  final Map<String, Uint8List> _done = {};
  final Map<String, BytesBuilder> _part = {};

  @override
  Future<bool> has(String h) async => _done.containsKey(h);
  @override
  Future<int> length(String h) async => _done[h]?.length ?? -1;
  @override
  Future<Uint8List> read(String h, int o, int n) async {
    final d = _done[h]!;
    return Uint8List.sublistView(d, o, o + n > d.length ? d.length : o + n);
  }

  @override
  Future<int> partLength(String h) async => _part[h]?.length ?? 0;
  @override
  Future<void> appendPart(String h, Uint8List b) async => (_part[h] ??= BytesBuilder()).add(b);
  @override
  Future<bool> finish(String h) async {
    final b = _part.remove(h)?.toBytes();
    if (b == null || sha256Hex(b) != h) return false;
    _done[h] = b;
    return true;
  }

  @override
  Future<void> discardPart(String h) async => _part.remove(h);
  @override
  Future<String> put(Uint8List bytes) async {
    final h = sha256Hex(bytes);
    _done[h] = bytes;
    return h;
  }
}

class FileBlobStore implements BlobStore {
  final Directory dir;
  FileBlobStore(this.dir);

  File _f(String h) {
    if (!isValidBlobHash(h)) throw ArgumentError('bad blob hash');
    return File('${dir.path}/$h');
  }

  File _p(String h) => File('${_f(h).path}.part');

  File file(String h) => _f(h);

  @override
  Future<bool> has(String h) => _f(h).exists();
  @override
  Future<int> length(String h) async => await _f(h).exists() ? await _f(h).length() : -1;
  @override
  Future<Uint8List> read(String h, int offset, int len) async {
    final raf = await _f(h).open();
    try {
      await raf.setPosition(offset);
      return await raf.read(len);
    } finally {
      await raf.close();
    }
  }

  @override
  Future<int> partLength(String h) async => await _p(h).exists() ? await _p(h).length() : 0;
  @override
  Future<void> appendPart(String h, Uint8List b) async {
    await dir.create(recursive: true);
    final raf = await _p(h).open(mode: FileMode.append);
    try {
      await raf.writeFrom(b);
    } finally {
      await raf.close();
    }
  }

  @override
  Future<bool> finish(String h) async {
    final part = _p(h);
    if (!await part.exists()) return false;
    final s = Sha256();
    final raf = await part.open();
    try {
      while (true) {
        final chunk = await raf.read(1 << 16);
        if (chunk.isEmpty) break;
        s.add(chunk);
      }
    } finally {
      await raf.close();
    }
    if (s.close() != h) {
      await part.delete();
      return false;
    }
    await part.rename(_f(h).path);
    return true;
  }

  @override
  Future<void> discardPart(String h) async {
    if (await _p(h).exists()) await _p(h).delete();
  }

  /// Hashes of complete blobs on disk (partial downloads are ignored).
  Future<List<String>> list() async {
    if (!await dir.exists()) return const [];
    return [
      await for (final e in dir.list())
        if (e is File && isValidBlobHash(e.uri.pathSegments.last)) e.uri.pathSegments.last
    ];
  }

  Future<void> delete(String h) async {
    if (await _f(h).exists()) await _f(h).delete();
  }

  @override
  Future<String> put(Uint8List bytes) async {
    final h = sha256Hex(bytes);
    if (await _f(h).exists()) return h;
    await dir.create(recursive: true);
    final tmp = File('${_f(h).path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_f(h).path);
    return h;
  }
}
