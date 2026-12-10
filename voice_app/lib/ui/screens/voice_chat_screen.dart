import 'dart:async';

import 'package:flutter/material.dart';
import 'package:voice_app/controllers/voice_chat_controller.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/chat_history_store.dart';
import 'package:voice_app/ui/widgets/chat_history_sheet.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';

class VoiceChatScreen extends StatefulWidget {
  const VoiceChatScreen({super.key});

  @override
  State<VoiceChatScreen> createState() => _VoiceChatScreenState();
}

class _VoiceChatScreenState extends State<VoiceChatScreen> {
  static const _accent = Color(0xFF005C97);
  static const _text = Color(0xFF2D3748);
  static const _divider = Color(0xFFE8EDF4);
  final _chat = VoiceChatController();
  final _scroll = ScrollController();
  late final AppLifecycleListener _lifecycle;
  List<ModelInfo> _asrModels = [];
  List<ModelInfo> _chatModels = [];
  List<ModelInfo> _ttsModels = [];
  List<ModelInfo> _languageAsr = [];
  List<ModelInfo> _languageTts = [];
  String? _language;
  ModelInfo? _asr;
  ModelInfo? _llm;
  ModelInfo? _tts;
  bool _loading = true;
  bool _scrollScheduled = false;
  int _loadVersion = 0;
  String? _loadError;

  bool get _idle => _chat.state == VoiceChatState.idle;
  bool get _configured =>
      LanguageManager.enabledLanguages.contains(_language) &&
      _asr != null &&
      _llm != null &&
      _tts != null;

  List<String> get _languages => LanguageManager.languages
      .where(LanguageManager.enabledLanguages.contains)
      .toList();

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
        final languages = _languages;
        if (!languages.contains(_language)) {
          _language = _defaultLanguage(languages);
        }
        _updateLanguageModels();
        _llm = _retained(_llm, _chatModels);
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

  String? _defaultLanguage(List<String> languages) {
    final compatible = languages.where((language) =>
        _asrModels.any((model) => model.languages.contains(language)) &&
        _ttsModels.any((model) => model.languages.contains(language)));
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    final preferred = switch (locale.languageCode) {
      'zh' => 'Chinese',
      'en' => 'English',
      _ => null,
    };
    if (preferred != null && compatible.contains(preferred)) return preferred;
    return compatible.firstOrNull ?? languages.firstOrNull;
  }

  void _updateLanguageModels() {
    final language = _language;
    _languageAsr = language == null
        ? []
        : _asrModels
            .where((model) => model.languages.contains(language))
            .toList();
    _languageTts = language == null
        ? []
        : _ttsModels
            .where((model) => model.languages.contains(language))
            .toList();
    _asr = _retained(_asr, _languageAsr);
    _tts = _retained(_tts, _languageTts);
  }

  void _selectLanguage(String language) {
    setState(() {
      _language = language;
      _updateLanguageModels();
    });
  }

  ModelInfo? _retained(ModelInfo? selected, List<ModelInfo> models) =>
      models.contains(selected) ? selected : models.firstOrNull;

  void _scrollToLatest() {
    if (!_chat.isListening ||
        _scrollScheduled ||
        !_scroll.hasClients ||
        !_scroll.position.hasContentDimensions ||
        _scroll.position.extentAfter > 96) {
      return;
    }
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
        language: _language!,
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

  void _showModels() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ModelManagementSheet(
        initialType: _asr == null ? 'asr' : (_tts == null ? 'tts' : 'llm'),
        onModelsChanged: _loadModels,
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
      builder: (context, _) => ColoredBox(
        color: const Color(0xFFF1F3F9),
        child: SafeArea(
          child: ResponsiveTwoColumnLayout(
            sidebarRatio: 0.34,
            leftColumnBuilder: (context, metrics) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildBanner(),
                const SizedBox(height: 14),
                _buildSettings(context, expanded: true),
              ],
            ),
            rightColumnBuilder: (context, metrics) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: _buildConversation(context, scrollable: true)),
                const SizedBox(height: 14),
                _buildMicBar(context),
              ],
            ),
            singleColumnBuilder: (context, metrics) => CenteredSingleColumn(
              child: Padding(
                padding: EdgeInsets.all(metrics.pagePadding),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: ListView(
                        controller: _scroll,
                        children: [
                          _buildBanner(),
                          const SizedBox(height: 12),
                          _buildSettings(context, expanded: false),
                          const SizedBox(height: 12),
                          _buildConversation(context, scrollable: false),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _buildMicBar(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBanner() => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [_accent, Color(0xFF363795)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(20),
          boxShadow: const [
            BoxShadow(
                color: Color(0x26005C97), blurRadius: 12, offset: Offset(0, 4)),
          ],
        ),
        child: const Row(
          children: [
            Icon(Icons.spatial_audio_off_rounded,
                color: Colors.white, size: 28),
            SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ResponsiveBilingualText(
                    english: 'AI Voice Chat',
                    chinese: '全双工对话',
                    style: TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.bold),
                  ),
                  SizedBox(height: 4),
                  Text('On-device conversation · hands-free interruption',
                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _panel(Widget child,
          {EdgeInsetsGeometry padding = const EdgeInsets.all(16)}) =>
      Container(
        padding: padding,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _divider),
          boxShadow: const [
            BoxShadow(
                color: Color(0x0A000000), blurRadius: 10, offset: Offset(0, 4)),
          ],
        ),
        child: child,
      );

  Widget _buildSettings(BuildContext context, {required bool expanded}) {
    final languages = _languages;
    final models = _buildModelFields(context);
    return _panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.language_rounded, color: _accent, size: 20),
              SizedBox(width: 8),
              Expanded(
                  child: Text('Conversation language',
                      style: TextStyle(
                          color: _text, fontWeight: FontWeight.bold))),
            ],
          ),
          const SizedBox(height: 10),
          _picker<String>(
            value: languages.contains(_language) ? _language : null,
            options: languages,
            labelFor: (language) => language,
            hint: 'Choose a language',
            onChanged: _selectLanguage,
          ),
          const SizedBox(height: 8),
          Text(
            languages.isEmpty
                ? 'Enable a language in Settings to continue.'
                : 'Used for speech recognition and spoken replies.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          if (expanded) ...[
            const Divider(color: _divider),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('Engine model settings',
                  style: TextStyle(color: _text, fontWeight: FontWeight.bold)),
            ),
            models,
          ] else
            ExpansionTile(
              shape: const Border(),
              collapsedShape: const Border(),
              tilePadding: EdgeInsets.zero,
              title: const Text('Engine model settings',
                  style: TextStyle(
                      color: _text, fontWeight: FontWeight.w600, fontSize: 14)),
              subtitle: !_loading && !_configured
                  ? const Text('Choose or import the missing models')
                  : null,
              children: [models],
            ),
        ],
      ),
    );
  }

  Widget _buildModelFields(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildModelField(context, 'Speech recognition', _asr, _languageAsr,
              (model) => setState(() => _asr = model)),
          _buildModelField(context, 'Chat model (GGUF)', _llm, _chatModels,
              (model) => setState(() => _llm = model)),
          _buildModelField(context, 'Speech synthesis', _tts, _languageTts,
              (model) => setState(() => _tts = model)),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _idle ? _showModels : null,
              icon: const Icon(Icons.inventory_2_outlined, size: 18),
              label: const Text('Model Repository'),
            ),
          ),
        ],
      );

  Widget _buildModelField(BuildContext context, String title, ModelInfo? value,
          List<ModelInfo> models, ValueChanged<ModelInfo> onChanged) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 6),
            _picker<ModelInfo>(
              value: value,
              options: models,
              labelFor: (model) => model.name,
              hint: 'No compatible models',
              onChanged: onChanged,
            ),
          ],
        ),
      );

  Widget _picker<T>({
    required T? value,
    required List<T> options,
    required String Function(T) labelFor,
    required String hint,
    required ValueChanged<T> onChanged,
  }) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFF7F9FC),
          border: Border.all(color: _divider),
          borderRadius: BorderRadius.circular(10),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<T>(
            value: value,
            isExpanded: true,
            menuMaxHeight: 360,
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            hint: Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis),
            disabledHint:
                Text(hint, maxLines: 1, overflow: TextOverflow.ellipsis),
            onChanged: _idle && !_loading && options.isNotEmpty
                ? (option) {
                    if (option != null) onChanged(option);
                  }
                : null,
            items: [
              for (final option in options)
                DropdownMenuItem<T>(
                  value: option,
                  child: Text(labelFor(option),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
            ],
          ),
        ),
      );

  Widget _buildConversation(BuildContext context, {required bool scrollable}) {
    final messages = _chat.messages;
    final turns = [
      for (final message in messages)
        _message(context, message.text,
            isUser: message.role == 'user',
            status: message.isInterrupted ? 'Interrupted' : null),
      if (_chat.replyText.isNotEmpty)
        _message(context, _chat.replyText, status: 'Replying'),
      if (_chat.partial.isNotEmpty)
        _message(context, _chat.partial, isUser: true, status: 'Transcribing'),
    ];
    return _panel(
      padding: EdgeInsets.zero,
      Column(
        mainAxisSize: scrollable ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Row(
              children: [
                const Expanded(
                  child: Text('Conversation',
                      style: TextStyle(
                          color: _text,
                          fontSize: 16,
                          fontWeight: FontWeight.bold)),
                ),
                if (_chat.isListening && _chat.maxSpeakerId > 0)
                  _buildVoiceMenu(),
                IconButton(
                  tooltip: 'History',
                  onPressed: _idle ? _showHistory : null,
                  icon: const Icon(Icons.history_rounded),
                ),
                IconButton(
                  tooltip: 'New conversation',
                  onPressed: _idle && messages.isNotEmpty
                      ? _chat.newConversation
                      : null,
                  icon: const Icon(Icons.add_comment_outlined),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: _divider),
          if (scrollable)
            Expanded(
              child: turns.isEmpty
                  ? Center(
                      child: SingleChildScrollView(
                          child: _buildEmptyState(context)))
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.all(16),
                      children: turns,
                    ),
            )
          else if (turns.isEmpty)
            _buildEmptyState(context)
          else
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: turns),
            ),
        ],
      ),
    );
  }

  Widget _buildVoiceMenu() => MenuAnchor(
        builder: (context, menu, child) => IconButton(
          tooltip: 'AI voice: ${_chat.speakerId + 1}',
          icon: const Icon(Icons.record_voice_over_outlined),
          onPressed: () {
            if (menu.isOpen) {
              menu.close();
            } else {
              menu.open();
            }
          },
        ),
        menuChildren: [
          for (var index = 0; index <= _chat.maxSpeakerId; index++)
            MenuItemButton(
              leadingIcon: Icon(index == _chat.speakerId
                  ? Icons.check_rounded
                  : Icons.person_outline),
              onPressed: () => _chat.selectSpeaker(index),
              child: Text('Voice ${index + 1}'),
            ),
        ],
      );

  Widget _buildEmptyState(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircleAvatar(
              radius: 24,
              backgroundColor: Color(0xFFE8EEF7),
              child: Icon(Icons.graphic_eq_rounded, color: _accent),
            ),
            const SizedBox(height: 12),
            Text(_chat.isListening ? 'Go ahead, speak' : 'No messages yet',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Talk naturally, and speak over the AI to interrupt it. Only text is saved in history.',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      );

  Widget _buildMicBar(BuildContext context) {
    final error = _chat.error ?? _loadError;
    final canStop = _chat.isListening || _chat.state == VoiceChatState.starting;
    final canStart = _idle && !_loading && _loadError == null && _configured;
    final status = Row(
      children: [
        Icon(
            _chat.isListening
                ? Icons.graphic_eq_rounded
                : Icons.mic_none_rounded,
            size: 22,
            color: _accent),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(_status,
                style:
                    const TextStyle(color: _text, fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
    final action = FilledButton.icon(
      style: FilledButton.styleFrom(
          backgroundColor: _accent, minimumSize: const Size(0, 44)),
      onPressed: canStop ? _stop : (canStart ? _start : null),
      icon: Icon(_idle ? Icons.mic_rounded : Icons.stop_rounded),
      label: Text(_idle ? 'Start voice chat' : 'End voice chat'),
    );
    return _panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (error != null) ...[
            Tooltip(
              message: error,
              child: Text(error,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
            const SizedBox(height: 8),
          ],
          LayoutBuilder(
            builder: (context, constraints) => constraints.maxWidth < 350
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [status, const SizedBox(height: 8), action],
                  )
                : Row(children: [
                    Expanded(child: status),
                    const SizedBox(width: 12),
                    action
                  ]),
          ),
        ],
      ),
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

  Widget _message(BuildContext context, String text,
      {bool isUser = false, String? status}) {
    final alignment = isUser ? Alignment.centerRight : Alignment.centerLeft;
    return Align(
      alignment: alignment,
      child: FractionallySizedBox(
        widthFactor: 0.9,
        child: Align(
          alignment: alignment,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 520),
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: isUser ? const Color(0xFFE8EEF7) : const Color(0xFFF7F9FC),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: isUser ? const Color(0xFFC5D4EA) : _divider),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${isUser ? 'You' : 'AI'}${status == null ? '' : ' · $status'}',
                  style: const TextStyle(
                      color: _accent,
                      fontWeight: FontWeight.w600,
                      fontSize: 12),
                ),
                const SizedBox(height: 4),
                SelectableText(text,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: _text, height: 1.45)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
