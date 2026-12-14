import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ink_core/ink_core.dart';
import '../state/ink_controller.dart';
import 'page_painter.dart';
import 'paper_painter.dart';
import '../pdf/pdf_page_view.dart';
import '../pdf/pdf_service.dart';

/// Page canvas: stylus draws, fingers pan/zoom (palm rejection by device
/// kind), S Pen button switches to eraser while held, hover shows a ring.
class InkCanvas extends StatefulWidget {
  final InkController controller;
  final String template;
  final PdfService? pdf;
  final Listenable? blobEvents;

  /// Playback: ghost unwritten strokes and report finger taps in document coords.
  final AudioTimeline? timeline;
  final ValueListenable<int>? audioPosition;
  final void Function(Vec2 docPoint)? onTap;
  const InkCanvas(this.controller,
      {this.template = 'blank', this.pdf, this.blobEvents, this.timeline, this.audioPosition, this.onTap, super.key});
  @override
  State<InkCanvas> createState() => _InkCanvasState();
}

class _InkCanvasState extends State<InkCanvas> {
  double get pageW => c.pageWidth;
  double get pageH => c.pageHeight;
  final Map<StrokeId, Path> _pathCache = {};
  final ValueNotifier<LiveStroke?> _live = ValueNotifier(null);
  final ValueNotifier<Offset?> _hover = ValueNotifier(null);

  Offset _pan = const Offset(40, 40);
  double _zoom = 1.0;

  StrokeBuilder? _builder;
  int? _stylusPointer;
  int _startMs = 0;
  bool _erasing = false;
  final Map<int, Offset> _fingers = {};
  Offset? _tapStart;
  int _tapStartMs = 0;
  bool _tapMoved = false;
  Offset? _gestureFocal;
  double? _gestureDist;

  InkController get c => widget.controller;

  Vec2 _toDoc(Offset p) => Vec2((p.dx - _pan.dx) / _zoom, (p.dy - _pan.dy) / _zoom);

  bool _isStylus(PointerEvent e) =>
      e.kind == PointerDeviceKind.stylus || e.kind == PointerDeviceKind.invertedStylus;

  bool _wantsErase(PointerEvent e) =>
      e.kind == PointerDeviceKind.invertedStylus ||
      (e.buttons & kSecondaryStylusButton) != 0 ||
      c.tool == ActiveTool.eraserStroke ||
      c.tool == ActiveTool.eraserPrecision;

  StrokePoint _sample(PointerEvent e) {
    final d = _toDoc(e.localPosition);
    final range = e.pressureMax - e.pressureMin;
    final pr = range <= 0 ? 0.5 : ((e.pressure - e.pressureMin) / range).clamp(0.0, 1.0);
    return StrokePoint(d.x, d.y,
        pressure: pr,
        tilt: e.tilt.clamp(0.0, math.pi / 2),
        azimuth: e.orientation,
        t: e.timeStamp.inMilliseconds);
  }

  void _down(PointerDownEvent e) {
    if (_isStylus(e)) {
      if (_stylusPointer != null) return;
      _fingers.clear(); // palm rejection: stylus wins
      _stylusPointer = e.pointer;
      _startMs = DateTime.now().millisecondsSinceEpoch;
      _erasing = _wantsErase(e);
      if (!c.canDraw) {
        _erasing = false; // layer locked/hidden: pen is inert
      } else if (_erasing) {
        _eraseStep(e);
      } else if (c.tool == ActiveTool.pen || c.tool == ActiveTool.highlighter) {
        _builder = StrokeBuilder(c.activeStyle)..add(_sample(e));
        _publishLive();
      }
      return;
    }
    if (_stylusPointer != null) return; // palm / finger while writing
    if (_fingers.isEmpty) {
      _tapStart = e.localPosition;
      _tapStartMs = DateTime.now().millisecondsSinceEpoch;
      _tapMoved = false;
    } else {
      _tapMoved = true; // second finger: pinch, not a tap
    }
    _fingers[e.pointer] = e.localPosition;
    _resetGesture();
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer == _stylusPointer) {
      if (_erasing) {
        _eraseStep(e);
      } else if (_builder != null) {
        _builder!.add(_sample(e));
        _publishLive();
      }
      return;
    }
    if (_stylusPointer != null || !_fingers.containsKey(e.pointer)) return;
    if (_tapStart != null && (e.localPosition - _tapStart!).distance > 12) _tapMoved = true;
    _fingers[e.pointer] = e.localPosition;
    _applyGesture();
  }

  void _up(PointerEvent e) {
    if (e.pointer == _stylusPointer) {
      if (_erasing) {
        c.endEraseGesture();
      } else if (_builder != null && e is PointerUpEvent) {
        final s = _builder!.finish(c.doc.nextStrokeId(), 1, startedAtMs: _startMs);
        if (s.points.isNotEmpty) c.commitStroke(s);
      }
      _builder = null;
      _stylusPointer = null;
      _erasing = false;
      _live.value = null;
      return;
    }
    final wasTap = e is PointerUpEvent &&
        _fingers.length == 1 &&
        !_tapMoved &&
        _tapStart != null &&
        DateTime.now().millisecondsSinceEpoch - _tapStartMs < 350;
    _fingers.remove(e.pointer);
    _resetGesture();
    if (wasTap && widget.onTap != null) widget.onTap!(_toDoc(_tapStart!));
  }

  void _eraseStep(PointerEvent e) {
    final d = _toDoc(e.localPosition);
    final r = 10.0 / _zoom;
    c.eraseAt(d, r, precision: c.tool == ActiveTool.eraserPrecision);
  }

  void _publishLive() {
    final b = _builder!;
    _live.value = LiveStroke(c.activeStyle, b.filtered, b.predict());
  }

  void _resetGesture() {
    if (_fingers.length >= 2) {
      final p = _fingers.values.take(2).toList();
      _gestureFocal = (p[0] + p[1]) / 2;
      _gestureDist = (p[0] - p[1]).distance;
    } else if (_fingers.length == 1) {
      _gestureFocal = _fingers.values.first;
      _gestureDist = null;
    } else {
      _gestureFocal = null;
      _gestureDist = null;
    }
  }

  void _applyGesture() {
    if (_gestureFocal == null) return;
    if (_fingers.length >= 2) {
      final p = _fingers.values.take(2).toList();
      final focal = (p[0] + p[1]) / 2;
      final dist = (p[0] - p[1]).distance;
      if (_gestureDist != null && _gestureDist! > 1) {
        final scale = dist / _gestureDist!;
        final newZoom = (_zoom * scale).clamp(0.1, 10.0);
        // keep the document point that was under the old focal under the new one
        final docPt = (_gestureFocal! - _pan) / _zoom;
        _pan = focal - docPt * newZoom;
        _zoom = newZoom;
      }
      _gestureFocal = focal;
      _gestureDist = dist;
    } else if (_fingers.length == 1) {
      final f = _fingers.values.first;
      _pan += f - _gestureFocal!;
      _gestureFocal = f;
    }
    setState(() {});
  }

  Widget _background() {
    final bg = c.background;
    final base = c.doc.layer(0);
    if (bg != null && bg.kind == 1 && widget.pdf != null) {
      if (base != null && !base.visible) return const SizedBox.shrink();
      return PdfPageView(
        service: widget.pdf!,
        hash: bg.blobHash,
        pageIndex: bg.pdfPage,
        width: bg.width,
        height: bg.height,
        zoom: _zoom,
        opacity: base?.opacity ?? 1,
        refresh: widget.blobEvents ?? c,
      );
    }
    final tpl = (bg != null && bg.kind == 0 && bg.template.isNotEmpty) ? bg.template : widget.template;
    return CustomPaint(size: Size(pageW, pageH), painter: PaperPainter(tpl));
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: _up,
      onPointerHover: (e) => _hover.value = _isStylus(e) ? e.localPosition : null,
      child: ClipRect(
        child: Container(
          color: const Color(0xFFE9EDF2),
          child: AnimatedBuilder(
            animation: c,
            builder: (context, _) {
              return Transform(
                transform: Matrix4.diagonal3Values(_zoom, _zoom, 1)
                  ..setTranslationRaw(_pan.dx, _pan.dy, 0),
                child: SizedBox(
                  width: pageW,
                  height: pageH,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(color: Colors.white, boxShadow: [
                      BoxShadow(color: Color(0x33000000), blurRadius: 12, offset: Offset(0, 3))
                    ]),
                    child: RepaintBoundary(
                      child: Stack(children: [
                        _background(),
                        CustomPaint(
                            size: Size(pageW, pageH),
                            painter: PagePainter(c.strokes, _pathCache, {1: c.doc.layer(1) ?? const LayerProps('Ink')}, c,
                                timeline: widget.timeline, position: widget.audioPosition)),
                        CustomPaint(size: Size(pageW, pageH), painter: LiveStrokePainter(_live)),
                      ]),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
