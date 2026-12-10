import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';
import 'package:voice_duplex_audio/voice_duplex_audio.dart';

import 'package:voice_app/ffi/voice_engine_ffi_bridge.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/tts_playback_queue.dart';

class TranslationAudioSession {
  TranslationAudioSession()
      : _duplex = !kIsWeb &&
                (defaultTargetPlatform == TargetPlatform.iOS ||
                    defaultTargetPlatform == TargetPlatform.macOS)
            ? VoiceDuplexAudio()
            : null;

  final VoiceDuplexAudio? _duplex;
  AudioRecorder? _rawRecorder;
  bool _closed = false;

  bool get supportsDuplex => _duplex != null;

  TtsPlaybackBackend? get playbackBackend {
    final duplex = _duplex;
    return duplex == null ? null : _DuplexPlaybackBackend(duplex);
  }

  Future<bool> requestPermission({required bool useTts}) async {
    final duplex = useTts ? _duplex : null;
    if (duplex != null) return duplex.requestPermission();
    return (_rawRecorder ??= AudioRecorder()).hasPermission();
  }

  Future<TranslationRecording> startRecording({
    required bool useTts,
    required AsrService asr,
    required void Function(VoiceEnginePollResult) onPoll,
    required void Function(Float32List) onSamples,
  }) async {
    if (_closed) throw StateError('Translation audio session is closed.');
    final duplex = useTts ? _duplex : null;
    if (duplex != null) {
      final capture = await duplex.startCapture();
      return TranslationRecording._(
        asr.startPcmStream(capture.pcm, onPoll, onAudioSamples: onSamples),
        () => duplex.stopCapture(capture),
        capture.ended,
      );
    }
    final recorder = _rawRecorder ??= AudioRecorder();
    final pcm = await recorder.startStream(AsrService.recordConfig);
    return TranslationRecording._(
      asr.startPcmStream(pcm, onPoll, onAudioSamples: onSamples),
      () async {
        await recorder.stop();
      },
      null,
    );
  }

  Future<void> close() async {
    _closed = true;
    try {
      await _duplex?.close();
    } finally {
      await _rawRecorder?.dispose();
    }
  }

  String startError(Object error, {required bool useTts}) {
    if (useTts && _duplex != null) {
      final detail = error is PlatformException ? error.message : null;
      final prefix = detail == null ? '' : '$detail ';
      return '${prefix}Could not start echo-cancelled recording. Try again or turn off TTS.';
    }
    return 'Could not start recording. Please try again.';
  }
}

class TranslationRecording {
  TranslationRecording._(this._pcm, this._stop, this.ended);

  final AsrPcmStream _pcm;
  final Future<void> Function() _stop;
  final Future<String?>? ended;

  Future<void> finish({required bool drain}) async {
    try {
      await _stop();
      if (drain) await _pcm.drain();
    } finally {
      await cancel();
    }
  }

  Future<void> cancel() => _pcm.cancel();
}

class _DuplexPlaybackBackend implements TtsPlaybackBackend {
  _DuplexPlaybackBackend(this._audio);

  final VoiceDuplexAudio _audio;

  @override
  Future<void> playWav(String path) async {
    try {
      await _audio.playWav(path);
    } on PlatformException catch (error) {
      if (error.code != 'duplex_audio_interrupted') rethrow;
      throw TtsPlaybackInterrupted(
          error.message ?? 'Audio interrupted. Please try again.');
    }
  }

  @override
  Future<void> stop() => _audio.stopPlayback();
}
