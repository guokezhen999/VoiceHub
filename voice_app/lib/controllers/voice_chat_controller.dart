import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:voice_app/ffi/voice_engine_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/chat_history_store.dart';
import 'package:voice_app/services/llama_chat_service.dart';
import 'package:voice_app/services/nmt_service_common.dart';
import 'package:voice_app/services/translation_audio_session.dart';
import 'package:voice_app/services/tts_playback_queue.dart';
import 'package:voice_app/services/tts_service.dart';
import 'package:voice_app/services/voice_reply_chunker.dart';

enum VoiceChatState { idle, starting, listening, stopping }

class _VoiceReply {
  _VoiceReply(this.speakerId);

  final int speakerId;
  final chunker = VoiceReplyChunker();
  CancellableChatReply? request;
  String text = '';
  bool generated = false;
}

class VoiceChatController extends ChangeNotifier {
  VoiceChatController({
    AsrService? asr,
    LlamaChatService? chat,
    TtsService? tts,
    TranslationAudioSession Function()? createAudio,
    Future<void> Function(ChatHistorySession)? saveHistory,
  })  : _asr = asr ?? AsrService(),
        _chat = chat ?? LlamaChatService(),
        _tts = tts ?? TtsService(),
        _createAudio = createAudio ?? TranslationAudioSession.new,
        _saveHistory = saveHistory ?? ChatHistoryStore.save;

  final AsrService _asr;
  final LlamaChatService _chat;
  final TtsService _tts;
  final TranslationAudioSession Function() _createAudio;
  final Future<void> Function(ChatHistorySession) _saveHistory;

  final _messages = <ChatHistoryMessage>[];
  final _utterance = <String>[];
  TranslationAudioSession? _audio;
  TranslationRecording? _capture;
  TtsPlaybackQueue<_VoiceReply>? _playback;
  _VoiceReply? _reply;
  Future<void>? _starting;
  Future<void>? _stopping;
  Future<void>? _generation;
  Future<void> _saving = Future<void>.value();
  VoiceChatState _state = VoiceChatState.idle;
  String? _sessionId;
  DateTime? _createdAt;
  String? _modelName;
  String? _chatModelPath;
  String? _ttsModelPath;
  String? _language;
  String? _error;
  String _partial = '';
  bool _speaking = false;
  bool _pendingPrompt = false;
  int _epoch = 0;
  int _speakerId = 0;
  bool _disposed = false;

  VoiceChatState get state => _state;
  bool get isListening => _state == VoiceChatState.listening;
  bool get isSpeaking => _speaking;
  bool get isPlaying => _playback?.isPlaying ?? false;
  bool get isReplying => _reply != null;
  String get partial => _partial;
  String get replyText => _reply?.text ?? '';
  String? get error => _error;
  String? get sessionId => _sessionId;
  int get speakerId => _speakerId;
  int get maxSpeakerId => _tts.maxSpeakerId;
  List<ChatHistoryMessage> get messages => List.unmodifiable(_messages);

  static bool supportsAsr(ModelInfo model) =>
      model.type == 'asr' && model.isStreamingASR && !model.isQwen3Asr;

  void selectSpeaker(int speakerId) {
    if (!isListening || speakerId < 0 || speakerId > maxSpeakerId) return;
    _speakerId = speakerId;
    _notify();
  }

  void newConversation() {
    if (_state != VoiceChatState.idle) return;
    _resetConversation();
    _error = null;
    _notify();
  }

  void onHistoryDeleted(String id) {
    if (_state != VoiceChatState.idle || _sessionId != id) return;
    _resetConversation();
    _notify();
  }

  void _resetConversation() {
    _messages.clear();
    _sessionId = null;
    _createdAt = null;
  }

  Future<void> start({
    required String language,
    required ModelInfo asrModel,
    required ModelInfo chatModel,
    required ModelInfo ttsModel,
  }) async {
    if (_disposed || _state != VoiceChatState.idle) return;
    if (!supportsAsr(asrModel)) {
      _error = 'Select a streaming Sherpa speech recognition model.';
      _notify();
      return;
    }
    if (language.isEmpty ||
        !asrModel.languages.contains(language) ||
        !ttsModel.languages.contains(language)) {
      _error = 'Select speech recognition and synthesis models for $language.';
      _notify();
      return;
    }
    if (_chatModelPath != chatModel.path || _language != language) {
      _resetConversation();
    }
    if (_ttsModelPath != ttsModel.path) _speakerId = 0;
    _chatModelPath = chatModel.path;
    _ttsModelPath = ttsModel.path;
    _language = language;
    _modelName = chatModel.name;
    _error = null;
    _state = VoiceChatState.starting;
    final epoch = ++_epoch;
    final opening =
        _starting = _open(epoch, language, asrModel, chatModel, ttsModel);
    _notify();

    try {
      await opening;
    } catch (error) {
      if (_current(epoch)) _fail('Could not start voice chat: $error');
    } finally {
      if (identical(_starting, opening)) _starting = null;
    }
  }

  Future<void> _open(int epoch, String language, ModelInfo asrModel,
      ModelInfo chatModel, ModelInfo ttsModel) async {
    final audio = _audio = _createAudio();
    final backend = audio.playbackBackend;
    if (!audio.supportsDuplex || backend == null) {
      throw StateError('Echo-cancelled audio is unavailable on this platform.');
    }
    if (!await audio.requestPermission(useTts: true)) {
      throw StateError('Allow microphone access in System Settings to start.');
    }
    if (!_current(epoch)) return;
    await _chat.loadModel(chatModel,
        systemPrompt:
            'Reply in $language. Keep replies brief and conversational, '
            'using plain text suitable for reading aloud.',
        maxTokens: 256,
        enableThinking: false,
        requireCancellable: true);
    if (!_current(epoch)) return;
    await _asr.initialize(asrModel);
    if (!_current(epoch)) return;
    await _tts.initialize(ttsModel);
    if (!_current(epoch)) return;
    if (_speakerId > _tts.maxSpeakerId) _speakerId = 0;

    _playback = TtsPlaybackQueue<_VoiceReply>(
      backend: backend,
      discardWavAfterUse: true,
      onIdle: _finishReplyIfReady,
      onError: (error, reply) {
        if (isListening && identical(reply, _reply)) {
          _fail('Voice playback failed: $error');
        }
      },
    )..addListener(_notify);
    final capture = await audio.startRecording(
      useTts: true,
      asr: _asr,
      onPoll: (poll) {
        if (_current(epoch) && isListening) _onPoll(poll, ttsModel);
      },
      onSamples: (_) {},
    );
    if (!_current(epoch)) {
      await capture.cancel();
      return;
    }
    _capture = capture;
    _state = VoiceChatState.listening;
    _notify();
    unawaited(capture.ended?.then((error) {
      if (!_current(epoch)) return;
      _fail(error ?? 'Microphone capture stopped. Start again to reconnect.');
    }));
  }

  void _onPoll(VoiceEnginePollResult poll, ModelInfo ttsModel) {
    if (poll.speaking && !_speaking && _reply != null) _interruptReply();
    final previousPartial = _partial;
    final previouslySpeaking = _speaking;
    _speaking = poll.speaking;
    _partial = _speaking ? poll.partial : '';
    _utterance.addAll(poll.finalized
        .map((text) => text.trim())
        .where((text) => text.isNotEmpty));

    if (!_speaking && _utterance.isNotEmpty) {
      if (_reply != null) _interruptReply();
      _appendMessage('user', _utterance.join(' '));
      _utterance.clear();
      _pendingPrompt = true;
      _persist();
      _notify();
    } else if (_partial != previousPartial || _speaking != previouslySpeaking) {
      _notify();
    }
    _startPendingReply(ttsModel);
  }

  void _startPendingReply(ModelInfo ttsModel) {
    if (!isListening || isSpeaking || !_pendingPrompt || _generation != null) {
      return;
    }
    _pendingPrompt = false;
    final reply = _reply = _VoiceReply(_speakerId);
    final generation = _generation = _runReply(reply, ttsModel);
    _notify();
    unawaited(generation.whenComplete(() {
      _generation = null;
      _startPendingReply(ttsModel);
    }));
  }

  Future<void> _runReply(_VoiceReply reply, ModelInfo ttsModel) async {
    try {
      final request = reply.request = _chat.startCancellableReply(_context());
      await for (final partial in request.partials) {
        if (identical(reply, _reply)) _updateReply(reply, ttsModel, partial);
      }
      final result = await request.done;
      if (!identical(reply, _reply)) return;
      if (result.cancelled) {
        _interruptReply();
        return;
      }
      if (result.error != null) throw StateError(result.error!);
      _updateReply(reply, ttsModel, result.text ?? '', isFinal: true);
      if (reply.text.trim().isEmpty) {
        _fail('The selected chat model returned no spoken reply.');
        return;
      }
      reply.generated = true;
      _finishReplyIfReady();
    } catch (error) {
      if (identical(reply, _reply)) _fail('Could not generate a reply: $error');
    } finally {
      final request = reply.request;
      if (request != null) {
        request.cancel();
        await request.done;
      }
    }
  }

  List<ChatMessage> _context() {
    final context = <ChatMessage>[];
    for (final message in _messages.reversed) {
      if (message.isInterrupted || message.isError) continue;
      if (context.isNotEmpty && context.last.role == message.role) {
        final newer = context.removeLast();
        context.add(ChatMessage(
            role: message.role, content: '${message.text}\n${newer.content}'));
      } else {
        if (context.length == 10) break;
        context.add(ChatMessage(role: message.role, content: message.text));
      }
    }
    return context.reversed
        .skipWhile((message) => message.role != 'user')
        .toList();
  }

  void _updateReply(_VoiceReply reply, ModelInfo model, String snapshot,
      {bool isFinal = false}) {
    reply.text = VoiceReplyChunker.visibleText(snapshot);
    for (final chunk in reply.chunker.take(reply.text, isFinal: isFinal)) {
      _playback?.enqueue(TtsPlaybackJob(
        ttsService: _tts,
        model: model,
        text: chunk,
        speakerId: reply.speakerId,
        speed: 1.0,
        prefix: 'tts-voice-chat',
        tag: reply,
      ));
    }
    _notify();
  }

  void _finishReplyIfReady() {
    final reply = _reply;
    if (reply == null ||
        !reply.generated ||
        _playback?.hasPendingJobs == true) {
      return;
    }
    _reply = null;
    if (reply.text.trim().isNotEmpty) {
      _appendMessage('assistant', reply.text.trim());
      _persist();
    }
    _notify();
  }

  void _interruptReply({bool stopPlayback = true}) {
    final reply = _reply;
    _reply = null;
    if (stopPlayback) unawaited(_playback?.stop());
    if (reply == null) return;
    reply.request?.cancel();
    if (reply.text.trim().isNotEmpty) {
      _appendMessage('assistant', reply.text.trim(), interrupted: true);
      _persist();
    }
    _notify();
  }

  void _appendMessage(String role, String text, {bool interrupted = false}) {
    _messages.add(ChatHistoryMessage(
      role: role,
      text: text,
      timestamp: DateTime.now().toUtc(),
      isInterrupted: interrupted,
    ));
  }

  void _persist() {
    if (_messages.isEmpty) return;
    final now = DateTime.now().toUtc();
    final session = ChatHistorySession(
      id: _sessionId ??= ChatHistoryStore.newId(),
      createdAt: _createdAt ??= now,
      updatedAt: now,
      firstUserMessage: _messages.first.text,
      modelName: _modelName,
      kind: ChatHistoryKind.voice,
      messages: List.of(_messages),
    );
    _saving =
        _saving.then((_) => _saveHistory(session)).catchError((Object error) {
      _error ??= 'Could not save voice chat history: $error';
      _notify();
    });
  }

  Future<void> stop() {
    if (_stopping case final stopping?) return stopping;
    if (_state == VoiceChatState.idle) return Future<void>.value();
    ++_epoch;
    _state = VoiceChatState.stopping;
    _speaking = false;
    _partial = '';
    _utterance.clear();
    _pendingPrompt = false;
    _interruptReply(stopPlayback: false);
    final stopping = _stopping = _close().whenComplete(() {
      _stopping = null;
      _state = VoiceChatState.idle;
      _notify();
    });
    _notify();
    return stopping;
  }

  Future<void> _close() async {
    final playback = _playback;
    final audio = _audio;
    final playbackDone = playback?.stopAndDrain();
    await _clean(() async => audio?.close());
    await _clean(() async => _starting, reportError: false);
    await _clean(() async => _capture?.cancel());
    _capture = null;
    _audio = null;
    await Future.wait([
      _clean(() async => playbackDone),
      _clean(() async => _generation),
      _clean(_asr.deinitialize),
      _clean(_chat.release),
      _saving,
    ]);
    playback?.dispose();
    _playback = null;
    _tts.deinitialize();
  }

  Future<void> _clean(Future<void> Function() close,
      {bool reportError = true}) async {
    try {
      await close();
    } catch (error) {
      if (reportError) _error ??= 'Could not close voice chat: $error';
    }
  }

  bool _current(int epoch) => !_disposed && epoch == _epoch;

  void _fail(String message) {
    _error = message;
    unawaited(stop());
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stop());
    super.dispose();
  }
}
