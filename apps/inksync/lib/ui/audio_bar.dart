import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:ink_core/ink_core.dart';
import 'package:path_provider/path_provider.dart';
import '../audio/audio_service.dart';
import '../state/app_state.dart';
import '../state/ink_controller.dart';

/// Recording + playback bar. Strokes written while recording are linked to
/// the audio by wall-clock time; during playback tapping ink seeks the audio.
class AudioBar extends StatefulWidget {
  final AppState app;
  final String notebookId;
  final InkController controller;
  final PlayerService player;
  final ValueChanged<Recording?> onSelected; // recording being played (or null)
  const AudioBar(this.app, this.notebookId, this.controller, this.player, {required this.onSelected, super.key});
  @override
  State<AudioBar> createState() => AudioBarState();
}

class AudioBarState extends State<AudioBar> {
  final RecorderService _recorder = RecorderService();
  RecordingSession? _session;
  String? _path;
  Timer? _tick;
  int _elapsed = 0;
  double _level = 0;
  StreamSubscription<double>? _levelSub;
  Recording? _selected;
  int _segment = 1;

  bool get recording => _session != null;

  Future<void> _start() async {
    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/rec_${DateTime.now().millisecondsSinceEpoch}.m4a';
    if (!await _recorder.start(path)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Microphone permission is needed to record')));
      }
      return;
    }
    _path = path;
    _session = widget.app.beginRecording(widget.notebookId);
    _levelSub = _recorder.level().listen((l) => setState(() => _level = l));
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_session != null) setState(() => _elapsed = DateTime.now().millisecondsSinceEpoch - _session!.startedAtMs);
    });
    setState(() {});
  }

  /// Ends the current segment and publishes it. Pause is stop + a new segment
  /// on resume, which keeps the stroke<->audio timing exact.
  Future<void> _finish({bool keepOpen = false}) async {
    final s = _session;
    if (s == null) return;
    _tick?.cancel();
    await _levelSub?.cancel();
    final path = await _recorder.stop();
    _session = null;
    final file = path == null ? null : File(path);
    if (file != null && await file.exists()) {
      final title = _segment == 1 ? 'Recording' : 'Recording ($_segment)';
      final rec = await widget.app.finishRecording(widget.notebookId, s, await file.readAsBytes(),
          title: title, durationMs: DateTime.now().millisecondsSinceEpoch - s.startedAtMs);
      await file.delete();
      _segment++;
      await _select(rec);
    }
    if (mounted) setState(() {});
  }

  Future<void> _select(Recording? r) async {
    _selected = r;
    widget.onSelected(r);
    if (r != null) {
      final f = widget.app.blobs.file(r.blobHash);
      if (await f.exists()) await widget.player.load(f.path);
    } else {
      await widget.player.stop();
    }
    if (mounted) setState(() {});
  }

  /// Called by the notebook screen when the user taps ink during playback.
  Future<void> seekTo(int ms) async {
    await widget.player.seek(ms);
  }

  @override
  void dispose() {
    _tick?.cancel();
    _levelSub?.cancel();
    _recorder.dispose();
    super.dispose();
  }

  String _fmt(int ms) {
    final s = ms ~/ 1000;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.app, widget.player.positionMs, widget.player.playing]),
      builder: (context, _) {
        final recs = widget.controller.recordings;
        final sel = _selected;
        Widget body;
        if (recording) {
          body = Row(children: [
            const Icon(Icons.fiber_manual_record, color: Colors.red, size: 18),
            const SizedBox(width: 8),
            Text('${_fmt(_elapsed)} • Recording linked to strokes'),
            const SizedBox(width: 12),
            SizedBox(width: 80, child: LinearProgressIndicator(value: _level, minHeight: 6)),
            const Spacer(),
            IconButton(tooltip: 'Bookmark', icon: const Icon(Icons.bookmark_add_outlined), onPressed: () {
              _session!.bookmark('Bookmark ${_session!.bookmarks.length + 1}');
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(duration: Duration(seconds: 1), content: Text('Bookmark added')));
            }),
            IconButton(tooltip: 'Pause (saves this part)', icon: const Icon(Icons.pause), onPressed: () => _finish()),
            IconButton(tooltip: 'Stop', icon: const Icon(Icons.stop), onPressed: () => _finish()),
          ]);
        } else if (sel != null && recs.any((r) => r.id == sel.id)) {
          final pos = widget.player.positionMs.value.clamp(0, sel.durationMs);
          body = Row(children: [
            IconButton(
              icon: Icon(widget.player.playing.value ? Icons.pause_circle : Icons.play_circle, size: 30),
              onPressed: () => widget.player.playing.value ? widget.player.pause() : widget.player.play(),
            ),
            Text('${_fmt(pos)} / ${_fmt(sel.durationMs)}'),
            Expanded(
              child: Slider(
                value: pos.toDouble(),
                max: sel.durationMs.toDouble().clamp(1, double.infinity),
                onChanged: (v) => widget.player.seek(v.round(), andPlay: false),
              ),
            ),
            PopupMenuButton<double>(
              tooltip: 'Speed',
              child: Chip(label: Text('${widget.player.rate}x'), visualDensity: VisualDensity.compact),
              onSelected: (r) => widget.player.setRate(r).then((_) => setState(() {})),
              itemBuilder: (_) => [for (final r in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]) PopupMenuItem(value: r, child: Text('${r}x'))],
            ),
            for (final b in widget.app.hub.notebook(widget.notebookId).bookmarksOf(sel.id))
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: ActionChip(
                  avatar: const Icon(Icons.bookmark, size: 14),
                  label: Text('${_fmt(b.atMs)} ${b.label}'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.player.seek(b.atMs),
                ),
              ),
            IconButton(tooltip: 'Close', icon: const Icon(Icons.close), onPressed: () => _select(null)),
          ]);
        } else {
          body = Row(children: [
            FilledButton.icon(icon: const Icon(Icons.mic), label: const Text('Record'), onPressed: _start),
            const SizedBox(width: 12),
            if (recs.isEmpty) const Text('Strokes you write while recording are linked to the audio') else
              Expanded(
                child: ListView(scrollDirection: Axis.horizontal, children: [
                  for (final r in recs)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: InputChip(
                        avatar: const Icon(Icons.play_arrow, size: 16),
                        label: Text('${r.title} • ${_fmt(r.durationMs)}'),
                        onPressed: () => _select(r),
                        onDeleted: () => widget.app.deleteRecording(widget.notebookId, r.id),
                      ),
                    ),
                ]),
              ),
          ]);
        }
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4), child: SizedBox(height: 48, child: body)),
        );
      },
    );
  }
}
