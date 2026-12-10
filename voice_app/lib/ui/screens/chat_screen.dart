import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

import 'package:voice_app/controllers/chat_controller.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/chat_history_store.dart';
import 'package:voice_app/ui/widgets/chat_history_sheet.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';

export 'package:voice_app/controllers/chat_controller.dart' show ParsedMessage;

class ChatScreen extends StatefulWidget {
  final bool showPerfMetrics;
  const ChatScreen({Key? key, this.showPerfMetrics = false}) : super(key: key);

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final ChatController _controller;
  final TextEditingController _inputController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _editController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _controller = ChatController(onScrollToBottom: _scrollToBottom);
  }

  @override
  void dispose() {
    _inputController.dispose();
    _editController.dispose();
    _inputFocusNode.dispose();
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _showSnack(String message, {Duration duration = const Duration(seconds: 2)}) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: duration,
      ),
    );
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _initializeEngine() async {
    final res = await _controller.initializeEngine();
    if (!mounted || res.message.isEmpty) return;
    _showSnack(
      res.message,
      duration: res.ok
          ? const Duration(milliseconds: 1500)
          : const Duration(seconds: 3),
    );
  }

  Future<void> _loadSession(ChatHistorySession session) async {
    _editController.clear();
    final msg = await _controller.loadSession(session);
    _showSnack(msg);
  }

  void _openHistorySheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ChatHistorySheet(
        currentSessionId: _controller.currentSessionId,
        onLoad: _loadSession,
        onDeleted: (id) async {
          if (_controller.currentSessionId == id) {
            _editController.clear();
          }
          await _controller.onSessionDeleted(id);
        },
      ),
    );
  }

  Future<void> _copyBubble(ChatBubble bubble) async {
    final text = ChatController.plainTextForBubble(bubble);
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    _showSnack('Copied');
  }

  Future<void> _playBubble(ChatBubble bubble) async {
    final msg = await _controller.playBubble(bubble);
    if (msg != null) _showSnack(msg);
  }

  Future<void> _sendMessage() async {
    final text = _inputController.text.trim();
    if (text.isEmpty ||
        !_controller.isInitialized ||
        _controller.isGenerating) {
      return;
    }
    _inputController.clear();
    _editController.clear();
    await _controller.sendMessage(text);
  }

  void _startEditing(ChatBubble bubble) {
    final err = _controller.startEditing(bubble);
    if (err != null) {
      _showSnack(err);
      return;
    }
    _editController.text = bubble.text;
  }

  void _cancelEditing() {
    _editController.clear();
    _controller.cancelEditing();
  }

  Future<void> _submitEditedMessage() async {
    final err = await _controller.submitEditedMessage(_editController.text);
    if (err != null) {
      _showSnack(err);
      return;
    }
    _editController.clear();
  }

  void _clearHistory() {
    _editController.clear();
    _controller.clearHistory();
  }

  void _openModelManagement({String initialType = 'llm'}) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ModelManagementSheet(
        initialType: initialType,
        onModelsChanged: _controller.loadModels,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final isInit = _controller.isInitialized;
        final bubbles = _controller.bubbles;

        return Container(
          color: const Color(0xFFF1F3F9),
          child: SafeArea(
            child: ResponsiveTwoColumnLayout(
              sidebarRatio: 0.34,
              leftColumnBuilder: (context, metrics) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTitleCard(),
                  const SizedBox(height: 14),
                  _buildConfigCard(
                    alwaysExpanded: true,
                    margin: EdgeInsets.zero,
                  ),
                  if (isInit || bubbles.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    _buildSessionControlsCard(isInit: isInit, bubbles: bubbles),
                  ],
                  const SizedBox(height: 16),
                ],
              ),
              rightColumnBuilder: (context, metrics) =>
                  _buildChatWorkspace(isInit: isInit, bubbles: bubbles, isTwoColumn: true),
              singleColumnBuilder: (context, metrics) => CenteredSingleColumn(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: _buildTitleCard(),
                    ),
                    _buildConfigCard(
                      alwaysExpanded: false,
                      margin: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    ),
                    if (isInit || bubbles.isNotEmpty) ...[
                      _buildCompactSessionBar(isInit: isInit, bubbles: bubbles),
                      Expanded(
                        child: _buildMessagesContainer(
                          bubbles: bubbles,
                          margin: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 8),
                        ),
                      ),
                      if (isInit &&
                          widget.showPerfMetrics &&
                          _controller.lastEncoderMs != null)
                        _buildPerfBanner(
                          margin: const EdgeInsets.symmetric(
                              horizontal: 16, vertical: 4),
                        ),
                      _buildBottomComposer(
                        isInit: isInit,
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      ),
                    ] else
                      Expanded(
                        child: _buildUninitializedCard(
                          margin: const EdgeInsets.all(16),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildChatWorkspace({
    required bool isInit,
    required List<ChatBubble> bubbles,
    required bool isTwoColumn,
  }) {
    if (!isInit && bubbles.isEmpty) {
      return _buildUninitializedCard(margin: EdgeInsets.zero);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _buildMessagesContainer(
            bubbles: bubbles,
            margin: EdgeInsets.zero,
          ),
        ),
        const SizedBox(height: 12),
        _buildBottomComposer(
          isInit: isInit,
          padding: EdgeInsets.zero,
        ),
      ],
    );
  }

  Widget _buildSessionControlsCard({
    required bool isInit,
    required List<ChatBubble> bubbles,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isInit
                      ? 'Chat Session Active'
                      : 'View only — initialize engine',
                  style: TextStyle(
                    fontSize: 13,
                    color: isInit ? const Color(0xFF2D3748) : Colors.orange.shade700,
                    fontWeight: FontWeight.bold,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (isInit) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Thinking Mode',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF4A5568),
                  ),
                ),
                Switch(
                  value: _controller.enableThinking,
                  activeColor: const Color(0xFF1E3C72),
                  onChanged: _controller.setEnableThinking,
                ),
              ],
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            onPressed:
                (bubbles.isEmpty || _controller.isGenerating) ? null : _clearHistory,
            icon: const Icon(Icons.add_comment_outlined, size: 16),
            label: const Text('New Chat',
                style: TextStyle(fontWeight: FontWeight.bold)),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.red.shade500,
              side: BorderSide(color: Colors.red.shade200),
              padding: const EdgeInsets.symmetric(vertical: 10),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
          ),
          if (isInit &&
              widget.showPerfMetrics &&
              _controller.lastEncoderMs != null) ...[
            const SizedBox(height: 12),
            _buildPerfBanner(margin: EdgeInsets.zero),
          ],
        ],
      ),
    );
  }

  Widget _buildCompactSessionBar({
    required bool isInit,
    required List<ChatBubble> bubbles,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              isInit
                  ? 'Chat Session Active'
                  : 'View only — initialize engine to continue',
              style: TextStyle(
                fontSize: 12,
                color: isInit ? Colors.grey : Colors.orange.shade700,
                fontWeight: FontWeight.bold,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (isInit) ...[
                    const SizedBox(width: 4),
                    const Text(
                      'Think',
                      style: TextStyle(
                          fontSize: 11,
                          color: Colors.grey,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(width: 4),
                    SizedBox(
                      height: 20,
                      width: 36,
                      child: FittedBox(
                        fit: BoxFit.contain,
                        child: Switch(
                          value: _controller.enableThinking,
                          activeColor: const Color(0xFF1E3C72),
                          onChanged: _controller.setEnableThinking,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: (bubbles.isEmpty || _controller.isGenerating)
                        ? null
                        : _clearHistory,
                    icon: const Icon(Icons.add_comment_outlined, size: 14),
                    label: const Text('New Chat',
                        style: TextStyle(
                            fontSize: 11, fontWeight: FontWeight.bold)),
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.red.shade400,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMessagesContainer({
    required List<ChatBubble> bubbles,
    required EdgeInsets margin,
  }) {
    return Container(
      margin: margin,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: bubbles.isEmpty
            ? const Center(
                child: Text(
                  'Start a conversation or load history.',
                  style: TextStyle(color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
              )
            : LayoutBuilder(
                builder: (context, constraints) {
                  final maxBubbleWidth =
                      (constraints.maxWidth * 0.78).clamp(200.0, 680.0);
                  return SelectionArea(
                    child: ListView.builder(
                      controller: _scrollController,
                      padding: const EdgeInsets.all(16),
                      itemCount: bubbles.length,
                      itemBuilder: (context, index) => _buildBubble(
                        bubbles[index],
                        isStreaming: _controller.isGenerating &&
                            index == bubbles.length - 1,
                        maxBubbleWidth: maxBubbleWidth,
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }

  Widget _buildPerfBanner({required EdgeInsets margin}) {
    return Container(
      margin: margin,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E3C72).withOpacity(0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF1E3C72).withOpacity(0.15)),
      ),
      child: Text(
        'Prompt: ${_controller.lastInputTokens}t / ${_controller.lastEncoderMs!.toStringAsFixed(0)}ms  |  '
        'Decode: ${_controller.lastDecoderTokens}t / ${(_controller.lastDecoderTokensPerSec ?? 0).toStringAsFixed(1)}t/s',
        style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: Color(0xFF1E3C72)),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _buildBottomComposer({
    required bool isInit,
    required EdgeInsets padding,
  }) {
    if (!isInit) {
      return Padding(
        padding: padding,
        child: Text(
          'Initialize the chat engine to continue this conversation.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
        ),
      );
    }

    return Padding(
      padding: padding,
      child: Row(
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.04),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: TextField(
                controller: _inputController,
                focusNode: _inputFocusNode,
                maxLength: 500,
                enableInteractiveSelection: true,
                style: const TextStyle(fontSize: 15, color: Color(0xFF2D3748)),
                decoration: InputDecoration(
                  hintText: 'Type a message...',
                  hintStyle: TextStyle(color: Colors.grey.shade400),
                  border: InputBorder.none,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  counterText: '',
                ),
                maxLines: 4,
                minLines: 1,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _sendMessage(),
                contextMenuBuilder: (context, editableTextState) {
                  return AdaptiveTextSelectionToolbar.editableText(
                    editableTextState: editableTextState,
                  );
                },
              ),
            ),
          ),
          const SizedBox(width: 12),
          GestureDetector(
            onTap: _sendMessage,
            child: Container(
              width: 48,
              height: 48,
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [Color(0xFF1E3C72), Color(0xFF2A5298)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                shape: BoxShape.circle,
              ),
              child:
                  const Icon(Icons.send_rounded, color: Colors.white, size: 20),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUninitializedCard({required EdgeInsets margin}) {
    return Container(
      margin: margin,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: const Text(
        'Please initialize the engine first to start chatting.',
        style: TextStyle(color: Colors.grey),
        textAlign: TextAlign.center,
      ),
    );
  }

  Widget _buildTitleCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF654ea3), Color(0xFFeaafc8)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF654ea3).withOpacity(0.3),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.forum_rounded,
                        size: 24, color: Colors.white),
                    const SizedBox(width: 8),
                    Flexible(
                      child: ResponsiveBilingualText(
                        english: 'LLM Smart Dialogue',
                        chinese: '智能对话',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Local LLM-powered intelligent chat assistant',
                  style: TextStyle(fontSize: 11, color: Colors.white70),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _controller.isGenerating ? null : _openHistorySheet,
            icon:
                const Icon(Icons.history_rounded, color: Colors.white, size: 24),
            tooltip: 'Chat History',
          ),
        ],
      ),
    );
  }

  Widget _buildConfigCard({
    required bool alwaysExpanded,
    required EdgeInsets margin,
  }) {
    final isInit = _controller.isInitialized;
    final llmModels = _controller.llmModels;
    final ttsModels = _controller.ttsModels;
    final isExpanded = alwaysExpanded || _controller.isConfigExpanded;

    return Container(
      margin: margin,
      padding: const EdgeInsets.all(16.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: alwaysExpanded ? null : _controller.toggleConfigExpanded,
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      const Flexible(
                        child: Text(
                          'LLM Chat Configuration',
                          style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF2D3748)),
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                        ),
                      ),
                      if (!alwaysExpanded) ...[
                        const SizedBox(width: 6),
                        Icon(
                          _controller.isConfigExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          color: Colors.grey.shade600,
                          size: 20,
                        ),
                      ],
                      if (alwaysExpanded || !_controller.isConfigExpanded) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: isInit
                                  ? Colors.green.shade50
                                  : Colors.grey.shade100,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: isInit
                                      ? Colors.green.shade200
                                      : Colors.grey.shade300),
                            ),
                            child: Text(
                              isInit
                                  ? (alwaysExpanded
                                      ? 'Ready'
                                      : 'Initialized: ${_controller.selectedModel?.name ?? ""}')
                                  : 'Not Initialized',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: isInit
                                    ? Colors.green.shade700
                                    : Colors.grey.shade600,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => _openModelManagement(),
                  icon: const Icon(Icons.inventory_2_outlined,
                      color: Color(0xFF1E3C72)),
                  tooltip: 'Model Repository',
                ),
              ],
            ),
          ),
          if (isExpanded) ...[
            const SizedBox(height: 10),
            if (_controller.loadingModels)
              const Center(child: CircularProgressIndicator())
            else if (llmModels.isEmpty)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.orange.shade200),
                ),
                child: Row(
                  children: [
                    Icon(Icons.warning_amber_rounded,
                        color: Colors.orange.shade600),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'No GGUF model imported.\nClick the model repository icon to import a model.',
                        style:
                            TextStyle(color: Color(0xFFC05621), fontSize: 12),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              const Text(
                'Select LLM Model:',
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey,
                    fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<ModelInfo>(
                value: _controller.selectedModel,
                isExpanded: true,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: Colors.grey.shade50,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide:
                        BorderSide(color: Colors.grey.shade200, width: 1.5),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide:
                        const BorderSide(color: Color(0xFF1E3C72), width: 2),
                  ),
                  isDense: true,
                ),
                items: llmModels
                    .map((m) => DropdownMenuItem(
                        value: m,
                        child: Text(m.name, overflow: TextOverflow.ellipsis)))
                    .toList(),
                onChanged: _controller.setSelectedModel,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Optional TTS',
                      style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                  Text(
                    _controller.ttsEnabled ? 'Enabled' : 'Disabled',
                    style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF2D3748)),
                  ),
                  const SizedBox(width: 4),
                  SizedBox(
                    height: 24,
                    child: Switch(
                      value: _controller.ttsEnabled,
                      activeColor: const Color(0xFF1E3C72),
                      onChanged: _controller.setTtsEnabled,
                    ),
                  ),
                ],
              ),
              if (_controller.ttsEnabled) ...[
                const SizedBox(height: 8),
                if (ttsModels.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.orange.shade200),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            color: Colors.orange.shade600, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'No TTS model imported.',
                            style: TextStyle(
                                color: Colors.orange.shade800, fontSize: 12),
                          ),
                        ),
                        TextButton(
                          onPressed: () =>
                              _openModelManagement(initialType: 'tts'),
                          child: const Text('Import',
                              style: TextStyle(
                                  fontSize: 12, fontWeight: FontWeight.bold)),
                        ),
                      ],
                    ),
                  )
                else ...[
                  const Text(
                    'Select TTS Model:',
                    style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey,
                        fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 6),
                  DropdownButtonFormField<ModelInfo>(
                    value: ttsModels.contains(_controller.selectedTtsModel)
                        ? _controller.selectedTtsModel
                        : null,
                    isExpanded: true,
                    decoration: InputDecoration(
                      filled: true,
                      fillColor: Colors.grey.shade50,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide:
                            BorderSide(color: Colors.grey.shade200, width: 1.5),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: const BorderSide(
                            color: Color(0xFF1E3C72), width: 2),
                      ),
                      isDense: true,
                    ),
                    items: ttsModels
                        .map((m) => DropdownMenuItem(
                              value: m,
                              child: Text('${m.name} (${m.ttsEngineType})',
                                  overflow: TextOverflow.ellipsis),
                            ))
                        .toList(),
                    onChanged: _controller.setSelectedTtsModel,
                  ),
                  if (_controller.isTtsInitialized &&
                      _controller.maxTtsSpeakerId > 0) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Speaker ID:',
                      style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<int>(
                      value: _controller.selectedSpeakerId
                          .clamp(0, _controller.maxTtsSpeakerId),
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                              color: Colors.grey.shade200, width: 1.5),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                              color: Color(0xFF1E3C72), width: 2),
                        ),
                        isDense: true,
                      ),
                      items: List.generate(
                        _controller.maxTtsSpeakerId + 1,
                        (i) =>
                            DropdownMenuItem(value: i, child: Text('Speaker #$i')),
                      ),
                      onChanged: (val) {
                        if (val != null) _controller.setSelectedSpeakerId(val);
                      },
                    ),
                  ],
                  if (_controller.ttsInitializing)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: LinearProgressIndicator(minHeight: 2),
                    ),
                ],
              ],
              if (_controller.selectedModel != null) ...[
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: isInit
                        ? _controller.deinitializeEngine
                        : _initializeEngine,
                    icon: Icon(
                      isInit
                          ? Icons.power_settings_new_rounded
                          : Icons.flash_on_rounded,
                      color: Colors.white,
                    ),
                    label: Text(
                      isInit ? 'Deinitialize Chat' : 'Initialize Chat Engine',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isInit
                          ? Colors.red.shade600
                          : const Color(0xFF1E3C72),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      elevation: 2,
                    ),
                  ),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildBubble(
    ChatBubble bubble, {
    required bool isStreaming,
    required double maxBubbleWidth,
  }) {
    final isUser = bubble.role == 'user';
    final alignment =
        isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start;
    const userBgColor = Color(0xFF1E3C72);
    final assistantBgColor = Colors.grey.shade100;
    final plain = ChatController.plainTextForBubble(bubble);
    final isEditing = _controller.editingBubbleId == bubble.id;
    final lastUserIndex = _controller.lastUserBubbleIndex();
    final isLastUser = isUser &&
        lastUserIndex != null &&
        _controller.bubbles[lastUserIndex].id == bubble.id;
    final canEdit = isLastUser &&
        _controller.isInitialized &&
        !_controller.isGenerating &&
        !bubble.isError;
    final showActions =
        !isStreaming && plain.isNotEmpty && !bubble.isError && !isEditing;
    final isPlaying = _controller.playingBubbleId == bubble.id;
    final isSynthesizing = _controller.synthesizingBubbleId == bubble.id;
    final actionColor = isUser ? Colors.white70 : const Color(0xFF1E3C72);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: alignment,
        children: [
          Container(
            constraints: BoxConstraints(maxWidth: maxBubbleWidth),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: bubble.isError
                  ? Colors.red.shade50
                  : (isUser ? userBgColor : assistantBgColor),
              borderRadius: isUser
                  ? const BorderRadius.only(
                      topLeft: Radius.circular(16),
                      topRight: Radius.circular(16),
                      bottomLeft: Radius.circular(16),
                      bottomRight: Radius.circular(4),
                    )
                  : const BorderRadius.only(
                      topLeft: Radius.circular(16),
                      topRight: Radius.circular(16),
                      bottomLeft: Radius.circular(4),
                      bottomRight: Radius.circular(16),
                    ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.03),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (isEditing)
                  SelectionContainer.disabled(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _editController,
                          autofocus: true,
                          maxLines: 6,
                          minLines: 1,
                          maxLength: 500,
                          style: const TextStyle(
                              fontSize: 14, color: Colors.white, height: 1.4),
                          cursorColor: Colors.white,
                          decoration: InputDecoration(
                            isDense: true,
                            counterText: '',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide:
                                  const BorderSide(color: Colors.white54),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide:
                                  const BorderSide(color: Colors.white54),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                              borderSide: const BorderSide(
                                  color: Colors.white, width: 1.5),
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 8),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            TextButton(
                              onPressed: _cancelEditing,
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.white70,
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              child: const Text('Cancel',
                                  style: TextStyle(fontSize: 12)),
                            ),
                            const SizedBox(width: 4),
                            ElevatedButton.icon(
                              onPressed: _submitEditedMessage,
                              icon: const Icon(Icons.send_rounded,
                                  size: 14, color: Color(0xFF1E3C72)),
                              label: const Text(
                                'Resubmit',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF1E3C72),
                                ),
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                elevation: 0,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                else if (isUser)
                  Text(
                    bubble.text,
                    style: const TextStyle(
                        fontSize: 14, color: Colors.white, height: 1.4),
                  )
                else
                  _AssistantMessageWidget(
                    text: bubble.text,
                    isError: bubble.isError,
                    isStreaming: isStreaming,
                  ),
                if (showActions)
                  SelectionContainer.disabled(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _BubbleActionButton(
                            icon: Icons.copy_rounded,
                            tooltip: 'Copy',
                            color: actionColor,
                            onPressed: () => _copyBubble(bubble),
                          ),
                          const SizedBox(width: 4),
                          _BubbleActionButton(
                            icon: isSynthesizing
                                ? Icons.hourglass_top_rounded
                                : (isPlaying
                                    ? Icons.stop_rounded
                                    : Icons.volume_up_rounded),
                            tooltip: !_controller.ttsEnabled
                                ? 'Enable TTS in configuration'
                                : (isPlaying ? 'Stop' : 'Speak'),
                            color: actionColor,
                            busy: isSynthesizing,
                            onPressed: isSynthesizing
                                ? null
                                : () => _playBubble(bubble),
                          ),
                          if (canEdit) ...[
                            const SizedBox(width: 4),
                            _BubbleActionButton(
                              icon: Icons.edit_rounded,
                              tooltip: 'Edit & re-ask',
                              color: actionColor,
                              onPressed: () => _startEditing(bubble),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BubbleActionButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final Color color;
  final VoidCallback? onPressed;
  final bool busy;

  const _BubbleActionButton({
    required this.icon,
    required this.tooltip,
    required this.color,
    required this.onPressed,
    this.busy = false,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 28,
      height: 28,
      child: IconButton(
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(),
        tooltip: tooltip,
        onPressed: onPressed,
        icon: busy
            ? SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: color,
                ),
              )
            : Icon(icon, size: 16, color: color),
      ),
    );
  }
}

class _AssistantMessageWidget extends StatefulWidget {
  final String text;
  final bool isError;
  final bool isStreaming;

  const _AssistantMessageWidget({
    Key? key,
    required this.text,
    required this.isError,
    this.isStreaming = false,
  }) : super(key: key);

  @override
  State<_AssistantMessageWidget> createState() =>
      _AssistantMessageWidgetState();
}

class _AssistantMessageWidgetState extends State<_AssistantMessageWidget> {
  bool? _isCollapsed;

  static const _baseTextStyle = TextStyle(
    fontSize: 14,
    color: Colors.black87,
    height: 1.4,
  );

  MarkdownStyleSheet _markdownStyle(BuildContext context) {
    final theme = Theme.of(context);
    return MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: _baseTextStyle,
      a: _baseTextStyle.copyWith(
        color: const Color(0xFF1E3C72),
        decoration: TextDecoration.underline,
      ),
      h1: _baseTextStyle.copyWith(fontSize: 20, fontWeight: FontWeight.bold),
      h2: _baseTextStyle.copyWith(fontSize: 18, fontWeight: FontWeight.bold),
      h3: _baseTextStyle.copyWith(fontSize: 16, fontWeight: FontWeight.bold),
      h4: _baseTextStyle.copyWith(fontSize: 15, fontWeight: FontWeight.bold),
      strong: _baseTextStyle.copyWith(fontWeight: FontWeight.bold),
      em: _baseTextStyle.copyWith(fontStyle: FontStyle.italic),
      listBullet: _baseTextStyle,
      blockquote: _baseTextStyle.copyWith(color: Colors.grey.shade700),
      blockquoteDecoration: BoxDecoration(
        color: Colors.grey.shade200,
        borderRadius: BorderRadius.circular(4),
        border: Border(
          left: BorderSide(color: Colors.grey.shade400, width: 3),
        ),
      ),
      code: TextStyle(
        fontSize: 13,
        fontFamily: 'monospace',
        color: const Color(0xFF2D3748),
        backgroundColor: Colors.grey.shade200,
      ),
      codeblockDecoration: BoxDecoration(
        color: Colors.grey.shade200,
        borderRadius: BorderRadius.circular(8),
      ),
      codeblockPadding: const EdgeInsets.all(12),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: Colors.grey.shade300, width: 1),
        ),
      ),
    );
  }

  Widget _buildResponseBody(String text) {
    if (text.isEmpty) {
      return const Text('...', style: _baseTextStyle);
    }
    if (widget.isError) {
      return Text(
        text,
        style: _baseTextStyle.copyWith(color: Colors.red),
      );
    }
    if (widget.isStreaming) {
      return Text(text, style: _baseTextStyle);
    }
    return MarkdownBody(
      data: text,
      selectable: false,
      styleSheet: _markdownStyle(context),
      softLineBreak: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final parsed = ParsedMessage.parse(widget.text);

    if (!parsed.hasThinking) {
      return _buildResponseBody(widget.text);
    }

    final collapsed = _isCollapsed ?? parsed.isThinkingComplete;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () {
            setState(() {
              _isCollapsed = !collapsed;
            });
          },
          borderRadius: BorderRadius.circular(4),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.psychology_outlined,
                  size: 16,
                  color: Colors.blue.shade700,
                ),
                const SizedBox(width: 6),
                Text(
                  parsed.isThinkingComplete
                      ? 'Thinking process'
                      : 'Thinking...',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Colors.blue.shade700,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  collapsed
                      ? Icons.keyboard_arrow_down_rounded
                      : Icons.keyboard_arrow_up_rounded,
                  size: 16,
                  color: Colors.blue.shade700,
                ),
              ],
            ),
          ),
        ),
        if (!collapsed)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(top: 4, bottom: 8),
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: Colors.blue.shade100,
                  width: 3,
                ),
              ),
            ),
            child: Text(
              parsed.thinking.trim().isEmpty ? '...' : parsed.thinking.trim(),
              style: TextStyle(
                fontSize: 12,
                color: Colors.grey.shade600,
                height: 1.4,
              ),
            ),
          ),
        if (parsed.isThinkingComplete)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: _buildResponseBody(parsed.response.trim()),
          ),
      ],
    );
  }
}
