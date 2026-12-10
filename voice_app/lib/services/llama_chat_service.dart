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

typedef ChatReplyResult = ({String? text, String? error, bool cancelled});

class CancellableChatReply {
  const CancellableChatReply(this.partials, this.done, this.cancel);

  final Stream<String> partials;
  final Future<ChatReplyResult> done;
  final void Function() cancel;
}

typedef _CancellableChatNative = Pointer<Utf8> Function(
  Pointer<Void>,
  Pointer<Utf8>,
  Pointer<NativeFunction<NmtWorkerTokenCallback>>,
  Pointer<Void>,
  Pointer<Void>,
);

class _CancelBindings {
  _CancelBindings(DynamicLibrary library)
      : create = library.lookupFunction<Pointer<Void> Function(),
            Pointer<Void> Function()>('llamacpp_create_cancel_token'),
        request = library.lookupFunction<Void Function(Pointer<Void>),
            void Function(Pointer<Void>)>('llamacpp_request_cancel'),
        destroy = library.lookupFunction<Void Function(Pointer<Void>),
            void Function(Pointer<Void>)>('llamacpp_destroy_cancel_token') {
    library.lookup<NativeFunction<_CancellableChatNative>>(
        'llamacpp_chat_streaming_cancellable');
  }

  final Pointer<Void> Function() create;
  final void Function(Pointer<Void>) request;
  final void Function(Pointer<Void>) destroy;
}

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
  _CancelBindings? _cancelBindings;
  CancellableChatReply? _activeReply;
  void Function(ChatReplyResult)? _finishReply;
  Future<void>? _releasing;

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
    bool requireCancellable = false,
  }) async {
    if (requireCancellable && _cancelBindings == null) {
      try {
        _cancelBindings = _CancelBindings(loadLlamaLibrary());
      } catch (error) {
        throw StateError(
            'Could not load voice chat inference. Rebuild the native llama.cpp library: $error');
      }
    }
    if (_currentModel?.path == modelInfo.path && _client.isRunning) {
      return; // Already loaded.
    }

    final modelPath = modelInfo.llmModelPath ?? modelInfo.path;
    await release();
    await _client.start<_ChatWorkerInit>(
      entryPoint: _workerEntry,
      onWorkerExit: () => _finishReply?.call((
        text: null,
        error: 'Chat inference worker exited unexpectedly.',
        cancelled: false,
      )),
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

  CancellableChatReply startCancellableReply(List<ChatMessage> messages) {
    final worker = _client.sendPort;
    final bindings = _cancelBindings;
    if (worker == null || bindings == null || _releasing != null) {
      throw StateError('Voice chat inference is not initialized.');
    }
    if (_activeReply != null) {
      throw StateError('A voice reply is still running.');
    }

    final token = bindings.create();
    if (token == nullptr) {
      throw StateError('Could not allocate a chat request.');
    }
    final replies = ReceivePort();
    final partials = StreamController<String>();
    final completed = Completer<ChatReplyResult>();
    var cancelled = false;

    void finish(ChatReplyResult result) {
      if (completed.isCompleted) return;
      _activeReply = null;
      _finishReply = null;
      replies.close();
      bindings.destroy(token);
      unawaited(partials.close());
      completed.complete(
          cancelled ? (text: null, error: null, cancelled: true) : result);
    }

    final reply = CancellableChatReply(partials.stream, completed.future, () {
      if (completed.isCompleted || cancelled) return;
      cancelled = true;
      bindings.request(token);
    });
    _activeReply = reply;
    _finishReply = finish;
    replies.listen((message) {
      if (message is NmtStreamToken) {
        if (!cancelled) partials.add(message.text);
      } else if (message is NmtWorkerError) {
        finish((text: null, error: message.error, cancelled: false));
      } else if (message is Map) {
        finish((
          text: message['text'] as String?,
          error: null,
          cancelled: message['cancelled'] == true,
        ));
      }
    });
    try {
      worker.send(_VoiceChatRequest(messages, replies.sendPort, token.address));
    } catch (error) {
      finish((text: null, error: error.toString(), cancelled: false));
    }
    return reply;
  }

  /// Clear the conversation history.
  void clearHistory() {
    _history.clear();
  }

  /// Replace in-memory conversation history (e.g. after loading a saved session).
  void setHistory(List<ChatMessage> messages) {
    _history
      ..clear()
      ..addAll(
          messages.where((m) => m.role == 'user' || m.role == 'assistant'));
    if (_history.length > 10) {
      _history.removeRange(0, _history.length - 10);
    }
  }

  /// The timing result from the most recent [chatStream] call.
  TranslationResult? get lastStreamTiming => _lastStreamResult;

  /// Release the loaded model and terminate the background isolate.
  Future<void> release() => _releasing ??= _release().whenComplete(() {
        _releasing = null;
      });

  Future<void> _release() async {
    final reply = _activeReply;
    if (reply != null) {
      reply.cancel();
      await reply.done;
    }
    await _client.release(timeout: const Duration(seconds: 10));
    _currentModel = null;
    _liveInstances.remove(this);
  }
}

class _VoiceChatRequest extends NmtChatRequest {
  const _VoiceChatRequest(
      List<ChatMessage> messages, SendPort replyPort, this.cancelAddress)
      : super(messages: messages, replyPort: replyPort);

  final int cancelAddress;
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
      .lookup<NativeFunction<Int32 Function(Pointer<Void>)>>(
          'llamacpp_is_ready')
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
        if (message is _VoiceChatRequest) {
          final translateCancellable = lib.lookupFunction<
              _CancellableChatNative,
              _CancellableChatNative>('llamacpp_chat_streaming_cancellable');
          resultPtr = translateCancellable(
              handle,
              textPtr,
              callback.nativeFunction,
              nullptr,
              Pointer<Void>.fromAddress(message.cancelAddress));
        } else {
          resultPtr = translateStreaming(
              handle, textPtr, callback.nativeFunction, nullptr);
        }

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
