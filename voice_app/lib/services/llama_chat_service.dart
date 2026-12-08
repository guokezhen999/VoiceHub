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

/// LLM chat service backed by llama.cpp + Metal GPU via FFI.
///
/// Runs in a dedicated background isolate so the synchronous llama_decode
/// loop never blocks the Flutter UI thread.
///
/// Supports multi-turn conversation with history management.
///
/// Usage:
///   await LlamaChatService.init();                  // once at startup
///   final svc = LlamaChatService();
///   await svc.loadModel(modelInfo);
///   svc.chatStream("Hello!").listen((partial) { ... });
///   await svc.release();
class LlamaChatService {
  // ---- Live instances (for graceful app exit) ----------------------------
  static final Set<LlamaChatService> _liveInstances = {};

  /// Release every loaded Llama chat instance. Used on app quit.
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

  // ---- Conversation history ----------------------------------------------
  final List<ChatMessage> _history = [];

  bool get isLoaded => _worker != null;
  ModelInfo? get currentModel => _currentModel;
  List<ChatMessage> get history => List.unmodifiable(_history);

  /// Initialize the native FFI bindings. Call once at app startup.
  static Future<void> init({String? libPath}) async {
    await LlamaCppBridge.init(libPath: libPath);
  }

  /// Load a GGUF model from [modelInfo] in a background isolate.
  ///
  /// [systemPrompt] is the custom system prompt for chat mode.
  Future<void> loadModel(
    ModelInfo modelInfo, {
    String systemPrompt = 'You are a helpful, respectful and honest AI assistant.',
    int nCtx = 2048,
    int maxTokens = 1024,
    int numThreads = 4,
    int nGpuLayers = -1,
    bool enableThinking = true,
  }) async {
    if (_currentModel?.path == modelInfo.path && _worker != null) {
      return; // Already loaded.
    }
    await release();

    final modelPath = modelInfo.llmModelPath ?? modelInfo.path;
    _workerReceivePort = ReceivePort();

    _worker = await Isolate.spawn(
      _workerEntry,
      _ChatWorkerInit(
        sendPort: _workerReceivePort!.sendPort,
        modelPath: modelPath,
        systemPrompt: systemPrompt,
        nCtx: nCtx,
        maxTokens: maxTokens,
        numThreads: numThreads,
        nGpuLayers: nGpuLayers,
        enableThinking: enableThinking,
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
        _history.clear();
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
  }

  /// Send a user message and get a streaming response.
  ///
  /// The conversation history (including this new message) is sent to the LLM.
  /// Returns a [Stream] of partial response text. When the stream completes,
  /// the final response is added to history.
  Stream<String> chatStream(String userMessage, {bool enableThinking = true}) {
    if (_workerSendPort == null) {
      throw Exception('LLM chat model not loaded. Call loadModel() first.');
    }

    // Add the user message to history for this request.
    final messages = List<ChatMessage>.from(_history)
      ..add(ChatMessage(role: 'user', content: userMessage));

    final replyPort = ReceivePort();
    late StreamController<String> controller;

    controller = StreamController<String>(
      onListen: () {
        _workerSendPort!.send(NmtToggleThinkingRequest(enableThinking: enableThinking));
        _workerSendPort!.send(NmtChatRequest(
          messages: messages,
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
            // Final result: add to history.
            final responseText = (message['text'] ?? '').toString();
            _history.add(ChatMessage(role: 'user', content: userMessage));
            _history.add(ChatMessage(role: 'assistant', content: responseText));
            if (_history.length > 10) {
              _history.removeRange(0, _history.length - 10);
            }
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

  /// Clear the conversation history.
  void clearHistory() {
    _history.clear();
  }

  /// Replace in-memory conversation history (e.g. after loading a saved session).
  ///
  /// Keeps at most the last 10 messages to match [chatStream] truncation.
  void setHistory(List<ChatMessage> messages) {
    _history
      ..clear()
      ..addAll(messages.where((m) => m.role == 'user' || m.role == 'assistant'));
    if (_history.length > 10) {
      _history.removeRange(0, _history.length - 10);
    }
  }

  /// The timing result from the most recent [chatStream] call.
  TranslationResult? _lastStreamResult;
  TranslationResult? get lastStreamTiming => _lastStreamResult;

  /// Release the loaded model and terminate the background isolate.
  ///
  /// Waits for the worker to finish [destroyTranslator] (Metal/GPU teardown)
  /// before killing the isolate, avoiding crashes on app exit.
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

/// Initialisation message sent to the worker isolate for chat mode.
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

/// Entry-point for the background isolate.
void _workerEntry(_ChatWorkerInit init) {
  try {
    _workerEntryInternal(init);
  } catch (e, st) {
    init.sendPort.send(NmtWorkerError('LLM chat worker isolate init failed: $e\n$st'));
  }
}

void _workerEntryInternal(_ChatWorkerInit init) {
  // Open the native library in this isolate via the plugin loader.
  final lib = loadLlamaLibrary();

  // Look up C functions.
  final createTranslator = lib
      .lookup<NativeFunction<Pointer<Void> Function(
          Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>,
          Int32, Int32, Int32, Int32,
          Int32, Pointer<Utf8>)>>(
          'llamacpp_create_translator')
      .asFunction<Pointer<Void> Function(
          Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>,
          int, int, int, int,
          int, Pointer<Utf8>)>();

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

  final setEnableThinking = lib
      .lookup<NativeFunction<Void Function(Pointer<Void>, Int32)>>(
          'llamacpp_set_enable_thinking')
      .asFunction<void Function(Pointer<Void>, int)>();

  final lastError = lib
      .lookup<NativeFunction<Pointer<Utf8> Function()>>(
          'llamacpp_last_error')
      .asFunction<Pointer<Utf8> Function()>();

  final isReady = lib
      .lookup<NativeFunction<Int32 Function(Pointer<Void>)>>(
          'llamacpp_is_ready')
      .asFunction<int Function(Pointer<Void>)>();

  // Create the translator handle in chat mode.
  final mp = init.modelPath.toNativeUtf8();
  final sp = init.systemPrompt.toNativeUtf8();
  final emptyLang = ''.toNativeUtf8();
  final chatModeVal = init.enableThinking ? 1 : 2;
  final Pointer<Void> handle;
  try {
    handle = createTranslator(
        mp, emptyLang, emptyLang, init.nCtx, init.numThreads, init.nGpuLayers, init.maxTokens,
        chatModeVal, sp);
  } finally {
    calloc.free(mp);
    calloc.free(sp);
    calloc.free(emptyLang);
  }

  if (handle == nullptr || isReady(handle) == 0) {
    final errPtr = lastError();
    final err = errPtr == nullptr ? 'unknown error' : _safeUtf8ToDart(errPtr);
    if (handle != nullptr) {
      destroyTranslator(handle);
    }
    init.sendPort.send(NmtWorkerError('Failed to create LLM chat translator: $err'));
    return;
  }

  // Tell the main isolate we are ready.
  final requestPort = ReceivePort();
  init.sendPort.send(kNmtReady);
  init.sendPort.send(requestPort.sendPort);

  // Process chat requests.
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
      NativeCallable<_WorkerTokenCallback>? callback;
      Pointer<Utf8>? textPtr;
      Pointer<Utf8> resultPtr = nullptr;
      try {
        // Serialize messages to JSON for the C++ layer.
        final jsonList = message.messages.map((m) => m.toJson()).toList();
        final jsonStr = jsonEncode(jsonList);

        callback = NativeCallable<_WorkerTokenCallback>.isolateLocal(
          (Pointer<Utf8> tokenPtr, Pointer<Void> _) {
            try {
              final partialText = _safeUtf8ToDart(tokenPtr);
              message.replyPort.send(NmtStreamToken(partialText));
            } catch (_) {}
          },
        );

        textPtr = jsonStr.toNativeUtf8();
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
