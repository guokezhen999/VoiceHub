import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';

import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/chat_history_store.dart';
import 'package:voice_app/services/llama_chat_service.dart';
import 'package:voice_app/services/nmt_service_common.dart';
import 'package:voice_app/services/tts_service.dart';

class ChatBubble {
  final String id;
  final String role;
  final String text;
  final bool isError;

  const ChatBubble({
    required this.id,
    required this.role,
    required this.text,
    this.isError = false,
  });
}

class ParsedMessage {
  final String thinking;
  final String response;
  final bool isThinkingComplete;
  final bool hasThinking;

  ParsedMessage({
    required this.thinking,
    required this.response,
    required this.isThinkingComplete,
    required this.hasThinking,
  });

  factory ParsedMessage.parse(String text) {
    const thinkStartTag = '<think>';
    const thinkEndTag = '</think>';

    final startIdx = text.indexOf(thinkStartTag);
    if (startIdx == -1) {
      return ParsedMessage(
        thinking: '',
        response: text,
        isThinkingComplete: false,
        hasThinking: false,
      );
    }

    final endIdx = text.indexOf(thinkEndTag, startIdx + thinkStartTag.length);
    if (endIdx == -1) {
      final thinking = text.substring(startIdx + thinkStartTag.length);
      return ParsedMessage(
        thinking: thinking,
        response: '',
        isThinkingComplete: false,
        hasThinking: true,
      );
    } else {
      final thinking = text.substring(startIdx + thinkStartTag.length, endIdx);
      final response = text.substring(endIdx + thinkEndTag.length);
      return ParsedMessage(
        thinking: thinking,
        response: response,
        isThinkingComplete: true,
        hasThinking: true,
      );
    }
  }
}

/// Controller for [ChatScreen] managing LLM chat engine lifecycle,
/// multi-turn streaming, optional TTS synthesis/playback, inline editing,
/// and chat history persistence.
class ChatController extends ChangeNotifier {
  final LlamaChatService _chatService = LlamaChatService();
  final TtsService _ttsService = TtsService();
  final AudioPlayer _audioPlayer = AudioPlayer();
  StreamSubscription<void>? _playerCompleteSub;

  bool _isInitialized = false;
  bool _isGenerating = false;
  bool _loadingModels = true;

  List<ModelInfo> _llmModels = [];
  ModelInfo? _selectedModel;

  // Optional TTS
  bool _ttsEnabled = false;
  bool _ttsInitializing = false;
  List<ModelInfo> _ttsModels = [];
  ModelInfo? _selectedTtsModel;
  int _selectedSpeakerId = 0;
  String? _playingBubbleId;
  String? _synthesizingBubbleId;

  // Persisted chat session
  String? _currentSessionId;
  DateTime? _sessionCreatedAt;

  // Edit last user question
  String? _editingBubbleId;

  final List<ChatBubble> _bubbles = [];
  int _bubbleSeq = 0;

  int? _lastInputTokens;
  double? _lastEncoderMs;
  int? _lastDecoderTokens;
  double? _lastDecoderTokensPerSec;
  bool _enableThinking = true;
  bool _isConfigExpanded = true;

  bool _disposed = false;
  VoidCallback? onScrollToBottom;

  ChatController({this.onScrollToBottom}) {
    _playerCompleteSub = _audioPlayer.onPlayerComplete.listen((_) {
      _playingBubbleId = null;
      _safeNotify();
    });
    loadModels();
    ModelManager.changeNotifier.addListener(loadModels);
  }

  // ---- Getters -------------------------------------------------------------

  bool get isInitialized => _isInitialized;
  bool get isGenerating => _isGenerating;
  bool get loadingModels => _loadingModels;

  List<ModelInfo> get llmModels => _llmModels;
  ModelInfo? get selectedModel => _selectedModel;

  bool get ttsEnabled => _ttsEnabled;
  bool get ttsInitializing => _ttsInitializing;
  List<ModelInfo> get ttsModels => _ttsModels;
  ModelInfo? get selectedTtsModel => _selectedTtsModel;
  int get selectedSpeakerId => _selectedSpeakerId;
  bool get isTtsInitialized => _ttsService.isInitialized;
  int get maxTtsSpeakerId => _ttsService.maxSpeakerId;
  String? get playingBubbleId => _playingBubbleId;
  String? get synthesizingBubbleId => _synthesizingBubbleId;

  String? get currentSessionId => _currentSessionId;
  String? get editingBubbleId => _editingBubbleId;
  List<ChatBubble> get bubbles => _bubbles;

  int? get lastInputTokens => _lastInputTokens;
  double? get lastEncoderMs => _lastEncoderMs;
  int? get lastDecoderTokens => _lastDecoderTokens;
  double? get lastDecoderTokensPerSec => _lastDecoderTokensPerSec;
  bool get enableThinking => _enableThinking;
  bool get isConfigExpanded => _isConfigExpanded;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  String _nextBubbleId() => 'b${_bubbleSeq++}';

  int? lastUserBubbleIndex() {
    for (var i = _bubbles.length - 1; i >= 0; i--) {
      if (_bubbles[i].role == 'user') return i;
    }
    return null;
  }

  /// Plain text used for copy / TTS (thinking stripped for assistant).
  static String plainTextForBubble(ChatBubble bubble) {
    if (bubble.role == 'user' || bubble.isError) return bubble.text.trim();
    final parsed = ParsedMessage.parse(bubble.text);
    if (parsed.hasThinking) {
      return parsed.isThinkingComplete ? parsed.response.trim() : '';
    }
    return bubble.text.trim();
  }

  // ---- Model loading & configuration ---------------------------------------

  Future<void> loadModels() async {
    if (_disposed) return;
    _loadingModels = true;
    _safeNotify();

    final models = await ModelManager.getModels('llm');
    final ttsModels = await ModelManager.getModels('tts');
    if (_disposed) return;

    _llmModels = models;
    _ttsModels = ttsModels;
    _loadingModels = false;

    if (_selectedModel != null &&
        !models.any((m) => m.path == _selectedModel!.path)) {
      _selectedModel = null;
      deinitializeEngine();
    }
    if (_selectedModel == null && models.isNotEmpty) {
      _selectedModel = models.first;
    }
    if (_selectedTtsModel != null &&
        !ttsModels.any((m) => m.path == _selectedTtsModel!.path)) {
      _selectedTtsModel = null;
      deinitializeTts();
    }
    if (_selectedTtsModel == null && ttsModels.isNotEmpty) {
      _selectedTtsModel = ttsModels.first;
    }
    _safeNotify();
  }

  void toggleConfigExpanded() {
    _isConfigExpanded = !_isConfigExpanded;
    _safeNotify();
  }

  void setEnableThinking(bool val) {
    _enableThinking = val;
    _safeNotify();
  }

  void setSelectedModel(ModelInfo? model) {
    _selectedModel = model;
    deinitializeEngine();
    _safeNotify();
  }

  void setTtsEnabled(bool val) {
    _ttsEnabled = val;
    if (!val) {
      deinitializeTts();
    }
    _safeNotify();
  }

  void setSelectedTtsModel(ModelInfo? model) {
    _selectedTtsModel = model;
    deinitializeTts();
    _safeNotify();
  }

  void setSelectedSpeakerId(int val) {
    _selectedSpeakerId = val;
    _safeNotify();
  }

  // ---- Engine lifecycle ----------------------------------------------------

  Future<void> deinitializeEngine() async {
    await _chatService.release();
    _isInitialized = false;
    _isConfigExpanded = true;
    _safeNotify();
  }

  void deinitializeTts() {
    _audioPlayer.stop();
    _ttsService.deinitialize();
    _playingBubbleId = null;
    _synthesizingBubbleId = null;
    _selectedSpeakerId = 0;
    _safeNotify();
  }

  Future<({bool ok, String message})> initializeEngine() async {
    if (_selectedModel == null) return (ok: false, message: '');
    try {
      await _chatService.loadModel(
        _selectedModel!,
        enableThinking: _enableThinking,
      );
      if (_disposed) {
        await _chatService.release();
        return (ok: false, message: '');
      }
      _isInitialized = true;
      _isConfigExpanded = false;
      _syncServiceHistoryFromBubbles();
      _safeNotify();
      return (
        ok: true,
        message: 'Chat engine initialized: ${_selectedModel!.name}',
      );
    } catch (e) {
      return (ok: false, message: 'Failed to initialize chat: $e');
    }
  }

  Future<({bool ok, String? message})> _ensureTtsInitialized() async {
    if (!_ttsEnabled) {
      return (ok: false, message: 'Enable TTS in configuration first.');
    }
    if (_selectedTtsModel == null) {
      return (ok: false, message: 'Please select a TTS model.');
    }
    if (_ttsService.isInitialized) return (ok: true, message: null);

    _ttsInitializing = true;
    _safeNotify();
    try {
      await _ttsService.initialize(_selectedTtsModel!);
      if (_disposed) return (ok: false, message: null);
      _selectedSpeakerId = 0;
      _ttsInitializing = false;
      _safeNotify();
      return (ok: true, message: null);
    } catch (e) {
      _ttsInitializing = false;
      _safeNotify();
      return (ok: false, message: 'Failed to initialize TTS: $e');
    }
  }

  // ---- Sessions & history --------------------------------------------------

  void _syncServiceHistoryFromBubbles() {
    if (!_chatService.isLoaded) return;
    _chatService.setHistory(
      _bubbles
          .where((b) => !b.isError && b.text.trim().isNotEmpty)
          .map((b) => ChatMessage(role: b.role, content: b.text))
          .toList(),
    );
  }

  Future<void> _persistSession() async {
    if (_bubbles.isEmpty) return;
    final hasUser =
        _bubbles.any((b) => b.role == 'user' && b.text.trim().isNotEmpty);
    if (!hasUser) return;

    final session = ChatHistoryStore.buildSession(
      existingId: _currentSessionId,
      createdAt: _sessionCreatedAt,
      modelName: _selectedModel?.name,
      messages: _bubbles
          .map((b) => (role: b.role, text: b.text, isError: b.isError))
          .toList(),
    );
    await ChatHistoryStore.save(session);
    if (_disposed) return;
    _currentSessionId = session.id;
    _sessionCreatedAt = session.createdAt;
    _safeNotify();
  }

  Future<String> loadSession(ChatHistorySession session) async {
    await _audioPlayer.stop();
    if (_disposed) return '';

    _bubbles
      ..clear()
      ..addAll(session.messages.map((m) => ChatBubble(
            id: _nextBubbleId(),
            role: m.role,
            text: m.text,
            isError: m.isError,
          )));
    _currentSessionId = session.id;
    _sessionCreatedAt = session.createdAt;
    _playingBubbleId = null;
    _synthesizingBubbleId = null;
    _editingBubbleId = null;
    _lastInputTokens = null;
    _lastEncoderMs = null;
    _lastDecoderTokens = null;
    _lastDecoderTokensPerSec = null;
    _syncServiceHistoryFromBubbles();
    _safeNotify();
    onScrollToBottom?.call();

    return _isInitialized
        ? 'Loaded chat history'
        : 'Loaded for viewing — initialize engine to continue';
  }

  Future<void> onSessionDeleted(String id) async {
    if (_currentSessionId != id) return;
    _chatService.clearHistory();
    await _audioPlayer.stop();
    if (_disposed) return;
    _bubbles.clear();
    _currentSessionId = null;
    _sessionCreatedAt = null;
    _playingBubbleId = null;
    _synthesizingBubbleId = null;
    _editingBubbleId = null;
    _safeNotify();
  }

  void clearHistory() {
    _chatService.clearHistory();
    _audioPlayer.stop();
    _bubbles.clear();
    _currentSessionId = null;
    _sessionCreatedAt = null;
    _playingBubbleId = null;
    _synthesizingBubbleId = null;
    _editingBubbleId = null;
    _lastInputTokens = null;
    _lastEncoderMs = null;
    _lastDecoderTokens = null;
    _lastDecoderTokensPerSec = null;
    _safeNotify();
  }

  // ---- TTS bubble playback -------------------------------------------------

  Future<String?> playBubble(ChatBubble bubble) async {
    final text = plainTextForBubble(bubble);
    if (text.isEmpty) return null;

    if (!_ttsEnabled || _selectedTtsModel == null) {
      return _ttsModels.isEmpty
          ? 'Import a TTS model first.'
          : 'Enable TTS and select a model in configuration.';
    }

    if (_playingBubbleId == bubble.id) {
      await _audioPlayer.stop();
      _playingBubbleId = null;
      _safeNotify();
      return null;
    }

    final initRes = await _ensureTtsInitialized();
    if (!initRes.ok || _disposed) return initRes.message;

    _synthesizingBubbleId = bubble.id;
    _playingBubbleId = null;
    _safeNotify();

    try {
      await _audioPlayer.stop();
      final result = await _ttsService.synthesize(
        text: text,
        model: _selectedTtsModel!,
        speakerId: _selectedSpeakerId,
        speed: 1.0,
        prefix: 'tts-chat',
        suffix: '-${bubble.id}',
      );
      if (_disposed) return null;
      _synthesizingBubbleId = null;
      _playingBubbleId = bubble.id;
      _safeNotify();
      await _audioPlayer.play(DeviceFileSource(result.wavPath));
      return null;
    } catch (e) {
      _synthesizingBubbleId = null;
      _playingBubbleId = null;
      _safeNotify();
      return 'TTS failed: $e';
    }
  }

  // ---- Chat messaging & editing --------------------------------------------

  Future<void> sendMessage(String rawText) async {
    final text = rawText.trim();
    if (text.isEmpty || !_isInitialized || _isGenerating) return;

    cancelEditing();
    _isGenerating = true;
    _bubbles.add(ChatBubble(id: _nextBubbleId(), role: 'user', text: text));
    _bubbles.add(ChatBubble(id: _nextBubbleId(), role: 'assistant', text: ''));
    _safeNotify();
    onScrollToBottom?.call();
    await _generateAssistantReply(text);
  }

  String? startEditing(ChatBubble bubble) {
    if (!_isInitialized || _isGenerating) {
      return 'Initialize the engine to edit and re-ask.';
    }
    final lastUser = lastUserBubbleIndex();
    if (lastUser == null || _bubbles[lastUser].id != bubble.id) {
      return 'Only the latest question can be edited.';
    }
    _editingBubbleId = bubble.id;
    _safeNotify();
    return null;
  }

  void cancelEditing() {
    if (_editingBubbleId == null) return;
    _editingBubbleId = null;
    _safeNotify();
  }

  Future<String?> submitEditedMessage(String rawText) async {
    if (!_isInitialized || _isGenerating || _editingBubbleId == null) {
      return null;
    }
    final text = rawText.trim();
    if (text.isEmpty) {
      return 'Question cannot be empty.';
    }

    final userIndex = _bubbles.indexWhere((b) => b.id == _editingBubbleId);
    final lastUser = lastUserBubbleIndex();
    if (userIndex < 0 || lastUser == null || userIndex != lastUser) {
      cancelEditing();
      return null;
    }

    final bubbleId = _bubbles[userIndex].id;
    _editingBubbleId = null;
    _isGenerating = true;
    if (userIndex + 1 < _bubbles.length) {
      _bubbles.removeRange(userIndex + 1, _bubbles.length);
    }
    _bubbles[userIndex] = ChatBubble(id: bubbleId, role: 'user', text: text);
    _bubbles.add(ChatBubble(id: _nextBubbleId(), role: 'assistant', text: ''));

    _chatService.setHistory(
      _bubbles
          .take(userIndex)
          .where((b) => !b.isError && b.text.trim().isNotEmpty)
          .map((b) => ChatMessage(role: b.role, content: b.text))
          .toList(),
    );

    _safeNotify();
    onScrollToBottom?.call();
    await _generateAssistantReply(text);
    return null;
  }

  Future<void> _generateAssistantReply(String text) async {
    try {
      await for (final partial
          in _chatService.chatStream(text, enableThinking: _enableThinking)) {
        if (_disposed) break;
        final last = _bubbles.last;
        _bubbles.last = ChatBubble(
          id: last.id,
          role: 'assistant',
          text: partial,
        );
        _safeNotify();
        onScrollToBottom?.call();
      }

      if (_disposed) return;
      final timing = _chatService.lastStreamTiming;
      if (timing != null) {
        _lastInputTokens = timing.inputTokens;
        _lastEncoderMs = timing.encoderMs;
        _lastDecoderTokens = timing.decoderTokens;
        _lastDecoderTokensPerSec = timing.decoderTokensPerSecond >= 0
            ? timing.decoderTokensPerSecond
            : null;
        _safeNotify();
      }
    } catch (e) {
      if (!_disposed && _bubbles.isNotEmpty) {
        final last = _bubbles.last;
        _bubbles.last = ChatBubble(
          id: last.id,
          role: 'assistant',
          text: '[Error: $e]',
          isError: true,
        );
        _safeNotify();
      }
    } finally {
      _isGenerating = false;
      _safeNotify();
      await _persistSession();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    ModelManager.changeNotifier.removeListener(loadModels);
    _playerCompleteSub?.cancel();
    _audioPlayer.dispose();
    _ttsService.dispose();
    _chatService.release();
    super.dispose();
  }
}
