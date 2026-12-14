import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:pdfrx/pdfrx.dart';
import '../state/app_state.dart';

/// Thin wrapper over pdfrx (PDFium). All PDF-library calls live here so a
/// version change only touches this file.
class PdfService {
  final AppState app;
  PdfService(this.app);
  final Map<String, Future<PdfDocument>> _docs = {};

  /// Reads page sizes (points) for a not-yet-imported file.
  static Future<List<PdfPageDims>> inspect(File f) async {
    final doc = await PdfDocument.openFile(f.path);
    try {
      return [for (final p in doc.pages) PdfPageDims(p.width, p.height)];
    } finally {
      doc.dispose();
    }
  }

  Future<PdfDocument?> _open(String hash) async {
    if (!await app.blobs.has(hash)) return null; // still downloading from peer
    return _docs.putIfAbsent(hash, () => PdfDocument.openFile(app.blobs.file(hash).path));
  }

  /// Renders page [index] at [pixelWidth] px wide. Null while the file is
  /// missing locally or the page index is out of range.
  Future<ui.Image?> render(String hash, int index, int pixelWidth) async {
    final doc = await _open(hash);
    if (doc == null || index < 0 || index >= doc.pages.length) return null;
    final page = doc.pages[index];
    final h = (pixelWidth * page.height / page.width).round();
    final img = await page.render(fullWidth: pixelWidth.toDouble(), fullHeight: h.toDouble(), backgroundColor: 0xFFFFFFFF);
    if (img == null) return null;
    try {
      return await img.createImage();
    } finally {
      img.dispose();
    }
  }

  Future<void> dispose() async {
    for (final f in _docs.values) {
      (await f).dispose();
    }
    _docs.clear();
  }
}
