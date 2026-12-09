import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'package:voice_app/ffi/voice_engine_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/models/subtitle_segment.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/audio_file_history_store.dart';
import 'package:voice_app/services/llama_nmt_service.dart';
import 'package:voice_app/services/native_nmt_service.dart';
import 'package:voice_app/services/nmt_service_common.dart';

/// Controller for [AudioFileTranscriptionScreen] managing model loading,
/// off-thread audio decoding, chunked ASR + streaming MT processing,
/// audio playback synchronization, and history persistence.
class AudioFileTranscriptionController extends ChangeNotifier {
  final AsrService _asr = AsrService();
  NmtBackend? _nmtBackend;
  final AudioPlayer _audioPlayer = AudioPlayer();

  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<PlayerState>? _playerStateSub;

  // Model lists
  List<ModelInfo> _allAsrModels = [];
  List<ModelInfo> _allNmtModels = [];
  List<ModelInfo> _allLlmModels = [];
  bool _loadingModels = true;
  bool _isConfigExpanded = true;

  // Selected models & options
  ModelInfo? _selectedAsrModel;
  ModelInfo? _selectedNmtModel;
  ModelInfo? _selectedLlmModel;
  String _selectedSourceLang = 'Chinese';
  String _selectedTargetLang = 'English';
  String _mtMode = 'llm'; // 'llm' or 'nmt'
  bool _enableTranslation = true;

  // Audio file state
  String? _selectedFilePath;
  String? _selectedFileName;
  int? _fileSampleRate;
  double? _fileDuration;
  Float32List? _audioSamples;

  // Execution & playback state
  bool _isProcessing = false;
  List<SubtitleSegment> _subtitles = [];
  int _currentPlayingIndex = -1;
  PlayerState _playerState = PlayerState.stopped;
  Duration _playbackPosition = Duration.zero;
  Duration _playbackDuration = Duration.zero;

  // Performance / stats
  double? _asrTimeSec;
  double? _asrRtf;
  double? _translationTimeSec;
  double? _translationRtf;
  int _totalTranslationTokens = 0;
  double? _translationTokensPerSec;

  double _asrProgress = 0.0;
  double _translationProgress = 0.0;
  final List<Future<void>> _translationFutures = [];
  Stopwatch? _processingStopwatch;
  String _partialText = '';

  bool _disposed = false;

  AudioFileTranscriptionController() {
    _positionSub = _audioPlayer.onPositionChanged.listen((pos) {
      _playbackPosition = pos;
      _updatePlayingSubtitleIndex();
      _safeNotify();
    });

    _durationSub = _audioPlayer.onDurationChanged.listen((dur) {
      _playbackDuration = dur;
      _safeNotify();
    });

    _playerStateSub = _audioPlayer.onPlayerStateChanged.listen((state) {
      _playerState = state;
      _safeNotify();
    });

    loadModels();
    ModelManager.changeNotifier.addListener(loadModels);
  }

  // ---- Getters -------------------------------------------------------------

  bool get loadingModels => _loadingModels;
  bool get isConfigExpanded => _isConfigExpanded;
  bool get isAsrInitialized => _asr.isInitialized;
  bool get isProcessing => _isProcessing;

  String get selectedSourceLang => _selectedSourceLang;
  String get selectedTargetLang => _selectedTargetLang;
  String get mtMode => _mtMode;
  bool get enableTranslation => _enableTranslation;

  ModelInfo? get selectedAsrModel => _selectedAsrModel;
  ModelInfo? get selectedNmtModel => _selectedNmtModel;
  ModelInfo? get selectedLlmModel => _selectedLlmModel;
  List<ModelInfo> get allLlmModels => _allLlmModels;

  List<ModelInfo> get filteredAsrs => _allAsrModels
      .where((m) => m.languages.contains(_selectedSourceLang))
      .toList();

  List<ModelInfo> get filteredNmts {
    final targetPair = '$_selectedSourceLang-$_selectedTargetLang';
    return _allNmtModels
        .where(
            (m) => m.path.contains(targetPair) || m.name.contains(targetPair))
        .toList();
  }

  String? get selectedFilePath => _selectedFilePath;
  String? get selectedFileName => _selectedFileName;
  int? get fileSampleRate => _fileSampleRate;
  double? get fileDuration => _fileDuration;
  Float32List? get audioSamples => _audioSamples;

  List<SubtitleSegment> get subtitles => _subtitles;
  int get currentPlayingIndex => _currentPlayingIndex;
  PlayerState get playerState => _playerState;
  Duration get playbackPosition => _playbackPosition;
  Duration get playbackDuration => _playbackDuration;

  double? get asrTimeSec => _asrTimeSec;
  double? get asrRtf => _asrRtf;
  double? get translationTimeSec => _translationTimeSec;
  double? get translationRtf => _translationRtf;
  int get totalTranslationTokens => _totalTranslationTokens;
  double? get translationTokensPerSec => _translationTokensPerSec;
  double get asrProgress => _asrProgress;
  double get translationProgress => _translationProgress;
  String get partialText => _partialText;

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

    if (_disposed) return;
    _allAsrModels = asrs;
    _allNmtModels = nmts;
    _allLlmModels = llms;
    _loadingModels = false;
    _updateSelectedModels();
    _safeNotify();
  }

  void _updateSelectedModels() {
    final targetLangAsrs = filteredAsrs;
    if (targetLangAsrs.isNotEmpty) {
      if (_selectedAsrModel == null ||
          !targetLangAsrs.contains(_selectedAsrModel)) {
        _selectedAsrModel = targetLangAsrs.first;
      }
    } else if (_allAsrModels.isNotEmpty) {
      _selectedAsrModel = _allAsrModels.first;
    } else {
      _selectedAsrModel = null;
    }

    final pairNmts = filteredNmts;
    if (pairNmts.isNotEmpty) {
      _selectedNmtModel = pairNmts.first;
    } else if (_allNmtModels.isNotEmpty) {
      _selectedNmtModel = _allNmtModels.first;
    } else {
      _selectedNmtModel = null;
    }

    if (_allLlmModels.isNotEmpty) {
      _selectedLlmModel = _allLlmModels.first;
    } else {
      _selectedLlmModel = null;
    }
  }

  void setConfigExpanded(bool expanded) {
    _isConfigExpanded = expanded;
    _safeNotify();
  }

  void setProcessing(bool processing) {
    _isProcessing = processing;
    _safeNotify();
  }

  void setSourceLanguage(String val) {
    _selectedSourceLang = val;
    _updateSelectedModels();
    _asr.deinitialize();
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
    if (_mtMode == 'llm') {
      _applyLlmLanguages();
    } else {
      _deinitializeMt();
    }
    _safeNotify();
  }

  void setAsrModel(ModelInfo? model) {
    _selectedAsrModel = model;
    _deinitializeAll();
    _safeNotify();
  }

  void setEnableTranslation(bool enabled) {
    _enableTranslation = enabled;
    _safeNotify();
  }

  void setMtMode(String mode) {
    _mtMode = mode;
    _deinitializeAll();
    _safeNotify();
  }

  void setNmtModel(ModelInfo? model) {
    _selectedNmtModel = model;
    _deinitializeMt();
    _safeNotify();
  }

  void setLlmModel(ModelInfo? model) {
    _selectedLlmModel = model;
    _deinitializeMt();
    _safeNotify();
  }

  void resetMetrics() {
    _asrProgress = 0.0;
    _translationProgress = 0.0;
    _asrTimeSec = null;
    _asrRtf = null;
    _translationTimeSec = null;
    _translationRtf = null;
    _totalTranslationTokens = 0;
    _translationTokensPerSec = null;
    _processingStopwatch = null;
    _partialText = '';
    _safeNotify();
  }

  // ---- Engine lifecycle ----------------------------------------------------

  void _applyLlmLanguages() {
    final backend = _nmtBackend;
    if (backend is LlamaNmtService && backend.isLoaded) {
      backend.setLanguages(_selectedSourceLang, _selectedTargetLang);
    }
  }

  Future<void> _deinitializeAll() async {
    _asr.deinitialize();
    await _nmtBackend?.release();
    _nmtBackend = null;
    _selectedFilePath = null;
    _selectedFileName = null;
    _audioSamples = null;
    _subtitles = [];
    _safeNotify();
  }

  Future<void> _deinitializeMt() async {
    await _nmtBackend?.release();
    _nmtBackend = null;
    _selectedFilePath = null;
    _selectedFileName = null;
    _audioSamples = null;
    _subtitles = [];
    _safeNotify();
  }

  Future<({bool ok, String message, bool isError})> initializeModels() async {
    if (_selectedAsrModel == null) {
      return (ok: false, message: 'Please select an ASR model.', isError: false);
    }

    if (_enableTranslation) {
      if (_mtMode == 'nmt' && _selectedNmtModel == null) {
        return (
          ok: false,
          message: 'Please select an Opus NMT model.',
          isError: false
        );
      }
      if (_mtMode == 'llm' && _selectedLlmModel == null) {
        return (
          ok: false,
          message: 'Please select an LLM model.',
          isError: false
        );
      }
    }

    _isProcessing = true;
    _safeNotify();

    try {
      if (!_asr.isInitialized) {
        await _asr.initialize(_selectedAsrModel!);
      } else {
        await _asr.reset();
      }

      if (_enableTranslation) {
        if (_mtMode == 'llm') {
          final llmBackend = _nmtBackend is LlamaNmtService
              ? _nmtBackend as LlamaNmtService
              : null;
          final needReload = llmBackend == null ||
              llmBackend.currentModel?.path != _selectedLlmModel!.path;
          if (needReload) {
            await _nmtBackend?.release();
            _nmtBackend = LlamaNmtService();
            await _nmtBackend!.loadModel(
              _selectedLlmModel!,
              sourceLang: _selectedSourceLang,
              targetLang: _selectedTargetLang,
            );
          } else {
            await llmBackend.setLanguages(
                _selectedSourceLang, _selectedTargetLang);
          }
        } else {
          final nativeBackend = _nmtBackend is NativeNmtService
              ? _nmtBackend as NativeNmtService
              : null;
          final needReload = nativeBackend == null ||
              nativeBackend.currentModel?.path != _selectedNmtModel!.path;
          if (needReload) {
            await _nmtBackend?.release();
            _nmtBackend = NativeNmtService();
            await _nmtBackend!.loadModel(_selectedNmtModel!);
          }
        }
      }

      if (_disposed) {
        await _deinitializeAll();
        return (ok: false, message: '', isError: false);
      }

      _isProcessing = false;
      _isConfigExpanded = false;
      _safeNotify();
      return (
        ok: true,
        message: 'Models loaded successfully! You can now pick a media file.',
        isError: false,
      );
    } catch (e) {
      _isProcessing = false;
      _safeNotify();
      return (
        ok: false,
        message: 'Failed to load models: $e',
        isError: true,
      );
    }
  }

  Future<String> releaseModels() async {
    _isProcessing = true;
    _safeNotify();
    await _deinitializeAll();
    _isProcessing = false;
    _safeNotify();
    return 'Models released.';
  }

  // ---- Media picking & decoding --------------------------------------------

  Future<({bool picked, bool ok, String message})> pickAudioFile() async {
    try {
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['wav', 'mp3', 'm4a', 'aac', 'mp4', 'mov', 'm4v'],
      );

      if (result == null || result.files.single.path == null) {
        return (picked: false, ok: false, message: '');
      }

      final originalPath = result.files.single.path!;
      String path = originalPath;

      if (Platform.isIOS) {
        final tempDir = await getTemporaryDirectory();
        final ext = result.files.single.extension ?? 'wav';
        final safePath =
            '${tempDir.path}/temp_transcribe_${DateTime.now().millisecondsSinceEpoch}.$ext';

        if (_selectedFilePath != null &&
            _selectedFilePath!.contains('temp_transcribe_')) {
          try {
            final oldFile = File(_selectedFilePath!);
            if (await oldFile.exists()) {
              await oldFile.delete();
            }
          } catch (e) {
            debugPrint('Failed to delete old temp file: $e');
          }
        }

        await File(originalPath).copy(safePath);
        path = safePath;
      }

      if (_disposed) return (picked: false, ok: false, message: '');
      _isProcessing = true;
      _safeNotify();

      final decodedSamples = await VoiceEngineBridge.decodeAudioFileAsync(path);

      if (decodedSamples == null || decodedSamples.isEmpty) {
        throw Exception('Could not read/decode audio file or file is empty.');
      }

      if (_disposed) return (picked: false, ok: false, message: '');
      _selectedFilePath = path;
      _selectedFileName = result.files.single.name;
      _fileSampleRate = 16000;
      _fileDuration = decodedSamples.length / 16000.0;
      _audioSamples = decodedSamples;
      _isProcessing = false;
      _subtitles = [];
      _asrProgress = 0.0;
      _translationProgress = 0.0;
      _asrTimeSec = null;
      _asrRtf = null;
      _translationTimeSec = null;
      _translationRtf = null;
      _totalTranslationTokens = 0;
      _translationTokensPerSec = null;
      _safeNotify();

      return (
        picked: true,
        ok: true,
        message:
            'Loaded & decoded media file: $_selectedFileName (${_fileDuration!.toStringAsFixed(1)}s, 16kHz mono)',
      );
    } catch (e) {
      _isProcessing = false;
      _safeNotify();
      return (
        picked: true,
        ok: false,
        message: 'Error loading audio file: $e',
      );
    }
  }

  // ---- Transcription & translation -----------------------------------------

  Future<({bool ok, String message, bool isError})> startProcessing() async {
    if (_audioSamples == null || _selectedFilePath == null) {
      return (
        ok: false,
        message: 'Please select an audio file first.',
        isError: false
      );
    }
    if (_selectedAsrModel == null) {
      return (ok: false, message: 'Please select an ASR model.', isError: false);
    }
    if (_enableTranslation) {
      if (_mtMode == 'nmt' && _selectedNmtModel == null) {
        return (
          ok: false,
          message: 'Please select an Opus NMT model.',
          isError: false
        );
      }
      if (_mtMode == 'llm' && _selectedLlmModel == null) {
        return (
          ok: false,
          message: 'Please select an LLM model.',
          isError: false
        );
      }
    }

    _isProcessing = true;
    _asrProgress = 0.0;
    _translationProgress = 0.0;
    _totalTranslationTokens = 0;
    _translationFutures.clear();
    _subtitles = [];
    _asrTimeSec = null;
    _asrRtf = null;
    _translationTimeSec = null;
    _translationRtf = null;
    _translationTokensPerSec = null;
    _safeNotify();

    _processingStopwatch = Stopwatch()..start();

    try {
      await _asr.reset();

      final samples = _audioSamples!;
      final totalSamples = samples.length;

      const chunkSize = 1600;
      final chunkCount = (totalSamples / chunkSize).ceil();
      int currentIdx = 0;
      int lastProgressPercent = -1;

      for (int i = 0; i < totalSamples; i += chunkSize) {
        if (_disposed || !_isProcessing) break;

        final end =
            (i + chunkSize < totalSamples) ? i + chunkSize : totalSamples;
        final chunk = samples.sublist(i, end);

        final pollResult = await _asr.acceptAndPoll(chunk);
        if (_disposed) break;

        await _handlePollResult(pollResult);
        if (_disposed) break;

        if (pollResult.partial != _partialText) {
          _partialText = pollResult.partial;
          _safeNotify();
        }

        currentIdx++;

        final progress = currentIdx / chunkCount;
        final progressPercent = (progress * 100).round();
        if (progressPercent != lastProgressPercent) {
          lastProgressPercent = progressPercent;
          _asrProgress = progress;
          _safeNotify();
        }

        if (currentIdx % 5 == 0) {
          await Future.delayed(const Duration(milliseconds: 1));
        }
      }

      if (!_disposed && _isProcessing) {
        final lastPoll = await _asr.flushAndPoll();
        if (!_disposed) {
          await _handlePollResult(lastPoll);
        }
      }

      if (_disposed) return (ok: false, message: '', isError: false);

      final double asrElapsed =
          _processingStopwatch!.elapsedMilliseconds / 1000.0;
      _asrProgress = 1.0;
      _asrTimeSec = asrElapsed;
      _partialText = '';
      if (_fileDuration != null && _fileDuration! > 0) {
        _asrRtf = _asrTimeSec! / _fileDuration!;
      }
      _safeNotify();

      if (_enableTranslation && _translationFutures.isNotEmpty) {
        await Future.wait(_translationFutures);
      }

      _processingStopwatch!.stop();
      if (_disposed) return (ok: false, message: '', isError: false);

      final double totalElapsed =
          _processingStopwatch!.elapsedMilliseconds / 1000.0;
      _isProcessing = false;
      _translationProgress = 1.0;
      _translationTimeSec = totalElapsed;
      if (_fileDuration != null && _fileDuration! > 0) {
        _translationRtf = _translationTimeSec! / _fileDuration!;
      }
      if (_totalTranslationTokens > 0 && _translationTimeSec! > 0) {
        _translationTokensPerSec =
            _totalTranslationTokens / _translationTimeSec!;
      }
      _safeNotify();

      if (_subtitles.isNotEmpty && _selectedFilePath != null) {
        try {
          final id = AudioFileHistoryStore.newId();
          final copiedAudioPath =
              await AudioFileHistoryStore.saveAudioFile(id, _selectedFilePath!);

          final session = AudioFileHistorySession(
            id: id,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
            fileName: _selectedFileName ?? 'Unnamed Audio',
            sourceLang: _selectedSourceLang,
            targetLang: _selectedTargetLang,
            duration: _fileDuration ?? 0.0,
            audioPath: copiedAudioPath,
            subtitles: List.from(_subtitles),
          );
          await AudioFileHistoryStore.save(session);
        } catch (e) {
          debugPrint('Failed to save audio file transcription history: $e');
        }
      }

      return (
        ok: true,
        message: 'Transcription & Translation complete!',
        isError: false,
      );
    } catch (e) {
      _processingStopwatch?.stop();
      _isProcessing = false;
      _safeNotify();
      return (
        ok: false,
        message: 'Error during processing: $e',
        isError: true,
      );
    }
  }

  Future<void> _handlePollResult(VoiceEnginePollResult r) async {
    if (_disposed || r.segments.isEmpty) return;

    for (final seg in r.segments) {
      var text = AsrService.stripLeadingPuncs(seg.text);
      text = AsrService.formatTextWithCasing(
          text, _selectedAsrModel?.casing ?? 'mixed');
      if (text.isEmpty) continue;

      final subSeg = SubtitleSegment(
        index: _subtitles.length + 1,
        start: seg.start,
        end: seg.end,
        originalText: text,
      );
      _subtitles.add(subSeg);
      _safeNotify();

      if (_enableTranslation && _nmtBackend != null) {
        final subIndex = _subtitles.length - 1;
        _translationFutures.add(_translateSegment(subIndex, text));
      }
    }
  }

  void _updateTranslationProgressStats() {
    double translatedDuration = 0.0;
    for (final seg in _subtitles) {
      if (seg.translatedText.isNotEmpty) {
        translatedDuration += (seg.end - seg.start);
      }
    }
    if (_fileDuration != null && _fileDuration! > 0) {
      _translationProgress =
          (translatedDuration / _fileDuration!).clamp(0.0, 1.0);
    }
    if (_processingStopwatch != null) {
      final double elapsed = _processingStopwatch!.elapsedMilliseconds / 1000.0;
      if (elapsed > 0) {
        _translationTokensPerSec = _totalTranslationTokens / elapsed;
      }
    }
  }

  Future<void> _translateSegment(int index, String text) async {
    try {
      final translationStream = _nmtBackend!.translateStream(text);
      String lastResult = '';
      int lastUpdateMs = 0;

      await for (final partial in translationStream) {
        lastResult = partial;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - lastUpdateMs > 100) {
          lastUpdateMs = now;
          if (!_disposed && index < _subtitles.length) {
            _subtitles[index].translatedText = lastResult.trim();
            _safeNotify();
          }
        }
      }
      if (_disposed) return;

      final timing = _nmtBackend!.lastStreamTiming;
      if (timing != null) {
        _totalTranslationTokens += timing.decoderTokens;
      }

      if (index < _subtitles.length) {
        _subtitles[index].translatedText = lastResult.trim();
      }
      _updateTranslationProgressStats();
      _safeNotify();
    } catch (e) {
      debugPrint('Translation error for segment $index: $e');
      if (!_disposed && index < _subtitles.length) {
        _subtitles[index].translatedText = '[Translation Error: $e]';
        _updateTranslationProgressStats();
        _safeNotify();
      }
    }
  }

  void stopProcessing() {
    _processingStopwatch?.stop();
    _isProcessing = false;
    _partialText = '';
    _safeNotify();
  }

  // ---- Playback & formatting -----------------------------------------------

  void _updatePlayingSubtitleIndex() {
    final sec = _playbackPosition.inMilliseconds / 1000.0;
    int foundIdx = -1;
    for (int i = 0; i < _subtitles.length; i++) {
      if (sec >= _subtitles[i].start && sec <= _subtitles[i].end) {
        foundIdx = i;
        break;
      }
    }
    if (foundIdx != _currentPlayingIndex) {
      _currentPlayingIndex = foundIdx;
    }
  }

  Future<void> togglePlayback() async {
    if (_selectedFilePath == null) return;
    if (_playerState == PlayerState.playing) {
      await _audioPlayer.pause();
    } else {
      await _audioPlayer.play(DeviceFileSource(_selectedFilePath!));
    }
  }

  Future<void> seekToMs(int ms) =>
      _audioPlayer.seek(Duration(milliseconds: ms));

  Future<void> seekToSegment(SubtitleSegment seg) async {
    if (_selectedFilePath == null) return;
    final ms = (seg.start * 1000).round();
    await _audioPlayer.seek(Duration(milliseconds: ms));
    if (_playerState != PlayerState.playing) {
      await _audioPlayer.play(DeviceFileSource(_selectedFilePath!));
    }
  }

  void stopPlayback() {
    _audioPlayer.stop();
  }

  String generateSrt() {
    final buffer = StringBuffer();
    for (final seg in _subtitles) {
      buffer.write(seg.toSrtString());
    }
    return buffer.toString();
  }

  String generatePlainText() {
    final buffer = StringBuffer();
    for (final seg in _subtitles) {
      buffer.writeln(
          '[${seg.formatTime(seg.start)} --> ${seg.formatTime(seg.end)}]');
      buffer.writeln(seg.originalText);
      if (seg.translatedText.isNotEmpty) {
        buffer.writeln(seg.translatedText);
      }
      buffer.writeln();
    }
    return buffer.toString();
  }

  @override
  void dispose() {
    _disposed = true;
    ModelManager.changeNotifier.removeListener(loadModels);
    _positionSub?.cancel();
    _durationSub?.cancel();
    _playerStateSub?.cancel();
    _audioPlayer.stop();
    _asr.deinitialize();
    _nmtBackend?.release();
    _nmtBackend = null;
    _audioPlayer.dispose();

    if (_selectedFilePath != null &&
        _selectedFilePath!.contains('temp_transcribe_')) {
      try {
        final file = File(_selectedFilePath!);
        if (file.existsSync()) {
          file.deleteSync();
        }
      } catch (e) {
        debugPrint('Failed to delete temp file on dispose: $e');
      }
    }
    super.dispose();
  }
}
