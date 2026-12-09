import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:llamacpp_macos/llamacpp_macos.dart';

import 'package:voice_app/ffi/llamacpp_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/nmt_isolate_helper.dart';
import 'package:voice_app/services/nmt_service_common.dart';

/// LLM chat service backed by llama.cpp + Metal GPU via FFI.
///
/// Runs in a dedicated background isolate so the synchronous llama_decode
/// loop never blocks the Flutter UI thread.
class LlamaChatService {
  // ---- Live instances (for graceful app exit) ----------------------------
  static final Set<LlamaChatService> _liveInstances = {};

  /// Release every loaded Llama chat instance. Used on app quit.
  static Future<void> releaseAll() async {
    final instances = _liveInstances.toList();
    await Future.wait(instances.map((s) => s.release()));
  }

  final NmtIsolateClient _client = NmtIsolateClient();
  ModelInfo? _currentModel;
  final List<ChatMessage> _history = [];
  TranslationResult? _lastStreamResult;

  bool get isLoaded => _client.isRunning;
  ModelInfo? get currentModel => _currentModel;
  List<ChatMessage> get history => List.unmodifiable(_history);

  /// Initialize the native FFI bindings. Call once at app startup.
  static Future<void> init({String? libPath}) async {
    await LlamaCppBridge.init(libPath: libPath);
  }

  /// Load a GGUF model from [modelInfo] in a background isolate.
  Future<void> loadModel(
    ModelInfo modelInfo, {
    String systemPrompt =
        'You are a helpful, respectful and honest AI assistant.',
    int nCtx = 2048,
    int maxTokens = 1024,
    int numThreads = 4,
    int nGpuLayers = -1,
    bool enableThinking = true,
  }) async {
    if (_currentModel?.path == modelInfo.path && _client.isRunning) {
      return; // Already loaded.
    }

    final modelPath = modelInfo.llmModelPath ?? modelInfo.path;
    await _client.start<_ChatWorkerInit>(
      entryPoint: _workerEntry,
      buildInit: (sendPort) => _ChatWorkerInit(
        sendPort: sendPort,
        modelPath: modelPath,
        systemPrompt: systemPrompt,
        nCtx: nCtx,
        maxTokens: maxTokens,
        numThreads: numThreads,
        nGpuLayers: nGpuLayers,
        enableThinking: enableThinking,
      ),
    );

    _currentModel = modelInfo;
    _history.clear();
    _liveInstances.add(this);
  }

  /// Send a user message and get a streaming response.
  Stream<String> chatStream(String userMessage, {bool enableThinking = true}) {
    final messages = List<ChatMessage>.from(_history)
      ..add(ChatMessage(role: 'user', content: userMessage));

    return _client.requestStream(
      sendRequest: (workerPort, replyPort) {
        workerPort
            .send(NmtToggleThinkingRequest(enableThinking: enableThinking));
        workerPort.send(NmtChatRequest(
          messages: messages,
          replyPort: replyPort,
        ));
      },
      notLoadedError: 'LLM chat model not loaded. Call loadModel() first.',
      onComplete: (result) {
        _history.add(ChatMessage(role: 'user', content: userMessage));
        _history.add(ChatMessage(role: 'assistant', content: result.text));
        if (_history.length > 10) {
          _history.removeRange(0, _history.length - 10);
        }
        _lastStreamResult = result;
      },
      emitFinalText: true,
    );
  }

  /// Clear the conversation history.
  void clearHistory() {
    _history.clear();
  }

  /// Replace in-memory conversation history (e.g. after loading a saved session).
  void setHistory(List<ChatMessage> messages) {
    _history
      ..clear()
      ..addAll(messages.where((m) => m.role == 'user' || m.role == 'assistant'));
    if (_history.length > 10) {
      _history.removeRange(0, _history.length - 10);
    }
  }

  /// The timing result from the most recent [chatStream] call.
  TranslationResult? get lastStreamTiming => _lastStreamResult;

  /// Release the loaded model and terminate the background isolate.
  Future<void> release() async {
    await _client.release(timeout: const Duration(seconds: 10));
    _currentModel = null;
    _liveInstances.remove(this);
  }
}

// ===========================================================================
// Background-isolate worker
// ===========================================================================

class _ChatWorkerInit {
  final SendPort sendPort;
  final String modelPath;
  final String systemPrompt;
  final int nCtx;
  final int maxTokens;
  final int numThreads;
  final int nGpuLayers;
  final bool enableThinking;
  const _ChatWorkerInit({
    required this.sendPort,
    required this.modelPath,
    required this.systemPrompt,
    this.nCtx = 2048,
    this.maxTokens = 1024,
    this.numThreads = 4,
    this.nGpuLayers = -1,
    this.enableThinking = true,
  });
}

void _workerEntry(_ChatWorkerInit init) {
  try {
    _workerEntryInternal(init);
  } catch (e, st) {
    init.sendPort
        .send(NmtWorkerError('LLM chat worker isolate init failed: $e\n$st'));
  }
}

void _workerEntryInternal(_ChatWorkerInit init) {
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

  final setEnableThinking = lib
      .lookup<NativeFunction<Void Function(Pointer<Void>, Int32)>>(
          'llamacpp_set_enable_thinking')
      .asFunction<void Function(Pointer<Void>, int)>();

  final lastError = lib
      .lookup<NativeFunction<Pointer<Utf8> Function()>>('llamacpp_last_error')
      .asFunction<Pointer<Utf8> Function()>();

  final isReady = lib
      .lookup<NativeFunction<Int32 Function(Pointer<Void>)>>('llamacpp_is_ready')
      .asFunction<int Function(Pointer<Void>)>();

  final mp = init.modelPath.toNativeUtf8();
  final sp = init.systemPrompt.toNativeUtf8();
  final emptyLang = ''.toNativeUtf8();
  final chatModeVal = init.enableThinking ? 1 : 2;
  final Pointer<Void> handle;
  try {
    handle = createTranslator(mp, emptyLang, emptyLang, init.nCtx,
        init.numThreads, init.nGpuLayers, init.maxTokens, chatModeVal, sp);
  } finally {
    calloc.free(mp);
    calloc.free(sp);
    calloc.free(emptyLang);
  }

  if (handle == nullptr || isReady(handle) == 0) {
    final errPtr = lastError();
    final err = errPtr == nullptr ? 'unknown error' : safeUtf8ToDart(errPtr);
    if (handle != nullptr) {
      destroyTranslator(handle);
    }
    init.sendPort
        .send(NmtWorkerError('Failed to create LLM chat translator: $err'));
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

    if (message is NmtToggleThinkingRequest) {
      setEnableThinking(handle, message.enableThinking ? 1 : 0);
      return;
    }

    if (message is NmtChatRequest) {
      NativeCallable<NmtWorkerTokenCallback>? callback;
      Pointer<Utf8>? textPtr;
      Pointer<Utf8> resultPtr = nullptr;
      try {
        final jsonList = message.messages.map((m) => m.toJson()).toList();
        final jsonStr = jsonEncode(jsonList);

        callback = NativeCallable<NmtWorkerTokenCallback>.isolateLocal(
          (Pointer<Utf8> tokenPtr, Pointer<Void> _) {
            try {
              message.replyPort.send(NmtStreamToken(safeUtf8ToDart(tokenPtr)));
            } catch (_) {}
          },
        );

        textPtr = jsonStr.toNativeUtf8();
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
