import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:ink_core/ink_core.dart';
import '../canvas/page_painter.dart';
import '../canvas/paper_painter.dart';
import '../pdf/pdf_service.dart';
import '../state/ink_controller.dart';

/// Builds export documents from the live notebook and saves them.
/// PDF/SVG generation is pure Dart (ink_core, tested); this class only
/// gathers pages, rasterises imported-PDF backgrounds and shows the save dialog.
class ExportService {
  final InkController c;
  final PdfService pdf;
  final String title, template;
  ExportService(this.c, this.pdf, {required this.title, required this.template});

  Map<int, LayerProps> get _layers =>
      {0: c.layerProps(0), 1: c.layerProps(1)};

  Future<PageRaster?> _raster(PageBg bg, double baseOpacity) async {
    final img = await pdf.render(bg.blobHash, bg.pdfPage, 1800);
    if (img == null) return null;
    try {
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) return null;
      final px = Uint8List.fromList(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      if (baseOpacity < 0.999) {
        for (var i = 3; i < px.length; i += 4) {
          px[i] = (px[i] * baseOpacity).round();
        }
      }
      return PageRaster(img.width, img.height, px);
    } finally {
      img.dispose();
    }
  }

  Future<ExportPage> _page(PageId id) async {
    final bg = c.doc.pageBackground(id);
    final w = bg?.width ?? 1200, h = bg?.height ?? 1600;
    final base = c.layerProps(0);
    PageRaster? raster;
    if (bg != null && bg.kind == 1 && base.visible) raster = await _raster(bg, base.opacity);
    final tpl = (bg != null && bg.kind == 0 && bg.template.isNotEmpty) ? bg.template : template;
    return ExportPage(w, h, c.doc.strokes(id), template: tpl, raster: raster);
  }

  Future<Uint8List> pdfBytes() async {
    final pages = <ExportPage>[];
    for (final id in c.doc.pages) {
      pages.add(await _page(id));
    }
    return exportPdf(pages, _layers, title: title);
  }

  Future<String> svgCurrentPage() async => exportSvg(await _page(c.page), _layers);

  Future<Uint8List> pngCurrentPage({double scale = 1.5}) async {
    final page = await _page(c.page);
    final size = Size(page.width, page.height);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec)..scale(scale);
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final r = page.raster;
    if (r != null) {
      final img = await _decode(r);
      canvas.drawImageRect(img, Rect.fromLTWH(0, 0, r.width.toDouble(), r.height.toDouble()),
          Offset.zero & size, Paint()..filterQuality = FilterQuality.high);
      img.dispose();
    } else {
      PaperPainter(page.template).paint(canvas, size);
    }
    PagePainter(page.strokes, {}, _layers, ValueNotifier<int>(0)).paint(canvas, size);
    final out = await rec.endRecording().toImage((page.width * scale).round(), (page.height * scale).round());
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    out.dispose();
    return data!.buffer.asUint8List();
  }

  Future<ui.Image> _decode(PageRaster r) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(r.rgba, r.width, r.height, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }

  /// Opens the system save dialog. Returns the saved path or null if cancelled.
  Future<String?> save(String fileName, Uint8List bytes, String ext) async {
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save $ext',
      fileName: fileName,
      type: FileType.custom,
      allowedExtensions: [ext],
      bytes: bytes,
    );
    if (path == null) return null;
    // Mobile writes `bytes` itself; desktop returns a path and expects us to write.
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      await File(path).writeAsBytes(bytes, flush: true);
    }
    return path;
  }

  Future<String?> saveSvg(String fileName) async =>
      save(fileName, Uint8List.fromList(utf8.encode(await svgCurrentPage())), 'svg');
}
