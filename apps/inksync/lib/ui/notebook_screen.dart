import 'package:flutter/material.dart';
import '../canvas/ink_canvas.dart';
import '../state/app_state.dart';
import '../state/ink_controller.dart';
import '../export/export_service.dart';
import '../pdf/pdf_service.dart';
import 'package:ink_core/ink_core.dart';
import '../audio/audio_service.dart';
import 'audio_bar.dart';
import 'layers_panel.dart';
import 'toolbar.dart';

void openNotebook(BuildContext context, AppState app, String id) {
  final c = app.open(id);
  Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => NotebookScreen(app, id, c)))
      .then((_) => app.close(id));
}

class NotebookScreen extends StatefulWidget {
  final AppState app;
  final String id;
  final InkController controller;
  const NotebookScreen(this.app, this.id, this.controller, {super.key});
  @override
  State<NotebookScreen> createState() => _NotebookScreenState();
}

class _NotebookScreenState extends State<NotebookScreen> {
  late final PdfService pdf = PdfService(widget.app);
  bool showLayers = false;
  final PlayerService player = PlayerService();
  final GlobalKey<AudioBarState> _audioKey = GlobalKey();
  Recording? playing;

  Future<void> _export(String kind) async {
    final meta = widget.app.library.notebook(widget.id);
    final title = meta?.title ?? 'Notebook';
    final svc = ExportService(widget.controller, pdf, title: title, template: meta?.template ?? 'blank');
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(const SnackBar(content: Text('Preparing export...')));
    try {
      final safe = title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      String? saved;
      switch (kind) {
        case 'pdf':
          saved = await svc.save('$safe.pdf', await svc.pdfBytes(), 'pdf');
        case 'svg':
          saved = await svc.saveSvg('$safe - page ${widget.controller.pageIndex + 1}.svg');
        case 'png':
          saved = await svc.save('$safe - page ${widget.controller.pageIndex + 1}.png', await svc.pngCurrentPage(), 'png');
      }
      messenger.hideCurrentSnackBar();
      if (saved != null) messenger.showSnackBar(SnackBar(content: Text('Saved: $saved')));
    } catch (e) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text('Export failed: $e')));
    }
  }

  @override
  void dispose() {
    player.dispose();
    pdf.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app, controller = widget.controller;
    final meta = app.library.notebook(widget.id);
    return Scaffold(
      appBar: AppBar(
        title: Text(meta?.title ?? 'Notebook'),
        actions: [
          IconButton(
            tooltip: 'Layers',
            icon: Icon(showLayers ? Icons.layers : Icons.layers_outlined),
            onPressed: () => setState(() => showLayers = !showLayers),
          ),
          PopupMenuButton<String>(
            tooltip: 'Export',
            icon: const Icon(Icons.ios_share),
            onSelected: _export,
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'pdf', child: Text('PDF with ink (all pages)')),
              PopupMenuItem(value: 'svg', child: Text('SVG vector (this page)')),
              PopupMenuItem(value: 'png', child: Text('PNG image (this page)')),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: AnimatedBuilder(
              animation: app,
              builder: (_, __) => Icon(app.syncConnected ? Icons.cloud_done : Icons.cloud_off_outlined,
                  color: app.syncConnected ? Colors.green : null),
            ),
          ),
        ],
      ),
      body: Column(children: [
        InkToolbar(controller),
        AudioBar(app, widget.id, controller, player,
            key: _audioKey, onSelected: (r) => setState(() => playing = r)),
        Expanded(
          child: Stack(children: [
            InkCanvas(
              controller,
              template: meta?.template ?? 'blank',
              pdf: pdf,
              blobEvents: app,
              timeline: playing == null ? null : AudioTimeline(playing!),
              audioPosition: playing == null ? null : player.positionMs,
              onTap: playing == null
                  ? null
                  : (p) {
                      final ms = controller.seekForTap(playing!, p);
                      if (ms != null) _audioKey.currentState?.seekTo(ms);
                    },
            ),
            if (showLayers)
              Positioned(
                right: 12,
                top: 12,
                child: LayersPanel(controller, onClose: () => setState(() => showLayers = false)),
              ),
          ]),
        ),
      ]),
    );
  }
}
