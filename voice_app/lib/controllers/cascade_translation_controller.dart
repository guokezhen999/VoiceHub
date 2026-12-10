import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:voice_app/ffi/voice_engine_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/models/subtitle_segment.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/audio_file_history_store.dart';
import 'package:voice_app/services/cascade_history_store.dart';
import 'package:voice_app/services/llama_nmt_service.dart';
import 'package:voice_app/services/native_nmt_service.dart';
import 'package:voice_app/services/nmt_service_common.dart';
import 'package:voice_app/services/translation_audio_session.dart';
import 'package:voice_app/services/tts_playback_queue.dart';
import 'package:voice_app/services/tts_service.dart';
import 'package:voice_app/utils/audio_utils.dart';

/// A single segment pairing an ASR sentence with its MT translation.
class CascadeSegment {
  String asr;
  String mt;
  double start;
  double end;

  CascadeSegment({
    required this.asr,
    this.mt = '',
    this.start = 0.0,
    this.end = 0.0,
  });
}

/// Controller for [CascadeTranslationScreen] managing ASR -> MT -> TTS engines,
/// model selection/filtering, live recording, streaming queues, and history saving.
class CascadeTranslationController extends ChangeNotifier {
  // Services
  NmtBackend? _nmtBackend;
  final AsrService _asr = AsrService();
  final TtsService _ttsService = TtsService();
  final TranslationAudioSession _audio = TranslationAudioSession();
  late final TtsPlaybackQueue<void> _ttsQueue;

  TranslationRecording? _recording;
  Completer<void>? _micChange;
  bool _suppressAutoTts = false;
  final void Function(String message)? onAudioInterrupted;

  bool _disposed = false;

  // Model lists
  List<ModelInfo> _allAsrModels = [];
  List<ModelInfo> _allNmtModels = [];
  List<ModelInfo> _allLlmModels = [];
  List<ModelInfo> _allTtsModels = [];
  bool _loadingModels = true;
  bool _isConfigExpanded = true;

  // Selected options
  String _selectedSourceLang = 'Chinese';
  String _selectedTargetLang = 'English';
  String _mtMode = 'llm'; // 'nmt' (Opus MT) or 'llm' (Llama GGUF)
  bool _useTts = true;

  ModelInfo? _selectedAsrModel;
  ModelInfo? _selectedNmtModel;
  ModelInfo? _selectedLlmModel;
  ModelInfo? _selectedTtsModel;

  // TTS settings
  int _selectedSpeakerId = 0;
  double _ttsSpeed = 1.0;

  // Pipeline state
  String _mtText = '';
  String _pipelineStatus = 'Ready';
  int _currentStep = 0; // 0: Idle, 1: ASR, 2: MT, 3: TTS/Playing, 4: Done
  bool _isRecording = false;

  final List<String> _sentences = [];
  String _currentAsrResult = '';

  final List<CascadeSegment> _cascadeSegments = [];
  int _currentTranslatingIndex = -1;

  // Performance metrics
  int? _mtInputTokens;
  double? _mtEncoderMs;
  int? _mtDecoderTokens;
  double? _mtDecoderTokensPerSec;

  double? _ttsElapsedSec;
  double? _ttsAudioDurationSec;
  double? _ttsRtf;

  // Sentence-by-sentence MT queue
  final List<({String text, int index})> _sentenceQueue = [];
  bool _isProcessingQueue = false;

  // Recorded audio chunks for VAD history export
  final List<Float32List> _sessionAudioChunks = [];
  int _recordedSampleCount = 0;
  bool _hasSavedCurrentSession = false;

  CascadeTranslationController({this.onAudioInterrupted}) {
    _ttsQueue = TtsPlaybackQueue<void>(
      backend: _audio.playbackBackend,
      onSynthesizing: (_) {
        _pipelineStatus = 'Synthesizing speech...';
        _safeNotify();
      },
      onSynthesized: (result, _) {
        _ttsElapsedSec = result.elapsedSec;
        _ttsAudioDurationSec = result.audioDurationSec;
        _ttsRtf = result.rtf;
        _pipelineStatus = 'Speaking translation...';
        _safeNotify();
      },
      onError: (e, _) {
        if (e is TtsPlaybackInterrupted) _suppressAutoTts = true;
        _pipelineStatus = 'TTS error: $e';
        if (!_isRecording) onAudioInterrupted?.call(_pipelineStatus);
        _safeNotify();
      },
      onIdle: () {
        if (!_isRecording && !_isProcessingQueue) {
          _pipelineStatus = 'Ready';
        }
        _safeNotify();
      },
    );
    _ttsQueue.addListener(_safeNotify);

    loadModels();
    ModelManager.changeNotifier.addListener(loadModels);
  }

  // ---- Getters -------------------------------------------------------------

  bool get loadingModels => _loadingModels;
  bool get isConfigExpanded => _isConfigExpanded;
  String get selectedSourceLang => _selectedSourceLang;
  String get selectedTargetLang => _selectedTargetLang;
  String get mtMode => _mtMode;
  bool get useTts => _useTts;
  bool get canChangeTts => !_isRecording && _micChange == null;

  ModelInfo? get selectedAsrModel => _selectedAsrModel;
  ModelInfo? get selectedNmtModel => _selectedNmtModel;
  ModelInfo? get selectedLlmModel => _selectedLlmModel;
  ModelInfo? get selectedTtsModel => _selectedTtsModel;

  int get selectedSpeakerId => _selectedSpeakerId;
  double get ttsSpeed => _ttsSpeed;

  String get pipelineStatus => _pipelineStatus;
  int get currentStep => _currentStep;
  bool get isRecording => _isRecording;
  String get currentAsrResult => _currentAsrResult;
  List<CascadeSegment> get cascadeSegments => _cascadeSegments;
  int get currentTranslatingIndex => _currentTranslatingIndex;

  bool get isTtsInitialized => _ttsService.isInitialized;
  int get maxTtsSpeakerId => _ttsService.maxSpeakerId;
  bool get isTtsActive => _ttsQueue.isActive;

  bool get isEnginesReady =>
      _asr.isInitialized &&
      (_nmtBackend?.isLoaded ?? false) &&
      (!_useTts || _ttsService.isInitialized);

  bool get isAllThreeReady =>
      _asr.isInitialized &&
      (_nmtBackend?.isLoaded ?? false) &&
      _ttsService.isInitialized;

  int? get mtInputTokens => _mtInputTokens;
  double? get mtEncoderMs => _mtEncoderMs;
  int? get mtDecoderTokens => _mtDecoderTokens;
  double? get mtDecoderTokensPerSec => _mtDecoderTokensPerSec;
  double? get ttsElapsedSec => _ttsElapsedSec;
  double? get ttsAudioDurationSec => _ttsAudioDurationSec;
  double? get ttsRtf => _ttsRtf;

  List<ModelInfo> get filteredAsrModels => _allAsrModels
      .where((m) => m.languages.contains(_selectedSourceLang))
      .toList();

  List<ModelInfo> get filteredNmtModels {
    final targetPair = '$_selectedSourceLang-$_selectedTargetLang';
    return _allNmtModels.where((m) => m.language == targetPair).toList();
  }

  List<ModelInfo> get filteredLlmModels => _allLlmModels;

  List<ModelInfo> get filteredTtsModels => _allTtsModels
      .where((m) => m.languages.contains(_selectedTargetLang))
      .toList();

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // ---- Model loading & configuration ---------------------------------------

  Future<void> loadModels() async {
    if (_disposed) return;
    _loadingModels = true;
    _safeNotify();

    final asrs = await ModelManager.getModels('asr');
    final nmts = await ModelManager.getModels('nmt');
    final llms = await ModelManager.getModels('llm');
    final ttss = await ModelManager.getModels('tts');

    if (_disposed) return;
    _allAsrModels = asrs;
    _allNmtModels = nmts;
    _allLlmModels = llms;
    _allTtsModels = ttss;
    _loadingModels = false;
    _updateSelectedModels();
    _safeNotify();
  }

  void _updateSelectedModels() {
    final asrList = filteredAsrModels;
    if (asrList.isNotEmpty) {
      if (_selectedAsrModel == null || !asrList.contains(_selectedAsrModel)) {
        _selectedAsrModel = asrList.first;
      }
    } else {
      _selectedAsrModel = null;
    }

    if (_mtMode == 'nmt') {
      final mtList = filteredNmtModels;
      if (mtList.isNotEmpty) {
        if (_selectedNmtModel == null || !mtList.contains(_selectedNmtModel)) {
          _selectedNmtModel = mtList.first;
        }
      } else {
        _selectedNmtModel = null;
      }
    } else {
      if (_allLlmModels.isNotEmpty) {
        if (_selectedLlmModel == null ||
            !_allLlmModels.contains(_selectedLlmModel)) {
          _selectedLlmModel = _allLlmModels.first;
        }
      } else {
        _selectedLlmModel = null;
      }
    }

    final ttsList = filteredTtsModels;
    if (ttsList.isNotEmpty) {
      if (_selectedTtsModel == null || !ttsList.contains(_selectedTtsModel)) {
        _selectedTtsModel = ttsList.first;
      }
    } else {
      _selectedTtsModel = null;
    }
  }

  void toggleConfigExpanded() {
    _isConfigExpanded = !_isConfigExpanded;
    _safeNotify();
  }

  void setSourceLanguage(String val) {
    _selectedSourceLang = val;
    _updateSelectedModels();
    _deinitializeAsr();
    _deinitializeTts();
    if (_mtMode == 'llm') {
      _applyLlmLanguages();
    } else {
      _deinitializeMt();
    }
    _safeNotify();
  }

  void setTargetLanguage(String val) {
    _selectedTargetLang = val;
    _updateSelectedModels();
    _deinitializeTts();
    if (_mtMode == 'llm') {
      _applyLlmLanguages();
    } else {
      _deinitializeMt();
    }
    _safeNotify();
  }

  void swapLanguages() {
    final temp = _selectedSourceLang;
    _selectedSourceLang = _selectedTargetLang;
    _selectedTargetLang = temp;
    _updateSelectedModels();
    _deinitializeAsr();
    _deinitializeTts();
    if (_mtMode == 'llm') {
      _applyLlmLanguages();
    } else {
      _deinitializeMt();
    }
    _safeNotify();
  }

  void setAsrModel(ModelInfo? model) {
    _selectedAsrModel = model;
    _deinitializeAsr();
    _safeNotify();
  }

  void setMtMode(String mode) {
    _mtMode = mode;
    _updateSelectedModels();
    _deinitializeMt();
    _safeNotify();
  }

  void setLlmModel(ModelInfo? model) {
    _selectedLlmModel = model;
    _deinitializeMt();
    _safeNotify();
  }

  void setNmtModel(ModelInfo? model) {
    _selectedNmtModel = model;
    _deinitializeMt();
    _safeNotify();
  }

  void setUseTts(bool enabled) {
    if (!canChangeTts) return;
    _useTts = enabled;
    if (!enabled) {
      unawaited(_ttsQueue.stop());
      _deinitializeTts();
    }
    _updateSelectedModels();
    _safeNotify();
  }

  void setTtsModel(ModelInfo? model) {
    _selectedTtsModel = model;
    _deinitializeTts();
    _safeNotify();
  }

  void setSpeakerId(int id) {
    _selectedSpeakerId = id;
    _safeNotify();
  }

  void setTtsSpeed(double speed) {
    _ttsSpeed = speed;
    _safeNotify();
  }

  // ---- Engine lifecycle ----------------------------------------------------

  void _deinitializeAsr() {
    _asr.deinitialize();
  }

  Future<void> _deinitializeMt() async {
    await _nmtBackend?.release();
    _nmtBackend = null;
  }

  void _deinitializeTts() {
    _ttsService.deinitialize();
  }

  void _applyLlmLanguages() {
    final backend = _nmtBackend;
    if (backend is LlamaNmtService && backend.isLoaded) {
      backend.setLanguages(_selectedSourceLang, _selectedTargetLang);
    }
  }

  Future<void> deinitializeAll() async {
    await _stopRecording(flush: false);
    _deinitializeAsr();
    await _deinitializeMt();
    _deinitializeTts();
    _sentenceQueue.clear();
    _isProcessingQueue = false;
    await _ttsQueue.stop();
    _cascadeSegments.clear();
    _currentTranslatingIndex = -1;
    _pipelineStatus = 'Ready (Not Initialized)';
    _currentStep = 0;
    _mtText = '';
    _isConfigExpanded = true;
    _safeNotify();
  }

  /// Initializes ASR, MT, and optionally TTS engines.
  /// Returns `(ok, message)` for the screen to show feedback via SnackBar.
  Future<({bool ok, String message})> initializeAllEngines() async {
    await deinitializeAll();
    if (_disposed) return (ok: false, message: '');

    if (_selectedAsrModel == null) {
      return (ok: false, message: 'Please select an ASR model first.');
    }
    try {
      await _asr.initialize(_selectedAsrModel!);
      if (_disposed) {
        await deinitializeAll();
        return (ok: false, message: '');
      }
      _safeNotify();
    } catch (e) {
      return (ok: false, message: 'ASR Initialization Failed: $e');
    }

    if (_mtMode == 'llm') {
      if (_selectedLlmModel == null) {
        return (ok: false, message: 'Please select an LLM model first.');
      }
      try {
        _nmtBackend = LlamaNmtService();
        await _nmtBackend!.loadModel(
          _selectedLlmModel!,
          sourceLang: _selectedSourceLang,
          targetLang: _selectedTargetLang,
        );
        if (_disposed) {
          await deinitializeAll();
          return (ok: false, message: '');
        }
        _safeNotify();
      } catch (e) {
        await _nmtBackend?.release();
        _nmtBackend = null;
        _safeNotify();
        return (ok: false, message: 'LLM Initialization Failed: $e');
      }
    } else {
      if (_selectedNmtModel == null) {
        return (ok: false, message: 'Please select an Opus MT model first.');
      }
      try {
        _nmtBackend = NativeNmtService();
        await _nmtBackend!.loadModel(_selectedNmtModel!);
        if (_disposed) {
          await deinitializeAll();
          return (ok: false, message: '');
        }
        _safeNotify();
      } catch (e) {
        await _nmtBackend?.release();
        _nmtBackend = null;
        _safeNotify();
        return (ok: false, message: 'Opus MT Initialization Failed: $e');
      }
    }

    if (_useTts) {
      if (_selectedTtsModel == null) {
        return (ok: false, message: 'Please select a TTS model first.');
      }
      try {
        await _ttsService.initialize(_selectedTtsModel!);
        if (_disposed) {
          await deinitializeAll();
          return (ok: false, message: '');
        }
        _selectedSpeakerId = 0;
        _pipelineStatus = 'Ready';
        _isConfigExpanded = false;
        _safeNotify();
      } catch (e) {
        return (ok: false, message: 'TTS Initialization Failed: $e');
      }
    } else {
      _pipelineStatus = 'Ready';
      _isConfigExpanded = false;
      _safeNotify();
    }

    return (
      ok: true,
      message: _useTts
          ? 'All Cascade Translation Engines initialized successfully!'
          : 'ASR and MT Engines initialized successfully!',
    );
  }

  // ---- Recording & ASR -> MT -> TTS pipeline -------------------------------

  /// Starts microphone recording. Returns an error message if blocked, else null.
  Future<String?> startRecording() async {
    if (_disposed || _micChange != null || _recording != null) return null;
    if (!isEnginesReady) {
      return 'Please initialize the engines first!';
    }

    final change = _micChange = Completer<void>();
    _safeNotify();
    try {
      if (!await _audio.requestPermission(useTts: _useTts)) {
        return 'Microphone permission is required.';
      }
      if (_disposed) return null;
      await _ttsQueue.stop();
      if (_disposed) return null;
      await _asr.reset();
      if (_disposed) return null;

      _mtText = '';
      _currentAsrResult = '';
      _currentStep = 1;
      _pipelineStatus = 'Listening...';

      _sentenceQueue.clear();
      _isProcessingQueue = false;

      _mtInputTokens = null;
      _mtEncoderMs = null;
      _mtDecoderTokens = null;
      _mtDecoderTokensPerSec = null;
      _ttsElapsedSec = null;
      _ttsAudioDurationSec = null;
      _ttsRtf = null;

      _sessionAudioChunks.clear();
      _recordedSampleCount = 0;
      _hasSavedCurrentSession = false;
      _suppressAutoTts = false;

      final started = await _audio.startRecording(
        useTts: _useTts,
        asr: _asr,
        onPoll: _onAsrPoll,
        onSamples: (samples) {
          _sessionAudioChunks.add(samples);
          _recordedSampleCount += samples.length;
        },
      );
      if (_disposed) {
        await started.cancel();
        return null;
      }
      _recording = started;
      _isRecording = true;
      unawaited(started.ended?.then((message) async {
        if (message == null || _disposed || _recording != started) return;
        _suppressAutoTts = true;
        await _ttsQueue.stop();
        await _stopRecording(flush: true, expected: started);
        if (_disposed) return;
        _pipelineStatus = message;
        onAudioInterrupted?.call(message);
        _safeNotify();
      }));
      return null;
    } catch (e) {
      debugPrint('Cascade ASR Recording Error: $e');
      return _pipelineStatus = _audio.startError(e, useTts: _useTts);
    } finally {
      _micChange = null;
      change.complete();
      _safeNotify();
    }
  }

  void _appendFinalizedFromPoll(VoiceEnginePollResult r) {
    for (int i = 0; i < r.finalized.length; i++) {
      final f = r.finalized[i];
      var text = AsrService.stripLeadingPuncs(f);
      text = AsrService.formatTextWithCasing(
          text, _selectedAsrModel?.casing ?? 'mixed');
      if (text.isNotEmpty) {
        final segIdx = _cascadeSegments.length;
        _sentences.add(text);

        double segStart = 0.0;
        double segEnd = 0.0;
        if (i < r.segments.length) {
          segStart = r.segments[i].start;
          segEnd = r.segments[i].end;
        }
        if (segEnd <= segStart) {
          segEnd = _recordedSampleCount / 16000.0;
          segStart = (segEnd - 2.0).clamp(0.0, segEnd);
        }

        _cascadeSegments.add(CascadeSegment(
          asr: text,
          start: segStart,
          end: segEnd,
        ));
        _addSentenceToPipeline(text, segIdx);
      }
    }
  }

  void _onAsrPoll(VoiceEnginePollResult r) {
    if (_disposed) return;
    _appendFinalizedFromPoll(r);

    final partialText = (r.speaking && r.partial.isNotEmpty)
        ? AsrService.formatTextWithCasing(
            r.partial, _selectedAsrModel?.casing ?? 'mixed')
        : '';
    _currentAsrResult =
        r.speaking ? (r.partial.isEmpty ? 'Speaking...' : partialText) : '';
    _safeNotify();
  }

  Future<void> stopRecording() => _stopRecording(flush: true);

  Future<void> _stopRecording({
    required bool flush,
    TranslationRecording? expected,
  }) async {
    while (_micChange != null) {
      await _micChange!.future;
    }
    final recording = _recording;
    if (recording == null ||
        _disposed ||
        (expected != null && expected != recording)) {
      return;
    }
    final change = _micChange = Completer<void>();
    try {
      await recording.finish(drain: flush);
      if (_disposed || !flush) return;
      if (_asr.isInitialized) {
        final r = await _asr.flushAndPoll();
        if (_disposed) return;
        _appendFinalizedFromPoll(r);
      }

      _currentAsrResult = '';
      final fullText = _sentences.join(' ').trim();
      if (fullText.isEmpty && _sentenceQueue.isEmpty && !_isProcessingQueue) {
        _currentStep = 0;
        _pipelineStatus = 'No Speech Detected';
      }
    } catch (e) {
      debugPrint('Cascade Stop Recording Error: $e');
    } finally {
      _recording = null;
      _isRecording = false;
      _micChange = null;
      change.complete();
      _safeNotify();
      if (!_disposed && flush && !_isProcessingQueue) _checkAndSaveHistory();
    }
  }

  void _addSentenceToPipeline(String sentence, int segmentIndex) {
    _sentenceQueue.add((text: sentence, index: segmentIndex));
    _processQueue();
  }

  Future<void> _processQueue() async {
    if (_isProcessingQueue) return;
    _isProcessingQueue = true;

    while (_sentenceQueue.isNotEmpty && !_disposed) {
      final entry = _sentenceQueue.removeAt(0);
      final sentence = entry.text;
      final segIdx = entry.index;

      _currentTranslatingIndex = segIdx;
      _pipelineStatus = 'Translating sentence...';
      _safeNotify();

      String translatedText = '';
      try {
        final backend = _nmtBackend;
        if (backend == null) break;
        final translationStream = backend.translateStream(sentence);

        await for (final partial in translationStream) {
          if (_disposed) break;
          translatedText = partial;
          _mtText = partial;
          if (segIdx < _cascadeSegments.length) {
            _cascadeSegments[segIdx].mt = partial;
          }
          _safeNotify();
        }
        if (_disposed) break;

        final timing = backend.lastStreamTiming;
        if (timing != null) {
          _mtInputTokens = timing.inputTokens;
          _mtEncoderMs = timing.encoderMs;
          _mtDecoderTokens = timing.decoderTokens;
          _mtDecoderTokensPerSec = timing.decoderTokensPerSecond >= 0
              ? timing.decoderTokensPerSecond
              : null;
          _safeNotify();
        }
      } catch (e) {
        if (_disposed) break;
        _mtText = 'Translation error: $e';
        if (segIdx < _cascadeSegments.length) {
          _cascadeSegments[segIdx].mt = '[Error] $e';
        }
        _safeNotify();
        continue;
      }

      final finalizedTranslation = translatedText.trim();
      if (finalizedTranslation.isEmpty) continue;

      if (!_disposed && segIdx < _cascadeSegments.length) {
        _cascadeSegments[segIdx].mt = finalizedTranslation;
        _safeNotify();
      }

      if (_useTts && !_suppressAutoTts && !_disposed) {
        _enqueueTts(finalizedTranslation);
      }
    }

    _isProcessingQueue = false;
    _currentTranslatingIndex = -1;
    _safeNotify();

    _checkAndSaveHistory();
  }

  void _enqueueTts(String text) {
    final model = _selectedTtsModel;
    if (!_ttsService.isInitialized || model == null) return;
    _ttsQueue.enqueue(TtsPlaybackJob<void>(
      ttsService: _ttsService,
      model: model,
      text: text,
      speakerId: _selectedSpeakerId,
      speed: _ttsSpeed,
      prefix: 'tts-cascade',
      suffix: '-sid-$_selectedSpeakerId-speed-${_ttsSpeed.toStringAsFixed(1)}',
    ));
  }

  void replayLastTranslation() {
    if (_ttsQueue.isActive) return;
    final lastMt = _cascadeSegments.lastOrNull?.mt;
    if (lastMt != null && lastMt.isNotEmpty) {
      _enqueueTts(lastMt);
    } else if (_mtText.isNotEmpty) {
      _enqueueTts(_mtText);
    }
  }

  Future<void> stopTts() async {
    await _ttsQueue.stop();
    _pipelineStatus = _isRecording ? 'Listening...' : 'Ready';
    _safeNotify();
  }

  void stopPlaybackForHistory() {
    _ttsQueue.stop();
  }

  void clearConversation() {
    _ttsQueue.stop();
    _sentences.clear();
    _currentAsrResult = '';
    _mtText = '';
    _cascadeSegments.clear();
    _currentTranslatingIndex = -1;
    _sentenceQueue.clear();
    _isProcessingQueue = false;
    _mtInputTokens = null;
    _mtEncoderMs = null;
    _mtDecoderTokens = null;
    _mtDecoderTokensPerSec = null;
    _ttsElapsedSec = null;
    _ttsAudioDurationSec = null;
    _ttsRtf = null;
    _safeNotify();
  }

  Future<void> _checkAndSaveHistory() async {
    if (_hasSavedCurrentSession) return;
    if (_isRecording) return;
    if (_isProcessingQueue) return;
    if (_cascadeSegments.isEmpty) return;

    _hasSavedCurrentSession = true;
    try {
      final id = CascadeHistoryStore.newId();
      final vadSamples = buildVadAudioSamples(
        audioChunks: _sessionAudioChunks,
        segments: _cascadeSegments.map((s) => (start: s.start, end: s.end)),
      );
      final audioPath = await CascadeHistoryStore.saveVadAudioWav(
        id: id,
        samples: vadSamples,
      );

      final subtitles = <SubtitleSegment>[];
      for (int i = 0; i < _cascadeSegments.length; i++) {
        final seg = _cascadeSegments[i];
        subtitles.add(SubtitleSegment(
          index: i + 1,
          start: seg.start,
          end: seg.end > seg.start ? seg.end : seg.start + 1.0,
          originalText: seg.asr,
          translatedText: seg.mt,
        ));
      }

      final double totalDuration =
          subtitles.isNotEmpty ? subtitles.last.end : 0.0;
      final now = DateTime.now();

      final session = AudioFileHistorySession(
        id: id,
        createdAt: now,
        updatedAt: now,
        fileName: '级联翻译_${_formatSessionTime(now)}',
        sourceLang: _selectedSourceLang,
        targetLang: _selectedTargetLang,
        duration: totalDuration,
        audioPath: audioPath,
        subtitles: subtitles,
      );

      await CascadeHistoryStore.save(session);
      debugPrint('Cascade translation history saved: $id');
    } catch (e) {
      debugPrint('Failed to save cascade translation history: $e');
    }
  }

  String _formatSessionTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}${two(dt.month)}${two(dt.day)}_${two(dt.hour)}${two(dt.minute)}${two(dt.second)}';
  }

  @override
  void dispose() {
    _disposed = true;
    ModelManager.changeNotifier.removeListener(loadModels);
    unawaited(_recording?.cancel());
    _ttsQueue.removeListener(_safeNotify);
    _ttsQueue.dispose();
    _asr.deinitialize();
    _nmtBackend?.release();
    _nmtBackend = null;
    _ttsService.dispose();
    unawaited(_audio.close().catchError((Object error) {
      debugPrint('Cascade audio close error: $error');
    }));
    super.dispose();
  }
}
