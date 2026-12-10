import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:voice_app/controllers/audio_file_transcription_controller.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/ui/widgets/audio_file_history_sheet.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';
import 'package:voice_app/ui/widgets/subtitle_export_helper.dart';

class AudioFileTranscriptionScreen extends StatefulWidget {
  final bool showPerfMetrics;
  const AudioFileTranscriptionScreen({Key? key, this.showPerfMetrics = false})
      : super(key: key);

  @override
  State<AudioFileTranscriptionScreen> createState() =>
      _AudioFileTranscriptionScreenState();
}

class _AudioFileTranscriptionScreenState
    extends State<AudioFileTranscriptionScreen> {
  late final AudioFileTranscriptionController _controller;
  final ScrollController _subtitlesScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _controller = AudioFileTranscriptionController();
  }

  @override
  void dispose() {
    _subtitlesScrollController.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _initializeModels() async {
    final res = await _controller.initializeModels();
    if (!mounted || res.message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        backgroundColor: res.ok
            ? Colors.green
            : (res.isError ? Colors.red : null),
      ),
    );
  }

  Future<void> _releaseModels() async {
    final msg = await _controller.releaseModels();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _pickAudioFile() async {
    final res = await _controller.pickAudioFile();
    if (!mounted || !res.picked || res.message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        backgroundColor: res.ok ? Colors.green : Colors.red,
      ),
    );
  }

  Future<void> _startProcessing() async {
    final res = await _controller.startProcessing();
    if (!mounted || res.message.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(res.message),
        backgroundColor: res.ok
            ? Colors.green
            : (res.isError ? Colors.red : null),
      ),
    );
  }

  void _copyToClipboard(String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Copied to clipboard!')),
    );
  }

  void _openHistory() {
    _controller.stopPlayback();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const AudioFileHistorySheet(),
    );
  }

  Future<void> _exportSrtFile() {
    return SubtitleExportHelper.exportSrt(
      context: context,
      subtitles: _controller.subtitles,
      audioFileName: _controller.selectedFileName,
      sourceLang: _controller.selectedSourceLang,
      targetLang: _controller.selectedTargetLang,
    );
  }

  Future<void> _exportZipArchive() {
    return SubtitleExportHelper.exportZip(
      context: context,
      subtitles: _controller.subtitles,
      audioFileName: _controller.selectedFileName,
      sourceLang: _controller.selectedSourceLang,
      targetLang: _controller.selectedTargetLang,
      audioSamples: _controller.audioSamples,
      onExportingChanged: _controller.setProcessing,
    );
  }

  String _formatDuration(Duration duration) {
    String twoDigits(int n) => n.toString().padLeft(2, '0');
    final twoDigitMinutes = twoDigits(duration.inMinutes.remainder(60));
    final twoDigitSeconds = twoDigits(duration.inSeconds.remainder(60));
    return '${twoDigits(duration.inHours)}:$twoDigitMinutes:$twoDigitSeconds';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFFF1F3F9),
          body: SafeArea(
            child: _controller.loadingModels
                ? const Center(child: CircularProgressIndicator())
                : ResponsiveTwoColumnLayout(
                    sidebarRatio: 0.40,
                    leftColumnBuilder: (context, metrics) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _buildTitleCard(),
                        const SizedBox(height: 14),
                        _buildConfigurationAccordion(alwaysExpanded: true),
                        const SizedBox(height: 14),
                        _buildFileAndProcessingCard(),
                        if (_controller.asrTimeSec != null) ...[
                          const SizedBox(height: 14),
                          _buildStatsCard(),
                        ],
                        const SizedBox(height: 16),
                      ],
                    ),
                    rightColumnBuilder: (context, metrics) =>
                        _buildSubtitlesCard(fillHeight: true),
                    singleColumnBuilder: (context, metrics) =>
                        SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: CenteredSingleColumn(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildTitleCard(),
                            const SizedBox(height: 16),
                            _buildConfigurationAccordion(alwaysExpanded: false),
                            const SizedBox(height: 16),
                            _buildFileAndProcessingCard(),
                            const SizedBox(height: 16),
                            if (_controller.asrTimeSec != null) ...[
                              _buildStatsCard(),
                              const SizedBox(height: 16),
                            ],
                            _buildSubtitlesCard(fillHeight: false),
                          ],
                        ),
                      ),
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
          colors: [Color(0xFF8E2DE2), Color(0xFF4A00E0)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF8E2DE2).withOpacity(0.3),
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
                    const Icon(Icons.subtitles_rounded,
                        size: 24, color: Colors.white),
                    const SizedBox(width: 8),
                    Flexible(
                      child: ResponsiveBilingualText(
                        english: 'Audio File Transcription',
                        chinese: '音频文件转录',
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
                  'Offline transcription & translation with timestamps',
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
            tooltip: 'Transcription History',
          ),
        ],
      ),
    );
  }

  Widget _buildConfigurationAccordion({required bool alwaysExpanded}) {
    final filteredAsrs = _controller.filteredAsrs;
    final filteredNmts = _controller.filteredNmts;
    final allLlms = _controller.allLlmModels;

    final bodyContent = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Source Language (ASR)',
                        style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    _buildLanguageDropdown(
                      value: _controller.selectedSourceLang,
                      onChanged: (val) {
                        if (val != null) {
                          _controller.setSourceLanguage(val);
                        }
                      },
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Target Language (MT)',
                        style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                            fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    _buildLanguageDropdown(
                      value: _controller.selectedTargetLang,
                      onChanged: (val) {
                        if (val != null) {
                          _controller.setTargetLanguage(val);
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text('ASR Speech Recognition Model',
              style: TextStyle(
                  fontSize: 12,
                  color: Colors.grey,
                  fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          DropdownButtonFormField<ModelInfo>(
            decoration: InputDecoration(
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              filled: true,
              fillColor: Colors.grey.shade50,
            ),
            isExpanded: true,
            value: filteredAsrs.contains(_controller.selectedAsrModel)
                ? _controller.selectedAsrModel
                : null,
            hint: const Text('Select ASR Model'),
            items: filteredAsrs.map((m) {
              return DropdownMenuItem(
                value: m,
                child: Text(m.name, overflow: TextOverflow.ellipsis),
              );
            }).toList(),
            onChanged: _controller.setAsrModel,
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable Translation',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
            subtitle: const Text('Translate subtitle segments streamingly'),
            value: _controller.enableTranslation,
            onChanged: _controller.setEnableTranslation,
            secondary:
                const Icon(Icons.g_translate_rounded, color: Colors.indigo),
          ),
          if (_controller.enableTranslation) ...[
            const Divider(),
            const Text('Translation Engine',
                style: TextStyle(
                    fontSize: 12,
                    color: Colors.grey,
                    fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                    value: 'llm',
                    label: Text('Llama LLM'),
                    icon: Icon(Icons.psychology_rounded)),
                ButtonSegment(
                    value: 'nmt',
                    label: Text('Opus MT'),
                    icon: Icon(Icons.translate_rounded)),
              ],
              selected: {_controller.mtMode},
              onSelectionChanged: (selection) {
                _controller.setMtMode(selection.first);
              },
            ),
            const SizedBox(height: 12),
            if (_controller.mtMode == 'nmt') ...[
              const Text('Opus NMT Model',
                  style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              DropdownButtonFormField<ModelInfo>(
                decoration: InputDecoration(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                  filled: true,
                  fillColor: Colors.grey.shade50,
                ),
                isExpanded: true,
                value: filteredNmts.contains(_controller.selectedNmtModel)
                    ? _controller.selectedNmtModel
                    : null,
                hint: const Text('Select Opus Model'),
                items: filteredNmts.map((m) {
                  return DropdownMenuItem(
                    value: m,
                    child: Text(m.name, overflow: TextOverflow.ellipsis),
                  );
                }).toList(),
                onChanged: _controller.setNmtModel,
              ),
            ] else ...[
              const Text('Llama GGUF Model',
                  style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey,
                      fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              DropdownButtonFormField<ModelInfo>(
                decoration: InputDecoration(
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                  filled: true,
                  fillColor: Colors.grey.shade50,
                ),
                isExpanded: true,
                value: allLlms.contains(_controller.selectedLlmModel)
                    ? _controller.selectedLlmModel
                    : null,
                hint: const Text('Select LLM Model'),
                items: allLlms.map((m) {
                  return DropdownMenuItem(
                    value: m,
                    child: Text(m.name, overflow: TextOverflow.ellipsis),
                  );
                }).toList(),
                onChanged: _controller.setLlmModel,
              ),
            ],
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _controller.isAsrInitialized
                        ? Colors.green.shade600
                        : const Color(0xFF1E3C72),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                  ),
                  onPressed: _controller.isProcessing
                      ? null
                      : (_controller.isAsrInitialized
                          ? _releaseModels
                          : _initializeModels),
                  icon: Icon(_controller.isAsrInitialized
                      ? Icons.check_circle_rounded
                      : Icons.cloud_download_rounded),
                  label: Text(
                    _controller.isAsrInitialized
                        ? 'Models Loaded (Tap to Release)'
                        : 'Load & Initialize Models',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (alwaysExpanded) {
      return Card(
        elevation: 2,
        margin: EdgeInsets.zero,
        color: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        child: Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const ListTile(
                leading: Icon(Icons.settings_outlined, color: Colors.indigo),
                title: Text(
                  'Engine and Model Configurations',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
              ),
              const Divider(height: 1),
              const SizedBox(height: 4),
              bodyContent,
            ],
          ),
        ),
      );
    }

    return Card(
      elevation: 3,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ExpansionPanelList(
        elevation: 0,
        expandedHeaderPadding: EdgeInsets.zero,
        expansionCallback: (index, isExpanded) {
          _controller.setConfigExpanded(isExpanded);
        },
        children: [
          ExpansionPanel(
            canTapOnHeader: true,
            isExpanded: _controller.isConfigExpanded,
            headerBuilder: (context, isOpen) {
              return const ListTile(
                leading: Icon(Icons.settings_outlined, color: Colors.indigo),
                title: Text(
                  'Engine and Model Configurations',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
              );
            },
            body: bodyContent,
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
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.grey.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.grey.shade200),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: value,
          isExpanded: true,
          icon:
              const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.grey),
          items: LanguageManager.languages.map((lang) {
            return DropdownMenuItem<String>(
              value: lang,
              child: Text(
                lang,
                style:
                    const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            );
          }).toList(),
          onChanged: onChanged,
        ),
      ),
    );
  }

  Widget _buildFileAndProcessingCard() {
    return Card(
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Media File Source (Audio/Video)',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Colors.black87),
            ),
            const SizedBox(height: 12),
            if (_controller.selectedFileName == null)
              _controller.isAsrInitialized
                  ? OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                        side:
                            const BorderSide(color: Colors.indigo, width: 1.5),
                      ),
                      onPressed: _pickAudioFile,
                      icon: const Icon(Icons.audio_file_rounded),
                      label: const Text(
                          'Pick Media File (WAV, MP3, MP4, MOV, etc.)'),
                    )
                  : Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.orange.shade50,
                        border: Border.all(color: Colors.orange.shade200),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Column(
                        children: [
                          Icon(Icons.warning_amber_rounded,
                              color: Colors.orange, size: 28),
                          SizedBox(height: 8),
                          Text(
                            'Please load and initialize models above before picking a media file.',
                            style: TextStyle(
                                color: Color(0xFFC05621),
                                fontSize: 13,
                                fontWeight: FontWeight.bold),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    )
            else
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.indigo.withOpacity(0.05),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.indigo.withOpacity(0.1)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.audiotrack_rounded,
                        color: Colors.indigo, size: 36),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _controller.selectedFileName!,
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 13),
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Duration: ${_controller.fileDuration!.toStringAsFixed(1)}s  |  Sample Rate: ${_controller.fileSampleRate}Hz',
                            style: const TextStyle(
                                fontSize: 11, color: Colors.grey),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, color: Colors.grey),
                      onPressed: _controller.resetMetrics,
                    ),
                  ],
                ),
              ),
            if (_controller.selectedFileName != null) ...[
              const SizedBox(height: 16),
              if (_controller.isProcessing) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        'ASR Progress: ${(_controller.asrProgress * 100).toStringAsFixed(1)}%',
                        style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.indigo),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (!_controller.enableTranslation ||
                        _controller.asrProgress < 1.0)
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(
                            strokeWidth: 1.5, color: Colors.indigo),
                      )
                    else
                      const Icon(Icons.check_circle_rounded,
                          color: Colors.green, size: 14),
                  ],
                ),
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: _controller.asrProgress,
                  borderRadius: BorderRadius.circular(4),
                  backgroundColor: Colors.grey.shade200,
                  valueColor:
                      const AlwaysStoppedAnimation<Color>(Colors.indigo),
                ),
                if (_controller.enableTranslation) ...[
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Translation Progress: ${(_controller.translationProgress * 100).toStringAsFixed(1)}%',
                          style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.teal),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (_controller.translationProgress < 1.0)
                        const SizedBox(
                          width: 12,
                          height: 12,
                          child: CircularProgressIndicator(
                              strokeWidth: 1.5, color: Colors.teal),
                        )
                      else
                        const Icon(Icons.check_circle_rounded,
                            color: Colors.green, size: 14),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Tokens: ${_controller.totalTranslationTokens}  |  Speed: ${_controller.translationTokensPerSec != null ? _controller.translationTokensPerSec!.toStringAsFixed(1) : '0.0'} tok/s',
                            style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: Colors.purple),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: _controller.translationProgress,
                    borderRadius: BorderRadius.circular(4),
                    backgroundColor: Colors.grey.shade200,
                    valueColor:
                        const AlwaysStoppedAnimation<Color>(Colors.teal),
                  ),
                ],
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: _controller.stopProcessing,
                  icon: const Icon(Icons.stop_circle_rounded, color: Colors.red),
                  label: const Text('Cancel Processing',
                      style: TextStyle(color: Colors.red)),
                )
              ] else
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.indigo,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _startProcessing,
                  icon: const Icon(Icons.rocket_launch_rounded),
                  label: const Text('Start Transcription & Translation',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStatsCard() {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Text(
                    'Processing Metrics',
                    style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13,
                        color: Colors.black87),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      'Audio Duration: ${_controller.fileDuration!.toStringAsFixed(1)}s',
                      style: const TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                          fontWeight: FontWeight.w500),
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 20),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'ASR (Speech Recognition)',
                        style: TextStyle(
                            fontSize: 11,
                            color: Colors.indigo,
                            fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Time: ${_controller.asrTimeSec != null ? _controller.asrTimeSec!.toStringAsFixed(2) : 'N/A'}s',
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'RTF: ${_controller.asrRtf != null ? _controller.asrRtf!.toStringAsFixed(3) : 'N/A'}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: (_controller.asrRtf != null &&
                                  _controller.asrRtf! < 1.0)
                              ? Colors.green
                              : Colors.orange,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(height: 48, width: 1, color: Colors.grey.shade200),
                const SizedBox(width: 16),
                if (_controller.enableTranslation) ...[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'MT (Translation)',
                          style: TextStyle(
                              fontSize: 11,
                              color: Colors.teal,
                              fontWeight: FontWeight.bold),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Time: ${_controller.translationTimeSec != null ? _controller.translationTimeSec!.toStringAsFixed(2) : 'N/A'}s',
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'RTF: ${_controller.translationRtf != null ? _controller.translationRtf!.toStringAsFixed(3) : 'N/A'}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: (_controller.translationRtf != null &&
                                    _controller.translationRtf! < 1.0)
                                ? Colors.green
                                : Colors.orange,
                          ),
                        ),
                        if (_controller.translationTokensPerSec != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            '${_controller.translationTokensPerSec!.toStringAsFixed(1)} tok/s (${_controller.totalTranslationTokens} tokens)',
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.purple),
                          ),
                        ],
                      ],
                    ),
                  ),
                ] else ...[
                  const Expanded(
                    child: Center(
                      child: Text(
                        'Translation Disabled',
                        style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                            fontStyle: FontStyle.italic),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSubtitlesCard({required bool fillHeight}) {
    final subtitles = _controller.subtitles;

    final listContent = subtitles.isEmpty
        ? Container(
            height: fillHeight ? null : 200,
            alignment: Alignment.center,
            child: Text(
              _controller.isProcessing
                  ? 'Analyzing and generating subtitles...'
                  : 'No subtitles generated yet.',
              style: const TextStyle(color: Colors.grey, fontSize: 13),
            ),
          )
        : Container(
            constraints:
                fillHeight ? null : const BoxConstraints(maxHeight: 450),
            child: ListView.builder(
              controller: _subtitlesScrollController,
              shrinkWrap: false,
              physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics()),
              itemCount: subtitles.length,
              itemBuilder: (context, index) {
                final seg = subtitles[index];
                final isCurrent = _controller.currentPlayingIndex == index;

                return GestureDetector(
                  onTap: () => _controller.seekToSegment(seg),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: isCurrent
                          ? Colors.indigo.withOpacity(0.08)
                          : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color:
                            isCurrent ? Colors.indigo : Colors.grey.shade200,
                        width: isCurrent ? 1.5 : 1,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade200,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '#${seg.index}',
                                style: const TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.black54),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${seg.formatTime(seg.start)} --> ${seg.formatTime(seg.end)}',
                                style: TextStyle(
                                  fontSize: 11,
                                  color:
                                      isCurrent ? Colors.indigo : Colors.grey,
                                  fontWeight: isCurrent
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const Icon(Icons.play_arrow_rounded,
                                size: 16, color: Colors.grey),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          seg.originalText,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: isCurrent
                                ? FontWeight.w600
                                : FontWeight.normal,
                            color: isCurrent
                                ? Colors.indigo.shade900
                                : Colors.black87,
                          ),
                        ),
                        if (seg.translatedText.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            seg.translatedText,
                            style: TextStyle(
                              fontSize: 13,
                              fontStyle: FontStyle.italic,
                              color: isCurrent
                                  ? Colors.indigo.shade700
                                  : Colors.indigo.shade400,
                            ),
                          ),
                        ] else if (_controller.enableTranslation) ...[
                          const SizedBox(height: 4),
                          const SizedBox(
                            height: 10,
                            width: 10,
                            child: CircularProgressIndicator(
                                strokeWidth: 1.5, color: Colors.indigo),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
          );

    return Card(
      elevation: 2,
      margin: fillHeight ? EdgeInsets.zero : null,
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Subtitles (${subtitles.length})',
                  style: const TextStyle(
                      fontSize: 15, fontWeight: FontWeight.bold),
                ),
                if (subtitles.isNotEmpty && !_controller.isProcessing)
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.share_rounded, color: Colors.indigo),
                    tooltip: 'Share / Export',
                    onSelected: (value) {
                      if (value == 'copy_srt') {
                        _copyToClipboard(_controller.generateSrt());
                      } else if (value == 'copy_text') {
                        _copyToClipboard(_controller.generatePlainText());
                      } else if (value == 'export_srt') {
                        _exportSrtFile();
                      } else if (value == 'export_zip') {
                        _exportZipArchive();
                      }
                    },
                    itemBuilder: (context) => [
                      const PopupMenuItem(
                        value: 'copy_srt',
                        child: Row(
                          children: [
                            Icon(Icons.copy_rounded, size: 18),
                            SizedBox(width: 8),
                            Expanded(
                                child: Text('Copy SRT Format',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis)),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'copy_text',
                        child: Row(
                          children: [
                            Icon(Icons.text_format_rounded, size: 18),
                            SizedBox(width: 8),
                            Expanded(
                                child: Text('Copy Plain Text',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis)),
                          ],
                        ),
                      ),
                      const PopupMenuDivider(),
                      const PopupMenuItem(
                        value: 'export_srt',
                        child: Row(
                          children: [
                            Icon(Icons.download_rounded, size: 18),
                            SizedBox(width: 8),
                            Expanded(
                                child: Text('Export SRT File',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis)),
                          ],
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'export_zip',
                        child: Row(
                          children: [
                            Icon(Icons.archive_outlined, size: 18),
                            SizedBox(width: 8),
                            Expanded(
                                child: Text('Export ZIP Archive (MD + Audio)',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis)),
                          ],
                        ),
                      ),
                    ],
                  ),
              ],
            ),
            const Divider(),
            if (_controller.selectedFilePath != null &&
                subtitles.isNotEmpty) ...[
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        _controller.playerState == PlayerState.playing
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_fill_rounded,
                        size: 36,
                        color: Colors.indigo,
                      ),
                      onPressed: _controller.togglePlayback,
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6),
                              trackHeight: 3,
                              overlayShape: const RoundSliderOverlayShape(
                                  overlayRadius: 12),
                            ),
                            child: Slider(
                              value: _controller
                                  .playbackPosition.inMilliseconds
                                  .toDouble()
                                  .clamp(
                                    0.0,
                                    _controller.playbackDuration.inMilliseconds
                                                .toDouble() >
                                            0
                                        ? _controller
                                            .playbackDuration.inMilliseconds
                                            .toDouble()
                                        : 1.0,
                                  ),
                              max: _controller.playbackDuration.inMilliseconds
                                          .toDouble() >
                                      0
                                  ? _controller.playbackDuration.inMilliseconds
                                      .toDouble()
                                  : 1.0,
                              onChanged: (val) =>
                                  _controller.seekToMs(val.round()),
                            ),
                          ),
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  _formatDuration(_controller.playbackPosition),
                                  style: const TextStyle(
                                      fontSize: 10, color: Colors.grey),
                                ),
                                Text(
                                  _formatDuration(_controller.playbackDuration),
                                  style: const TextStyle(
                                      fontSize: 10, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            if (fillHeight) Expanded(child: listContent) else listContent,
            if (_controller.isProcessing &&
                _controller.partialText.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Colors.indigo.withOpacity(0.2),
                    width: 1,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: const BoxDecoration(
                            color: Colors.redAccent,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Text(
                          'Transcribing...',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: Colors.redAccent),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      _controller.partialText,
                      style: TextStyle(
                        fontSize: 13,
                        color: Colors.grey.shade700,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
