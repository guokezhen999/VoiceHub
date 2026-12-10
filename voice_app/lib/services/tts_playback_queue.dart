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

abstract interface class TtsPlaybackBackend {
  Future<void> playWav(String path);
  Future<void> stop();
}

class TtsPlaybackInterrupted implements Exception {
  const TtsPlaybackInterrupted(this.message);

  final String message;

  @override
  String toString() => message;
}

class _AudioPlayerBackend implements TtsPlaybackBackend {
  ({AudioPlayer player, Completer<void> done})? _active;

  @override
  Future<void> playWav(String path) async {
    final player = AudioPlayer();
    final done = Completer<void>();
    _active = (player: player, done: done);
    final subscription = player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await player.play(DeviceFileSource(path));
      await done.future;
    } finally {
      if (_active?.player == player) _active = null;
      await subscription.cancel();
      await player.dispose();
    }
  }

  @override
  Future<void> stop() async {
    final active = _active;
    if (active == null) return;
    try {
      await active.player.stop();
    } finally {
      if (!active.done.isCompleted) active.done.complete();
    }
  }
}

/// Reusable non-blocking sequential TTS synthesis and audio playback queue.
class TtsPlaybackQueue<TTag> extends ChangeNotifier {
  final TtsPlaybackBackend _backend;
  Completer<void>? _cancelPlayback;
  Future<void>? _stopping;
  bool _draining = false;
  Completer<void>? _drained;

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
  final bool discardWavAfterUse;

  TtsPlaybackQueue({
    TtsPlaybackBackend? backend,
    this.onSynthesizing,
    this.onSynthesized,
    this.onError,
    this.onIdle,
    this.discardWavAfterUse = false,
  }) : _backend = backend ?? _AudioPlayerBackend();

  bool get isProcessing => _isProcessing;
  bool get isPlaying => _isPlaying;
  bool get isActive => _isProcessing || _isPlaying;
  bool get hasPendingJobs => isActive || _queue.isNotEmpty;
  TTag? get activeTag => _activeTag;
  TtsSynthesisResult? get lastResult => _lastResult;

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
    if (_draining || _stopping != null || _disposed || _queue.isEmpty) return;
    _draining = true;
    final drained = _drained = Completer<void>();

    while (_queue.isNotEmpty && _stopping == null && !_disposed) {
      final epochAtStart = _stopEpoch;
      final job = _queue.removeAt(0);
      if (!job.ttsService.isInitialized) continue;

      _isProcessing = true;
      _activeTag = job.tag;
      onSynthesizing?.call(job.tag);
      _safeNotify();

      TtsSynthesisResult? synthesized;
      try {
        final result = await job.ttsService.synthesize(
          text: job.text,
          model: job.model,
          speakerId: job.speakerId,
          speed: job.speed,
          prefix: job.prefix,
          suffix: job.suffix,
        );
        synthesized = result;
        if (_disposed || epochAtStart != _stopEpoch) continue;

        _lastResult = result;
        _isPlaying = true;
        onSynthesized?.call(result, job.tag);
        _safeNotify();

        if (_disposed || epochAtStart != _stopEpoch) continue;
        final cancellation = _cancelPlayback = Completer<void>();
        await Future.any(
            [_backend.playWav(result.wavPath), cancellation.future]);
      } catch (e) {
        if (!_disposed && epochAtStart == _stopEpoch) {
          if (e is TtsPlaybackInterrupted) _queue.clear();
          onError?.call(e, job.tag);
        }
      } finally {
        if (discardWavAfterUse && synthesized != null) {
          await job.ttsService.discardTemporaryWav(synthesized.wavPath);
        }
        _cancelPlayback = null;
        _isPlaying = false;
        _activeTag = null;
        _safeNotify();
      }
    }

    _draining = false;
    _isProcessing = false;
    _isPlaying = false;
    _activeTag = null;
    _drained = null;
    drained.complete();
    if (!_disposed) {
      onIdle?.call();
      notifyListeners();
    }
  }

  /// Stops current playback and clears all pending queued jobs.
  Future<void> stop() {
    _stopEpoch++;
    _queue.clear();
    _isProcessing = false;
    _isPlaying = false;
    _activeTag = null;
    final stopping = _stopping ??= _stopBackend();
    _safeNotify();
    return stopping;
  }

  Future<void> stopAndDrain() async {
    await stop();
    await _drained?.future;
  }

  Future<void> _stopBackend() async {
    final cancellation = _cancelPlayback;
    try {
      await Future<void>.sync(_backend.stop);
    } catch (_) {
    } finally {
      cancellation?.complete();
      _stopping = null;
      unawaited(_processQueue());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
