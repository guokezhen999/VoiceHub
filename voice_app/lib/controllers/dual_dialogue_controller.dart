import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:voice_app/ffi/voice_engine_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/dual_dialogue_history_store.dart';
import 'package:voice_app/services/llama_nmt_service.dart';
import 'package:voice_app/services/native_nmt_service.dart';
import 'package:voice_app/services/nmt_service_common.dart';
import 'package:voice_app/services/translation_audio_session.dart';
import 'package:voice_app/services/tts_playback_queue.dart';
import 'package:voice_app/services/tts_service.dart';

enum SpeakerSide { a, b }

class SideEngines {
  final AsrService asr = AsrService();
  NmtBackend? nmt;
  final TtsService tts = TtsService();
  ModelInfo? asrModel;
  ModelInfo? nmtModel;
  ModelInfo? ttsModel;
  int speakerId = 0;
  double ttsSpeed = 1.0;
}

class DialogueBubble {
  final String id;
  final SpeakerSide side;
  String asr;
  String mt;
  final DateTime at;
  double start;
  double end;
  bool mtDone;

  DialogueBubble({
    required this.id,
    required this.side,
    required this.asr,
    this.mt = '',
    required this.at,
    this.start = 0.0,
    this.end = 0.0,
    this.mtDone = false,
  });
}

/// Controller for [DualDialogueScreen] managing dual ASR/MT/TTS engines,
/// shared LLM translation, exclusive mic switching, TTS playback queue, and
/// history persistence.
class DualDialogueController extends ChangeNotifier {
  final TranslationAudioSession _audio = TranslationAudioSession();
  late final TtsPlaybackQueue<SpeakerSide> _ttsQueue;

  TranslationRecording? _recording;
  Completer<void>? _micChange;
  bool _suppressAutoTts = false;

  final SideEngines sideA = SideEngines();
  final SideEngines sideB = SideEngines();
  LlamaNmtService? _sharedLlm;

  List<ModelInfo> _allAsrModels = [];
  List<ModelInfo> _allNmtModels = [];
  List<ModelInfo> _allLlmModels = [];
  List<ModelInfo> _allTtsModels = [];
  bool _loadingModels = true;
  bool _isConfigExpanded = true;

  String _langA = 'Chinese';
  String _langB = 'English';
  String _mtMode = 'llm'; // 'nmt' | 'llm'
  ModelInfo? _selectedLlmModel;
  bool _useTts = true;

  bool _isInitializing = false;
  SpeakerSide? _activeSide;
  String _livePartial = '';

  final List<DialogueBubble> _bubbles = [];
  int _bubbleSeq = 0;

  // Sentence -> MT queue
  final List<({String bubbleId, SpeakerSide side, String text})>
      _sentenceQueue = [];
  bool _isProcessingQueue = false;

  // History session
  String? _currentSessionId;
  DateTime? _sessionCreatedAt;
  String? _sessionTitle;
  Timer? _persistDebounce;
  Future<void>? _persistInFlight;

  // Session audio
  final List<Float32List> _sessionAudioChunks = [];
  int _recordedSampleCount = 0;
  int _samplesAtRecordingStart = 0;
  int _lastSavedWavSampleCount = -1;
  String _lastSavedAudioPath = '';

  bool _disposed = false;
  VoidCallback? onBubbleAdded;
  final void Function(String message)? onAudioInterrupted;

  DualDialogueController({this.onBubbleAdded, this.onAudioInterrupted}) {
    _ttsQueue = TtsPlaybackQueue<SpeakerSide>(
      backend: _audio.playbackBackend,
      onError: (e, _) {
        debugPrint('Dual dialogue TTS error: $e');
        if (e is TtsPlaybackInterrupted) _suppressAutoTts = true;
        if (!isRecording) {
          onAudioInterrupted?.call(e is TtsPlaybackInterrupted
              ? e.message
              : 'TTS playback failed. Please try again.');
        }
      },
    );
    _ttsQueue.addListener(_safeNotify);

    loadModels();
    ModelManager.changeNotifier.addListener(loadModels);
  }

  // ---- Getters -------------------------------------------------------------

  bool get loadingModels => _loadingModels;
  bool get isConfigExpanded => _isConfigExpanded;
  String get langA => _langA;
  String get langB => _langB;
  String get mtMode => _mtMode;
  ModelInfo? get selectedLlmModel => _selectedLlmModel;
  bool get useTts => _useTts;
  bool get canChangeTts => !isRecording && _micChange == null;
  bool get isInitializing => _isInitializing;
  SpeakerSide? get activeSide => _activeSide;
  bool get isRecording => _recording != null;
  String get livePartial => _livePartial;
  List<DialogueBubble> get bubbles => _bubbles;
  SpeakerSide? get currentlyPlayingSide => _ttsQueue.activeTag;

  List<ModelInfo> get allLlmModels => _allLlmModels;
  List<ModelInfo> get asrAList =>
      _allAsrModels.where((m) => m.languages.contains(_langA)).toList();
  List<ModelInfo> get asrBList =>
      _allAsrModels.where((m) => m.languages.contains(_langB)).toList();
  List<ModelInfo> get nmtAList =>
      _allNmtModels.where((m) => m.language == '$_langA-$_langB').toList();
  List<ModelInfo> get nmtBList =>
      _allNmtModels.where((m) => m.language == '$_langB-$_langA').toList();
  List<ModelInfo> get ttsAList =>
      _allTtsModels.where((m) => m.languages.contains(_langA)).toList();
  List<ModelInfo> get ttsBList =>
      _allTtsModels.where((m) => m.languages.contains(_langB)).toList();

  SideEngines _engines(SpeakerSide side) =>
      side == SpeakerSide.a ? sideA : sideB;

  bool get isEnginesReady {
    final asrOk = sideA.asr.isInitialized && sideB.asr.isInitialized;
    final mtOk = _mtMode == 'llm'
        ? (_sharedLlm?.isLoaded ?? false)
        : ((sideA.nmt?.isLoaded ?? false) && (sideB.nmt?.isLoaded ?? false));
    final ttsOk =
        !_useTts || (sideA.tts.isInitialized && sideB.tts.isInitialized);
    return asrOk && mtOk && ttsOk;
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  // ---- Model loading & config ----------------------------------------------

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
    final aAsr = asrAList;
    if (aAsr.isNotEmpty) {
      if (sideA.asrModel == null || !aAsr.contains(sideA.asrModel)) {
        sideA.asrModel = aAsr.first;
      }
    } else {
      sideA.asrModel = null;
    }

    final bAsr = asrBList;
    if (bAsr.isNotEmpty) {
      if (sideB.asrModel == null || !bAsr.contains(sideB.asrModel)) {
        sideB.asrModel = bAsr.first;
      }
    } else {
      sideB.asrModel = null;
    }

    if (_mtMode == 'nmt') {
      final aNmt = nmtAList;
      if (aNmt.isNotEmpty) {
        if (sideA.nmtModel == null || !aNmt.contains(sideA.nmtModel)) {
          sideA.nmtModel = aNmt.first;
        }
      } else {
        sideA.nmtModel = null;
      }

      final bNmt = nmtBList;
      if (bNmt.isNotEmpty) {
        if (sideB.nmtModel == null || !bNmt.contains(sideB.nmtModel)) {
          sideB.nmtModel = bNmt.first;
        }
      } else {
        sideB.nmtModel = null;
      }
      _selectedLlmModel = null;
    } else {
      if (_allLlmModels.isNotEmpty) {
        if (_selectedLlmModel == null ||
            !_allLlmModels.contains(_selectedLlmModel)) {
          _selectedLlmModel = _allLlmModels.first;
        }
      } else {
        _selectedLlmModel = null;
      }
      sideA.nmtModel = null;
      sideB.nmtModel = null;
    }

    final aTts = ttsAList;
    if (aTts.isNotEmpty) {
      if (sideA.ttsModel == null || !aTts.contains(sideA.ttsModel)) {
        sideA.ttsModel = aTts.first;
      }
    } else {
      sideA.ttsModel = null;
    }

    final bTts = ttsBList;
    if (bTts.isNotEmpty) {
      if (sideB.ttsModel == null || !bTts.contains(sideB.ttsModel)) {
        sideB.ttsModel = bTts.first;
      }
    } else {
      sideB.ttsModel = null;
    }
  }

  void toggleConfigExpanded() {
    _isConfigExpanded = !_isConfigExpanded;
    _safeNotify();
  }

  void setLangA(String v) {
    _langA = v;
    _updateSelectedModels();
    _safeNotify();
    deinitializeAll();
  }

  void setLangB(String v) {
    _langB = v;
    _updateSelectedModels();
    _safeNotify();
    deinitializeAll();
  }

  void swapLanguages() {
    final tmp = _langA;
    _langA = _langB;
    _langB = tmp;

    final asrTmp = sideA.asrModel;
    sideA.asrModel = sideB.asrModel;
    sideB.asrModel = asrTmp;

    final nmtTmp = sideA.nmtModel;
    sideA.nmtModel = sideB.nmtModel;
    sideB.nmtModel = nmtTmp;

    final ttsTmp = sideA.ttsModel;
    sideA.ttsModel = sideB.ttsModel;
    sideB.ttsModel = ttsTmp;

    _updateSelectedModels();
    _safeNotify();
    deinitializeAll();
  }

  void setAsrModel(SpeakerSide side, ModelInfo? model) {
    final e = _engines(side);
    e.asrModel = model;
    e.asr.deinitialize();
    _safeNotify();
  }

  void setMtMode(String mode) {
    _mtMode = mode;
    _updateSelectedModels();
    sideA.nmt?.release();
    sideA.nmt = null;
    sideB.nmt?.release();
    sideB.nmt = null;
    _sharedLlm?.release();
    _sharedLlm = null;
    _safeNotify();
  }

  void setLlmModel(ModelInfo? model) {
    _selectedLlmModel = model;
    _sharedLlm?.release();
    _sharedLlm = null;
    _safeNotify();
  }

  void setNmtModel(SpeakerSide side, ModelInfo? model) {
    final e = _engines(side);
    e.nmtModel = model;
    e.nmt?.release();
    e.nmt = null;
    _safeNotify();
  }

  void setUseTts(bool enabled) {
    if (!canChangeTts) return;
    _useTts = enabled;
    if (!enabled) {
      unawaited(_ttsQueue.stop());
      sideA.tts.deinitialize();
      sideB.tts.deinitialize();
    }
    _safeNotify();
  }

  void setTtsModel(SpeakerSide side, ModelInfo? model) {
    final e = _engines(side);
    e.ttsModel = model;
    e.tts.deinitialize();
    _safeNotify();
  }

  // ---- Engine lifecycle ----------------------------------------------------

  Future<void> deinitializeAll({bool stopRecorder = true}) async {
    if (stopRecorder) {
      await _stopRecording(flush: false);
    } else {
      _activeSide = null;
      _livePartial = '';
    }
    await sideA.asr.deinitialize();
    await sideB.asr.deinitialize();
    await sideA.nmt?.release();
    sideA.nmt = null;
    await sideB.nmt?.release();
    sideB.nmt = null;
    await _sharedLlm?.release();
    _sharedLlm = null;
    sideA.tts.deinitialize();
    sideB.tts.deinitialize();
    _sentenceQueue.clear();
    _isProcessingQueue = false;
    await _ttsQueue.stop();
    _safeNotify();
  }

  Future<({bool ok, String message})> initializeAllEngines() async {
    if (_isInitializing) return (ok: false, message: '');

    if (sideA.asrModel == null || sideB.asrModel == null) {
      return (ok: false, message: 'Please select ASR models for both sides.');
    }
    if (_mtMode == 'llm' && _selectedLlmModel == null) {
      return (ok: false, message: 'Please select a shared LLM model.');
    }
    if (_mtMode == 'nmt' &&
        (sideA.nmtModel == null || sideB.nmtModel == null)) {
      return (
        ok: false,
        message: 'Please select Opus MT models for both directions.'
      );
    }
    if (_useTts && (sideA.ttsModel == null || sideB.ttsModel == null)) {
      return (ok: false, message: 'Please select TTS models for both sides.');
    }

    _isInitializing = true;
    _safeNotify();

    try {
      await deinitializeAll();
      if (_disposed) return (ok: false, message: '');

      await sideA.asr.initialize(sideA.asrModel!);
      if (_disposed) {
        await deinitializeAll(stopRecorder: false);
        return (ok: false, message: '');
      }

      await sideB.asr.initialize(sideB.asrModel!);
      if (_disposed) {
        await deinitializeAll(stopRecorder: false);
        return (ok: false, message: '');
      }

      if (_mtMode == 'llm') {
        final llm = LlamaNmtService();
        await llm.loadModel(
          _selectedLlmModel!,
          sourceLang: _langA,
          targetLang: _langB,
        );
        _sharedLlm = llm;
      } else {
        final nmtA = NativeNmtService();
        await nmtA.loadModel(sideA.nmtModel!);
        sideA.nmt = nmtA;
        if (_disposed) {
          await deinitializeAll(stopRecorder: false);
          return (ok: false, message: '');
        }

        final nmtB = NativeNmtService();
        await nmtB.loadModel(sideB.nmtModel!);
        sideB.nmt = nmtB;
      }
      if (_disposed) {
        await deinitializeAll(stopRecorder: false);
        return (ok: false, message: '');
      }

      if (_useTts) {
        await Future<void>.delayed(Duration.zero);
        if (_disposed) {
          await deinitializeAll(stopRecorder: false);
          return (ok: false, message: '');
        }
        await sideA.tts.initialize(sideA.ttsModel!);
        sideA.speakerId = 0;
        if (_disposed) {
          await deinitializeAll(stopRecorder: false);
          return (ok: false, message: '');
        }

        await Future<void>.delayed(Duration.zero);
        if (_disposed) {
          await deinitializeAll(stopRecorder: false);
          return (ok: false, message: '');
        }
        await sideB.tts.initialize(sideB.ttsModel!);
        sideB.speakerId = 0;
      }

      if (_disposed) {
        await deinitializeAll(stopRecorder: false);
        return (ok: false, message: '');
      }

      final now = DateTime.now();
      _currentSessionId = DualDialogueHistoryStore.newId();
      _sessionCreatedAt = now;
      _sessionTitle = DualDialogueHistoryStore.defaultTitle(now);
      _bubbles.clear();
      _bubbleSeq = 0;
      _sessionAudioChunks.clear();
      _recordedSampleCount = 0;
      _samplesAtRecordingStart = 0;
      _lastSavedWavSampleCount = -1;
      _lastSavedAudioPath = '';

      _isInitializing = false;
      _isConfigExpanded = false;
      _safeNotify();

      return (
        ok: true,
        message: 'Dual dialogue engines initialized successfully!'
      );
    } catch (e) {
      await deinitializeAll(stopRecorder: !_disposed);
      _isInitializing = false;
      _safeNotify();
      return (ok: false, message: 'Initialization failed: $e');
    }
  }

  // ---- Recording & MT/TTS pipeline -----------------------------------------

  Future<String?> toggleRecording(SpeakerSide side) async {
    if (_disposed || _micChange != null) return null;
    if (_activeSide != side && !isEnginesReady) {
      return 'Please initialize the engines first!';
    }

    final change = _micChange = Completer<void>();
    _safeNotify();
    try {
      final stopOnly = _activeSide == side;
      if (_recording != null) await _stopRecordingInternal(flush: true);
      return stopOnly ? null : await _startRecording(side);
    } finally {
      _micChange = null;
      change.complete();
      _safeNotify();
    }
  }

  Future<String?> _startRecording(SpeakerSide side) async {
    if (_disposed || !isEnginesReady || _activeSide != null) return null;

    try {
      if (!await _audio.requestPermission(useTts: _useTts)) {
        return 'Microphone permission is required.';
      }
      if (_disposed) return null;

      final engines = _engines(side);
      await engines.asr.reset();
      if (_disposed) return null;
      _samplesAtRecordingStart = _recordedSampleCount;
      _livePartial = '';
      _suppressAutoTts = false;

      final started = await _audio.startRecording(
        useTts: _useTts,
        asr: engines.asr,
        onPoll: (r) => _onAsrPoll(side, r),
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
      _activeSide = side;
      unawaited(started.ended?.then((message) async {
        if (message == null || _disposed || _recording != started) return;
        _suppressAutoTts = true;
        await _ttsQueue.stop();
        await _stopRecording(flush: true, expected: started);
        if (!_disposed) onAudioInterrupted?.call(message);
      }));
    } catch (e) {
      debugPrint('Dual dialogue recording error: $e');
      return _audio.startError(e, useTts: _useTts);
    }
    return null;
  }

  Future<void> stopRecording() => _stopRecording(flush: true);

  Future<void> _stopRecording({
    required bool flush,
    TranslationRecording? expected,
  }) async {
    while (_micChange != null) {
      await _micChange!.future;
    }
    if (_recording == null ||
        _disposed ||
        (expected != null && expected != _recording)) {
      return;
    }
    final change = _micChange = Completer<void>();
    try {
      await _stopRecordingInternal(flush: flush);
    } finally {
      _micChange = null;
      change.complete();
      _safeNotify();
    }
  }

  Future<void> _stopRecordingInternal({required bool flush}) async {
    final side = _activeSide;
    try {
      await _recording?.finish(drain: flush);
      if (_disposed) return;

      if (flush && side != null) {
        final engines = _engines(side);
        if (engines.asr.isInitialized) {
          final r = await engines.asr.flushAndPoll();
          if (_disposed) return;
          _consumeFinalized(side, r);
        }
        if (_bubbles.isNotEmpty) {
          _persistHistory(immediate: true, writeWav: true);
        }
      }
    } catch (e) {
      debugPrint('Dual dialogue stop error: $e');
    } finally {
      _recording = null;
      _activeSide = null;
      _livePartial = '';
      _safeNotify();
    }
  }

  void _onAsrPoll(SpeakerSide side, VoiceEnginePollResult r) {
    if (_disposed) return;
    _consumeFinalized(side, r);
    final engines = _engines(side);
    _livePartial = (r.speaking && r.partial.isNotEmpty)
        ? AsrService.formatTextWithCasing(
            r.partial, engines.asrModel?.casing ?? 'mixed')
        : (r.speaking ? 'Speaking...' : '');
    _safeNotify();
  }

  void _consumeFinalized(SpeakerSide side, VoiceEnginePollResult r) {
    final engines = _engines(side);
    final offsetSec = _samplesAtRecordingStart / 16000.0;

    for (int i = 0; i < r.finalized.length; i++) {
      final f = r.finalized[i];
      var text = AsrService.stripLeadingPuncs(f);
      text =
          AsrService.formatTextWithCasing(text, engines.asrModel?.casing ?? 'mixed');
      if (text.isEmpty) continue;

      double segStart = 0.0;
      double segEnd = 0.0;
      if (i < r.segments.length) {
        segStart = offsetSec + r.segments[i].start;
        segEnd = offsetSec + r.segments[i].end;
      }
      if (segEnd <= segStart) {
        segEnd = _recordedSampleCount / 16000.0;
        segStart = (segEnd - 2.0).clamp(offsetSec, segEnd);
      }

      final bubble = DialogueBubble(
        id: 'b${_bubbleSeq++}',
        side: side,
        asr: text,
        at: DateTime.now(),
        start: segStart,
        end: segEnd,
      );
      _bubbles.add(bubble);
      _safeNotify();
      onBubbleAdded?.call();

      _persistHistory(immediate: true, writeWav: false);

      _sentenceQueue.add((bubbleId: bubble.id, side: side, text: text));
      _processQueue();
    }
  }

  Future<void> _processQueue() async {
    if (_isProcessingQueue) return;
    _isProcessingQueue = true;

    while (_sentenceQueue.isNotEmpty && !_disposed) {
      final entry = _sentenceQueue.removeAt(0);
      final bubbleId = entry.bubbleId;
      final side = entry.side;
      final sentence = entry.text;

      final srcLang = side == SpeakerSide.a ? _langA : _langB;
      final tgtLang = side == SpeakerSide.a ? _langB : _langA;

      NmtBackend? backend;
      if (_mtMode == 'llm') {
        final llm = _sharedLlm;
        if (llm != null && llm.isLoaded) {
          await llm.setLanguages(srcLang, tgtLang);
          backend = llm;
        }
      } else {
        backend = _engines(side).nmt;
      }

      if (backend == null || !backend.isLoaded) {
        _updateBubbleMt(bubbleId, '[Error] MT not ready', done: true);
        _persistHistory(immediate: true, writeWav: true);
        continue;
      }

      String translated = '';
      try {
        await for (final partial in backend.translateStream(sentence)) {
          if (_disposed) break;
          translated = partial;
          _updateBubbleMt(bubbleId, partial, done: false);
        }
      } catch (e) {
        _updateBubbleMt(bubbleId, '[Error] $e', done: true);
        _persistHistory(immediate: true, writeWav: true);
        continue;
      }

      final finalized = translated.trim();
      if (finalized.isEmpty) {
        _updateBubbleMt(bubbleId, '', done: true);
        _persistHistory(immediate: true, writeWav: true);
        continue;
      }

      _updateBubbleMt(bubbleId, finalized, done: true);
      _persistHistory(immediate: true, writeWav: true);

      if (_useTts && !_suppressAutoTts && !_disposed) {
        final ttsSide = side == SpeakerSide.a ? SpeakerSide.b : SpeakerSide.a;
        _enqueueTts(finalized, ttsSide);
      }
    }

    _isProcessingQueue = false;
    _safeNotify();
  }

  void _updateBubbleMt(String bubbleId, String mt, {required bool done}) {
    final idx = _bubbles.indexWhere((b) => b.id == bubbleId);
    if (idx < 0) return;
    _bubbles[idx].mt = mt;
    _bubbles[idx].mtDone = done;
    _safeNotify();
  }

  void _enqueueTts(String text, SpeakerSide ttsSide) {
    final engines = _engines(ttsSide);
    if (!engines.tts.isInitialized || engines.ttsModel == null) return;
    _ttsQueue.enqueue(TtsPlaybackJob<SpeakerSide>(
      ttsService: engines.tts,
      model: engines.ttsModel!,
      text: text,
      speakerId: engines.speakerId,
      speed: engines.ttsSpeed,
      prefix: 'tts-dual-${ttsSide == SpeakerSide.a ? 'a' : 'b'}',
      suffix:
          '-sid-${engines.speakerId}-speed-${engines.ttsSpeed.toStringAsFixed(1)}',
      tag: ttsSide,
    ));
  }

  Future<void> stopTts() => _ttsQueue.stop();

  Future<void> stopTtsForSide(SpeakerSide side) async {
    if (_ttsQueue.activeTag == side) {
      await _ttsQueue.stop();
    }
  }

  bool canStopTtsForSide(SpeakerSide side) {
    return _useTts && _ttsQueue.isActive && _ttsQueue.activeTag == side;
  }

  Future<void> replayTtsForSide(SpeakerSide side) async {
    if (!_useTts) return;

    await _ttsQueue.stop();
    if (isRecording && !_audio.supportsDuplex) {
      await stopRecording();
    }

    final counterpart = side == SpeakerSide.a ? SpeakerSide.b : SpeakerSide.a;

    DialogueBubble? lastCounterpartBubble;
    for (int i = _bubbles.length - 1; i >= 0; i--) {
      if (_bubbles[i].side == counterpart &&
          _bubbles[i].mt.trim().isNotEmpty &&
          !_bubbles[i].mt.startsWith('[Error]')) {
        lastCounterpartBubble = _bubbles[i];
        break;
      }
    }
    if (lastCounterpartBubble == null) return;

    _enqueueTts(lastCounterpartBubble.mt.trim(), side);
  }

  bool canReplayTtsForSide(SpeakerSide side) {
    if (!_useTts) return false;
    final engines = _engines(side);
    if (!engines.tts.isInitialized || engines.ttsModel == null) return false;

    final counterpart = side == SpeakerSide.a ? SpeakerSide.b : SpeakerSide.a;
    return _bubbles.any((b) =>
        b.side == counterpart &&
        b.mt.trim().isNotEmpty &&
        !b.mt.startsWith('[Error]'));
  }

  // ---- History persistence -------------------------------------------------

  Float32List _concatSessionAudio() {
    if (_sessionAudioChunks.isEmpty || _recordedSampleCount <= 0) {
      return Float32List(1600);
    }
    final all = Float32List(_recordedSampleCount);
    int offset = 0;
    for (final chunk in _sessionAudioChunks) {
      final remaining = all.length - offset;
      if (remaining <= 0) break;
      final n = chunk.length < remaining ? chunk.length : remaining;
      all.setRange(offset, offset + n, chunk);
      offset += n;
    }
    return all;
  }

  void _persistHistory({required bool immediate, bool writeWav = true}) {
    if (_currentSessionId == null || _bubbles.isEmpty) return;

    Future<void> enqueueSave() {
      final prev = _persistInFlight ?? Future<void>.value();
      final next = prev
          .catchError((_) {})
          .then((_) => _writeHistorySnapshot(writeWav: writeWav));
      _persistInFlight = next;
      return next;
    }

    if (immediate) {
      _persistDebounce?.cancel();
      enqueueSave();
    } else {
      _persistDebounce?.cancel();
      _persistDebounce = Timer(const Duration(milliseconds: 300), enqueueSave);
    }
  }

  Future<void> _writeHistorySnapshot({bool writeWav = true}) async {
    if (_currentSessionId == null || _bubbles.isEmpty) return;

    try {
      String audioPath = _lastSavedAudioPath;
      int sampleCount = _recordedSampleCount;
      if (writeWav &&
          (audioPath.isEmpty || sampleCount != _lastSavedWavSampleCount)) {
        final samples = _concatSessionAudio();
        audioPath = await DualDialogueHistoryStore.saveVadAudioWav(
          id: _currentSessionId!,
          samples: samples,
        );
        _lastSavedAudioPath = audioPath;
        _lastSavedWavSampleCount = sampleCount;
      }

      final existing = await DualDialogueHistoryStore.load(_currentSessionId!);
      final existingMtByKey = <String, String>{};
      if (existing != null) {
        if (audioPath.isEmpty && existing.audioPath.isNotEmpty) {
          audioPath = existing.audioPath;
        }
        for (final t in existing.turns) {
          final key = '${t.side}|${t.asr}';
          if (t.mt.trim().isNotEmpty) {
            existingMtByKey[key] = t.mt;
          }
        }
      }

      final turns = _bubbles.map((b) {
        final side = b.side == SpeakerSide.a ? 'A' : 'B';
        var mt = b.mt;
        if (mt.trim().isEmpty) {
          mt = existingMtByKey['$side|${b.asr}'] ?? '';
        }
        return DualDialogueTurn(
          side: side,
          asr: b.asr,
          mt: mt,
          at: b.at,
          start: b.start,
          end: b.end > b.start ? b.end : b.start + 1.0,
        );
      }).toList();

      double duration = sampleCount / 16000.0;
      for (final t in turns) {
        if (t.end > duration) duration = t.end;
      }

      final session = DualDialogueHistoryStore.buildSession(
        turns: turns,
        langA: _langA,
        langB: _langB,
        mtMode: _mtMode,
        existingId: _currentSessionId,
        createdAt: _sessionCreatedAt,
        title: _sessionTitle,
        audioPath: audioPath,
        duration: duration,
      );
      await DualDialogueHistoryStore.save(session);
    } catch (e) {
      debugPrint('Failed to save dual dialogue history: $e');
    }
  }

  void clearConversation() {
    _ttsQueue.stop();
    _sentenceQueue.clear();
    _bubbles.clear();
    _bubbleSeq = 0;
    _livePartial = '';
    _sessionAudioChunks.clear();
    _recordedSampleCount = 0;
    _samplesAtRecordingStart = 0;
    _lastSavedWavSampleCount = -1;
    _lastSavedAudioPath = '';
    if (isEnginesReady) {
      final now = DateTime.now();
      _currentSessionId = DualDialogueHistoryStore.newId();
      _sessionCreatedAt = now;
      _sessionTitle = DualDialogueHistoryStore.defaultTitle(now);
    } else {
      _currentSessionId = null;
      _sessionCreatedAt = null;
      _sessionTitle = null;
    }
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    ModelManager.changeNotifier.removeListener(loadModels);
    _persistDebounce?.cancel();
    unawaited(_recording?.cancel());
    _ttsQueue.removeListener(_safeNotify);
    _ttsQueue.dispose();
    unawaited(_audio.close().catchError((Object error) {
      debugPrint('Dual dialogue audio close error: $error');
    }));
    sideA.asr.deinitialize();
    sideB.asr.deinitialize();
    sideA.nmt?.release();
    sideA.nmt = null;
    sideB.nmt?.release();
    sideB.nmt = null;
    _sharedLlm?.release();
    _sharedLlm = null;
    sideA.tts.dispose();
    sideB.tts.dispose();
    super.dispose();
  }
}
