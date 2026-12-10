import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

import 'package:voice_app/models/model_manager.dart';

/// Synthesis result returned by [TtsService.synthesize].
class TtsSynthesisResult {
  /// Absolute path of the written WAV file.
  final String wavPath;

  /// Wall-clock time for the synthesis call (seconds).
  final double elapsedSec;

  /// Duration of the generated audio (seconds).
  final double audioDurationSec;

  /// Real-Time Factor = elapsedSec / audioDurationSec.
  final double rtf;

  const TtsSynthesisResult({
    required this.wavPath,
    required this.elapsedSec,
    required this.audioDurationSec,
    required this.rtf,
  });
}

// -----------------------------------------------------------------------------
// Worker isolate protocol
// -----------------------------------------------------------------------------

class _TtsInitRequest {
  final bool isSplit;
  final String ttsEngineType;
  final String? encoderPath;
  final String? decoderPath;
  final String modelPath;
  final String modelDirPath;
  final String tokensPath;
  final String lexiconPath;
  final String ruleFsts;
  final String dataDir;
  final String dictDir;
  final String provider;
  final SendPort replyPort;

  const _TtsInitRequest({
    required this.isSplit,
    required this.ttsEngineType,
    required this.encoderPath,
    required this.decoderPath,
    required this.modelPath,
    required this.modelDirPath,
    required this.tokensPath,
    required this.lexiconPath,
    required this.ruleFsts,
    required this.dataDir,
    required this.dictDir,
    required this.provider,
    required this.replyPort,
  });
}

class _TtsInitResponse {
  final int numSpeakers;
  final String? error;

  const _TtsInitResponse({this.numSpeakers = 0, this.error});
}

class _TtsSynthesizeRequest {
  final String normalizedText;
  final int speakerId;
  final double speed;
  final String filename;
  final bool reportProgress;
  final SendPort replyPort;

  const _TtsSynthesizeRequest({
    required this.normalizedText,
    required this.speakerId,
    required this.speed,
    required this.filename,
    required this.reportProgress,
    required this.replyPort,
  });
}

class _TtsProgressEvent {
  final Float32List samples;
  final double progress;

  const _TtsProgressEvent(this.samples, this.progress);
}

class _TtsSynthesizeResponse {
  final String? wavPath;
  final double elapsedSec;
  final double audioDurationSec;
  final double rtf;
  final String? error;

  const _TtsSynthesizeResponse({
    this.wavPath,
    this.elapsedSec = 0.0,
    this.audioDurationSec = 0.0,
    this.rtf = 0.0,
    this.error,
  });
}

class _TtsDisposeRequest {
  const _TtsDisposeRequest();
}

void _ttsWorkerMain(SendPort mainSendPort) {
  final commandPort = ReceivePort();
  mainSendPort.send(commandPort.sendPort);

  sherpa_onnx.OfflineTts? tts;

  commandPort.listen((message) {
    if (message is _TtsInitRequest) {
      try {
        tts?.free();
        tts = null;

        sherpa_onnx.initBindings();

        final sherpa_onnx.OfflineTtsModelConfig modelConfig;
        if (message.isSplit && message.ttsEngineType == 'matcha') {
          final matcha = sherpa_onnx.OfflineTtsMatchaModelConfig(
            acousticModel: message.encoderPath!,
            vocoder: message.decoderPath!,
            lexicon: message.lexiconPath,
            tokens: message.tokensPath,
            dataDir: message.dataDir,
          );
          modelConfig = sherpa_onnx.OfflineTtsModelConfig(
            numThreads: 2,
            matcha: matcha,
            provider: message.provider,
          );
        } else if (message.isSplit && message.ttsEngineType == 'vits_online') {
          final vits = sherpa_onnx.OfflineTtsVitsModelConfig(
            model: message.modelDirPath,
            lexicon: message.lexiconPath,
            tokens: message.tokensPath,
            dataDir: message.dataDir,
            dictDir: message.dictDir,
          );
          modelConfig = sherpa_onnx.OfflineTtsModelConfig(
            numThreads: 2,
            vits: vits,
            provider: message.provider,
          );
        } else {
          final vits = sherpa_onnx.OfflineTtsVitsModelConfig(
            model: message.modelPath,
            lexicon: message.lexiconPath,
            tokens: message.tokensPath,
            dataDir: message.dataDir,
            dictDir: message.dictDir,
          );
          modelConfig = sherpa_onnx.OfflineTtsModelConfig(
            numThreads: 2,
            vits: vits,
            provider: message.provider,
          );
        }

        final config = sherpa_onnx.OfflineTtsConfig(
          model: modelConfig,
          ruleFsts: message.ruleFsts,
        );
        tts = sherpa_onnx.OfflineTts(config);
        message.replyPort.send(_TtsInitResponse(numSpeakers: tts!.numSpeakers));
      } catch (e) {
        tts?.free();
        tts = null;
        message.replyPort.send(_TtsInitResponse(error: e.toString()));
      }
    } else if (message is _TtsSynthesizeRequest) {
      final engine = tts;
      if (engine == null) {
        message.replyPort.send(
          const _TtsSynthesizeResponse(
              error: 'TtsService worker is not initialized.'),
        );
        return;
      }

      try {
        final genConfig = sherpa_onnx.OfflineTtsGenerationConfig(
          sid: message.speakerId,
          speed: message.speed,
          silenceScale: 0.2,
        );

        final stopwatch = Stopwatch()..start();

        final audio = message.reportProgress
            ? engine.generateWithConfig(
                text: message.normalizedText,
                config: genConfig,
                onProgress: (samples, progress) {
                  message.replyPort.send(_TtsProgressEvent(samples, progress));
                  return 1;
                },
              )
            : engine.generateWithConfig(
                text: message.normalizedText,
                config: genConfig,
              );

        final file = File(message.filename);
        if (!file.parent.existsSync()) {
          file.parent.createSync(recursive: true);
        }

        final ok = sherpa_onnx.writeWave(
          filename: message.filename,
          samples: audio.samples,
          sampleRate: audio.sampleRate,
        );
        if (!ok) {
          throw Exception('Failed to write WAV file: ${message.filename}');
        }

        stopwatch.stop();
        final elapsed = stopwatch.elapsed.inMilliseconds / 1000.0;
        final audioDuration =
            audio.sampleRate > 0 ? audio.samples.length / audio.sampleRate : 0.0;
        final rtf = audioDuration > 0 ? elapsed / audioDuration : 0.0;

        message.replyPort.send(_TtsSynthesizeResponse(
          wavPath: message.filename,
          elapsedSec: elapsed,
          audioDurationSec: audioDuration,
          rtf: rtf,
        ));
      } catch (e) {
        message.replyPort.send(_TtsSynthesizeResponse(error: e.toString()));
      }
    } else if (message is _TtsDisposeRequest) {
      try {
        tts?.free();
      } catch (_) {}
      tts = null;
      commandPort.close();
    }
  });
}

/// Shared TTS engine lifecycle and synthesis helpers.
///
/// Runs [sherpa_onnx.OfflineTts] initialization, synthesis, and WAV encoding
/// inside a dedicated background worker isolate so the Flutter UI thread
/// never stalls.
class TtsService {
  // ---------------------------------------------------------------------------
  // Engine state (readable by callers)
  // ---------------------------------------------------------------------------

  bool _isInitialized = false;
  ModelInfo? _currentModel;
  int _maxSpeakerId = 0;

  Isolate? _workerIsolate;
  SendPort? _workerSendPort;
  int _generation = 0;
  final Set<String> _generatedWavPaths = <String>{};

  bool get isInitialized => _isInitialized;
  ModelInfo? get currentModel => _currentModel;

  /// Maximum valid speaker ID (numSpeakers - 1). 0 when only one speaker.
  int get maxSpeakerId => _maxSpeakerId;

  // ---------------------------------------------------------------------------
  // Engine lifecycle
  // ---------------------------------------------------------------------------

  /// Initialises [sherpa_onnx.OfflineTts] for [model] on a background isolate.
  ///
  /// Handles all three engine types automatically:
  ///   - `matcha`      → [sherpa_onnx.OfflineTtsMatchaModelConfig]
  ///   - `vits_online` → [sherpa_onnx.OfflineTtsVitsModelConfig] (dir path)
  ///   - else          → [sherpa_onnx.OfflineTtsVitsModelConfig] (file path)
  ///
  /// Throws on failure so callers can catch and show a snack-bar.
  Future<void> initialize(ModelInfo model) async {
    if (_isInitialized) return;

    final gen = ++_generation;

    final encoderPath = model.ttsEncoderPath;
    final decoderPath = model.ttsDecoderPath;
    final isSplit = encoderPath != null && decoderPath != null;

    final tokensPath = model.tokensPath!;
    final lexiconPath = model.lexiconPath ?? '';
    final ruleFsts = model.ruleFsts;

    // The espeak-ng data_dir is ONLY for phoneme-based VITS models
    // (piper/coqui/icefall) that lack a lexicon. Feeding it to jieba/lexicon
    // models such as melo or fanchen corrupts synthesis, so we only resolve it
    // when no lexicon exists.
    var dataDir = '';
    if (lexiconPath.isEmpty) {
      dataDir = model.ttsDataDirPath ?? '';
      if (dataDir.isEmpty) {
        final appSupport = await getApplicationSupportDirectory();
        final globalEspeakDir =
            Directory(p.join(appSupport.path, 'espeak-ng-data'));
        if (globalEspeakDir.existsSync()) {
          dataDir = globalEspeakDir.path;
        }
      }
    }

    final modelPath = model.ttsModelPath ?? '';
    if (!isSplit && modelPath.isEmpty) {
      throw Exception('VITS model file not found in directory ${model.path}');
    }

    final provider = (Platform.isMacOS || Platform.isIOS) ? 'coreml' : 'cpu';

    final readyPort = ReceivePort();
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(_ttsWorkerMain, readyPort.sendPort);
      final workerSendPort = await readyPort.first as SendPort;
      readyPort.close();

      if (gen != _generation) {
        workerSendPort.send(const _TtsDisposeRequest());
        return;
      }

      final initReply = ReceivePort();
      workerSendPort.send(_TtsInitRequest(
        isSplit: isSplit,
        ttsEngineType: model.ttsEngineType,
        encoderPath: encoderPath,
        decoderPath: decoderPath,
        modelPath: modelPath,
        modelDirPath: model.path,
        tokensPath: tokensPath,
        lexiconPath: lexiconPath,
        ruleFsts: ruleFsts,
        dataDir: dataDir,
        dictDir: model.ttsDictDirPath ?? '',
        provider: provider,
        replyPort: initReply.sendPort,
      ));

      final response = await initReply.first as _TtsInitResponse;
      initReply.close();

      if (gen != _generation) {
        workerSendPort.send(const _TtsDisposeRequest());
        return;
      }

      if (response.error != null) {
        workerSendPort.send(const _TtsDisposeRequest());
        throw Exception(response.error);
      }

      _workerIsolate = isolate;
      _workerSendPort = workerSendPort;
      _currentModel = model;
      _maxSpeakerId = (response.numSpeakers > 0) ? response.numSpeakers - 1 : 0;
      _isInitialized = true;
    } catch (_) {
      readyPort.close();
      isolate?.kill(priority: Isolate.immediate);
      rethrow;
    }
  }

  /// Frees the native TTS engine, shuts down the worker isolate, and cleans up
  /// temporary WAV files generated by this service.
  void deinitialize() {
    _generation++;
    _workerSendPort?.send(const _TtsDisposeRequest());
    _workerSendPort = null;
    _workerIsolate?.kill(priority: Isolate.beforeNextEvent);
    _workerIsolate = null;
    _currentModel = null;
    _isInitialized = false;
    _maxSpeakerId = 0;
    _cleanupTempWavFiles();
  }

  /// Disposes this service (alias for [deinitialize]) and cleans up old temp
  /// `tts-*.wav` files.
  void dispose() {
    deinitialize();
    _cleanupStaleTempTtsFiles();
  }

  void _cleanupTempWavFiles() {
    if (_generatedWavPaths.isEmpty) return;
    final paths = List<String>.from(_generatedWavPaths);
    _generatedWavPaths.clear();
    for (final path in paths) {
      try {
        final f = File(path);
        if (f.existsSync()) {
          f.deleteSync();
        }
      } catch (_) {}
    }
  }

  Future<void> discardTemporaryWav(String path) async {
    if (!_generatedWavPaths.remove(path)) return;
    try {
      await File(path).delete();
    } on FileSystemException {
      if (await File(path).exists()) _generatedWavPaths.add(path);
    }
  }

  void _cleanupStaleTempTtsFiles() {
    getTemporaryDirectory().then((dir) async {
      if (!await dir.exists()) return;
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is File) {
          final name = p.basename(entity.path);
          if (name.startsWith('tts-') && name.endsWith('.wav')) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    }).catchError((_) {});
  }

  // ---------------------------------------------------------------------------
  // Synthesis
  // ---------------------------------------------------------------------------

  /// Synthesises [text] on the background isolate and writes the result to a
  /// temporary WAV file.
  ///
  /// [prefix] is prepended to the file name (e.g. `'tts'` or `'tts-cascade'`).
  /// [suffix] is appended before the `.wav` extension (e.g. speaker/speed tag).
  ///
  /// Returns a [TtsSynthesisResult] with the file path and timing metrics.
  /// Throws if the engine is not initialised or if WAV encoding fails.
  Future<TtsSynthesisResult> synthesize({
    required String text,
    required ModelInfo model,
    required int speakerId,
    required double speed,
    String prefix = 'tts',
    String suffix = '',
    int Function(Float32List samples, double progress)? onProgress,
  }) async {
    final workerPort = _workerSendPort;
    if (!_isInitialized || workerPort == null) {
      throw StateError('TtsService is not initialized. Call initialize() first.');
    }

    // Pre-process text based on engine type.
    final encoderPath = model.ttsEncoderPath;
    final decoderPath = model.ttsDecoderPath;
    final isSplit = encoderPath != null && decoderPath != null;

    final String normalizedText =
        isSplit ? model.normalizeText(text) : convertFullWidthToHalfWidth(text);

    final filename = await generateWavFilename(prefix, suffix);
    final replyPort = ReceivePort();
    final completer = Completer<TtsSynthesisResult>();

    late final StreamSubscription<dynamic> sub;
    sub = replyPort.listen((msg) {
      if (msg is _TtsProgressEvent) {
        onProgress?.call(msg.samples, msg.progress);
      } else if (msg is _TtsSynthesizeResponse) {
        sub.cancel();
        replyPort.close();
        if (msg.error != null || msg.wavPath == null) {
          completer.completeError(
            Exception(msg.error ?? 'Unknown TTS synthesis error'),
          );
        } else {
          _generatedWavPaths.add(msg.wavPath!);
          completer.complete(TtsSynthesisResult(
            wavPath: msg.wavPath!,
            elapsedSec: msg.elapsedSec,
            audioDurationSec: msg.audioDurationSec,
            rtf: msg.rtf,
          ));
        }
      }
    });

    workerPort.send(_TtsSynthesizeRequest(
      normalizedText: normalizedText,
      speakerId: speakerId,
      speed: speed,
      filename: filename,
      reportProgress: onProgress != null,
      replyPort: replyPort.sendPort,
    ));

    return completer.future;
  }

  // ---------------------------------------------------------------------------
  // Static helpers
  // ---------------------------------------------------------------------------

  /// Converts full-width CJK punctuation to ASCII half-width equivalents.
  ///
  /// Used for VITS (non-split) models that do not have an online text
  /// normaliser.
  static String convertFullWidthToHalfWidth(String text) {
    var result = text;
    const fullToHalf = {
      '，': ',',
      '。': '.',
      '！': '!',
      '？': '?',
      '：': ':',
      '；': ';',
      '（': '(',
      '）': ')',
      '【': '[',
      '】': ']',
      '《': '<',
      '》': '>',
      '\u201c': '"', // "
      '\u201d': '"', // "
      '\u2018': "'", // '
      '\u2019': "'", // '
      '、': ',',
      '—': '-',
      '～': '~',
      '\u3000': ' ', // ideographic space
    };
    fullToHalf.forEach((full, half) {
      result = result.replaceAll(full, half);
    });
    return result;
  }

  /// Generates a temporary WAV file path.
  ///
  /// Example: `tts-1721012345678-sid-0-speed-1.0.wav`
  static Future<String> generateWavFilename(
      String prefix, String suffix) async {
    final dir = await getTemporaryDirectory();
    final name = '$prefix-${DateTime.now().millisecondsSinceEpoch}$suffix.wav';
    return p.join(dir.path, name);
  }
}
