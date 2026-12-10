import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:voice_app/controllers/simultaneous_translation_controller.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/simulst_history_store.dart';
import 'package:voice_app/ui/widgets/audio_file_history_sheet.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';

class SimultaneousTranslationScreen extends StatefulWidget {
  final bool showPerfMetrics;
  const SimultaneousTranslationScreen({Key? key, this.showPerfMetrics = false})
      : super(key: key);

  @override
  State<SimultaneousTranslationScreen> createState() =>
      _SimultaneousTranslationScreenState();
}

class _SimultaneousTranslationScreenState
    extends State<SimultaneousTranslationScreen> {
  late final SimultaneousTranslationController _controller;
  late final ScrollController _pageScrollController;
  late final ScrollController _outputScrollController;
  bool _userScrolledUp = false;

  @override
  void initState() {
    super.initState();
    _pageScrollController = ScrollController();
    _outputScrollController = ScrollController();
    _outputScrollController.addListener(_onScroll);
    _controller = SimultaneousTranslationController(
      onOutputUpdated: _scrollToBottom,
    );
  }

  @override
  void dispose() {
    _pageScrollController.dispose();
    _outputScrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _showSnack(String message) {
    if (!mounted || message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _initializeEngine() async {
    final res = await _controller.initializeEngine();
    if (!mounted || res.message.isEmpty) return;
    _showSnack(res.message);
  }

  Future<void> _onMicTap() async {
    if (_controller.isRecording) {
      await _controller.stopRecording();
    } else {
      _userScrolledUp = false;
      final err = await _controller.startRecording();
      if (err != null) _showSnack(err);
    }
  }

  void _onScroll() {
    if (_outputScrollController.hasClients) {
      final position = _outputScrollController.position;
      final isAtBottom = position.pixels >= position.maxScrollExtent - 10;
      if (isAtBottom) {
        if (_userScrolledUp) {
          setState(() => _userScrolledUp = false);
        }
      } else if (position.userScrollDirection != ScrollDirection.idle) {
        if (!_userScrolledUp) {
          setState(() => _userScrolledUp = true);
        }
      }
    }
  }

  void _scrollToBottom() {
    if (_outputScrollController.hasClients) {
      final position = _outputScrollController.position;
      if (_userScrolledUp) return;

      final isAtBottom = position.pixels >= position.maxScrollExtent - 10;
      final shouldScroll = isAtBottom || position.maxScrollExtent == 0;

      if (shouldScroll) {
        Future.delayed(const Duration(milliseconds: 50), () {
          if (mounted && _outputScrollController.hasClients) {
            _outputScrollController.animateTo(
              _outputScrollController.position.maxScrollExtent,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
            );
          }
        });
      }
    }
  }

  void _openHistory() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AudioFileHistorySheet(
        title: '同声传译历史记录',
        subtitle: '浏览同声传译历史，回放 VAD 识别语音段与对应字幕',
        fetchItems: SimulstHistoryStore.list,
        loadSession: SimulstHistoryStore.load,
        deleteItem: SimulstHistoryStore.delete,
        renameItem: SimulstHistoryStore.rename,
      ),
    );
  }

  void _openModelManagement() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ModelManagementSheet(
        initialType: 'simulst',
        onModelsChanged: _controller.loadModels,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final isRecording = _controller.isRecording;

        return Scaffold(
          backgroundColor: const Color(0xFFF1F3F9),
          body: SafeArea(
            child: ResponsiveTwoColumnLayout(
              sidebarRatio: 0.37,
              leftScrollController: _pageScrollController,
              leftColumnBuilder: (context, metrics) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTitleCard(),
                  const SizedBox(height: 14),
                  _buildConfigCard(alwaysExpanded: true),
                  const SizedBox(height: 16),
                ],
              ),
              rightColumnBuilder: (context, metrics) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _controller.isInitialized
                        ? _buildOutputCard(
                            title: 'Interpretation Results',
                            enabled: true,
                            hint: isRecording
                                ? 'Listening & Translating...'
                                : 'Results appear here...',
                            fillHeight: true,
                          )
                        : _buildPlaceholderCard(fillHeight: true),
                  ),
                  if (_controller.isInitialized) ...[
                    const SizedBox(height: 14),
                    _buildMicPanel(isRecording, isCard: true),
                  ],
                ],
              ),
              singleColumnBuilder: (context, metrics) => Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      controller: _pageScrollController,
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      child: CenteredSingleColumn(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildTitleCard(),
                            const SizedBox(height: 16),
                            _buildConfigCard(alwaysExpanded: false),
                            const SizedBox(height: 16),
                            if (_controller.isInitialized)
                              _buildOutputCard(
                                title: 'Interpretation Results',
                                enabled: true,
                                hint: isRecording
                                    ? 'Listening & Translating...'
                                    : 'Results appear here...',
                                fillHeight: false,
                              )
                            else
                              _buildPlaceholderCard(fillHeight: false),
                            const SizedBox(height: 24),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_controller.isInitialized)
                    _buildMicPanel(isRecording, isCard: false),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTitleCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF0F2027), Color(0xFF203A43)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0F2027).withOpacity(0.3),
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
                    const Icon(Icons.hearing_rounded,
                        size: 24, color: Colors.white),
                    const SizedBox(width: 8),
                    Flexible(
                      child: ResponsiveBilingualText(
                        english: 'Simultaneous Interpretation',
                        chinese: '同声传译',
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
                  'End-to-end streaming speech recognition & translation',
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

  Widget _buildConfigCard({required bool alwaysExpanded}) {
    final models = _controller.models;
    final isExpanded = alwaysExpanded || _controller.isConfigExpanded;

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
                          'Engine Settings',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF2D3748),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (alwaysExpanded) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: _controller.isInitialized
                                ? Colors.green.shade50
                                : Colors.grey.shade100,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: _controller.isInitialized
                                  ? Colors.green.shade200
                                  : Colors.grey.shade300,
                            ),
                          ),
                          child: Text(
                            _controller.isInitialized ? 'Ready' : 'Not Setup',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: _controller.isInitialized
                                  ? Colors.green.shade700
                                  : Colors.grey.shade600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (!alwaysExpanded)
                  Icon(
                    _controller.isConfigExpanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: Colors.grey.shade600,
                  ),
                IconButton(
                  onPressed: _openModelManagement,
                  icon: const Icon(Icons.inventory_2_outlined,
                      color: Color(0xFF1E3C72)),
                  tooltip: 'Model Repository',
                ),
              ],
            ),
          ),
          if (isExpanded) ...[
            const SizedBox(height: 12),
            if (_controller.loadingModels)
              const Center(child: CircularProgressIndicator())
            else if (models.isEmpty)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.orange.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.orange.shade200),
                ),
                child: const Text(
                  'No SpeechLLM model installed.\n'
                  'Import a simulst export bundle via the model repository.',
                  style: TextStyle(color: Color(0xFFC05621), fontSize: 12),
                ),
              )
            else ...[
              const Text(
                'SpeechLLM Model',
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey,
                    fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<ModelInfo>(
                value: _controller.selectedModel,
                isExpanded: true,
                decoration: _inputDecoration(),
                items: models
                    .map((m) => DropdownMenuItem(value: m, child: Text(m.name)))
                    .toList(),
                onChanged: _controller.setSelectedModel,
              ),
              const SizedBox(height: 12),
              const Text(
                'Streaming Latency (num_chunks)',
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey,
                    fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              DropdownButtonFormField<int>(
                value: _controller.numChunks,
                isExpanded: true,
                decoration: _inputDecoration(),
                items: const [
                  DropdownMenuItem(
                      value: 1, child: Text('1 (Low Latency / Fast)')),
                  DropdownMenuItem(value: 2, child: Text('2 (Medium Latency)')),
                  DropdownMenuItem(
                      value: 4,
                      child: Text('4 (High Latency / Better Quality)')),
                ],
                onChanged: (val) {
                  if (val != null) _controller.setNumChunks(val);
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Transcribe',
                          style: TextStyle(fontSize: 13)),
                      value: _controller.enableTranscribe,
                      onChanged: (v) async {
                        final err =
                            await _controller.setEnableTranscribe(v ?? false);
                        if (err != null) _showSnack(err);
                      },
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                  ),
                  Expanded(
                    child: CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Translate',
                          style: TextStyle(fontSize: 13)),
                      value: _controller.enableTranslate,
                      onChanged: (v) async {
                        final err =
                            await _controller.setEnableTranslate(v ?? false);
                        if (err != null) _showSnack(err);
                      },
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                  ),
                ],
              ),
              if (_controller.enableTranscribe) ...[
                const Text(
                  'Source Language (transcribe)',
                  style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey,
                      fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  value: _controller.transcribeLang,
                  isExpanded: true,
                  decoration: _inputDecoration(),
                  items: [
                    const DropdownMenuItem(
                        value: 'auto', child: Text('Auto detect')),
                    ...LanguageManager.languages.map(
                      (lang) =>
                          DropdownMenuItem(value: lang, child: Text(lang)),
                    ),
                  ],
                  onChanged: (val) async {
                    if (val == null) return;
                    final err = await _controller.setTranscribeLang(val);
                    if (err != null) _showSnack(err);
                  },
                ),
                const SizedBox(height: 12),
              ],
              if (_controller.enableTranslate) ...[
                const Text(
                  'Target Language (translate)',
                  style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey,
                      fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                DropdownButtonFormField<String>(
                  value: _controller.translateLang,
                  isExpanded: true,
                  decoration: _inputDecoration(),
                  items: LanguageManager.languages
                      .map((lang) =>
                          DropdownMenuItem(value: lang, child: Text(lang)))
                      .toList(),
                  onChanged: (val) async {
                    if (val == null) return;
                    final err = await _controller.setTranslateLang(val);
                    if (err != null) _showSnack(err);
                  },
                ),
                const SizedBox(height: 12),
              ],
            ],
            if (_controller.selectedModel != null) ...[
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: _controller.isInitializing
                      ? null
                      : (_controller.isInitialized
                          ? _controller.deinitializeEngine
                          : _initializeEngine),
                  icon: _controller.isInitializing
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      : Icon(
                          _controller.isInitialized
                              ? Icons.power_settings_new_rounded
                              : Icons.flash_on_rounded,
                          color: Colors.white,
                        ),
                  label: Text(
                    _controller.isInitialized
                        ? 'Deinitialize Engine'
                        : 'Initialize Engine',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _controller.isInitialized
                        ? Colors.red.shade600
                        : const Color(0xFF1E3C72),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildOutputCard({
    required String title,
    required bool enabled,
    required String hint,
    required bool fillHeight,
  }) {
    if (!enabled) return const SizedBox.shrink();

    final widgets = <Widget>[];
    final segments = _controller.segments;

    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      final segmentWidgets = <Widget>[];

      if (_controller.enableTranscribe && seg.transcript.isNotEmpty) {
        segmentWidgets.add(
          Text(
            SimultaneousTranslationController.removeSpacesBetweenChinese(
                seg.transcript),
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: Color(0xFF4A5568),
              height: 1.4,
            ),
          ),
        );
      }

      if (_controller.enableTranslate && seg.translation.isNotEmpty) {
        if (segmentWidgets.isNotEmpty) {
          segmentWidgets.add(const SizedBox(height: 4));
        }
        segmentWidgets.add(
          Text(
            SimultaneousTranslationController.removeSpacesBetweenChinese(
                seg.translation),
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: Color(0xFF1E3C72),
              height: 1.4,
            ),
          ),
        );
      }

      if (segmentWidgets.isNotEmpty) {
        widgets.add(
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.grey.shade50,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: Colors.grey.shade200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: segmentWidgets,
            ),
          ),
        );
      }
    }

    final partialWidgets = <Widget>[];
    if (_controller.partialTranscript.isNotEmpty &&
        _controller.enableTranscribe) {
      partialWidgets.add(
        Text(
          SimultaneousTranslationController.removeSpacesBetweenChinese(
              _controller.partialTranscript),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: const Color(0xFF4A5568).withOpacity(0.5),
            height: 1.4,
          ),
        ),
      );
    }

    if (_controller.partialTranslation.isNotEmpty &&
        _controller.enableTranslate) {
      if (partialWidgets.isNotEmpty) {
        partialWidgets.add(const SizedBox(height: 4));
      }
      partialWidgets.add(
        Text(
          SimultaneousTranslationController.removeSpacesBetweenChinese(
              _controller.partialTranslation),
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: const Color(0xFF1E3C72).withOpacity(0.5),
            height: 1.4,
          ),
        ),
      );
    }

    if (partialWidgets.isNotEmpty) {
      widgets.add(
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.blue.shade50.withOpacity(0.3),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: Colors.blue.shade100.withOpacity(0.5)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: partialWidgets,
          ),
        ),
      );
    }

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
          Text(
            title,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.bold,
              color: Color(0xFF2D3748),
            ),
          ),
          const SizedBox(height: 12),
          if (widgets.isEmpty)
            if (fillHeight)
              Expanded(
                child: Container(
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.grey.shade200),
                  ),
                  child: Text(
                    hint,
                    style:
                        TextStyle(color: Colors.grey.shade400, fontSize: 14),
                  ),
                ),
              )
            else
              Container(
                height: 200,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Text(
                  hint,
                  style: TextStyle(color: Colors.grey.shade400, fontSize: 14),
                ),
              )
          else if (fillHeight)
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                child: Scrollbar(
                  controller: _outputScrollController,
                  thumbVisibility: true,
                  child: SingleChildScrollView(
                    controller: _outputScrollController,
                    physics: const BouncingScrollPhysics(),
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: widgets,
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            Container(
              height: 480,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.grey.shade200),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
              child: Scrollbar(
                controller: _outputScrollController,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _outputScrollController,
                  physics: const BouncingScrollPhysics(),
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: widgets,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPlaceholderCard({required bool fillHeight}) {
    return Container(
      height: fillHeight ? null : 160,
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
        'Initialize the engine to start simultaneous interpretation.',
        style: TextStyle(color: Colors.grey),
        textAlign: TextAlign.center,
      ),
    );
  }

  InputDecoration _inputDecoration() {
    return InputDecoration(
      filled: true,
      fillColor: Colors.grey.shade50,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade200, width: 1.5),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: Color(0xFF1E3C72), width: 2),
      ),
      isDense: true,
    );
  }

  Widget _buildMicPanel(bool isRecording, {required bool isCard}) {
    final hasAny = _controller.segments.isNotEmpty ||
        _controller.partialTranscript.isNotEmpty ||
        _controller.partialTranslation.isNotEmpty;

    return Container(
      padding: EdgeInsets.symmetric(
        vertical: isCard ? 14 : 20,
        horizontal: 24,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: isCard
            ? BorderRadius.circular(20)
            : const BorderRadius.only(
                topLeft: Radius.circular(28),
                topRight: Radius.circular(28),
              ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(isCard ? 0.04 : 0.06),
            blurRadius: isCard ? 10 : 16,
            offset: isCard ? const Offset(0, 4) : const Offset(0, -6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            isRecording ? 'Listening & Translating...' : 'Ready to Record',
            style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Color(0xFF2D3748)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              SizedBox(
                width: 52,
                height: 52,
                child: IconButton(
                  onPressed: hasAny
                      ? () {
                          _userScrolledUp = false;
                          _controller.clearResults();
                        }
                      : null,
                  icon: const Icon(Icons.delete_outline, size: 26),
                  color: Colors.red.shade400,
                  disabledColor: Colors.grey.shade300,
                  tooltip: 'Clear',
                ),
              ),
              GestureDetector(
                onTap: _onMicTap,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  width: 76,
                  height: 76,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: isRecording
                          ? [Colors.red.shade600, Colors.red.shade400]
                          : [const Color(0xFF1E3C72), const Color(0xFF2A5298)],
                    ),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: (isRecording
                                ? Colors.red.shade300
                                : const Color(0xFF1E3C72))
                            .withOpacity(0.4),
                        blurRadius: isRecording ? 20 : 12,
                        spreadRadius: isRecording ? 4 : 1,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: Icon(
                    isRecording ? Icons.stop_rounded : Icons.mic_rounded,
                    color: Colors.white,
                    size: 32,
                  ),
                ),
              ),
              const SizedBox(width: 52, height: 52),
            ],
          ),
        ],
      ),
    );
  }
}
