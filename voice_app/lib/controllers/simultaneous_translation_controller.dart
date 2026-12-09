import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import 'package:voice_app/ffi/simulst_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/models/subtitle_segment.dart';
import 'package:voice_app/services/advanced_settings.dart';
import 'package:voice_app/services/audio_file_history_store.dart';
import 'package:voice_app/services/simulst_history_store.dart';
import 'package:voice_app/services/simulst_service.dart';
import 'package:voice_app/services/vad_settings.dart';
import 'package:voice_app/utils/audio_utils.dart';

class SimulstSegmentRow {
  String transcript;
  String translation;
  double start;
  double end;

  SimulstSegmentRow({
    this.transcript = '',
    this.translation = '',
    this.start = 0.0,
    this.end = 0.0,
  });
}

/// Controller for [SimultaneousTranslationScreen] managing SpeechLLM engine
/// lifecycle, streaming recording/polling, runtime task updates, and VAD
/// history persistence.
class SimultaneousTranslationController extends ChangeNotifier {
  final SimulstService _simulst = SimulstService();
  final AudioRecorder _audioRecorder = AudioRecorder();

  StreamSubscription<RecordState>? _recordSub;
  StreamSubscription<Uint8List>? _audioStreamSub;
  RecordState _recordState = RecordState.stop;

  List<ModelInfo> _models = [];
  ModelInfo? _selectedModel;
  bool _loadingModels = true;
  bool _isConfigExpanded = true;
  bool _isInitializing = false;

  String _transcribeLang = 'auto';
  String _translateLang = 'English';
  bool _enableTranscribe = true;
  bool _enableTranslate = true;
  int _numChunks = 1;

  final List<SimulstSegmentRow> _segments = [];
  String _partialTranscript = '';
  String _partialTranslation = '';
  int _currentSessionStartIndex = 0;

  final List<Float32List> _sessionAudioChunks = [];
  int _recordedSampleCount = 0;

  bool _disposed = false;
  VoidCallback? onOutputUpdated;

  SimultaneousTranslationController({this.onOutputUpdated}) {
    _recordSub = _audioRecorder.onStateChanged().listen((state) {
      _recordState = state;
      _safeNotify();
    });
    loadModels();
    ModelManager.changeNotifier.addListener(loadModels);
  }

  // ---- Getters -------------------------------------------------------------

  bool get isInitialized => _simulst.isInitialized;
  bool get isRecording => _recordState != RecordState.stop;
  bool get loadingModels => _loadingModels;
  bool get isConfigExpanded => _isConfigExpanded;
  bool get isInitializing => _isInitializing;

  List<ModelInfo> get models => _models;
  ModelInfo? get selectedModel => _selectedModel;
  String get transcribeLang => _transcribeLang;
  String get translateLang => _translateLang;
  bool get enableTranscribe => _enableTranscribe;
  bool get enableTranslate => _enableTranslate;
  int get numChunks => _numChunks;

  List<SimulstSegmentRow> get segments => _segments;
  String get partialTranscript => _partialTranscript;
  String get partialTranslation => _partialTranslation;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  static String removeSpacesBetweenChinese(String text) {
    final regExp = RegExp(
        r'(?<=[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef])\s+(?=[\u4e00-\u9fff\u3000-\u303f\uff00-\uffef])');
    return text.replaceAll(regExp, '');
  }

  // ---- Model loading & configuration ---------------------------------------

  Future<void> loadModels() async {
    if (_disposed) return;
    _loadingModels = true;
    _safeNotify();

    final models = await ModelManager.getModels('simulst');
    if (_disposed) return;

    _models = models;
    _loadingModels = false;
    if (_selectedModel == null ||
        !_models.any((m) => m.path == _selectedModel!.path)) {
      _selectedModel = _models.isNotEmpty ? _models.first : null;
    }
    if (_simulst.isInitialized) {
      deinitializeEngine();
    }
    _safeNotify();
  }

  void toggleConfigExpanded() {
    _isConfigExpanded = !_isConfigExpanded;
    _safeNotify();
  }

  void setSelectedModel(ModelInfo? model) {
    _selectedModel = model;
    if (_simulst.isInitialized) {
      deinitializeEngine();
    } else {
      _safeNotify();
    }
  }

  void setNumChunks(int chunks) {
    _numChunks = chunks;
    if (_simulst.isInitialized) {
      deinitializeEngine();
    } else {
      _safeNotify();
    }
  }

  Future<String?> setEnableTranscribe(bool enabled) {
    _enableTranscribe = enabled;
    _safeNotify();
    return applyTaskSettings();
  }

  Future<String?> setEnableTranslate(bool enabled) {
    _enableTranslate = enabled;
    _safeNotify();
    return applyTaskSettings();
  }

  Future<String?> setTranscribeLang(String lang) {
    _transcribeLang = lang;
    _safeNotify();
    return applyTaskSettings();
  }

  Future<String?> setTranslateLang(String lang) {
    _translateLang = lang;
    _safeNotify();
    return applyTaskSettings();
  }

  // ---- Engine lifecycle ----------------------------------------------------

  void deinitializeEngine() {
    _simulst.deinitialize();
    _isConfigExpanded = true;
    _safeNotify();
  }

  Future<({bool ok, String message})> initializeEngine() async {
    if (_selectedModel == null) {
      return (ok: false, message: 'Please import a SpeechLLM model first.');
    }
    if (!_enableTranscribe && !_enableTranslate) {
      return (ok: false, message: 'Enable transcription or translation.');
    }

    _isInitializing = true;
    _safeNotify();

    try {
      await _simulst.initialize(
        model: _selectedModel!,
        enableTranscribe: _enableTranscribe,
        enableTranslate: _enableTranslate,
        transcribeLang: _transcribeLang,
        translateLang: _translateLang,
        numChunks: _numChunks,
        repetitionPenalty: AdvancedSettings.repetitionPenalty,
        vadThreshold: VadSettings.simulstMode.threshold,
        vadMinSilenceDuration: VadSettings.simulstMode.minSilenceDuration,
        vadMinSpeechDuration: VadSettings.simulstMode.minSpeechDuration,
      );
      if (_disposed) {
        await _simulst.deinitialize();
        return (ok: false, message: '');
      }
      _isConfigExpanded = false;
      _segments.clear();
      _partialTranscript = '';
      _partialTranslation = '';
      _isInitializing = false;
      _safeNotify();
      onOutputUpdated?.call();
      return (ok: true, message: 'Engine initialized: ${_selectedModel!.name}');
    } catch (e) {
      _simulst.deinitialize();
      _isInitializing = false;
      _safeNotify();
      return (ok: false, message: 'Failed to initialize: $e');
    }
  }

  Future<String?> applyTaskSettings() async {
    if (!_simulst.isInitialized) return null;
    try {
      final ok = await _simulst.updateTasks(
        enableTranscribe: _enableTranscribe,
        enableTranslate: _enableTranslate,
        transcribeLang: _transcribeLang,
        translateLang: _translateLang,
      );
      if (!ok) {
        return 'Runtime task update is unavailable. Please reinitialize the engine.';
      }
      return null;
    } catch (e) {
      return 'Failed to update tasks: $e';
    }
  }

  // ---- Recording & polling -------------------------------------------------

  Future<String?> startRecording() async {
    if (!_simulst.isInitialized || _simulst.handle == null) {
      return 'Please initialize the engine first.';
    }
    if (!await _audioRecorder.hasPermission()) {
      return 'Microphone permission is required.';
    }

    try {
      _sessionAudioChunks.clear();
      _recordedSampleCount = 0;
      await _simulst.reset();
      if (_disposed) return null;

      _currentSessionStartIndex = _segments.length;
      _partialTranscript = '';
      _partialTranslation = '';
      _safeNotify();
      onOutputUpdated?.call();

      _audioStreamSub = await _simulst.startStream(
        _audioRecorder,
        _onPoll,
        onAudioSamples: (samples) {
          _sessionAudioChunks.add(samples);
          _recordedSampleCount += samples.length;
        },
      );
      return null;
    } catch (e) {
      debugPrint('Simulst recording error: $e');
      return 'Failed to start recording: $e';
    }
  }

  Future<void> stopRecording() async {
    final sub = _audioStreamSub;
    if (sub == null) return;
    _audioStreamSub = null;

    await Future.delayed(const Duration(milliseconds: 600));

    await sub.cancel();
    await _audioRecorder.stop();

    if (_simulst.handle != null) {
      final pollResult = await _simulst.flushAndPoll();
      if (!_disposed) {
        _onPoll(pollResult);
      }
    }

    if (_disposed) return;
    if (_partialTranscript.isNotEmpty || _partialTranslation.isNotEmpty) {
      final segEnd = _recordedSampleCount / 16000.0;
      final segStart = (segEnd - 2.0).clamp(0.0, segEnd);
      _segments.add(SimulstSegmentRow(
        transcript: _partialTranscript,
        translation: _partialTranslation,
        start: segStart,
        end: segEnd,
      ));
    }
    _partialTranscript = '';
    _partialTranslation = '';
    _safeNotify();
    onOutputUpdated?.call();

    _checkAndSaveHistory();
  }

  void _onPoll(SimulstPollResult r) {
    if (_disposed) return;

    if (r.segments.isNotEmpty) {
      for (final seg in r.segments) {
        final transcript = seg.transcript.trim();
        final translation = seg.translation.trim();
        if (transcript.isEmpty && translation.isEmpty) continue;

        double segStart = seg.start;
        double segEnd = seg.end;
        if (segEnd <= segStart) {
          segEnd = _recordedSampleCount / 16000.0;
          segStart = (segEnd - 2.0).clamp(0.0, segEnd);
        }

        _segments.add(SimulstSegmentRow(
          transcript: transcript,
          translation: translation,
          start: segStart,
          end: segEnd,
        ));
      }
      _partialTranscript = '';
      _partialTranslation = '';
    } else {
      for (final t in r.finalizedTranscripts) {
        final text = t.trim();
        if (text.isEmpty) continue;
        final segEnd = _recordedSampleCount / 16000.0;
        final segStart = (segEnd - 2.0).clamp(0.0, segEnd);
        _segments.add(SimulstSegmentRow(
          transcript: text,
          start: segStart,
          end: segEnd,
        ));
      }
      for (final t in r.finalizedTranslations) {
        final text = t.trim();
        if (text.isEmpty) continue;
        if (_segments.isNotEmpty &&
            _segments.length - 1 >= _currentSessionStartIndex &&
            _segments.last.translation.isEmpty) {
          _segments.last.translation = text;
        } else {
          final segEnd = _recordedSampleCount / 16000.0;
          final segStart = (segEnd - 2.0).clamp(0.0, segEnd);
          _segments.add(SimulstSegmentRow(
            translation: text,
            start: segStart,
            end: segEnd,
          ));
        }
      }
    }

    _partialTranscript = _enableTranscribe ? r.partialTranscript.trim() : '';
    _partialTranslation = _enableTranslate ? r.partialTranslation.trim() : '';
    _safeNotify();
    onOutputUpdated?.call();
  }

  Future<void> _checkAndSaveHistory() async {
    if (_segments.isEmpty) return;

    try {
      final id = SimulstHistoryStore.newId();
      final vadSamples = buildVadAudioSamples(
        audioChunks: _sessionAudioChunks,
        segments: _segments.map((s) => (start: s.start, end: s.end)),
      );
      final audioPath = await SimulstHistoryStore.saveVadAudioWav(
        id: id,
        samples: vadSamples,
      );

      final subtitles = <SubtitleSegment>[];
      for (int i = 0; i < _segments.length; i++) {
        final seg = _segments[i];
        subtitles.add(SubtitleSegment(
          index: i + 1,
          start: seg.start,
          end: seg.end > seg.start ? seg.end : seg.start + 1.0,
          originalText: seg.transcript,
          translatedText: seg.translation,
        ));
      }

      final double totalDuration =
          subtitles.isNotEmpty ? subtitles.last.end : 0.0;
      final now = DateTime.now();

      final session = AudioFileHistorySession(
        id: id,
        createdAt: now,
        updatedAt: now,
        fileName: '同声传译_${_formatSessionTime(now)}',
        sourceLang: _transcribeLang,
        targetLang: _translateLang,
        duration: totalDuration,
        audioPath: audioPath,
        subtitles: subtitles,
      );

      await SimulstHistoryStore.save(session);
      debugPrint('Simultaneous translation history saved: $id');
    } catch (e) {
      debugPrint('Failed to save simulst translation history: $e');
    }
  }

  String _formatSessionTime(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dt.year}${two(dt.month)}${two(dt.day)}_${two(dt.hour)}${two(dt.minute)}${two(dt.second)}';
  }

  void clearResults() {
    _segments.clear();
    _partialTranscript = '';
    _partialTranslation = '';
    _safeNotify();
    onOutputUpdated?.call();
  }

  @override
  void dispose() {
    _disposed = true;
    ModelManager.changeNotifier.removeListener(loadModels);
    _recordSub?.cancel();
    _audioStreamSub?.cancel();
    _audioRecorder.dispose();
    _simulst.deinitialize();
    super.dispose();
  }
}
