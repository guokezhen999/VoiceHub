import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:opus_mt_macos/opus_mt_macos.dart';

import 'package:voice_app/ffi/opus_mt_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/nmt_isolate_helper.dart';
import 'package:voice_app/services/nmt_service_common.dart';

/// NMT service backed by the native opus-mt C++ library via FFI.
///
/// Translation runs in a dedicated **background isolate** so that the
/// encoder-decoder inference loop (which is synchronous C++ code) never
/// blocks the Flutter UI thread.
class NativeNmtService implements NmtBackend {
  final NmtIsolateClient _client = NmtIsolateClient();
  ModelInfo? _currentModel;
  TranslationResult? _lastStreamResult;

  @override
  bool get isLoaded => _client.isRunning;
  ModelInfo? get currentModel => _currentModel;

  /// Initialize the native FFI bindings. Call once at app startup.
  static Future<void> init({String? libPath}) async {
    await OpusMtBridge.init(libPath: libPath);
  }

  /// Load an opus-mt model from [modelInfo] in a background isolate.
  ///
  /// [sourceLang] and [targetLang] are accepted for interface compatibility
  /// but are not used by the Marian ONNX backend.
  @override
  Future<void> loadModel(
    ModelInfo modelInfo, {
    String? sourceLang, // unused — Marian selects lang from model dir
    String? targetLang, // unused — Marian selects lang from model dir
    int maxLength = 512,
    int numThreads = 4,
  }) async {
    if (_currentModel?.path == modelInfo.path && _client.isRunning) {
      return; // Already loaded.
    }

    await _client.start<NmtWorkerInit>(
      entryPoint: _workerEntry,
      releaseTimeout: const Duration(seconds: 2),
      buildInit: (sendPort) => NmtWorkerInit(
        sendPort: sendPort,
        modelPath: modelInfo.path,
        maxLength: maxLength,
        numThreads: numThreads,
      ),
    );
    _currentModel = modelInfo;
  }

  /// Translate [text] in the background isolate.
  Future<TranslationResult> translate(String text, {String? targetLangToken}) {
    final sourceText = (targetLangToken != null && targetLangToken.isNotEmpty)
        ? '$targetLangToken $text'
        : text;

    return _client.requestTranslation(
      buildRequest: (replyPort) =>
          NmtTranslateRequest(text: sourceText, replyPort: replyPort),
      notLoadedError: 'Native NMT model not loaded. Call loadModel() first.',
      unexpectedResponseLabel: 'NMT worker',
    );
  }

  /// Release the loaded model and terminate the background isolate.
  @override
  Future<void> release() async {
    await _client.release(timeout: const Duration(seconds: 2));
    _currentModel = null;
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
      notLoadedError: 'Native NMT model not loaded. Call loadModel() first.',
      onComplete: (result) {
        _lastStreamResult = result;
      },
      emitFinalText: false,
    );
  }

  /// The timing result from the most recent [translateStream] call.
  @override
  TranslationResult? get lastStreamTiming => _lastStreamResult;
}

// ===========================================================================
// Background-isolate worker
// ===========================================================================

void _workerEntry(NmtWorkerInit init) {
  try {
    _workerEntryInternal(init);
  } catch (e, st) {
    init.sendPort.send(NmtWorkerError('Worker isolate init failed: $e\n$st'));
  }
}

void _workerEntryInternal(NmtWorkerInit init) {
  final lib = loadOpusMtLibrary();

  final createTranslator = lib
      .lookup<NativeFunction<Pointer<Void> Function(Pointer<Utf8>, Int32, Int32)>>(
          'opus_mt_create_translator')
      .asFunction<Pointer<Void> Function(Pointer<Utf8>, int, int)>();

  final translate = lib
      .lookup<NativeFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>>(
          'opus_mt_translate')
      .asFunction<Pointer<Utf8> Function(Pointer<Void>, Pointer<Utf8>)>();

  final destroyTranslator = lib
      .lookup<NativeFunction<Void Function(Pointer<Void>)>>(
          'opus_mt_destroy_translator')
      .asFunction<void Function(Pointer<Void>)>();

  final freeString = lib
      .lookup<NativeFunction<Void Function(Pointer<Utf8>)>>(
          'opus_mt_free_string')
      .asFunction<void Function(Pointer<Utf8>)>();

  final lastError = lib
      .lookup<NativeFunction<Pointer<Utf8> Function()>>('opus_mt_last_error')
      .asFunction<Pointer<Utf8> Function()>();

  final isReady = lib
      .lookup<NativeFunction<Int32 Function(Pointer<Void>)>>('opus_mt_is_ready')
      .asFunction<int Function(Pointer<Void>)>();

  final translateStreaming = lib
      .lookup<
          NativeFunction<
              Pointer<Utf8> Function(
                  Pointer<Void>,
                  Pointer<Utf8>,
                  Pointer<NativeFunction<NmtWorkerTokenCallback>>,
                  Pointer<Void>)>>('opus_mt_translate_streaming')
      .asFunction<
          Pointer<Utf8> Function(
              Pointer<Void>,
              Pointer<Utf8>,
              Pointer<NativeFunction<NmtWorkerTokenCallback>>,
              Pointer<Void>)>();

  final dirPtr = init.modelPath.toNativeUtf8();
  final Pointer<Void> handle;
  try {
    handle = createTranslator(dirPtr, init.maxLength, init.numThreads);
  } finally {
    calloc.free(dirPtr);
  }

  if (handle == nullptr || isReady(handle) == 0) {
    final errPtr = lastError();
    final err = errPtr == nullptr ? 'unknown error' : safeUtf8ToDart(errPtr);
    if (handle != nullptr) {
      destroyTranslator(handle);
    }
    init.sendPort.send(NmtWorkerError('Failed to create translator: $err'));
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
