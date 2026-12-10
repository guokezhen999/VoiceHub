import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/tts_playback_queue.dart';
import 'package:voice_app/services/tts_service.dart';

void main() {
  final model = ModelInfo(name: 'test', language: 'en', path: '', type: 'tts');
  TtsPlaybackJob<String> job(String tag) => TtsPlaybackJob(
        ttsService: _TestTts(),
        model: model,
        text: tag,
        tag: tag,
        speakerId: 0,
        speed: 1,
        prefix: 'test',
        suffix: '',
      );

  test('clears pending jobs and ignores stale completion after stop', () async {
    final backend = _TestPlayback();
    final queue = TtsPlaybackQueue<String>(backend: backend);
    addTearDown(queue.dispose);
    queue.enqueue(job('first'));
    queue.enqueue(job('discarded'));
    await _settle();
    expect(backend.paths, ['first']);

    await queue.stop();
    queue.enqueue(job('next'));
    queue.enqueue(job('last'));
    await _settle();
    expect(backend.paths, ['first', 'next']);

    backend.completions.first.complete();
    await _settle();
    expect(queue.activeTag, 'next');
    expect(backend.paths, ['first', 'next']);

    backend.completions[1].complete();
    await _settle();
    expect(backend.paths, ['first', 'next', 'last']);
    backend.completions.last.complete();
    await _settle();
    expect(queue.isActive, isFalse);
  });

  test('playback failure reports the job and lets the next job play', () async {
    final backend = _TestPlayback();
    final failed = <String?>[];
    final queue = TtsPlaybackQueue<String>(
      backend: backend,
      onError: (_, tag) => failed.add(tag),
    );
    addTearDown(queue.dispose);
    queue.enqueue(job('bad'));
    queue.enqueue(job('good'));
    await _settle();
    backend.completions.first.completeError(StateError('Invalid file'));
    await _settle();
    expect(failed, ['bad']);
    expect(backend.paths, ['bad', 'good']);
    backend.completions.last.complete();
    await _settle();
    expect(queue.isActive, isFalse);
  });

  test('route interruption clears pending playback until explicitly retried',
      () async {
    final backend = _TestPlayback();
    final queue = TtsPlaybackQueue<String>(backend: backend);
    addTearDown(queue.dispose);
    queue.enqueue(job('first'));
    queue.enqueue(job('discarded'));
    await _settle();
    backend.completions.first
        .completeError(const TtsPlaybackInterrupted('Route changed'));
    await _settle();
    expect(backend.paths, ['first']);
    expect(queue.isActive, isFalse);

    queue.enqueue(job('retry'));
    await _settle();
    expect(backend.paths, ['first', 'retry']);
    backend.completions.last.complete();
    await _settle();
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _TestPlayback implements TtsPlaybackBackend {
  final paths = <String>[];
  final completions = <Completer<void>>[];

  @override
  Future<void> playWav(String path) {
    paths.add(path);
    final completion = Completer<void>();
    completions.add(completion);
    return completion.future;
  }

  @override
  Future<void> stop() async {}
}

class _TestTts extends TtsService {
  @override
  bool get isInitialized => true;

  @override
  Future<TtsSynthesisResult> synthesize({
    required String text,
    required ModelInfo model,
    required int speakerId,
    required double speed,
    String prefix = 'tts',
    String suffix = '',
    int Function(Float32List, double)? onProgress,
  }) async =>
      TtsSynthesisResult(
          wavPath: text, elapsedSec: 0, audioDurationSec: 1, rtf: 0);
}
