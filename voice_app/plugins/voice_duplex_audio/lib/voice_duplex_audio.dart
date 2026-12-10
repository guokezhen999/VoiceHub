import 'dart:async';

import 'package:flutter/services.dart';

class DuplexCapture {
  DuplexCapture._(this._id);

  final int _id;
  final _pcm = StreamController<Uint8List>(sync: true);
  final _ended = Completer<String?>();

  Stream<Uint8List> get pcm => _pcm.stream;
  Future<String?> get ended => _ended.future;

  void _finish(String? error) {
    if (_ended.isCompleted) return;
    unawaited(_pcm.close());
    _ended.complete(error);
  }
}

class VoiceDuplexAudio {
  VoiceDuplexAudio() : _session = ++_nextSession {
    _sessions[_session] = this;
    _channel.setMethodCallHandler(_handleEvent);
  }

  static const _channel = MethodChannel('voicehub/duplex_audio');
  static final _sessions = <int, VoiceDuplexAudio>{};
  static int _nextSession = 0;

  final int _session;
  int _nextCapture = 0;
  DuplexCapture? _capture;

  Future<T?> _call<T>(String method, [Map<String, Object>? arguments]) =>
      _channel.invokeMethod<T>(method, {'session': _session, ...?arguments});

  Future<bool> requestPermission() async =>
      await _call<bool>('requestPermission') ?? false;

  Future<DuplexCapture> startCapture() async {
    if (!_sessions.containsKey(_session) || _capture != null) {
      throw StateError('Audio session is closed or already recording.');
    }
    final capture = DuplexCapture._(++_nextCapture);
    _capture = capture;
    try {
      await _call<void>('startCapture', {'capture': capture._id});
      return capture;
    } catch (_) {
      if (identical(_capture, capture)) _capture = null;
      capture._finish(null);
      rethrow;
    }
  }

  Future<void> stopCapture(DuplexCapture capture) async {
    if (identical(_capture, capture)) {
      await _call<void>('stopCapture', {'capture': capture._id});
    }
    await capture.ended;
  }

  Future<void> playWav(String path) => _call<void>('playWav', {'path': path});

  Future<void> stopPlayback() => _call<void>('stopPlayback');

  Future<void> close() async {
    if (_sessions.remove(_session) == null) return;
    _capture?._finish(null);
    _capture = null;
    await _call<void>('close');
  }

  static Future<void> _handleEvent(MethodCall event) async {
    final arguments = event.arguments as Map;
    final session = _sessions[arguments['session']];
    final capture = session?._capture;
    if (session == null ||
        capture == null ||
        capture._id != arguments['capture']) {
      return;
    }
    switch (event.method) {
      case 'pcm':
        capture._pcm.add(arguments['data'] as Uint8List);
        break;
      case 'captureEnded':
        session._capture = null;
        capture._finish(arguments['error'] as String?);
        break;
    }
  }
}
