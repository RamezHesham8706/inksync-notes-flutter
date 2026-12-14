import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'pdf_service.dart';

/// Draws one PDF page at the annotation size, re-rendering sharper when the
/// zoom crosses a resolution bucket. Between renders the GPU scales the last
/// image, so pinch-zoom stays fluid.
class PdfPageView extends StatefulWidget {
  final PdfService service;
  final String hash;
  final int pageIndex;
  final double width, height; // annotation-space size
  final double zoom;
  final double opacity;
  final Listenable refresh; // fires when a missing blob arrives
  const PdfPageView({
    super.key,
    required this.service,
    required this.hash,
    required this.pageIndex,
    required this.width,
    required this.height,
    required this.zoom,
    required this.refresh,
    this.opacity = 1,
  });
  @override
  State<PdfPageView> createState() => _PdfPageViewState();
}

class _PdfPageViewState extends State<PdfPageView> {
  static const buckets = [600, 1200, 1800, 2600, 3600];
  ui.Image? _image;
  int _renderedBucket = 0;
  bool _busy = false;
  bool _missing = false;

  int _wantedBucket(double dpr) {
    final px = widget.width * widget.zoom * dpr;
    for (final b in buckets) {
      if (b >= px) return b;
    }
    return buckets.last;
  }

  Future<void> _ensure() async {
    if (_busy || !mounted) return;
    final want = _wantedBucket(MediaQuery.devicePixelRatioOf(context));
    if (_image != null && _renderedBucket >= want) return;
    _busy = true;
    final hash = widget.hash, idx = widget.pageIndex;
    final img = await widget.service.render(hash, idx, want);
    _busy = false;
    if (!mounted) return;
    if (img == null) {
      setState(() => _missing = true);
      return;
    }
    if (hash != widget.hash || idx != widget.pageIndex) {
      img.dispose();
      _ensure();
      return;
    }
    final old = _image;
    setState(() {
      _image = img;
      _renderedBucket = want;
      _missing = false;
    });
    old?.dispose();
  }

  @override
  void initState() {
    super.initState();
    widget.refresh.addListener(_onRefresh);
  }

  void _onRefresh() {
    if (_missing && mounted) _ensure();
  }

  @override
  void didUpdateWidget(PdfPageView old) {
    super.didUpdateWidget(old);
    if (old.hash != widget.hash || old.pageIndex != widget.pageIndex) {
      _image?.dispose();
      _image = null;
      _renderedBucket = 0;
    }
  }

  @override
  void dispose() {
    widget.refresh.removeListener(_onRefresh);
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _ensure());
    final img = _image;
    return Opacity(
      opacity: widget.opacity,
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: img != null
            ? RawImage(image: img, fit: BoxFit.fill, filterQuality: FilterQuality.medium)
            : Center(
                child: Text(_missing ? 'Downloading PDF from your other device...' : 'Rendering page...',
                    style: const TextStyle(color: Colors.black45))),
      ),
    );
  }
}
