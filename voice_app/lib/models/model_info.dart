import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:voice_app/models/model_manager.dart';

class _ModelCacheEntry<T> {
  final int signature;
  final T value;
  const _ModelCacheEntry(this.signature, this.value);
}

class ModelInfo {
  final String name;
  final String language;
  final String path; // Root folder path of the model
  final String type; // 'asr', 'tts', 'nmt', 'llm', or 'simulst'

  // Lightweight cross-instance caches so fresh ModelInfo objects returned by
  // ModelManager.getModels() do not re-scan large ONNX binaries or walk
  // directories on every widget rebuild.
  static final Map<String, _ModelCacheEntry<List<String>>>
      _staticLanguagesCache = {};
  static final Map<String, _ModelCacheEntry<String>> _staticCasingCache = {};
  static final Map<String, _ModelCacheEntry<bool>> _staticStreamingAsrCache =
      {};
  static final Map<String, _ModelCacheEntry<String>>
      _staticTtsEngineTypeCache = {};
  static final Map<String, _ModelCacheEntry<bool>> _staticIsValidCache = {};

  static void invalidateCache([String? modelPath]) {
    if (modelPath == null) {
      _staticLanguagesCache.clear();
      _staticCasingCache.clear();
      _staticStreamingAsrCache.clear();
      _staticTtsEngineTypeCache.clear();
      _staticIsValidCache.clear();
      return;
    }
    _staticLanguagesCache.removeWhere((k, _) => k.startsWith('$modelPath|'));
    _staticCasingCache.removeWhere((k, _) => k.startsWith('$modelPath|'));
    _staticStreamingAsrCache.removeWhere((k, _) => k.startsWith('$modelPath|'));
    _staticTtsEngineTypeCache
        .removeWhere((k, _) => k.startsWith('$modelPath|'));
    _staticIsValidCache.removeWhere((k, _) => k.startsWith('$modelPath|'));
  }

  List<String>? _languagesCache;
  String? _casingCache;
  bool? _isStreamingCache;
  String? _ttsEngineTypeCache;
  bool? _isValidCache;

  ModelInfo({
    required this.name,
    required this.language,
    required this.path,
    required this.type,
  });

  int _computePathSignature() {
    final rootStat = FileStat.statSync(path);
    final metaPath = p.join(path, 'metadata.json');
    final metaStat = FileStat.statSync(metaPath);
    return Object.hash(
      rootStat.type,
      rootStat.size,
      rootStat.modified.millisecondsSinceEpoch,
      metaStat.type,
      metaStat.size,
      metaStat.modified.millisecondsSinceEpoch,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ModelInfo &&
        other.name == name &&
        other.language == language &&
        other.path == path &&
        other.type == type;
  }

  @override
  int get hashCode => Object.hash(name, language, path, type);

  List<String> get languages {
    if (_languagesCache != null) {
      return List<String>.unmodifiable(_languagesCache!);
    }

    final cacheKey = '$path|$type|$language';
    final sig = _computePathSignature();
    final cached = _staticLanguagesCache[cacheKey];
    if (cached != null && cached.signature == sig) {
      _languagesCache = cached.value;
      return List<String>.unmodifiable(cached.value);
    }

    List<String> result;
    final metaFile = File(p.join(path, 'metadata.json'));
    if (metaFile.existsSync()) {
      try {
        final jsonStr = metaFile.readAsStringSync();
        final data = jsonDecode(jsonStr);
        if (data['languages'] != null) {
          result = List<String>.from(data['languages']);
          _languagesCache = result;
          _staticLanguagesCache[cacheKey] = _ModelCacheEntry(sig, result);
          return List<String>.unmodifiable(result);
        }
      } catch (e) {
        print('Error reading metadata.json: $e');
      }
    }
    if (isQwen3Asr) {
      result = const [
        'Chinese',
        'English',
        'Cantonese',
        'Japanese',
        'Korean',
        'Spanish',
        'French',
        'German',
        'Russian'
      ];
    } else {
      result = [language];
    }
    _languagesCache = result;
    _staticLanguagesCache[cacheKey] = _ModelCacheEntry(sig, result);
    return List<String>.unmodifiable(result);
  }

  String get casing {
    // LLM models don't have a tokenizer casing concept.
    if (type == 'llm') return 'mixed';
    if (_casingCache != null) return _casingCache!;

    final cacheKey = '$path|$type';
    final sig = _computePathSignature();
    final cached = _staticCasingCache[cacheKey];
    if (cached != null && cached.signature == sig) {
      _casingCache = cached.value;
      return cached.value;
    }

    final metaFile = File(p.join(path, 'metadata.json'));
    if (metaFile.existsSync()) {
      try {
        final jsonStr = metaFile.readAsStringSync();
        final data = jsonDecode(jsonStr);
        if (data['casing'] is String && (data['casing'] as String).isNotEmpty) {
          final stored = data['casing'] as String;
          _casingCache = stored;
          _staticCasingCache[cacheKey] = _ModelCacheEntry(sig, stored);
          return stored;
        }
      } catch (e) {
        print('Error reading metadata.json for casing: $e');
      }
    }

    final tokFile = tokensPath != null ? File(tokensPath!) : null;
    final detected = (tokFile != null && tokFile.existsSync())
        ? detectTokensCasing(tokFile)
        : 'mixed';

    // Persist detected casing silently (never trigger notifyChange inside a getter).
    _updateMetadataKeySilently('casing', detected);
    _casingCache = detected;
    _staticCasingCache[cacheKey] =
        _ModelCacheEntry(_computePathSignature(), detected);
    return detected;
  }

  void _updateMetadataKeySilently(String key, dynamic value) {
    final metaFile = File(p.join(path, 'metadata.json'));
    try {
      Map<String, dynamic> data = {};
      if (metaFile.existsSync()) {
        final jsonStr = metaFile.readAsStringSync();
        final decoded = jsonDecode(jsonStr);
        if (decoded is Map) {
          data = Map<String, dynamic>.from(decoded);
        }
      }
      if (data[key] == value) return;
      data[key] = value;
      metaFile.writeAsStringSync(jsonEncode(data));
    } catch (e) {
      print('Error updating metadata.json for $key: $e');
    }
  }

  /// Detects casing (`'upper'`, `'lower'`, or `'mixed'`) from a `tokens.txt` file.
  static String detectTokensCasing(File tokensFile) {
    if (!tokensFile.existsSync()) return 'mixed';
    try {
      final lines = tokensFile.readAsLinesSync();
      bool hasUpper = false;
      bool hasLower = false;

      for (var line in lines) {
        if (line.trim().isEmpty) continue;
        final parts = line.trim().split(RegExp(r'\s+'));
        if (parts.isEmpty) continue;
        final token = parts[0];

        // Skip special tokens enclosed in <...> or [...]
        if ((token.startsWith('<') && token.endsWith('>')) ||
            (token.startsWith('[') && token.endsWith(']'))) {
          continue;
        }

        for (int i = 0; i < token.length; i++) {
          final charCode = token.codeUnitAt(i);
          if (charCode >= 65 && charCode <= 90) {
            // A-Z
            hasUpper = true;
          } else if (charCode >= 97 && charCode <= 122) {
            // a-z
            hasLower = true;
          }
        }
        if (hasUpper && hasLower) {
          return 'mixed';
        }
      }

      if (hasUpper && !hasLower) {
        return 'upper';
      } else if (hasLower && !hasUpper) {
        return 'lower';
      }
    } catch (e) {
      print('Error detecting token casing: $e');
    }
    return 'mixed';
  }

  Future<void> updateLanguages(List<String> langs) async {
    final metaFile = File(p.join(path, 'metadata.json'));
    try {
      Map<String, dynamic> data = {};
      if (await metaFile.exists()) {
        try {
          final decoded = jsonDecode(await metaFile.readAsString());
          if (decoded is Map) {
            data = Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      }
      data['languages'] = List<String>.from(langs);
      await metaFile.writeAsString(jsonEncode(data));
      _languagesCache = List<String>.from(langs);
      invalidateCache(path);
      ModelManager.notifyChange();
    } catch (e) {
      print('Error writing metadata.json: $e');
    }
  }

  /// Returns a map indicating whether each punctuation should be normalized to full-width (true) or half-width (false).
  Map<String, bool> getPunctuationWidths() {
    final Map<String, bool> results = {
      'comma': true, // default to full-width
      'period': true,
      'question': true,
      'exclamation': true,
    };

    final tokPath = tokensPath;
    if (tokPath == null) return results;

    final file = File(tokPath);
    if (!file.existsSync()) return results;

    try {
      final lines = file.readAsLinesSync();
      final Set<String> tokensSet = {};
      for (var line in lines) {
        final trimmed = line.trim();
        if (trimmed.isEmpty) continue;
        final parts = trimmed.split(RegExp(r'\s+'));
        if (parts.isNotEmpty) {
          tokensSet.add(parts[0]);
        }
      }

      if (tokensSet.contains('，')) {
        results['comma'] = true;
      } else if (tokensSet.contains(',')) {
        results['comma'] = false;
      }

      if (tokensSet.contains('。')) {
        results['period'] = true;
      } else if (tokensSet.contains('.')) {
        results['period'] = false;
      }

      if (tokensSet.contains('？')) {
        results['question'] = true;
      } else if (tokensSet.contains('?')) {
        results['question'] = false;
      }

      if (tokensSet.contains('！')) {
        results['exclamation'] = true;
      } else if (tokensSet.contains('!')) {
        results['exclamation'] = false;
      }
    } catch (e) {
      print('Error parsing tokens.txt for punctuation widths: $e');
    }

    return results;
  }

  String normalizeText(String text) {
    final widths = getPunctuationWidths();
    var result = text;

    // 1. Quotes and hyphens replaced by space
    final replaceWithSpace = ["'", '"', '“', '”', '‘', '’', '-', '—', '–'];
    for (var char in replaceWithSpace) {
      result = result.replaceAll(char, ' ');
    }

    // 2. Colon becomes comma
    final commaChar = widths['comma'] == true ? '，' : ',';
    result = result.replaceAll(':', commaChar);
    result = result.replaceAll('：', commaChar);

    // 3. Commas, periods, question marks, exclamation marks
    if (widths['comma'] == true) {
      result = result.replaceAll(',', '，');
    } else {
      result = result.replaceAll('，', ', ');
    }

    if (widths['period'] == true) {
      result = result.replaceAll('.', '。');
    } else {
      result = result.replaceAll('。', '. ');
    }

    if (widths['question'] == true) {
      result = result.replaceAll('?', '？');
    } else {
      result = result.replaceAll('？', '? ');
    }

    if (widths['exclamation'] == true) {
      result = result.replaceAll('!', '！');
    } else {
      result = result.replaceAll('！', '! ');
    }

    // 4. Collapse consecutive spaces to a single space
    result = result.replaceAll(RegExp(r' +'), ' ');

    return result.trim();
  }

  // ASR specific resolved paths
  String? get asrEncoderPath =>
      _findFile('encoder.onnx') ?? _findFile('encoder.int8.onnx');
  String? get asrDecoderPath =>
      _findFile('decoder.onnx') ?? _findFile('decoder.int8.onnx');
  String? get asrJoinerPath =>
      _findFile('joiner.onnx') ?? _findFile('joiner.int8.onnx');
  String? get tokensPath => _findFile('tokens.txt');
  String? get convFrontendPath =>
      _findFile('conv_frontend.onnx') ?? _findFile('conv_frontend.int8.onnx');

  String? get qwen3AsrGgufPath {
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (name.endsWith('.gguf') &&
            name.contains('qwen3-asr') &&
            name.contains('q8_0') &&
            !name.startsWith('mmproj-')) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  String? get qwen3AsrMmprojPath {
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is! File) continue;
        final name = p.basename(entity.path).toLowerCase();
        if (name.endsWith('.gguf') &&
            name.startsWith('mmproj-') &&
            name.contains('qwen3-asr') &&
            name.contains('q8_0')) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  bool get isQwen3AsrGguf =>
      qwen3AsrGgufPath != null && qwen3AsrMmprojPath != null;

  String? get tokenizerDirPath {
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (var entity in dir.listSync(recursive: true)) {
        if (entity is Directory && p.basename(entity.path) == 'tokenizer') {
          return entity.path;
        }
      }
    } catch (_) {}
    if (File(p.join(path, 'vocab.json')).existsSync() &&
        File(p.join(path, 'merges.txt')).existsSync()) {
      return path;
    }
    return null;
  }

  bool get isQwen3Asr => isQwen3AsrGguf;

  bool get isStreamingASR {
    if (type != 'asr') return false;
    if (_isStreamingCache != null) return _isStreamingCache!;

    final cacheKey = '$path|asr';
    final sig = _computePathSignature();
    final cached = _staticStreamingAsrCache[cacheKey];
    if (cached != null && cached.signature == sig) {
      _isStreamingCache = cached.value;
      return cached.value;
    }

    if (isQwen3Asr) {
      _isStreamingCache = true;
      _staticStreamingAsrCache[cacheKey] = _ModelCacheEntry(sig, true);
      return true;
    }

    final encPath = asrEncoderPath;
    if (encPath == null) {
      _isStreamingCache = false;
      _staticStreamingAsrCache[cacheKey] = _ModelCacheEntry(sig, false);
      return false;
    }

    final file = File(encPath);
    if (!file.existsSync()) {
      _isStreamingCache = false;
      _staticStreamingAsrCache[cacheKey] = _ModelCacheEntry(sig, false);
      return false;
    }

    const pattern = [101, 110, 99, 111, 100, 101, 114, 95, 100, 105, 109, 115];
    const overlap = 11; // pattern.length - 1
    const chunkSize = 1024 * 1024; // 1MB chunk
    bool found = false;

    try {
      final raf = file.openSync();
      try {
        final buffer = Uint8List(overlap + chunkSize);
        int carry = 0;
        while (true) {
          final bytesRead = raf.readIntoSync(buffer, carry, carry + chunkSize);
          if (bytesRead <= 0) break;

          final totalLen = carry + bytesRead;
          if (_searchBytes(buffer, totalLen, pattern)) {
            found = true;
            break;
          }

          if (totalLen >= overlap) {
            buffer.setRange(0, overlap, buffer, totalLen - overlap);
            carry = overlap;
          } else {
            carry = totalLen;
          }
        }
      } finally {
        raf.closeSync();
      }
    } catch (e) {
      print('Error checking streaming ASR: $e');
    }

    _isStreamingCache = found;
    _staticStreamingAsrCache[cacheKey] = _ModelCacheEntry(sig, found);
    return found;
  }

  bool get isStreaming {
    if (type == 'asr') {
      return isStreamingASR;
    } else if (type == 'tts') {
      if (_isStreamingCache != null) return _isStreamingCache!;
      final cacheKey = '$path|tts_streaming';
      final sig = _computePathSignature();
      final cached = _staticStreamingAsrCache[cacheKey];
      if (cached != null && cached.signature == sig) {
        _isStreamingCache = cached.value;
        return cached.value;
      }
      final result = ttsEncoderPath != null && ttsDecoderPath != null;
      _isStreamingCache = result;
      _staticStreamingAsrCache[cacheKey] = _ModelCacheEntry(sig, result);
      return result;
    }
    return false;
  }

  static bool _searchBytes(Uint8List buffer, int length, List<int> pattern) {
    if (length < pattern.length) return false;
    for (int i = 0; i <= length - pattern.length; i++) {
      bool found = true;
      for (int j = 0; j < pattern.length; j++) {
        if (buffer[i + j] != pattern[j]) {
          found = false;
          break;
        }
      }
      if (found) return true;
    }
    return false;
  }

  // NMT specific resolved paths
  String? get nmtEncoderPath => _findFile('encoder.onnx');
  String? get nmtDecoderPath => _findFile('decoder.onnx');
  String? get nmtDecoderInitPath => _findFile('decoder_init.onnx');
  String? get nmtVocabPath => _findFile('vocab.json');

  // LLM / simulst specific resolved paths
  String? get llmModelPath => _findFileEndingWith('.gguf');

  String? get simulstGgufPath {
    final metaFile = File(p.join(path, 'speechllm_meta.json'));
    if (metaFile.existsSync()) {
      try {
        final data = jsonDecode(metaFile.readAsStringSync());
        final gguf = data['gguf_file']?.toString();
        if (gguf != null && gguf.isNotEmpty) {
          final resolved = p.join(path, gguf);
          if (File(resolved).existsSync()) return resolved;
        }
      } catch (_) {}
    }
    return llmModelPath;
  }

  bool get _hasSimulstSpecialTokenPatch {
    if (_findFile('special_token_input_patch.npz') != null ||
        _findFile('special_token_input_patch.int8.npz') != null ||
        _findFile('special_token_input_patch.bin') != null ||
        _findFile('special_token_embeddings.npz') != null) {
      return true;
    }
    final metaFile = File(p.join(path, 'speechllm_meta.json'));
    if (metaFile.existsSync()) {
      try {
        final data = jsonDecode(metaFile.readAsStringSync());
        for (final key in [
          'special_token_input_patch_file',
          'special_token_embeddings_file',
        ]) {
          final name = data[key]?.toString();
          if (name != null && name.isNotEmpty) {
            if (File(p.join(path, name)).existsSync()) return true;
          }
        }
      } catch (_) {}
    }
    return false;
  }

  // TTS specific resolved paths
  String? get ttsEncoderPath => _findFile('encoder.onnx');
  String? get ttsDecoderPath => _findFile('decoder.onnx');
  String? get lexiconPath => _findFile('lexicon.txt');

  String get ruleFsts {
    final dir = Directory(path);
    if (!dir.existsSync()) return '';
    final fsts = <String>[];
    try {
      for (var entity in dir.listSync(recursive: true)) {
        if (entity is File && entity.path.toLowerCase().endsWith('.fst')) {
          fsts.add(entity.path);
        }
      }
    } catch (_) {}
    return fsts.join(',');
  }

  String get ttsEngineType {
    if (_ttsEngineTypeCache != null) return _ttsEngineTypeCache!;

    final cacheKey = '$path|tts_engine';
    final sig = _computePathSignature();
    final cached = _staticTtsEngineTypeCache[cacheKey];
    if (cached != null && cached.signature == sig) {
      _ttsEngineTypeCache = cached.value;
      return cached.value;
    }

    String? readMetaJsonModelType() {
      final metaFile = File(p.join(path, 'metadata.json'));
      if (metaFile.existsSync()) {
        try {
          final data = jsonDecode(metaFile.readAsStringSync());
          if (data['model_type'] != null) {
            return data['model_type'] as String;
          }
        } catch (_) {}
      }
      return null;
    }

    String resolved;
    if (ttsEncoderPath != null && ttsDecoderPath != null) {
      final mt = readMetaJsonModelType();
      if (mt == 'vits') {
        resolved = 'vits_online';
      } else if (mt == 'matcha') {
        resolved = 'matcha';
      } else {
        _updateMetadataKeySilently('model_type', 'vits');
        resolved = 'vits_online';
      }
    } else {
      final mt = readMetaJsonModelType();
      if (mt != null) {
        resolved = mt;
      } else {
        String detected = 'vits';
        final modelFile = ttsEncoderPath != null
            ? File(ttsEncoderPath!)
            : (ttsModelPath != null ? File(ttsModelPath!) : null);
        if (modelFile != null && modelFile.existsSync()) {
          try {
            final raf = modelFile.openSync();
            try {
              final len = raf.lengthSync();
              final bytesToRead = len < 128 * 1024 ? len : 128 * 1024;
              final bytes = raf.readSync(bytesToRead);
              final content = String.fromCharCodes(bytes);
              if (content.contains('matcha')) {
                detected = 'matcha';
              }
            } finally {
              raf.closeSync();
            }
          } catch (_) {}
        }
        _updateMetadataKeySilently('model_type', detected);
        resolved = detected;
      }
    }

    _ttsEngineTypeCache = resolved;
    _staticTtsEngineTypeCache[cacheKey] =
        _ModelCacheEntry(_computePathSignature(), resolved);
    return resolved;
  }

  String? get ttsModelPath {
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (var entity in dir.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith('.onnx')) {
          final filename = p.basename(entity.path);
          if (filename != 'encoder.onnx' &&
              filename != 'decoder.onnx' &&
              filename != 'joiner.onnx' &&
              filename != 'encoder_model.onnx' &&
              filename != 'decoder_model.onnx') {
            return entity.path;
          }
        }
      }
    } catch (_) {}
    return null;
  }

  String? get ttsDataDirPath {
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (var entity in dir.listSync(recursive: true)) {
        if (entity is Directory &&
            p.basename(entity.path) == 'espeak-ng-data') {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  String? get ttsDictDirPath {
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (var entity in dir.listSync(recursive: true)) {
        if (entity is Directory && p.basename(entity.path) == 'dict') {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  String? _findFile(String filename) {
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (var entity in dir.listSync(recursive: true)) {
        if (entity is File && p.basename(entity.path) == filename) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  String? _findFileEndingWith(String suffix) {
    final pathFile = File(path);
    if (pathFile.existsSync() && path.endsWith(suffix)) {
      return path;
    }
    final dir = Directory(path);
    if (!dir.existsSync()) return null;
    try {
      for (var entity in dir.listSync(recursive: true)) {
        if (entity is File && entity.path.endsWith(suffix)) {
          return entity.path;
        }
      }
    } catch (_) {}
    return null;
  }

  bool get isValid {
    if (_isValidCache != null) return _isValidCache!;

    final cacheKey = '$path|$type';
    final sig = _computePathSignature();
    final cached = _staticIsValidCache[cacheKey];
    if (cached != null && cached.signature == sig) {
      _isValidCache = cached.value;
      return cached.value;
    }

    bool valid = false;
    if (type == 'asr') {
      if (isQwen3Asr) {
        valid = true;
      } else {
        valid = asrEncoderPath != null &&
            asrDecoderPath != null &&
            asrJoinerPath != null &&
            tokensPath != null;
      }
    } else if (type == 'tts') {
      valid = (ttsModelPath != null ||
              (ttsEncoderPath != null && ttsDecoderPath != null)) &&
          tokensPath != null;
    } else if (type == 'nmt') {
      valid = nmtEncoderPath != null &&
          nmtDecoderPath != null &&
          nmtDecoderInitPath != null &&
          nmtVocabPath != null;
    } else if (type == 'llm') {
      valid = llmModelPath != null;
    } else if (type == 'simulst') {
      valid = File(p.join(path, 'speechllm_meta.json')).existsSync() &&
          File(p.join(path, 'metadata.json')).existsSync() &&
          File(p.join(path, 'init_states.npz')).existsSync() &&
          simulstGgufPath != null &&
          _hasSimulstSpecialTokenPatch;
    }

    _isValidCache = valid;
    _staticIsValidCache[cacheKey] = _ModelCacheEntry(sig, valid);
    return valid;
  }

  // Calculate total size of the model directory (or single file for file-based LLM).
  Future<int> getDirectorySize() async {
    final file = File(path);
    if (file.existsSync()) {
      try {
        return await file.length();
      } catch (_) {
        return 0;
      }
    }
    final dir = Directory(path);
    if (!dir.existsSync()) return 0;
    int totalSize = 0;
    try {
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          totalSize += await entity.length();
        }
      }
    } catch (_) {}
    return totalSize;
  }

  // Get list of all files in the model directory (or the single file for file-based LLM) with their sizes.
  Future<List<Map<String, dynamic>>> getFilesWithSize() async {
    final file = File(path);
    if (file.existsSync()) {
      try {
        final size = await file.length();
        return [
          {
            'name': p.basename(path),
            'size': size,
          }
        ];
      } catch (_) {
        return [];
      }
    }
    final dir = Directory(path);
    if (!dir.existsSync()) return [];
    List<Map<String, dynamic>> files = [];
    try {
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          final size = await entity.length();
          final relativePath = p.relative(entity.path, from: path);
          files.add({
            'name': relativePath,
            'size': size,
          });
        }
      }
    } catch (_) {}
    files.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));
    return files;
  }
}
