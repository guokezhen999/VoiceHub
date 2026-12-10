import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'package:voice_app/services/nmt_service_common.dart';

/// FFI callback type for streaming token callbacks from C++ NMT / LLM engines.
typedef NmtWorkerTokenCallback = Void Function(Pointer<Utf8>, Pointer<Void>);

/// Safely converts a C UTF-8 pointer to a Dart String without throwing on
/// malformed byte sequences (e.g. partial multi-byte streaming tokens).
String safeUtf8ToDart(Pointer<Utf8> ptr) {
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

/// Decodes a JSON result payload returned by the C++ worker, falling back to a
/// plain-text map for backward compatibility.
Map<String, dynamic> decodeWorkerResultJson(String resultStr) {
  try {
    return jsonDecode(resultStr) as Map<String, dynamic>;
  } catch (_) {
    return <String, dynamic>{
      'text': resultStr,
      'encoder_ms': -1.0,
      'decoder_ms': -1.0,
      'decoder_tokens': -1,
    };
  }
}

/// Parses a worker result map into a [TranslationResult].
TranslationResult translationResultFromMap(Map<dynamic, dynamic> map) {
  return TranslationResult(
    text: (map['text'] ?? '').toString(),
    inputTokens: (map['input_tokens'] ?? 0) as int,
    encoderMs: (map['encoder_ms'] ?? 0).toDouble(),
    decoderMs: (map['decoder_ms'] ?? 0).toDouble(),
    decoderTokens: (map['decoder_tokens'] ?? 0) as int,
  );
}

/// Reusable host-side lifecycle manager for background NMT / LLM worker isolates.
///
/// Handles spawning, ready handshake (`kNmtReady` + `SendPort` / `NmtWorkerError`),
/// single-shot translation requests, streaming token responses, and serialized
/// graceful shutdown (`kNmtShutdown` -> `kNmtShutdownDone`).
class NmtIsolateClient {
  Isolate? _worker;
  SendPort? _workerSendPort;
  ReceivePort? _workerReceivePort;
  StreamSubscription<dynamic>? _workerSub;
  Completer<void>? _shutdownCompleter;
  Future<void>? _releasing;

  bool get isRunning => _worker != null;
  SendPort? get sendPort => _workerSendPort;

  /// Spawns a worker isolate with [entryPoint] and waits until the worker sends
  /// its request [SendPort] (or fails with [NmtWorkerError]).
  Future<void> start<TInit>({
    required void Function(TInit) entryPoint,
    required TInit Function(SendPort sendPort) buildInit,
    Duration releaseTimeout = const Duration(seconds: 10),
    void Function()? onWorkerExit,
  }) async {
    await release(timeout: releaseTimeout);

    _workerReceivePort = ReceivePort();
    _worker = await Isolate.spawn<TInit>(
      entryPoint,
      buildInit(_workerReceivePort!.sendPort),
      onExit: _workerReceivePort!.sendPort,
    );

    final completer = Completer<void>();
    _workerSub = _workerReceivePort!.listen((message) {
      if (message == null) {
        _worker = null;
        _workerSendPort = null;
        if (!completer.isCompleted) {
          completer.completeError(StateError('Inference worker exited during initialization.'));
        }
        if (_shutdownCompleter case final shutdown? when !shutdown.isCompleted) {
          shutdown.complete();
        }
        onWorkerExit?.call();
        return;
      }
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
      await release(timeout: releaseTimeout);
      rethrow;
    }
  }

  /// Sends a fire-and-forget command message to the worker if running.
  void sendCommand(Object message) {
    _workerSendPort?.send(message);
  }

  /// Sends a single-shot request and awaits a [TranslationResult] reply.
  Future<TranslationResult> requestTranslation({
    required Object Function(SendPort replyPort) buildRequest,
    required String notLoadedError,
    required String unexpectedResponseLabel,
  }) async {
    final port = _workerSendPort;
    if (port == null) {
      throw Exception(notLoadedError);
    }

    final replyPort = ReceivePort();
    try {
      port.send(buildRequest(replyPort.sendPort));
      final result = await replyPort.first;
      if (result is NmtWorkerError) {
        throw Exception(result.error);
      }
      if (result is Map) {
        return translationResultFromMap(result);
      }
      throw Exception('Unexpected response from $unexpectedResponseLabel: $result');
    } finally {
      replyPort.close();
    }
  }

  /// Sends a streaming request and exposes cumulative partial text tokens as a
  /// Dart [Stream<String>].
  Stream<String> requestStream({
    required void Function(SendPort workerPort, SendPort replyPort) sendRequest,
    required String notLoadedError,
    required void Function(TranslationResult result) onComplete,
    bool emitFinalText = true,
  }) {
    final port = _workerSendPort;
    if (port == null) {
      throw Exception(notLoadedError);
    }

    final replyPort = ReceivePort();
    late StreamController<String> controller;

    controller = StreamController<String>(
      onListen: () {
        sendRequest(port, replyPort.sendPort);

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
            final result = translationResultFromMap(message);
            onComplete(result);
            if (!controller.isClosed) {
              if (emitFinalText) {
                controller.add(result.text);
              }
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

  /// Gracefully shuts down the worker isolate, waiting up to [timeout] for
  /// `kNmtShutdownDone` before falling back to `Isolate.kill`.
  Future<void> release({Duration timeout = const Duration(seconds: 10)}) async {
    if (_releasing != null) return _releasing!;
    if (_worker == null && _workerReceivePort == null) return;

    _releasing = _doRelease(timeout);
    try {
      await _releasing;
    } finally {
      _releasing = null;
    }
  }

  Future<void> _doRelease(Duration timeout) async {
    bool shutdownAcked = false;
    if (_workerSendPort != null) {
      _shutdownCompleter = Completer<void>();
      try {
        _workerSendPort!.send(kNmtShutdown);
        await _shutdownCompleter!.future.timeout(timeout, onTimeout: () {});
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
  }
}
