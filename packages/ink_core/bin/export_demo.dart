import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:ink_core/ink_core.dart';

List<StrokePoint> wave(double x0, double y0, double len, double amp, double freq, {double press = 0.6, int t0 = 0}) => [
      for (var i = 0; i <= 200; i++)
        StrokePoint(x0 + len * i / 200, y0 + amp * math.sin(i / 200 * freq * 6.283),
            pressure: (press + 0.35 * math.sin(i / 14)).clamp(0.05, 1.0), tilt: 0.5, t: t0 + i * 6)
    ];

Stroke stroke(StrokeId id, int layer, StrokeStyle st, List<StrokePoint> pts) {
  final b = StrokeBuilder(st);
  for (final p in pts) {
    b.add(p);
  }
  return b.finish(id, layer);
}

void main(List<String> args) {
  final outDir = Directory(args.isNotEmpty ? args[0] : '/tmp/out')..createSync(recursive: true);
  var n = 0;
  StrokeId id() => StrokeId(++n, 'demo');
  final strokes = <Stroke>[];
  var y = 150.0;
  for (final pen in PenType.values) {
    strokes.add(stroke(id(), 1, StrokeStyle(pen: pen, widthMm: 0.9, colorArgb: 0xFF1A237E), wave(120, y, 700, 22, 3)));
    y += 100;
  }
  strokes.add(stroke(id(), 1, const StrokeStyle(pen: PenType.fountain, widthMm: 1.2, colorArgb: 0xFFD32F2F), wave(120, 700, 900, 40, 1.5, press: 0.8)));
  strokes.add(stroke(
      id(),
      1,
      const StrokeStyle(tool: ToolKind.highlighter, pen: PenType.ballpoint, colorArgb: 0xFFFFEB3B, widthMm: 6, pressureEnabled: false),
      [for (var i = 0; i <= 60; i++) StrokePoint(120 + i * 12.0, 148, t: i * 8)]));
  // handwriting-like loops
  strokes.add(stroke(id(), 1, const StrokeStyle(pen: PenType.fountain, widthMm: 0.6),
      [for (var i = 0; i <= 300; i++) StrokePoint(200 + i * 2.5 + 30 * math.cos(i / 6), 900 + 30 * math.sin(i / 6), pressure: 0.5 + 0.4 * math.sin(i / 20), t: i * 5)]));
  strokes.add(stroke(id(), 2, const StrokeStyle(pen: PenType.ballpoint, widthMm: 1.0, colorArgb: 0xFF2E7D32), wave(120, 1100, 900, 15, 6)));

  final layers = {1: const LayerProps('Ink'), 2: const LayerProps('Notes', opacity: 0.5)};
  final grid = ExportPage(1200, 1600, strokes, template: 'grid');
  final planner = ExportPage(1200, 1600, strokes.take(3).toList(), template: 'planner');
  // fake "PDF page" raster: gradient + black border, 300x400 RGBA
  final rgba = Uint8List(300 * 400 * 4);
  for (var yy = 0; yy < 400; yy++) {
    for (var xx = 0; xx < 300; xx++) {
      final o = (yy * 300 + xx) * 4;
      final edge = xx < 4 || yy < 4 || xx > 295 || yy > 395;
      rgba[o] = edge ? 0 : 200 + (xx ~/ 6);
      rgba[o + 1] = edge ? 0 : 220;
      rgba[o + 2] = edge ? 0 : 255 - (yy ~/ 6);
      rgba[o + 3] = 255;
    }
  }
  final onPdf = ExportPage(1200, 1600, strokes, raster: PageRaster(300, 400, rgba));

  final sw = Stopwatch()..start();
  final pdf = exportPdf([grid, planner, onPdf], layers, title: 'Engineering Physics - Lecture 04');
  print('pdf: ${pdf.length} bytes in ${sw.elapsedMilliseconds}ms');
  File('${outDir.path}/demo.pdf').writeAsBytesSync(pdf);
  File('${outDir.path}/grid.svg').writeAsStringSync(exportSvg(grid, layers));
  File('${outDir.path}/pdfpage.svg').writeAsStringSync(exportSvg(onPdf, layers));
  print('svg sizes: ${File('${outDir.path}/grid.svg').lengthSync()} / ${File('${outDir.path}/pdfpage.svg').lengthSync()}');
  File('${outDir.path}/bg.png').writeAsBytesSync(encodePng(300, 400, rgba));
}
