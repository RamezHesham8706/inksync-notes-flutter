import 'dart:convert';
import 'dart:io' show ZLibCodec;
import 'dart:math' as math;
import 'dart:typed_data';
import '../crdt.dart';
import '../stroke.dart';
import 'export_model.dart';
import 'paper.dart';

String _n(double v) {
  final s = v.toStringAsFixed(3);
  return s.contains('.') ? s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '') : s;
}

String _rgb(int c) =>
    '${_n(((c >> 16) & 0xFF) / 255)} ${_n(((c >> 8) & 0xFF) / 255)} ${_n((c & 0xFF) / 255)}';

String _pdfText(String s) {
  if (s.codeUnits.every((c) => c >= 32 && c < 127)) {
    return '(${s.replaceAll('\\', '\\\\').replaceAll('(', '\\(').replaceAll(')', '\\)')})';
  }
  final b = StringBuffer('<FEFF');
  for (final u in s.codeUnits) {
    b.write(u.toRadixString(16).padLeft(4, '0'));
  }
  return '$b>';
}

/// Vector PDF of the pages: ink as filled paths (crisp at any zoom), paper
/// templates as vector lines, PDF-page backgrounds as embedded images.
/// 1 annotation unit = [ptPerUnit] PDF points (default 0.5 -> 1200 units = 600 pt).
Uint8List exportPdf(List<ExportPage> pages, Map<int, LayerProps> layers,
    {String title = 'InkSync Notes', double ptPerUnit = 0.5}) {
  if (pages.isEmpty) throw ArgumentError('no pages');
  final out = BytesBuilder(copy: false);
  final offsets = <int>[];
  var pos = 0;
  void raw(List<int> b) {
    out.add(b);
    pos += b.length;
  }

  void rawStr(String s) => raw(latin1.encode(s));
  void obj(int id, String dict, {List<int>? stream}) {
    offsets.add(pos);
    rawStr('$id 0 obj\n');
    if (stream == null) {
      rawStr('$dict\nendobj\n');
    } else {
      rawStr('${dict.replaceFirst('>>', '/Length ${stream.length} >>')}\nstream\n');
      raw(stream);
      rawStr('\nendstream\nendobj\n');
    }
  }

  rawStr('%PDF-1.5\n%\xE2\xE3\xCF\xD3\n');
  // ids: 1 catalog, 2 pages, 3 font, 4 info, then 3 objects per page max
  final firstPage = 5;
  final pageIds = <int>[];
  var next = firstPage;
  final plans = <_PagePlan>[];
  for (final p in pages) {
    final plan = _PagePlan(next, next + 1, p.raster != null ? next + 2 : null);
    next += p.raster != null ? 3 : 2;
    plans.add(plan);
    pageIds.add(plan.page);
  }
  obj(1, '<< /Type /Catalog /Pages 2 0 R >>');
  obj(2, '<< /Type /Pages /Kids [${pageIds.map((i) => '$i 0 R').join(' ')}] /Count ${pages.length} >>');
  obj(3, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-Bold /Encoding /WinAnsiEncoding >>');
  obj(4, '<< /Producer (InkSync Notes) /Title ${_pdfText(title)} >>');

  final deferred = <void Function()>[];
  for (var i = 0; i < pages.length; i++) {
    final p = pages[i], plan = plans[i];
    final H = p.height * ptPerUnit;
    final W = p.width * ptPerUnit;
    final gs = <String, String>{}; // key -> name
    String gsName(double alpha, bool multiply) {
      final key = '${_n(alpha)}|$multiply';
      return gs.putIfAbsent(key, () => 'GS${gs.length}');
    }

    final c = StringBuffer()
      ..write('${_n(ptPerUnit)} 0 0 ${_n(-ptPerUnit)} 0 ${_n(H)} cm\n')
      ..write('1 1 1 rg 0 0 ${_n(p.width)} ${_n(p.height)} re f\n');
    if (p.raster != null) {
      c.write('q ${_n(p.width)} 0 0 ${_n(-p.height)} 0 ${_n(p.height)} cm /Im0 Do Q\n');
    } else {
      for (final s in paperShapes(p.template, p.width, p.height)) {
        switch (s.kind) {
          case PaperShapeKind.line:
            c.write('${_rgb(s.strong ? kPaperStrong : kPaperLine)} RG ${s.strong ? 1.5 : 1} w '
                '${_n(s.x1)} ${_n(s.y1)} m ${_n(s.x2)} ${_n(s.y2)} l S\n');
          case PaperShapeKind.dot:
            c.write('${_rgb(kPaperDot)} rg ');
            const k = 8;
            for (var j = 0; j < k; j++) {
              final a = 6.283185307 * j / k;
              final x = s.x1 + s.size * math.cos(a), y = s.y1 + s.size * math.sin(a);
              c.write('${_n(x)} ${_n(y)} ${j == 0 ? 'm' : 'l'} ');
            }
            c.write('h f\n');
          case PaperShapeKind.text:
            c.write('BT ${_rgb(kPaperText)} rg /F1 ${_n(s.size)} Tf 1 0 0 -1 ${_n(s.x1)} ${_n(s.y1 + s.size * 0.8)} Tm '
                '${_pdfText(s.text)} Tj ET\n');
        }
      }
    }
    for (final (s, opacity) in visibleStrokes(p, layers)) {
      final poly = exportOutline(s);
      if (poly.length < 3) continue;
      final hl = s.style.tool == ToolKind.highlighter;
      final name = (opacity < 0.999 || hl) ? gsName(opacity, hl) : null;
      c.write('q ${name != null ? '/$name gs ' : ''}${_rgb(s.style.colorArgb)} rg ');
      for (var j = 0; j < poly.length; j++) {
        c.write('${_n(poly[j].x)} ${_n(poly[j].y)} ${j == 0 ? 'm' : 'l'} ');
      }
      c.write('h f Q\n');
    }
    final content = ZLibCodec(level: 6).encode(latin1.encode(c.toString()));
    final res = StringBuffer('<< /ProcSet [/PDF /Text /ImageC]');
    res.write(' /Font << /F1 3 0 R >>');
    if (gs.isNotEmpty) {
      res.write(' /ExtGState << ');
      gs.forEach((key, name) {
        final parts = key.split('|');
        res.write('/$name << /Type /ExtGState /ca ${parts[0]} /CA ${parts[0]}${parts[1] == 'true' ? ' /BM /Multiply' : ''} >> ');
      });
      res.write('>>');
    }
    if (plan.image != null) res.write(' /XObject << /Im0 ${plan.image} 0 R >>');
    res.write(' >>');
    // Objects must be emitted in id order.
    deferred.add(() {
      obj(plan.page,
          '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${_n(W)} ${_n(H)}] /Resources $res /Contents ${plan.content} 0 R >>');
      obj(plan.content, '<< /Filter /FlateDecode >>', stream: content);
      if (plan.image != null) {
        final r = p.raster!;
        final rgb = Uint8List(r.width * r.height * 3);
        for (var px = 0, o = 0; px < r.width * r.height; px++) {
          final a = r.rgba[px * 4 + 3];
          // composite over white so transparent areas stay white
          for (var ch = 0; ch < 3; ch++) {
            rgb[o++] = ((r.rgba[px * 4 + ch] * a + 255 * (255 - a)) / 255).round();
          }
        }
        obj(plan.image!,
            '<< /Type /XObject /Subtype /Image /Width ${r.width} /Height ${r.height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode >>',
            stream: ZLibCodec(level: 6).encode(rgb));
      }
    });
  }
  for (final d in deferred) {
    d();
  }
  final xrefPos = pos;
  final total = offsets.length + 1;
  rawStr('xref\n0 $total\n0000000000 65535 f \n');
  for (final o in offsets) {
    rawStr('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  rawStr('trailer\n<< /Size $total /Root 1 0 R /Info 4 0 R >>\nstartxref\n$xrefPos\n%%EOF\n');
  return out.toBytes();
}

class _PagePlan {
  final int page, content;
  final int? image;
  _PagePlan(this.page, this.content, this.image);
}
