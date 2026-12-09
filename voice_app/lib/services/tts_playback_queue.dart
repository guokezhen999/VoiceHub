import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/tts_service.dart';

/// A single synthesis + audio playback request handled sequentially by
/// [TtsPlaybackQueue].
class TtsPlaybackJob<TTag> {
  final TtsService ttsService;
  final ModelInfo model;
  final String text;
  final int speakerId;
  final double speed;
  final String prefix;
  final String suffix;
  final TTag? tag;

  const TtsPlaybackJob({
    required this.ttsService,
    required this.model,
    required this.text,
    required this.speakerId,
    required this.speed,
    this.prefix = 'tts',
    this.suffix = '',
    this.tag,
  });
}

/// Reusable non-blocking sequential TTS synthesis and audio playback queue.
///
/// Encapsulates [AudioPlayer], player-state completion signaling
/// (`_playCompleter`), queue draining, [stop], and [dispose].
class TtsPlaybackQueue<TTag> extends ChangeNotifier {
  final AudioPlayer _audioPlayer = AudioPlayer();
  StreamSubscription<PlayerState>? _playerStateSub;
  Completer<void>? _playCompleter;

  final List<TtsPlaybackJob<TTag>> _queue = [];
  bool _isProcessing = false;
  bool _isPlaying = false;
  bool _disposed = false;
  int _stopEpoch = 0;
  TTag? _activeTag;
  TtsSynthesisResult? _lastResult;

  final void Function(TTag? tag)? onSynthesizing;
  final void Function(TtsSynthesisResult result, TTag? tag)? onSynthesized;
  final void Function(Object error, TTag? tag)? onError;
  final VoidCallback? onIdle;

  TtsPlaybackQueue({
    this.onSynthesizing,
    this.onSynthesized,
    this.onError,
    this.onIdle,
  }) {
    _playerStateSub = _audioPlayer.onPlayerStateChanged.listen((state) {
      if (state == PlayerState.completed || state == PlayerState.stopped) {
        _completePlayback();
      }
    });
  }

  bool get isProcessing => _isProcessing;
  bool get isPlaying => _isPlaying;
  bool get isActive => _isProcessing || _isPlaying;
  TTag? get activeTag => _activeTag;
  TtsSynthesisResult? get lastResult => _lastResult;

  void _completePlayback() {
    if (_playCompleter != null && !_playCompleter!.isCompleted) {
      _playCompleter!.complete();
    }
    _playCompleter = null;
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Appends [job] to the queue and starts draining if idle.
  void enqueue(TtsPlaybackJob<TTag> job) {
    if (_disposed) return;
    _queue.add(job);
    _processQueue();
  }

  Future<void> _processQueue() async {
    if (_isProcessing || _disposed) return;
    _isProcessing = true;
    _safeNotify();

    while (_queue.isNotEmpty && !_disposed) {
      final epochAtStart = _stopEpoch;
      final job = _queue.removeAt(0);
      if (!job.ttsService.isInitialized) continue;

      _activeTag = job.tag;
      onSynthesizing?.call(job.tag);
      _safeNotify();

      try {
        final result = await job.ttsService.synthesize(
          text: job.text,
          model: job.model,
          speakerId: job.speakerId,
          speed: job.speed,
          prefix: job.prefix,
          suffix: job.suffix,
        );
        if (_disposed || epochAtStart != _stopEpoch) break;

        _lastResult = result;
        _isPlaying = true;
        onSynthesized?.call(result, job.tag);
        _safeNotify();

        _playCompleter = Completer<void>();
        await _audioPlayer.play(DeviceFileSource(result.wavPath));
        await _playCompleter?.future;
      } catch (e) {
        if (!_disposed && epochAtStart == _stopEpoch) {
          onError?.call(e, job.tag);
        }
      } finally {
        _isPlaying = false;
        _activeTag = null;
        _safeNotify();
      }
    }

    _isProcessing = false;
    _isPlaying = false;
    _activeTag = null;
    if (!_disposed) {
      onIdle?.call();
      notifyListeners();
    }
  }

  /// Stops current playback and clears all pending queued jobs.
  Future<void> stop() async {
    _stopEpoch++;
    _queue.clear();
    try {
      await _audioPlayer.stop();
    } catch (_) {}
    _completePlayback();
    _isProcessing = false;
    _isPlaying = false;
    _activeTag = null;
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopEpoch++;
    _queue.clear();
    _playerStateSub?.cancel();
    _playerStateSub = null;
    _completePlayback();
    _audioPlayer.dispose();
    super.dispose();
  }
}
