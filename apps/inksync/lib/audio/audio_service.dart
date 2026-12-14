import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

/// All microphone/recorder calls live here so a plugin update touches one file.
class RecorderService {
  final AudioRecorder _rec = AudioRecorder();

  /// Starts AAC capture into [path]. False if microphone permission was denied.
  Future<bool> start(String path) async {
    if (!await _rec.hasPermission()) return false;
    await _rec.start(
      const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 64000, sampleRate: 44100, numChannels: 1),
      path: path,
    );
    return true;
  }

  /// Stops and returns the file path (null if nothing was recorded).
  Future<String?> stop() => _rec.stop();

  /// 0..1 live input level for the waveform indicator.
  Stream<double> level() => _rec
      .onAmplitudeChanged(const Duration(milliseconds: 80))
      .map((a) => ((a.current + 60) / 60).clamp(0.0, 1.0));

  Future<void> dispose() => _rec.dispose();
}

/// Playback with position/duration notifiers for the seek bar and replay.
class PlayerService {
  final AudioPlayer _p = AudioPlayer();
  final ValueNotifier<int> positionMs = ValueNotifier(0);
  final ValueNotifier<bool> playing = ValueNotifier(false);
  double _rate = 1.0;
  late final StreamSubscription<Duration> _posSub;
  late final StreamSubscription<PlayerState> _stateSub;

  PlayerService() {
    _posSub = _p.onPositionChanged.listen((d) => positionMs.value = d.inMilliseconds);
    _stateSub = _p.onPlayerStateChanged.listen((s) => playing.value = s == PlayerState.playing);
  }

  double get rate => _rate;

  Future<void> load(String path) async {
    await _p.stop();
    await _p.setSourceDeviceFile(path);
    positionMs.value = 0;
  }

  Future<void> play() => _p.resume();
  Future<void> pause() => _p.pause();
  Future<void> stop() => _p.stop();

  /// Jump to [ms]; starts playback if [andPlay].
  Future<void> seek(int ms, {bool andPlay = true}) async {
    await _p.seek(Duration(milliseconds: ms));
    positionMs.value = ms;
    if (andPlay) await _p.resume();
  }

  Future<void> setRate(double r) async {
    _rate = r;
    await _p.setPlaybackRate(r);
  }

  Future<void> dispose() async {
    await _posSub.cancel();
    await _stateSub.cancel();
    await _p.dispose();
  }
}
