import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:llamacpp_macos/llamacpp_macos.dart';

import 'package:voice_app/ffi/llamacpp_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/nmt_service_common.dart';

// FFI callback type for streaming token callbacks from C++.
typedef _WorkerTokenCallback = Void Function(Pointer<Utf8>, Pointer<Void>);

/// NMT service backed by llama.cpp + Metal GPU via FFI.
///
/// Translation runs in a dedicated **background isolate** so that the
/// synchronous llama_decode loop never blocks the Flutter UI thread.
///
/// Usage:
///   await LlamaNmtService.init();                  // once at startup
///   final svc = LlamaNmtService();
///   await svc.loadModel(modelInfo);
///   final result = await svc.translate("你好世界");
///   await svc.release();
class LlamaNmtService implements NmtBackend {
  // ---- Live instances (for graceful app exit) ----------------------------
  static final Set<LlamaNmtService> _liveInstances = {};

  /// Release every loaded Llama NMT instance. Used on app quit.
  static Future<void> releaseAll() async {
    final instances = _liveInstances.toList();
    await Future.wait(instances.map((s) => s.release()));
  }

  // ---- Background-isolate communication ----------------------------------
  Isolate? _worker;
  SendPort? _workerSendPort;
  ReceivePort? _workerReceivePort;
  StreamSubscription<dynamic>? _workerSub;
  Completer<void>? _shutdownCompleter;
  Future<void>? _releasing;

  ModelInfo? _currentModel;
  String _sourceLang = 'Chinese';
  String _targetLang = 'English';

  @override
  bool get isLoaded => _worker != null;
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
    if (_currentModel?.path == modelInfo.path && _worker != null) {
      return; // Already loaded.
    }
    await release();

    _sourceLang = sourceLang ?? 'Chinese';
    _targetLang = targetLang ?? 'English';

    final modelPath = modelInfo.llmModelPath ?? modelInfo.path;
    _workerReceivePort = ReceivePort();

    _worker = await Isolate.spawn(
      _workerEntry,
      NmtWorkerInit(
        sendPort: _workerReceivePort!.sendPort,
        modelPath: modelPath,
        nCtx: nCtx,
        maxLength: maxLength,
        numThreads: numThreads,
        nGpuLayers: nGpuLayers,
      ),
    );

    // Wait for the worker to signal it is ready.
    final completer = Completer<void>();
    _workerSub = _workerReceivePort!.listen((message) {
      if (message == kNmtShutdownDone) {
        if (_shutdownCompleter != null && !_shutdownCompleter!.isCompleted) {
          _shutdownCompleter!.complete();
        }
        return;
      }

      if (completer.isCompleted) return;

      if (message == kNmtReady) {
        return;
      }

      if (message is SendPort) {
        _workerSendPort = message;
        _currentModel = modelInfo;
        _liveInstances.add(this);
        completer.complete();
        return;
      }

      if (message is NmtWorkerError) {
        completer.completeError(Exception(message.error));
        return;
      }
    });

    try {
      await completer.future;
    } catch (_) {
      await release();
      rethrow;
    }
    await setLanguages(_sourceLang, _targetLang);
  }

  /// Update translation languages without reloading the GGUF model.
  Future<void> setLanguages(String sourceLang, String targetLang) async {
    _sourceLang = sourceLang;
    _targetLang = targetLang;
    if (_workerSendPort == null) return;

    _workerSendPort!.send(NmtSetLanguagesRequest(
      sourceLang: sourceLang,
      targetLang: targetLang,
    ));
  }

  String get sourceLang => _sourceLang;
  String get targetLang => _targetLang;

  /// Translate [text] in the background isolate.
  Future<TranslationResult> translate(String text) async {
    if (_workerSendPort == null) {
      throw Exception('Llama NMT model not loaded. Call loadModel() first.');
    }

    final replyPort = ReceivePort();
    try {
      _workerSendPort!.send(NmtTranslateRequest(
        text: text,
        replyPort: replyPort.sendPort,
      ));

      final result = await replyPort.first;
      if (result is NmtWorkerError) {
        throw Exception(result.error);
      }
      if (result is Map) {
        return TranslationResult(
          text: (result['text'] ?? '').toString(),
          inputTokens: (result['input_tokens'] ?? 0) as int,
          encoderMs: (result['encoder_ms'] ?? 0).toDouble(),
          decoderMs: (result['decoder_ms'] ?? 0).toDouble(),
          decoderTokens: (result['decoder_tokens'] ?? 0) as int,
        );
      }
      throw Exception('Unexpected response from Llama worker: $result');
    } finally {
      replyPort.close();
    }
  }

  /// Translate [text] with per-token streaming.
  @override
  Stream<String> translateStream(String text) {
    if (_workerSendPort == null) {
      throw Exception('Llama NMT model not loaded. Call loadModel() first.');
    }

    final replyPort = ReceivePort();
    late StreamController<String> controller;

    controller = StreamController<String>(
      onListen: () {
        _workerSendPort!.send(NmtTranslateStreamRequest(
          text: text,
          replyPort: replyPort.sendPort,
        ));

        replyPort.listen((message) {
          if (message is NmtWorkerError) {
            if (!controller.isClosed) {
              controller.addError(Exception(message.error));
              controller.close();
            }
            replyPort.close();
          } else if (message is NmtStreamToken) {
            if (!controller.isClosed) {
              controller.add(message.text);
            }
          } else if (message is Map) {
            final responseText = (message['text'] ?? '').toString();
            _lastStreamResult = TranslationResult(
              text: responseText,
              inputTokens: (message['input_tokens'] ?? 0) as int,
              encoderMs: (message['encoder_ms'] ?? 0).toDouble(),
              decoderMs: (message['decoder_ms'] ?? 0).toDouble(),
              decoderTokens: (message['decoder_tokens'] ?? 0) as int,
            );
            if (!controller.isClosed) {
              controller.add(responseText);
              controller.close();
            }
            replyPort.close();
          }
        });
      },
      onCancel: () {
        replyPort.close();
      },
    );

    return controller.stream;
  }

  /// The timing result from the most recent [translateStream] call.
  TranslationResult? _lastStreamResult;
  @override
  TranslationResult? get lastStreamTiming => _lastStreamResult;

  /// Release the loaded model and terminate the background isolate.
  ///
  /// Waits for the worker to finish [destroyTranslator] (Metal/GPU teardown)
  /// before killing the isolate, avoiding crashes on app exit.
  @override
  Future<void> release() async {
    if (_releasing != null) return _releasing!;
    if (_worker == null && _workerReceivePort == null) return;

    _releasing = _doRelease();
    try {
      await _releasing;
    } finally {
      _releasing = null;
    }
  }

  Future<void> _doRelease() async {
    bool shutdownAcked = false;
    if (_workerSendPort != null) {
      _shutdownCompleter = Completer<void>();
      try {
        _workerSendPort!.send(kNmtShutdown);
        await _shutdownCompleter!.future.timeout(
          const Duration(seconds: 10),
          onTimeout: () {},
        );
        shutdownAcked = _shutdownCompleter?.isCompleted ?? false;
      } catch (_) {}
      _shutdownCompleter = null;
      _workerSendPort = null;
    }

    await _workerSub?.cancel();
    _workerSub = null;
    _workerReceivePort?.close();
    _workerReceivePort = null;

    // Native resources are already freed; a gentle kill is only a fallback.
    _worker?.kill(
      priority: shutdownAcked ? Isolate.beforeNextEvent : Isolate.immediate,
    );
    _worker = null;
    _currentModel = null;
    _liveInstances.remove(this);
  }
}

// ===========================================================================
// Background-isolate worker
// ===========================================================================

/// Entry-point for the background isolate.
void _workerEntry(NmtWorkerInit init) {
  try {
    _workerEntryInternal(init);
  } catch (e, st) {
    init.sendPort.send(NmtWorkerError('Llama worker isolate init failed: $e\n$st'));
  }
}

String _safeUtf8ToDart(Pointer<Utf8> ptr) {
  if (ptr == nullptr) return '';
  try {
    return ptr.toDartString();
  } catch (_) {
    final units = ptr.cast<Uint8>();
    int len = 0;
    while (units[len] != 0) {
      len++;
    }
    return utf8.decode(units.asTypedList(len), allowMalformed: true);
  }
}

void _workerEntryInternal(NmtWorkerInit init) {
  // Open the native library in this isolate via the plugin loader.
  final lib = loadLlamaLibrary();

  // Look up C functions.
  final createTranslator = lib
      .lookup<NativeFunction<Pointer<Void> Function(
          Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Int32, Int32, Int32, Int32,
          Int32, Pointer<Utf8>)>>(
          'llamacpp_create_translator')
      .asFunction<Pointer<Void> Function(
          Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, int, int, int, int,
          int, Pointer<Utf8>)>();

  final translate = lib
      .lookup<NativeFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>>(
          'llamacpp_translate')
      .asFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>();

  final translateStreaming = lib
      .lookup<NativeFunction<Pointer<Utf8> Function(
          Pointer<Void>, Pointer<Utf8>,
          Pointer<NativeFunction<_WorkerTokenCallback>>, Pointer<Void>)>>(
          'llamacpp_translate_streaming')
      .asFunction<Pointer<Utf8> Function(
          Pointer<Void>, Pointer<Utf8>,
          Pointer<NativeFunction<_WorkerTokenCallback>>, Pointer<Void>)>();

  final destroyTranslator = lib
      .lookup<NativeFunction<Void Function(Pointer<Void>)>>(
          'llamacpp_destroy_translator')
      .asFunction<void Function(Pointer<Void>)>();

  final freeString = lib
      .lookup<NativeFunction<Void Function(Pointer<Utf8>)>>(
          'llamacpp_free_string')
      .asFunction<void Function(Pointer<Utf8>)>();

  final lastError = lib
      .lookup<NativeFunction<Pointer<Utf8> Function()>>(
          'llamacpp_last_error')
      .asFunction<Pointer<Utf8> Function()>();

  final isReady = lib
      .lookup<NativeFunction<Int32 Function(Pointer<Void>)>>(
          'llamacpp_is_ready')
      .asFunction<int Function(Pointer<Void>)>();

  final setLanguages = lib
      .lookup<NativeFunction<Void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>>(
          'llamacpp_set_languages')
      .asFunction<void Function(Pointer<Void>, Pointer<Utf8>, Pointer<Utf8>)>();

  // Create the translator handle (translation mode: chat_mode=0).
  // Languages are set after load via llamacpp_set_languages.
  final mp = init.modelPath.toNativeUtf8();
  final emptyLang = ''.toNativeUtf8();
  final emptySp = ''.toNativeUtf8();
  final Pointer<Void> handle;
  try {
    handle = createTranslator(
        mp, emptyLang, emptyLang, init.nCtx, init.numThreads, init.nGpuLayers, init.maxLength,
        0, emptySp);
  } finally {
    calloc.free(mp);
    calloc.free(emptyLang);
    calloc.free(emptySp);
  }

  if (handle == nullptr || isReady(handle) == 0) {
    final errPtr = lastError();
    final err = errPtr == nullptr ? 'unknown error' : _safeUtf8ToDart(errPtr);
    if (handle != nullptr) {
      destroyTranslator(handle);
    }
    init.sendPort.send(NmtWorkerError('Failed to create Llama translator: $err'));
    return;
  }

  // Tell the main isolate we are ready.
  final requestPort = ReceivePort();
  init.sendPort.send(kNmtReady);
  init.sendPort.send(requestPort.sendPort);

  // Process translation requests.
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
          final err = errPtr == nullptr ? 'unknown error' : _safeUtf8ToDart(errPtr);
          message.replyPort.send(NmtWorkerError(err));
        } else {
          final resultStr = _safeUtf8ToDart(resultPtr);
          try {
            final jsonMap = jsonDecode(resultStr) as Map<String, dynamic>;
            message.replyPort.send(jsonMap);
          } catch (_) {
            message.replyPort.send(<String, dynamic>{
              'text': resultStr,
              'encoder_ms': -1.0,
              'decoder_ms': -1.0,
              'decoder_tokens': -1,
            });
          }
        }
      } catch (e) {
        message.replyPort.send(NmtWorkerError(e.toString()));
      } finally {
        if (textPtr != null) calloc.free(textPtr);
        if (resultPtr != nullptr) freeString(resultPtr);
      }
    }

    if (message is NmtTranslateStreamRequest) {
      NativeCallable<_WorkerTokenCallback>? callback;
      Pointer<Utf8>? textPtr;
      Pointer<Utf8> resultPtr = nullptr;
      try {
        callback = NativeCallable<_WorkerTokenCallback>.isolateLocal(
          (Pointer<Utf8> tokenPtr, Pointer<Void> _) {
            try {
              final partialText = _safeUtf8ToDart(tokenPtr);
              message.replyPort.send(NmtStreamToken(partialText));
            } catch (_) {}
          },
        );

        textPtr = message.text.toNativeUtf8();
        resultPtr = translateStreaming(
            handle, textPtr, callback.nativeFunction, nullptr);

        if (resultPtr == nullptr) {
          final errPtr = lastError();
          final err = errPtr == nullptr ? 'unknown error' : _safeUtf8ToDart(errPtr);
          message.replyPort.send(NmtWorkerError(err));
        } else {
          final resultStr = _safeUtf8ToDart(resultPtr);
          try {
            final jsonMap = jsonDecode(resultStr) as Map<String, dynamic>;
            message.replyPort.send(jsonMap);
          } catch (_) {
            message.replyPort.send(<String, dynamic>{
              'text': resultStr,
              'encoder_ms': -1.0,
              'decoder_ms': -1.0,
              'decoder_tokens': -1,
            });
          }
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
