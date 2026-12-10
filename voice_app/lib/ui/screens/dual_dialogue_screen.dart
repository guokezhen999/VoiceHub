import 'package:flutter/material.dart';

import 'package:voice_app/controllers/dual_dialogue_controller.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/dual_dialogue_history_store.dart';
import 'package:voice_app/ui/widgets/audio_file_history_sheet.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';

/// Dual-person dialogue: two ASR/MT/TTS sets, shared LLM MT, exclusive mic.
class DualDialogueScreen extends StatefulWidget {
  final bool showPerfMetrics;
  const DualDialogueScreen({Key? key, this.showPerfMetrics = false})
      : super(key: key);

  @override
  State<DualDialogueScreen> createState() => _DualDialogueScreenState();
}

class _DualDialogueScreenState extends State<DualDialogueScreen> {
  late final DualDialogueController _controller;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _controller = DualDialogueController(
      onBubbleAdded: _scrollToBottom,
      onAudioInterrupted: _showAudioError,
    );
  }

  void _showAudioError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _initializeAllEngines() async {
    final res = await _controller.initializeAllEngines();
    if (!mounted || res.message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        backgroundColor: res.ok ? Colors.green : null,
      ),
    );
  }

  Future<void> _onToggleRecording(SpeakerSide side) async {
    final err = await _controller.toggleRecording(side);
    if (err != null) _showAudioError(err);
  }

  void _openHistory() {
    _controller.stopTts();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AudioFileHistorySheet(
        title: '双人对话历史记录',
        subtitle: '浏览双人对话历史，回放录音并导出字幕 / ZIP',
        fetchItems: DualDialogueHistoryStore.listAsAudioSummaries,
        loadSession: DualDialogueHistoryStore.loadAsAudioSession,
        deleteItem: DualDialogueHistoryStore.delete,
        renameItem: DualDialogueHistoryStore.rename,
        stackedTranslationPreview: true,
      ),
    );
  }

  void _openModelManagement(String type) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ModelManagementSheet(
        initialType: type,
        onModelsChanged: _controller.loadModels,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFFF1F3F9),
          body: SafeArea(
            child: ResponsiveTwoColumnLayout(
              sidebarRatio: 0.39,
              leftColumnBuilder: (context, metrics) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildBanner(),
                  const SizedBox(height: 14),
                  _buildConfigCard(alwaysExpanded: true),
                  const SizedBox(height: 16),
                ],
              ),
              rightColumnBuilder: (context, metrics) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _buildChatArea(margin: EdgeInsets.zero)),
                  const SizedBox(height: 14),
                  _buildMicBar(isCard: true),
                ],
              ),
              singleColumnBuilder: (context, metrics) => Column(
                children: [
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final chatHeight =
                            (constraints.maxHeight * 0.72).clamp(420.0, 900.0);
                        return SingleChildScrollView(
                          physics: const BouncingScrollPhysics(),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: CenteredSingleColumn(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                  minHeight: constraints.maxHeight),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 12, 16, 0),
                                    child: _buildBanner(),
                                  ),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16),
                                    child:
                                        _buildConfigCard(alwaysExpanded: false),
                                  ),
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    height: chatHeight,
                                    child: _buildChatArea(
                                      margin: const EdgeInsets.symmetric(
                                          horizontal: 16),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  _buildMicBar(isCard: false),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF134E5E), Color(0xFF71B280)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF134E5E).withOpacity(0.3),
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
                    const Icon(Icons.people_alt_rounded,
                        size: 24, color: Colors.white),
                    const SizedBox(width: 8),
                    Flexible(
                      child: ResponsiveBilingualText(
                        english: 'Dual Dialogue',
                        chinese: '双人对话',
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
                  'Two-sided ASR/MT/TTS real-time translation',
                  style: TextStyle(fontSize: 11, color: Colors.white70),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _openHistory,
            icon:
                const Icon(Icons.history_rounded, color: Colors.white, size: 24),
            tooltip: 'History',
          ),
        ],
      ),
    );
  }

  Widget _buildLanguageInnerCard() {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Speaker A',
                    style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                _buildLangDropdown(
                  value: _controller.langA,
                  onChanged: (v) {
                    if (v != null) _controller.setLangA(v);
                  },
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _controller.swapLanguages,
            icon: Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: const Color(0xFF1E3C72).withOpacity(0.08),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.swap_horiz_rounded,
                  color: Color(0xFF1E3C72), size: 20),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Speaker B',
                    style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                _buildLangDropdown(
                  value: _controller.langB,
                  onChanged: (v) {
                    if (v != null) _controller.setLangB(v);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLangDropdown({
    required String value,
    required ValueChanged<String?> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          icon: const Icon(Icons.keyboard_arrow_down_rounded,
              color: Colors.grey, size: 18),
          items: LanguageManager.languages
              .map((lang) => DropdownMenuItem(
                    value: lang,
                    child: Text(lang,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
                  ))
              .toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildConfigCard({required bool alwaysExpanded}) {
    final langA = _controller.langA;
    final langB = _controller.langB;
    final isExpanded = alwaysExpanded || _controller.isConfigExpanded;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: alwaysExpanded ? null : _controller.toggleConfigExpanded,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  const Icon(Icons.settings_outlined,
                      size: 18, color: Color(0xFF1E3C72)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Engine Model Settings',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF2D3748)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!alwaysExpanded)
                    Icon(
                      _controller.isConfigExpanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      color: Colors.grey.shade600,
                      size: 20,
                    ),
                  const SizedBox(width: 8),
                  _buildReadyBadge(),
                ],
              ),
            ),
          ),
          if (isExpanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1),
                  const SizedBox(height: 12),
                  _buildLanguageInnerCard(),
                  const SizedBox(height: 12),
                  _dropdownLabel('ASR A ($langA)', 'asr'),
                  const SizedBox(height: 4),
                  _modelDropdown(
                    value: _controller.sideA.asrModel,
                    items: _controller.asrAList,
                    hint: 'Select ASR A',
                    onChanged: (v) => _controller.setAsrModel(SpeakerSide.a, v),
                  ),
                  const SizedBox(height: 10),
                  _dropdownLabel('ASR B ($langB)', 'asr'),
                  const SizedBox(height: 4),
                  _modelDropdown(
                    value: _controller.sideB.asrModel,
                    items: _controller.asrBList,
                    hint: 'Select ASR B',
                    onChanged: (v) => _controller.setAsrModel(SpeakerSide.b, v),
                  ),
                  const SizedBox(height: 12),
                  const Text('Translation Method',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey)),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                          child: _mtModeButton(
                              'Llama GGUF', 'llm', Icons.psychology_rounded)),
                      const SizedBox(width: 8),
                      Expanded(
                          child: _mtModeButton(
                              'Opus MT', 'nmt', Icons.shuffle_on_rounded)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (_controller.mtMode == 'llm') ...[
                    _dropdownLabel('Shared LLM', 'llm'),
                    const SizedBox(height: 4),
                    _modelDropdown(
                      value: _controller.selectedLlmModel,
                      items: _controller.allLlmModels,
                      hint: 'Select LLM',
                      onChanged: _controller.setLlmModel,
                    ),
                  ] else ...[
                    _dropdownLabel('NMT A→B ($langA-$langB)', 'nmt'),
                    const SizedBox(height: 4),
                    _modelDropdown(
                      value: _controller.sideA.nmtModel,
                      items: _controller.nmtAList,
                      hint: 'Select NMT A→B',
                      onChanged: (v) =>
                          _controller.setNmtModel(SpeakerSide.a, v),
                    ),
                    const SizedBox(height: 10),
                    _dropdownLabel('NMT B→A ($langB-$langA)', 'nmt'),
                    const SizedBox(height: 4),
                    _modelDropdown(
                      value: _controller.sideB.nmtModel,
                      items: _controller.nmtBList,
                      hint: 'Select NMT B→A',
                      onChanged: (v) =>
                          _controller.setNmtModel(SpeakerSide.b, v),
                    ),
                  ],
                  const SizedBox(height: 12),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text('Enable TTS',
                        style: TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600)),
                    value: _controller.useTts,
                    onChanged: _controller.canChangeTts
                        ? _controller.setUseTts
                        : null,
                  ),
                  if (_controller.useTts) ...[
                    _dropdownLabel('TTS A ($langA, plays B→A)', 'tts'),
                    const SizedBox(height: 4),
                    _modelDropdown(
                      value: _controller.sideA.ttsModel,
                      items: _controller.ttsAList,
                      hint: 'Select TTS A',
                      onChanged: (v) =>
                          _controller.setTtsModel(SpeakerSide.a, v),
                    ),
                    const SizedBox(height: 10),
                    _dropdownLabel('TTS B ($langB, plays A→B)', 'tts'),
                    const SizedBox(height: 4),
                    _modelDropdown(
                      value: _controller.sideB.ttsModel,
                      items: _controller.ttsBList,
                      hint: 'Select TTS B',
                      onChanged: (v) =>
                          _controller.setTtsModel(SpeakerSide.b, v),
                    ),
                  ],
                  const SizedBox(height: 14),
                  ElevatedButton.icon(
                    onPressed: (_controller.loadingModels ||
                            _controller.isInitializing)
                        ? null
                        : _initializeAllEngines,
                    icon: _controller.isInitializing
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white),
                          )
                        : const Icon(Icons.flash_on_rounded,
                            color: Colors.white),
                    label: Text(
                      _controller.isInitializing
                          ? 'Initializing...'
                          : 'Initialize Both Sides',
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, color: Colors.white),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1E3C72),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildReadyBadge() {
    final ready = _controller.isEnginesReady;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: ready ? Colors.green.shade50 : Colors.amber.shade50,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
            color: ready ? Colors.green.shade200 : Colors.amber.shade200),
      ),
      child: Text(
        ready ? 'Ready' : 'Not Setup',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.bold,
          color: ready ? Colors.green : Colors.amber.shade800,
        ),
      ),
    );
  }

  Widget _dropdownLabel(String label, String type) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
                fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 6),
        InkWell(
          onTap: () => _openModelManagement(type),
          child: Text(
            'Manage',
            style: TextStyle(
              fontSize: 11,
              color: Colors.blue.shade700,
              fontWeight: FontWeight.w600,
              decoration: TextDecoration.underline,
            ),
          ),
        ),
      ],
    );
  }

  Widget _modelDropdown({
    required ModelInfo? value,
    required List<ModelInfo> items,
    required String hint,
    required ValueChanged<ModelInfo?> onChanged,
  }) {
    final effective = (value != null && items.contains(value)) ? value : null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<ModelInfo>(
          value: effective,
          isExpanded: true,
          hint: Text(hint,
              style: const TextStyle(fontSize: 12, color: Colors.grey)),
          icon: const Icon(Icons.keyboard_arrow_down_rounded,
              color: Colors.grey, size: 18),
          items: items
              .map((m) => DropdownMenuItem(
                    value: m,
                    child: Text(
                      m.name,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.w500),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ))
              .toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _mtModeButton(String label, String value, IconData icon) {
    final selected = _controller.mtMode == value;
    return GestureDetector(
      onTap: () => _controller.setMtMode(value),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFF1E3C72) : Colors.grey.shade50,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color:
                  selected ? const Color(0xFF1E3C72) : Colors.grey.shade300),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon,
                size: 14,
                color: selected ? Colors.white : Colors.grey.shade600),
            const SizedBox(width: 6),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: selected ? Colors.white : Colors.grey.shade700,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChatArea({required EdgeInsets margin}) {
    final bubbles = _controller.bubbles;
    final livePartial = _controller.livePartial;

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
      child: bubbles.isEmpty && livePartial.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  _controller.isEnginesReady
                      ? '按底部两侧麦克风开始对话\nOnly one side can record at a time'
                      : '请先初始化两边模型',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey.shade500, height: 1.5),
                ),
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final maxBubbleWidth =
                    (constraints.maxWidth * 0.76).clamp(180.0, 620.0);
                return ListView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                  itemCount: bubbles.length + (livePartial.isNotEmpty ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index >= bubbles.length) {
                      final side = _controller.activeSide ?? SpeakerSide.a;
                      return _bubbleWidget(
                        side: side,
                        asr: livePartial,
                        mt: '',
                        isLive: true,
                        maxBubbleWidth: maxBubbleWidth,
                      );
                    }
                    final b = bubbles[index];
                    return _bubbleWidget(
                      side: b.side,
                      asr: b.asr,
                      mt: b.mt,
                      isLive: false,
                      maxBubbleWidth: maxBubbleWidth,
                    );
                  },
                );
              },
            ),
    );
  }

  Widget _bubbleWidget({
    required SpeakerSide side,
    required String asr,
    required String mt,
    required bool isLive,
    required double maxBubbleWidth,
  }) {
    final isA = side == SpeakerSide.a;
    final bg = isA ? const Color(0xFFE8EEF7) : const Color(0xFFE6F5F2);
    final border = isA ? const Color(0xFFC5D4EA) : const Color(0xFFB7E0D8);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: isA ? Alignment.centerLeft : Alignment.centerRight,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxBubbleWidth),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: isLive ? bg.withOpacity(0.7) : bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  asr.isEmpty ? '...' : asr,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.35,
                    color: const Color(0xFF2D3748),
                    fontStyle: isLive ? FontStyle.italic : FontStyle.normal,
                  ),
                ),
                if (mt.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.only(top: 6),
                    decoration: BoxDecoration(
                      border: Border(top: BorderSide(color: border)),
                    ),
                    child: Text(
                      mt,
                      style: TextStyle(
                          fontSize: 13, height: 1.3, color: Colors.grey.shade700),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMicBar({required bool isCard}) {
    final ready = _controller.isEnginesReady && !_controller.isInitializing;
    final aRecording =
        _controller.activeSide == SpeakerSide.a && _controller.isRecording;
    final bRecording =
        _controller.activeSide == SpeakerSide.b && _controller.isRecording;

    final aCanStop = _controller.canStopTtsForSide(SpeakerSide.a);
    final aCanReplay = _controller.canReplayTtsForSide(SpeakerSide.a);

    final bCanStop = _controller.canStopTtsForSide(SpeakerSide.b);
    final bCanReplay = _controller.canReplayTtsForSide(SpeakerSide.b);

    final aPlaying = _controller.currentlyPlayingSide == SpeakerSide.a;
    final bPlaying = _controller.currentlyPlayingSide == SpeakerSide.b;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: isCard ? BorderRadius.circular(20) : null,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isCard ? 0.04 : 0.06),
            blurRadius: isCard ? 10 : 12,
            offset: isCard ? const Offset(0, 4) : const Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _sideControlGroup(
            side: SpeakerSide.a,
            label: 'A (${_controller.langA})',
            color: const Color(0xFF1E3C72),
            recording: aRecording,
            enabled: ready,
            canStop: aCanStop,
            canReplay: aCanReplay,
            onMicPressed: () => _onToggleRecording(SpeakerSide.a),
            onStopPressed: () => _controller.stopTtsForSide(SpeakerSide.a),
            onReplayPressed: () => _controller.replayTtsForSide(SpeakerSide.a),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  aRecording
                      ? 'A 收音中'
                      : bRecording
                          ? 'B 收音中'
                          : aPlaying
                              ? 'A 播放中'
                              : bPlaying
                                  ? 'B 播放中'
                                  : '点一侧开始 · 可切换',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: (aRecording ||
                            bRecording ||
                            aPlaying ||
                            bPlaying)
                        ? FontWeight.bold
                        : FontWeight.normal,
                    color: (aRecording || bRecording)
                        ? Colors.redAccent
                        : (aPlaying || bPlaying)
                            ? const Color(0xFF1E3C72)
                            : Colors.grey.shade600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(height: 8),
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: _controller.clearConversation,
                  borderRadius: BorderRadius.circular(20),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.grey.shade100,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.delete_outline_rounded,
                            size: 16, color: Colors.grey.shade700),
                        const SizedBox(width: 4),
                        Text(
                          '清空',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.grey.shade700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          _sideControlGroup(
            side: SpeakerSide.b,
            label: 'B (${_controller.langB})',
            color: const Color(0xFF2A9D8F),
            recording: bRecording,
            enabled: ready,
            canStop: bCanStop,
            canReplay: bCanReplay,
            onMicPressed: () => _onToggleRecording(SpeakerSide.b),
            onStopPressed: () => _controller.stopTtsForSide(SpeakerSide.b),
            onReplayPressed: () => _controller.replayTtsForSide(SpeakerSide.b),
          ),
        ],
      ),
    );
  }

  Widget _sideControlGroup({
    required SpeakerSide side,
    required String label,
    required Color color,
    required bool recording,
    required bool enabled,
    required bool canStop,
    required bool canReplay,
    required VoidCallback onMicPressed,
    required VoidCallback onStopPressed,
    required VoidCallback onReplayPressed,
  }) {
    final isA = side == SpeakerSide.a;

    final stopBtn = _sideActionButton(
      icon: Icons.stop_rounded,
      tooltip: '停止播放 ($label)',
      color: Colors.deepOrange.shade600,
      enabled: canStop,
      isFilledWhenEnabled: true,
      onTap: onStopPressed,
    );

    final replayBtn = _sideActionButton(
      icon: Icons.replay_rounded,
      tooltip: '重播对方翻译 ($label)',
      color: color,
      enabled: canReplay,
      onTap: onReplayPressed,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: recording ? Colors.redAccent : color,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (isA) ...[
              stopBtn,
              const SizedBox(width: 4),
              _micButtonCircle(
                color: color,
                recording: recording,
                enabled: enabled,
                onPressed: onMicPressed,
              ),
              const SizedBox(width: 4),
              replayBtn,
            ] else ...[
              replayBtn,
              const SizedBox(width: 4),
              _micButtonCircle(
                color: color,
                recording: recording,
                enabled: enabled,
                onPressed: onMicPressed,
              ),
              const SizedBox(width: 4),
              stopBtn,
            ],
          ],
        ),
      ],
    );
  }

  Widget _sideActionButton({
    required IconData icon,
    required String tooltip,
    required Color color,
    required bool enabled,
    required VoidCallback onTap,
    bool isFilledWhenEnabled = false,
  }) {
    final activeBg = isFilledWhenEnabled ? color : color.withOpacity(0.12);
    final activeIconColor = isFilledWhenEnabled ? Colors.white : color;

    return Tooltip(
      message: tooltip,
      child: AnimatedOpacity(
        opacity: enabled ? 1.0 : 0.3,
        duration: const Duration(milliseconds: 180),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: enabled ? onTap : null,
            customBorder: const CircleBorder(),
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: enabled ? activeBg : Colors.grey.shade100,
                border: Border.all(
                  color:
                      enabled ? color.withOpacity(0.4) : Colors.grey.shade300,
                ),
                boxShadow: (enabled && isFilledWhenEnabled)
                    ? [
                        BoxShadow(
                          color: color.withOpacity(0.35),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ]
                    : null,
              ),
              child: Icon(
                icon,
                color: enabled ? activeIconColor : Colors.grey.shade400,
                size: 18,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _micButtonCircle({
    required Color color,
    required bool recording,
    required bool enabled,
    required VoidCallback onPressed,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onPressed : null,
        customBorder: const CircleBorder(),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: !enabled
                ? Colors.grey.shade300
                : recording
                    ? Colors.redAccent
                    : color,
            boxShadow: enabled
                ? [
                    BoxShadow(
                      color: (recording ? Colors.redAccent : color)
                          .withOpacity(0.35),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    ),
                  ]
                : null,
          ),
          child: Icon(
            recording ? Icons.stop_rounded : Icons.mic_rounded,
            color: Colors.white,
            size: 26,
          ),
        ),
      ),
    );
  }
}
