import 'dart:async';

import 'package:flutter/material.dart';
import 'package:voice_app/controllers/voice_chat_controller.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/chat_history_store.dart';
import 'package:voice_app/ui/widgets/chat_history_sheet.dart';

class VoiceChatScreen extends StatefulWidget {
  const VoiceChatScreen({super.key});

  @override
  State<VoiceChatScreen> createState() => _VoiceChatScreenState();
}

class _VoiceChatScreenState extends State<VoiceChatScreen> {
  final _chat = VoiceChatController();
  final _scroll = ScrollController();
  late final AppLifecycleListener _lifecycle;
  List<ModelInfo> _asrModels = [];
  List<ModelInfo> _chatModels = [];
  List<ModelInfo> _ttsModels = [];
  ModelInfo? _asr;
  ModelInfo? _llm;
  ModelInfo? _tts;
  bool _loading = true;
  bool _scrollScheduled = false;
  int _loadVersion = 0;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _chat.addListener(_scrollToLatest);
    _lifecycle = AppLifecycleListener(
      onHide: _stop,
      onPause: _stop,
      onDetach: _stop,
    );
    ModelManager.changeNotifier.addListener(_loadModels);
    unawaited(_loadModels());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _stop();
      });
    }
  }

  Future<void> _loadModels() async {
    final version = ++_loadVersion;
    try {
      final models = await Future.wait([
        ModelManager.getModels('asr'),
        ModelManager.getModels('llm'),
        ModelManager.getModels('tts'),
      ]);
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _asrModels = models[0].where(VoiceChatController.supportsAsr).toList();
        _chatModels = models[1];
        _ttsModels = models[2];
        _asr = _retained(_asr, _asrModels);
        _llm = _retained(_llm, _chatModels);
        _tts = _retained(_tts, _ttsModels);
        _loading = false;
        _loadError = null;
      });
    } catch (error) {
      if (!mounted || version != _loadVersion) return;
      setState(() {
        _loading = false;
        _loadError = 'Could not list local models: $error';
      });
    }
  }

  ModelInfo? _retained(ModelInfo? selected, List<ModelInfo> models) =>
      models.contains(selected) ? selected : models.firstOrNull;

  void _scrollToLatest() {
    if (!_chat.isListening || _scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      if (mounted && _chat.isListening && _scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  void _stop() => unawaited(_chat.stop());

  void _start() => unawaited(_chat.start(
        asrModel: _asr!,
        chatModel: _llm!,
        ttsModel: _tts!,
      ));

  void _showHistory() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ChatHistorySheet(
        kind: ChatHistoryKind.voice,
        currentSessionId: _chat.sessionId,
        onDeleted: (id) async => _chat.onHistoryDeleted(id),
      ),
    );
  }

  @override
  void dispose() {
    ModelManager.changeNotifier.removeListener(_loadModels);
    _lifecycle.dispose();
    _chat.removeListener(_scrollToLatest);
    _chat.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _chat,
      builder: (context, _) {
        final idle = _chat.state == VoiceChatState.idle;
        final canStop =
            _chat.isListening || _chat.state == VoiceChatState.starting;
        final ready =
            idle && !_loading && _asr != null && _llm != null && _tts != null;
        final messages = _chat.messages;
        final error = _chat.error ?? _loadError;
        return SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: Column(
                children: [
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    children: [
                      TextButton.icon(
                        onPressed: idle ? _showHistory : null,
                        icon: const Icon(Icons.history),
                        label: const Text('History'),
                      ),
                      TextButton.icon(
                        onPressed: idle && messages.isNotEmpty
                            ? _chat.newConversation
                            : null,
                        icon: const Icon(Icons.add_comment_outlined),
                        label: const Text('New conversation'),
                      ),
                      if (_chat.isListening && _chat.maxSpeakerId > 0)
                        DropdownMenu<int>(
                          width: 144,
                          requestFocusOnTap: false,
                          initialSelection: _chat.speakerId,
                          onSelected: (id) {
                            if (id != null) _chat.selectSpeaker(id);
                          },
                          dropdownMenuEntries: List.generate(
                            _chat.maxSpeakerId + 1,
                            (index) => DropdownMenuEntry(
                                value: index, label: 'Voice ${index + 1}'),
                          ),
                        ),
                    ],
                  ),
                  Expanded(
                    child: ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      children: [
                        if (idle) _buildModels(),
                        if (messages.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 18),
                            child: Text(
                              'Speak naturally after starting. Talk over the AI to interrupt it. '
                              'Only text is saved in local history.',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        for (final message in messages)
                          _message(
                            context,
                            message.role == 'user' ? 'You' : 'AI',
                            message.text,
                            isUser: message.role == 'user',
                            interrupted: message.isInterrupted,
                          ),
                        if (_chat.replyText.isNotEmpty)
                          _message(context, 'AI', _chat.replyText),
                        if (_chat.partial.isNotEmpty)
                          _message(context, 'You · Transcribing', _chat.partial,
                              isUser: true),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Column(
                      children: [
                        if (error != null)
                          Tooltip(
                            message: error,
                            child: Text(error,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    color:
                                        Theme.of(context).colorScheme.error)),
                          ),
                        Wrap(
                          spacing: 12,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          alignment: WrapAlignment.center,
                          children: [
                            Semantics(liveRegion: true, child: Text(_status)),
                            FilledButton.icon(
                              onPressed:
                                  canStop ? _stop : (ready ? _start : null),
                              icon: Icon(canStop
                                  ? Icons.stop_rounded
                                  : Icons.mic_rounded),
                              label: Text(canStop
                                  ? 'End voice chat'
                                  : 'Start voice chat'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  String get _status => switch (_chat.state) {
        VoiceChatState.starting => 'Preparing local models…',
        VoiceChatState.stopping => 'Ending voice chat…',
        VoiceChatState.idle => 'Microphone off',
        VoiceChatState.listening when _chat.isSpeaking => 'Hearing you…',
        VoiceChatState.listening when _chat.isPlaying =>
          'Listening · AI speaking',
        VoiceChatState.listening when _chat.isReplying =>
          'Listening · AI preparing a reply',
        VoiceChatState.listening => 'Listening…',
      };

  Widget _buildModels() => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_loading) const LinearProgressIndicator(),
              _modelPicker('Streaming Sherpa ASR', _asr, _asrModels, (model) {
                setState(() => _asr = model);
              }),
              _modelPicker('GGUF chat model', _llm, _chatModels, (model) {
                setState(() => _llm = model);
              }),
              _modelPicker('Speech synthesis', _tts, _ttsModels, (model) {
                setState(() => _tts = model);
              }),
              if (!_loading && (_asr == null || _llm == null || _tts == null))
                const Text(
                    'Import the missing local models from Model Repository on the home screen.'),
            ],
          ),
        ),
      );

  Widget _modelPicker(String label, ModelInfo? value, List<ModelInfo> models,
      ValueChanged<ModelInfo?> change) {
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<ModelInfo>(
          isExpanded: true,
          value: value,
          hint: const Text('No compatible models'),
          onChanged: models.isEmpty ? null : change,
          items: models.map((model) {
            return DropdownMenuItem(
              value: model,
              child: Text(model.name, overflow: TextOverflow.ellipsis),
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _message(BuildContext context, String label, String text,
      {bool isUser = false, bool interrupted = false}) {
    final colors = Theme.of(context).colorScheme;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Card(
        color:
            isUser ? colors.primaryContainer : colors.surfaceContainerHighest,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(interrupted ? '$label · Interrupted' : label,
                  style: Theme.of(context).textTheme.labelMedium),
              SelectableText(text),
            ],
          ),
        ),
      ),
    );
  }
}
