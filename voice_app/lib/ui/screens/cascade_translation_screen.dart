import 'package:flutter/material.dart';

import 'package:voice_app/controllers/cascade_translation_controller.dart';
import 'package:voice_app/main.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/cascade_history_store.dart';
import 'package:voice_app/ui/widgets/audio_file_history_sheet.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';

class CascadeTranslationScreen extends StatefulWidget {
  final bool showPerfMetrics;
  const CascadeTranslationScreen({Key? key, this.showPerfMetrics = false})
      : super(key: key);

  @override
  State<CascadeTranslationScreen> createState() =>
      _CascadeTranslationScreenState();
}

class _CascadeTranslationScreenState extends State<CascadeTranslationScreen> {
  late final CascadeTranslationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = CascadeTranslationController(onAudioInterrupted: _showAudioError);
  }

  void _showAudioError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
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

  Future<void> _onMicTap() async {
    if (_controller.isRecording) {
      await _controller.stopRecording();
    } else {
      final err = await _controller.startRecording();
      if (err != null) _showAudioError(err);
    }
  }

  void _openHistory() {
    _controller.stopPlaybackForHistory();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => AudioFileHistorySheet(
        title: '级联翻译历史记录',
        subtitle: '浏览级联翻译历史，回放 VAD 识别语音段与对应字幕',
        fetchItems: CascadeHistoryStore.list,
        loadSession: CascadeHistoryStore.load,
        deleteItem: CascadeHistoryStore.delete,
        renameItem: CascadeHistoryStore.rename,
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
        onModelsChanged: () {
          _controller.loadModels();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final showPerfMetrics =
        widget.showPerfMetrics || MyHomePage.showPerfMetricsNotifier.value;
    final hasPerfData = _controller.mtEncoderMs != null ||
        _controller.ttsElapsedSec != null;

    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFFF1F3F9),
          body: SafeArea(
            child: ResponsiveTwoColumnLayout(
              sidebarRatio: 0.40,
              leftColumnBuilder: (context, metrics) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTitleCard(),
                  const SizedBox(height: 14),
                  _buildModelConfigurationCard(alwaysExpanded: true),
                  if (showPerfMetrics && hasPerfData) ...[
                    const SizedBox(height: 14),
                    _buildPerfMetricsCard(),
                  ],
                  const SizedBox(height: 16),
                ],
              ),
              rightColumnBuilder: (context, metrics) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildStepVisualizer(),
                  const SizedBox(height: 14),
                  Expanded(
                    child: _buildResultsCard(
                      showPerfMetrics: false,
                      fillHeight: true,
                    ),
                  ),
                  const SizedBox(height: 14),
                  _buildMicControlPanel(isCard: true),
                ],
              ),
              singleColumnBuilder: (context, metrics) => Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.all(16.0),
                      child: CenteredSingleColumn(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildTitleCard(),
                            const SizedBox(height: 16),
                            _buildStepVisualizer(),
                            const SizedBox(height: 16),
                            _buildModelConfigurationCard(alwaysExpanded: false),
                            const SizedBox(height: 16),
                            _buildResultsCard(
                              showPerfMetrics: showPerfMetrics,
                              fillHeight: false,
                            ),
                            const SizedBox(height: 24),
                          ],
                        ),
                      ),
                    ),
                  ),
                  _buildMicControlPanel(isCard: false),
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
          colors: [Color(0xFF1E3C72), Color(0xFF2A5298)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1E3C72).withOpacity(0.3),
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
                    const Icon(Icons.layers_rounded,
                        size: 24, color: Colors.white),
                    const SizedBox(width: 8),
                    Flexible(
                      child: ResponsiveBilingualText(
                        english: 'Cascade Voice Translation',
                        chinese: '级联式翻译',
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
                  'End-to-end voice translation (ASR -> MT -> TTS)',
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

  Widget _buildStepVisualizer() {
    final steps = [
      {'icon': Icons.mic_rounded, 'label': 'Speech'},
      {'icon': Icons.translate_rounded, 'label': 'Translate'},
      if (_controller.useTts)
        {'icon': Icons.volume_up_rounded, 'label': 'Speech Out'},
    ];

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 20),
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
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: List.generate(steps.length * 2 - 1, (index) {
          if (index.isOdd) {
            final stepIdx = index ~/ 2;
            final isPassed = _controller.currentStep > stepIdx + 1;
            return Expanded(
              child: Container(
                height: 3,
                color:
                    isPassed ? const Color(0xFF1E3C72) : Colors.grey.shade300,
              ),
            );
          } else {
            final stepIdx = index ~/ 2;
            final isActive = _controller.currentStep == stepIdx + 1;
            final isPassed = _controller.currentStep > stepIdx + 1;

            Color bgColor = Colors.grey.shade100;
            Color iconColor = Colors.grey.shade400;
            Border border = Border.all(color: Colors.grey.shade300, width: 2);

            if (isActive) {
              bgColor = const Color(0xFF1E3C72).withOpacity(0.1);
              iconColor = const Color(0xFF1E3C72);
              border = Border.all(color: const Color(0xFF1E3C72), width: 2);
            } else if (isPassed) {
              bgColor = const Color(0xFF1E3C72);
              iconColor = Colors.white;
              border = Border.all(color: const Color(0xFF1E3C72), width: 2);
            }

            return Column(
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: bgColor,
                    shape: BoxShape.circle,
                    border: border,
                    boxShadow: isActive
                        ? [
                            BoxShadow(
                              color: const Color(0xFF1E3C72).withOpacity(0.2),
                              blurRadius: 8,
                              spreadRadius: 2,
                            )
                          ]
                        : null,
                  ),
                  child: Icon(
                    steps[stepIdx]['icon'] as IconData,
                    color: iconColor,
                    size: 20,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  steps[stepIdx]['label'] as String,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: isActive || isPassed
                        ? FontWeight.bold
                        : FontWeight.normal,
                    color: isActive || isPassed
                        ? const Color(0xFF1E3C72)
                        : Colors.grey,
                  ),
                )
              ],
            );
          }
        }),
      ),
    );
  }

  Widget _buildLanguageInnerCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Source Language',
                    style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                _buildLanguageDropdown(
                  value: _controller.selectedSourceLang,
                  onChanged: (val) {
                    if (val != null) _controller.setSourceLanguage(val);
                  },
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: IconButton(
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
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Target Language',
                    style: TextStyle(
                        fontSize: 11,
                        color: Colors.grey,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                _buildLanguageDropdown(
                  value: _controller.selectedTargetLang,
                  onChanged: (val) {
                    if (val != null) _controller.setTargetLanguage(val);
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLanguageDropdown({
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
          items: LanguageManager.languages.map((lang) {
            return DropdownMenuItem<String>(
              value: lang,
              child: Text(
                lang,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF2D3748)),
              ),
            );
          }).toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildModelConfigurationCard({required bool alwaysExpanded}) {
    final filteredAsrs = _controller.filteredAsrModels;
    final filteredNmts = _controller.filteredNmtModels;
    final filteredLlms = _controller.filteredLlmModels;
    final filteredTtss = _controller.filteredTtsModels;
    final targetPair =
        '${_controller.selectedSourceLang}-${_controller.selectedTargetLang}';
    final isExpanded = alwaysExpanded || _controller.isConfigExpanded;

    return Container(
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
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: alwaysExpanded ? null : _controller.toggleConfigExpanded,
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: Row(
                children: [
                  const Icon(Icons.settings_outlined,
                      size: 20, color: Color(0xFF1E3C72)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Engine Model Settings',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF2D3748)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (!alwaysExpanded) ...[
                    const SizedBox(width: 4),
                    Icon(
                      _controller.isConfigExpanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      color: Colors.grey.shade600,
                      size: 20,
                    ),
                  ],
                  const SizedBox(width: 8),
                  _buildSetupIndicator(),
                ],
              ),
            ),
          ),
          if (isExpanded) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Divider(height: 1, color: Color(0xFFEEEEEE)),
                  const SizedBox(height: 12),
                  _buildLanguageInnerCard(),
                  const SizedBox(height: 16),
                  _buildDropdownLabel('1. Speech Recognition Model (ASR)', 'asr'),
                  const SizedBox(height: 6),
                  _buildModelDropdown<ModelInfo>(
                    value: _controller.selectedAsrModel,
                    items: filteredAsrs,
                    hintText: 'Select ASR Model',
                    onChanged: _controller.setAsrModel,
                    displayString: (model) =>
                        "${model.name} (${model.isStreaming ? 'Streaming' : 'Offline'})",
                  ),
                  const SizedBox(height: 16),
                  const Text('2. Translation (MT) Method',
                      style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _buildMtModeButton(
                          label: 'Llama GGUF',
                          value: 'llm',
                          icon: Icons.psychology_rounded,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildMtModeButton(
                          label: 'Opus MT (ONNX)',
                          value: 'nmt',
                          icon: Icons.shuffle_on_rounded,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _buildDropdownLabel(
                    _controller.mtMode == 'llm'
                        ? 'Translation Model (LLM)'
                        : 'Translation Model (Opus MT)',
                    _controller.mtMode == 'llm' ? 'llm' : 'nmt',
                  ),
                  const SizedBox(height: 6),
                  _controller.mtMode == 'llm'
                      ? _buildModelDropdown<ModelInfo>(
                          value: _controller.selectedLlmModel,
                          items: filteredLlms,
                          hintText: 'Select LLM Model',
                          onChanged: _controller.setLlmModel,
                          displayString: (model) => model.name,
                        )
                      : _buildModelDropdown<ModelInfo>(
                          value: _controller.selectedNmtModel,
                          items: filteredNmts,
                          hintText: 'No Marian Model for $targetPair',
                          onChanged: _controller.setNmtModel,
                          displayString: (model) => model.name,
                        ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Text(
                          '3. Speech Synthesis (TTS)',
                          style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: Colors.grey),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            _controller.useTts ? 'Enabled' : 'Disabled',
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF2D3748)),
                          ),
                          const SizedBox(width: 4),
                          Switch(
                            value: _controller.useTts,
                            activeColor: const Color(0xFF1E3C72),
                            onChanged: _controller.canChangeTts
                                ? _controller.setUseTts
                                : null,
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (_controller.useTts) ...[
                    _buildDropdownLabel('Select TTS Model', 'tts'),
                    const SizedBox(height: 6),
                    _buildModelDropdown<ModelInfo>(
                      value: _controller.selectedTtsModel,
                      items: filteredTtss,
                      hintText: 'Select TTS Model',
                      onChanged: _controller.setTtsModel,
                      displayString: (model) =>
                          '${model.name} (${model.ttsEngineType})',
                    ),
                    if (_controller.isTtsInitialized &&
                        _controller.maxTtsSpeakerId > 0) ...[
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text('TTS Speaker ID',
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey,
                                        fontWeight: FontWeight.bold)),
                                const SizedBox(height: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.grey.shade50,
                                    borderRadius: BorderRadius.circular(10),
                                    border:
                                        Border.all(color: Colors.grey.shade200),
                                  ),
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<int>(
                                      value: _controller.selectedSpeakerId,
                                      isExpanded: true,
                                      items: List.generate(
                                          _controller.maxTtsSpeakerId + 1, (i) {
                                        return DropdownMenuItem<int>(
                                          value: i,
                                          child: Text('Speaker #$i'),
                                        );
                                      }),
                                      onChanged: (val) {
                                        if (val != null) {
                                          _controller.setSpeakerId(val);
                                        }
                                      },
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                    'Speed: ${_controller.ttsSpeed.toStringAsFixed(1)}x',
                                    style: const TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey,
                                        fontWeight: FontWeight.bold)),
                                Slider(
                                  value: _controller.ttsSpeed,
                                  min: 0.5,
                                  max: 2.0,
                                  divisions: 15,
                                  label:
                                      '${_controller.ttsSpeed.toStringAsFixed(1)}x',
                                  activeColor: const Color(0xFF1E3C72),
                                  onChanged: _controller.setTtsSpeed,
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                  const SizedBox(height: 20),
                  ElevatedButton.icon(
                    onPressed:
                        _controller.loadingModels ? null : _initializeAllEngines,
                    icon: const Icon(Icons.flash_on_rounded, color: Colors.white),
                    label: const Text('Initialize Selected Engines',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, color: Colors.white)),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFF1E3C72),
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                      elevation: 2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSetupIndicator() {
    if (_controller.isAllThreeReady) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.green.shade50,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.green.shade200),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.check_circle_outline_rounded,
                size: 12, color: Colors.green),
            SizedBox(width: 4),
            Text('Ready',
                style: TextStyle(
                    fontSize: 10,
                    color: Colors.green,
                    fontWeight: FontWeight.bold)),
          ],
        ),
      );
    } else {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: Colors.amber.shade50,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.amber.shade200),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.warning_amber_rounded, size: 12, color: Colors.amber),
            SizedBox(width: 4),
            Text('Not Setup',
                style: TextStyle(
                    fontSize: 10,
                    color: Colors.amber,
                    fontWeight: FontWeight.bold)),
          ],
        ),
      );
    }
  }

  Widget _buildDropdownLabel(String label, String modelType) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(
                fontSize: 12, fontWeight: FontWeight.bold, color: Colors.grey),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        InkWell(
          onTap: () => _openModelManagement(modelType),
          child: Text(
            'Manage Models',
            style: TextStyle(
                fontSize: 11,
                color: Colors.blue.shade700,
                fontWeight: FontWeight.w600,
                decoration: TextDecoration.underline),
          ),
        ),
      ],
    );
  }

  Widget _buildModelDropdown<T>({
    required T? value,
    required List<T> items,
    required String hintText,
    required ValueChanged<T?> onChanged,
    required String Function(T) displayString,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          hint: Text(hintText,
              style: const TextStyle(fontSize: 13, color: Colors.grey)),
          icon:
              const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.grey),
          items: items.map((item) {
            return DropdownMenuItem<T>(
              value: item,
              child: Text(
                displayString(item),
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Color(0xFF2D3748)),
                overflow: TextOverflow.ellipsis,
              ),
            );
          }).toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildMtModeButton({
    required String label,
    required String value,
    required IconData icon,
  }) {
    final isSelected = _controller.mtMode == value;
    return GestureDetector(
      onTap: () => _controller.setMtMode(value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF1E3C72) : Colors.grey.shade50,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: isSelected
                  ? const Color(0xFF1E3C72)
                  : Colors.grey.shade300),
          boxShadow: isSelected
              ? [
                  BoxShadow(
                    color: const Color(0xFF1E3C72).withOpacity(0.2),
                    blurRadius: 6,
                    offset: const Offset(0, 3),
                  )
                ]
              : null,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon,
                size: 16,
                color: isSelected ? Colors.white : Colors.grey.shade600),
            const SizedBox(width: 6),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: isSelected ? Colors.white : Colors.grey.shade700,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildCascadeBubbles(double maxBubbleWidth) {
    final widgets = <Widget>[];
    final segments = _controller.cascadeSegments;

    for (int i = 0; i < segments.length; i++) {
      final seg = segments[i];
      final bool isTranslating =
          (i == _controller.currentTranslatingIndex &&
              _controller.currentStep == 2);
      widgets.add(_buildCascadeBubbleWidget(
        asr: seg.asr,
        mt: seg.mt,
        isLive: false,
        isTranslating: isTranslating,
        maxBubbleWidth: maxBubbleWidth,
      ));
    }

    if (_controller.currentAsrResult.isNotEmpty) {
      widgets.add(_buildCascadeBubbleWidget(
        asr: '${_controller.currentAsrResult} ▍',
        mt: '',
        isLive: true,
        isTranslating: false,
        maxBubbleWidth: maxBubbleWidth,
      ));
    }

    return widgets;
  }

  Widget _buildCascadeBubbleWidget({
    required String asr,
    required String mt,
    required bool isLive,
    required bool isTranslating,
    required double maxBubbleWidth,
  }) {
    const bg = Color(0xFFE8EEF7);
    const border = Color(0xFFC5D4EA);

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxBubbleWidth,
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            decoration: BoxDecoration(
              color: isLive ? bg.withOpacity(0.7) : bg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.02),
                  blurRadius: 4,
                  offset: const Offset(0, 2),
                ),
              ],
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
                    fontWeight: FontWeight.w500,
                    fontStyle: isLive ? FontStyle.italic : FontStyle.normal,
                  ),
                ),
                if (mt.isNotEmpty || isTranslating) ...[
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.only(top: 8),
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: border)),
                    ),
                    child: Text(
                      isTranslating && mt.isEmpty
                          ? 'Translating... ▍'
                          : mt + (isTranslating ? ' ▍' : ''),
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        color: const Color(0xFF1E3C72),
                        fontWeight: FontWeight.w400,
                        fontStyle:
                            isTranslating ? FontStyle.italic : FontStyle.normal,
                      ),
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

  Widget _buildPerfMetricsCard() {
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
          const Text(
            'Performance Metrics',
            style: TextStyle(
                fontSize: 13,
                color: Color(0xFF2D3748),
                fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          _buildPerfMetricsInner(),
        ],
      ),
    );
  }

  Widget _buildPerfMetricsInner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.indigo.shade50.withOpacity(0.3),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.indigo.shade50),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_controller.mtEncoderMs != null) ...[
            Text(
              'Translation (MT):\n'
              ' - Input Tokens: ${_controller.mtInputTokens ?? "N/A"}\n'
              ' - Prompt Time: ${_controller.mtEncoderMs!.toStringAsFixed(1)} ms\n'
              ' - Output Tokens: ${_controller.mtDecoderTokens ?? "N/A"}\n'
              ' - Decode Speed: ${_controller.mtDecoderTokensPerSec?.toStringAsFixed(1) ?? "N/A"} tok/s',
              style: TextStyle(
                  fontSize: 11,
                  fontFamily: 'monospace',
                  color: Colors.indigo.shade900),
            ),
          ],
          if (_controller.mtEncoderMs != null &&
              _controller.ttsElapsedSec != null)
            const Divider(height: 12, color: Colors.black12),
          if (_controller.ttsElapsedSec != null) ...[
            Text(
              'Speech Synthesis (TTS):\n'
              ' - Elapsed Time: ${_controller.ttsElapsedSec!.toStringAsFixed(3)} s\n'
              ' - Audio Duration: ${_controller.ttsAudioDurationSec!.toStringAsFixed(3)} s\n'
              ' - RTF (Real-Time Factor): ${_controller.ttsRtf!.toStringAsFixed(3)}',
              style: TextStyle(
                  fontSize: 11,
                  fontFamily: 'monospace',
                  color: Colors.indigo.shade900),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildResultsCard({
    required bool showPerfMetrics,
    required bool fillHeight,
  }) {
    final segments = _controller.cascadeSegments;
    final hasAnyText =
        segments.isNotEmpty || _controller.currentAsrResult.isNotEmpty;

    final bubblesBox = Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      constraints: fillHeight ? null : const BoxConstraints(minHeight: 100),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: !hasAnyText
          ? Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 20),
                child: Text(
                  _controller.isRecording
                      ? 'Listening...\n(正在倾听中...)'
                      : '暂无识别与翻译记录\n点击底部麦克风开始说话',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 13, color: Colors.grey.shade500, height: 1.5),
                ),
              ),
            )
          : LayoutBuilder(
              builder: (context, constraints) {
                final maxBubbleWidth =
                    (constraints.maxWidth * 0.88).clamp(200.0, 680.0);
                final content = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: _buildCascadeBubbles(maxBubbleWidth),
                );
                if (fillHeight) {
                  return SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: content,
                  );
                }
                return content;
              },
            ),
    );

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
          const Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Translation Output',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF2D3748)),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'Conversation (ASR → MT)',
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey,
                    fontWeight: FontWeight.bold),
              ),
              if (hasAnyText)
                Text(
                  '${segments.length} segments',
                  style: const TextStyle(fontSize: 11, color: Colors.grey),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (fillHeight) Expanded(child: bubblesBox) else bubblesBox,
          if (!fillHeight &&
              showPerfMetrics &&
              (_controller.mtEncoderMs != null ||
                  _controller.ttsElapsedSec != null)) ...[
            const SizedBox(height: 16),
            const Text('Performance Metrics',
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            _buildPerfMetricsInner(),
          ],
        ],
      ),
    );
  }

  Widget _buildMicControlPanel({required bool isCard}) {
    final segments = _controller.cascadeSegments;
    final hasAny =
        segments.isNotEmpty || _controller.currentAsrResult.isNotEmpty;
    final canReplay = _controller.useTts &&
        _controller.isTtsInitialized &&
        segments.isNotEmpty;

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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _controller.pipelineStatus,
            style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: Color(0xFF2D3748)),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              SizedBox(
                width: 36,
                height: 36,
                child: IconButton(
                  padding: EdgeInsets.zero,
                  onPressed: hasAny ? _controller.clearConversation : null,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  color: Colors.red.shade400,
                  disabledColor: Colors.grey.shade300,
                  tooltip: 'Clear Conversation',
                ),
              ),
              SizedBox(
                width: 36,
                height: 36,
                child: AnimatedOpacity(
                  opacity: _controller.isTtsActive ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: !_controller.isTtsActive,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _controller.stopTts,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              Colors.orange.shade600,
                              Colors.orange.shade400
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: Colors.orange.shade300.withOpacity(0.4),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: const Icon(Icons.volume_off_rounded,
                            color: Colors.white, size: 18),
                      ),
                    ),
                  ),
                ),
              ),
              GestureDetector(
                onTap: _onMicTap,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: _controller.isRecording
                          ? [Colors.red.shade600, Colors.red.shade400]
                          : (_controller.isEnginesReady
                              ? [
                                  const Color(0xFF1E3C72),
                                  const Color(0xFF2A5298)
                                ]
                              : [Colors.grey.shade400, Colors.grey.shade500]),
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: (_controller.isRecording
                                ? Colors.red.shade300
                                : (_controller.isEnginesReady
                                    ? const Color(0xFF1E3C72)
                                    : Colors.grey))
                            .withOpacity(0.35),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Icon(
                    _controller.isRecording
                        ? Icons.stop_rounded
                        : Icons.mic_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
              SizedBox(
                width: 36,
                height: 36,
                child: AnimatedOpacity(
                  opacity: canReplay ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: !canReplay,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _controller.isTtsActive
                          ? null
                          : _controller.replayLastTranslation,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFF1E3C72), Color(0xFF2A5298)],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: const Color(0xFF1E3C72).withOpacity(0.3),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ],
                        ),
                        child: const Icon(Icons.volume_up_rounded,
                            color: Colors.white, size: 18),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 36, height: 36),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _controller.isRecording
                ? 'Tap to Stop'
                : (_controller.isEnginesReady
                    ? 'Tap to Speak'
                    : 'Initialize Models to Speak'),
            style: TextStyle(
              fontSize: 11,
              color: Colors.grey.shade600,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
