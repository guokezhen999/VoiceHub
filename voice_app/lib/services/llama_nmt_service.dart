import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:llamacpp_macos/llamacpp_macos.dart';

import 'package:voice_app/ffi/llamacpp_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/nmt_isolate_helper.dart';
import 'package:voice_app/services/nmt_service_common.dart';

/// NMT service backed by llama.cpp + Metal GPU via FFI.
///
/// Translation runs in a dedicated **background isolate** so that the
/// synchronous llama_decode loop never blocks the Flutter UI thread.
class LlamaNmtService implements NmtBackend {
  // ---- Live instances (for graceful app exit) ----------------------------
  static final Set<LlamaNmtService> _liveInstances = {};

  /// Release every loaded Llama NMT instance. Used on app quit.
  static Future<void> releaseAll() async {
    final instances = _liveInstances.toList();
    await Future.wait(instances.map((s) => s.release()));
  }

  final NmtIsolateClient _client = NmtIsolateClient();
  ModelInfo? _currentModel;
  String _sourceLang = 'Chinese';
  String _targetLang = 'English';
  TranslationResult? _lastStreamResult;

  @override
  bool get isLoaded => _client.isRunning;
  ModelInfo? get currentModel => _currentModel;

  /// Initialize the native FFI bindings. Call once at app startup.
  static Future<void> init({String? libPath}) async {
    await LlamaCppBridge.init(libPath: libPath);
  }

  /// Load a GGUF model from [modelInfo] in a background isolate.
  /// Language settings are applied separately via [setLanguages].
  @override
  Future<void> loadModel(
    ModelInfo modelInfo, {
    String? sourceLang,
    String? targetLang,
    int nCtx = 2048,
    int maxLength = 512,
    int numThreads = 4,
    int nGpuLayers = -1,
  }) async {
    if (_currentModel?.path == modelInfo.path && _client.isRunning) {
      return; // Already loaded.
    }

    _sourceLang = sourceLang ?? 'Chinese';
    _targetLang = targetLang ?? 'English';

    final modelPath = modelInfo.llmModelPath ?? modelInfo.path;
    await _client.start<NmtWorkerInit>(
      entryPoint: _workerEntry,
      buildInit: (sendPort) => NmtWorkerInit(
        sendPort: sendPort,
        modelPath: modelPath,
        nCtx: nCtx,
        maxLength: maxLength,
        numThreads: numThreads,
        nGpuLayers: nGpuLayers,
      ),
    );

    _currentModel = modelInfo;
    _liveInstances.add(this);
    await setLanguages(_sourceLang, _targetLang);
  }

  /// Update translation languages without reloading the GGUF model.
  Future<void> setLanguages(String sourceLang, String targetLang) async {
    _sourceLang = sourceLang;
    _targetLang = targetLang;
    _client.sendCommand(NmtSetLanguagesRequest(
      sourceLang: sourceLang,
      targetLang: targetLang,
    ));
  }

  String get sourceLang => _sourceLang;
  String get targetLang => _targetLang;

  /// Translate [text] in the background isolate.
  Future<TranslationResult> translate(String text) {
    return _client.requestTranslation(
      buildRequest: (replyPort) =>
          NmtTranslateRequest(text: text, replyPort: replyPort),
      notLoadedError: 'Llama NMT model not loaded. Call loadModel() first.',
      unexpectedResponseLabel: 'Llama worker',
    );
  }

  /// Translate [text] with per-token streaming.
  @override
  Stream<String> translateStream(String text) {
    return _client.requestStream(
      sendRequest: (workerPort, replyPort) {
        workerPort.send(NmtTranslateStreamRequest(
          text: text,
          replyPort: replyPort,
        ));
      },
      notLoadedError: 'Llama NMT model not loaded. Call loadModel() first.',
      onComplete: (result) {
        _lastStreamResult = result;
      },
      emitFinalText: true,
    );
  }

  /// The timing result from the most recent [translateStream] call.
  @override
  TranslationResult? get lastStreamTiming => _lastStreamResult;

  /// Release the loaded model and terminate the background isolate.
  @override
  Future<void> release() async {
    await _client.release(timeout: const Duration(seconds: 10));
    _currentModel = null;
    _liveInstances.remove(this);
  }
}

// ===========================================================================
// Background-isolate worker
// ===========================================================================

void _workerEntry(NmtWorkerInit init) {
  try {
    _workerEntryInternal(init);
  } catch (e, st) {
    init.sendPort
        .send(NmtWorkerError('Llama worker isolate init failed: $e\n$st'));
  }
}

void _workerEntryInternal(NmtWorkerInit init) {
  final lib = loadLlamaLibrary();

  final createTranslator = lib
      .lookup<
          NativeFunction<
              Pointer<Void> Function(
                  Pointer<Utf8>,
                  Pointer<Utf8>,
                  Pointer<Utf8>,
                  Int32,
                  Int32,
                  Int32,
                  Int32,
                  Int32,
                  Pointer<Utf8>)>>('llamacpp_create_translator')
      .asFunction<
          Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>,
              int, int, int, int, int, Pointer<Utf8>)>();

  final translate = lib
      .lookup<NativeFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>>(
          'llamacpp_translate')
      .asFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>();

  final translateStreaming = lib
      .lookup<
          NativeFunction<
              Pointer<Utf8> Function(
                  Pointer<Void>,
                  Pointer<Utf8>,
                  Pointer<NativeFunction<NmtWorkerTokenCallback>>,
                  Pointer<Void>)>>('llamacpp_translate_streaming')
      .asFunction<
          Pointer<Utf8> Function(
              Pointer<Void>,
              Pointer<Utf8>,
              Pointer<NativeFunction<NmtWorkerTokenCallback>>,
              Pointer<Void>)>();

  final destroyTranslator = lib
      .lookup<NativeFunction<Void Function(Pointer<Void>)>>(
          'llamacpp_destroy_translator')
      .asFunction<void Function(Pointer<Void>)>();

  final freeString = lib
      .lookup<NativeFunction<Void Function(Pointer<Utf8>)>>(
          'llamacpp_free_string')
      .asFunction<void Function(Pointer<Utf8>)>();

  final lastError = lib
      .lookup<NativeFunction<Pointer<Utf8> Function()>>('llamacpp_last_error')
      .asFunction<Pointer<Utf8> Function()>();

  final isReady = lib
      .lookup<NativeFunction<Int32 Function(Pointer<Void>)>>('llamacpp_is_ready')
      .asFunction<int Function(Pointer<Void>)>();

  final setLanguages = lib
      .lookup<
          NativeFunction<
              Void Function(Pointer<Void>, Pointer<Utf8>,
                  Pointer<Utf8>)>>('llamacpp_set_languages')
      .asFunction<void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>();

  final mp = init.modelPath.toNativeUtf8();
  final emptyLang = ''.toNativeUtf8();
  final emptySp = ''.toNativeUtf8();
  final Pointer<Void> handle;
  try {
    handle = createTranslator(mp, emptyLang, emptyLang, init.nCtx,
        init.numThreads, init.nGpuLayers, init.maxLength, 0, emptySp);
  } finally {
    calloc.free(mp);
    calloc.free(emptyLang);
    calloc.free(emptySp);
  }

  if (handle == nullptr || isReady(handle) == 0) {
    final errPtr = lastError();
    final err = errPtr == nullptr ? 'unknown error' : safeUtf8ToDart(errPtr);
    if (handle != nullptr) {
      destroyTranslator(handle);
    }
    init.sendPort
        .send(NmtWorkerError('Failed to create Llama translator: $err'));
    return;
  }

  final requestPort = ReceivePort();
  init.sendPort.send(kNmtReady);
  init.sendPort.send(requestPort.sendPort);

  requestPort.listen((message) {
    if (message == kNmtShutdown) {
      destroyTranslator(handle);
      init.sendPort.send(kNmtShutdownDone);
      requestPort.close();
      return;
    }

    if (message is NmtSetLanguagesRequest) {
      final sl = message.sourceLang.toNativeUtf8();
      final tl = message.targetLang.toNativeUtf8();
      try {
        setLanguages(handle, sl, tl);
      } finally {
        calloc.free(sl);
        calloc.free(tl);
      }
      return;
    }

    if (message is NmtTranslateRequest) {
      Pointer<Utf8>? textPtr;
      Pointer<Utf8> resultPtr = nullptr;
      try {
        textPtr = message.text.toNativeUtf8();
        resultPtr = translate(handle, textPtr);

        if (resultPtr == nullptr) {
          final errPtr = lastError();
          final err =
              errPtr == nullptr ? 'unknown error' : safeUtf8ToDart(errPtr);
          message.replyPort.send(NmtWorkerError(err));
        } else {
          message.replyPort
              .send(decodeWorkerResultJson(safeUtf8ToDart(resultPtr)));
        }
      } catch (e) {
        message.replyPort.send(NmtWorkerError(e.toString()));
      } finally {
        if (textPtr != null) calloc.free(textPtr);
        if (resultPtr != nullptr) freeString(resultPtr);
      }
    }

    if (message is NmtTranslateStreamRequest) {
      NativeCallable<NmtWorkerTokenCallback>? callback;
      Pointer<Utf8>? textPtr;
      Pointer<Utf8> resultPtr = nullptr;
      try {
        callback = NativeCallable<NmtWorkerTokenCallback>.isolateLocal(
          (Pointer<Utf8> tokenPtr, Pointer<Void> _) {
            try {
              message.replyPort.send(NmtStreamToken(safeUtf8ToDart(tokenPtr)));
            } catch (_) {}
          },
        );

        textPtr = message.text.toNativeUtf8();
        resultPtr = translateStreaming(
            handle, textPtr, callback.nativeFunction, nullptr);

        if (resultPtr == nullptr) {
          final errPtr = lastError();
          final err =
              errPtr == nullptr ? 'unknown error' : safeUtf8ToDart(errPtr);
          message.replyPort.send(NmtWorkerError(err));
        } else {
          message.replyPort
              .send(decodeWorkerResultJson(safeUtf8ToDart(resultPtr)));
        }
      } catch (e) {
        message.replyPort.send(NmtWorkerError(e.toString()));
      } finally {
        if (textPtr != null) calloc.free(textPtr);
        if (resultPtr != nullptr) freeString(resultPtr);
        callback?.close();
      }
    }
  });
}
