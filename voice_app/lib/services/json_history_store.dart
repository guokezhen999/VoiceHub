import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

/// Reusable persistent JSON history store managing:
///   `<Application Support>/history/<subDir>/index.json`
///   `<Application Support>/history/<subDir>/sessions/<id>.json`
///   `<Application Support>/history/<subDir>/audio/<id>.*`
///
/// Serializes all mutating writes per store instance and uses atomic
/// write-to-temp + rename to prevent `index.json` / session corruption.
class JsonHistoryStore<TSession, TSummary> {
  static final Random _rand = Random();

  final String subDir;
  final String? idPrefix;
  final String Function(TSession) sessionId;
  final String Function(TSummary) summaryId;
  final DateTime Function(TSummary) summaryUpdatedAt;
  final TSummary Function(TSession) toSummary;
  final TSession Function(Map<String, dynamic>) sessionFromJson;
  final Map<String, dynamic> Function(TSession) sessionToJson;
  final TSummary Function(Map<String, dynamic>) summaryFromJson;
  final Map<String, dynamic> Function(TSummary) summaryToJson;
  final String? Function(TSession)? audioPathOf;
  final TSession Function(TSession session, String newName, DateTime now)?
      applyRename;
  final Future<Directory> Function()? baseDirProvider;

  Future<void> _writeLock = Future<void>.value();

  JsonHistoryStore({
    required this.subDir,
    this.idPrefix,
    required this.sessionId,
    required this.summaryId,
    required this.summaryUpdatedAt,
    required this.toSummary,
    required this.sessionFromJson,
    required this.sessionToJson,
    required this.summaryFromJson,
    required this.summaryToJson,
    this.audioPathOf,
    this.applyRename,
    this.baseDirProvider,
  });

  /// Serializes all mutating operations on this store to avoid concurrent
  /// `index.json` read-modify-write races.
  Future<R> _serialized<R>(Future<R> Function() action) {
    final completer = Completer<R>();
    _writeLock = _writeLock.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<Directory> _baseDir() async {
    final appSupport = baseDirProvider != null
        ? await baseDirProvider!()
        : await getApplicationSupportDirectory();
    final dir = Directory(p.join(appSupport.path, 'history', subDir));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _sessionsDir() async {
    final base = await _baseDir();
    final dir = Directory(p.join(base.path, 'sessions'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<Directory> _audioDir() async {
    final base = await _baseDir();
    final dir = Directory(p.join(base.path, 'audio'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _indexFile() async {
    final base = await _baseDir();
    return File(p.join(base.path, 'index.json'));
  }

  Future<File> _sessionFile(String id) async {
    final sessions = await _sessionsDir();
    return File(p.join(sessions.path, '$id.json'));
  }

  Future<void> _atomicWriteString(File target, String content) async {
    final nonce = '${DateTime.now().microsecondsSinceEpoch}-${_rand.nextInt(1 << 20)}';
    final tmp = File('${target.path}.tmp.$nonce');
    try {
      await tmp.writeAsString(content, flush: true);
      await tmp.rename(target.path);
    } catch (_) {
      if (await tmp.exists()) {
        try {
          await tmp.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  String newId() {
    final now = DateTime.now().toUtc();
    final stamp =
        '${now.year.toString().padLeft(4, '0')}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}-'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    final suffix =
        List.generate(4, (_) => _rand.nextInt(16).toRadixString(16)).join();
    if (idPrefix != null && idPrefix!.isNotEmpty) {
      return '$idPrefix-$stamp-$suffix';
    }
    return '$stamp-$suffix';
  }

  /// Lists all history summaries sorted by updatedAt descending.
  Future<List<TSummary>> list() async {
    final file = await _indexFile();
    if (!await file.exists()) return [];
    try {
      final raw = jsonDecode(await file.readAsString());
      if (raw is! List) return [];
      final items = raw
          .map((e) => summaryFromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      items.sort((a, b) => summaryUpdatedAt(b).compareTo(summaryUpdatedAt(a)));
      return items;
    } catch (_) {
      return [];
    }
  }

  Future<void> _writeIndexUnlocked(List<TSummary> items) async {
    final file = await _indexFile();
    items.sort((a, b) => summaryUpdatedAt(b).compareTo(summaryUpdatedAt(a)));
    await _atomicWriteString(
      file,
      const JsonEncoder.withIndent('  ')
          .convert(items.map(summaryToJson).toList()),
    );
  }

  /// Loads full details of a session.
  Future<TSession?> load(String id) async {
    final file = await _sessionFile(id);
    if (!await file.exists()) return null;
    try {
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return sessionFromJson(json);
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveUnlocked(TSession session) async {
    final id = sessionId(session);
    final file = await _sessionFile(id);
    await _atomicWriteString(
      file,
      const JsonEncoder.withIndent('  ').convert(sessionToJson(session)),
    );

    final index = await list();
    final summary = toSummary(session);
    final existing = index.indexWhere((e) => summaryId(e) == id);
    if (existing >= 0) {
      index[existing] = summary;
    } else {
      index.add(summary);
    }
    await _writeIndexUnlocked(index);
  }

  /// Saves a session and updates the index atomically.
  Future<void> save(TSession session) => _serialized(() => _saveUnlocked(session));

  /// Renames a session and updates the index atomically.
  Future<void> rename(String id, String newName) => _serialized(() async {
        final renamer = applyRename;
        if (renamer == null) return;
        final session = await load(id);
        if (session == null) return;
        final updated = renamer(session, newName.trim(), DateTime.now());
        await _saveUnlocked(updated);
      });

  /// Deletes a session, its optional saved audio file, and updates the index.
  Future<void> delete(String id) => _serialized(() async {
        if (audioPathOf != null) {
          final session = await load(id);
          if (session != null) {
            final audioPath = audioPathOf!(session);
            if (audioPath != null && audioPath.isNotEmpty) {
              final audioFile = File(audioPath);
              if (await audioFile.exists()) {
                await audioFile.delete();
              }
            }
          }
        }

        final file = await _sessionFile(id);
        if (await file.exists()) {
          await file.delete();
        }

        final index = await list();
        index.removeWhere((e) => summaryId(e) == id);
        await _writeIndexUnlocked(index);
      });

  /// Copies a source media file into this store's `audio/` directory.
  Future<String> saveAudioFile(String id, String sourcePath) async {
    final audioDir = await _audioDir();
    final ext = p.extension(sourcePath);
    final targetPath = p.join(audioDir.path, '$id$ext');

    final file = File(sourcePath);
    if (await file.exists()) {
      await file.copy(targetPath);
    } else {
      throw Exception('Source audio file not found: $sourcePath');
    }

    return targetPath;
  }

  /// Writes Float32 PCM samples into a WAV file off the UI thread.
  Future<String> saveVadAudioWav({
    required String id,
    required Float32List samples,
    int sampleRate = 16000,
    String? errorPrefix,
  }) async {
    final audioDir = await _audioDir();
    final targetPath = p.join(audioDir.path, '$id.wav');

    final ok = await Isolate.run(() {
      sherpa_onnx.initBindings();
      return sherpa_onnx.writeWave(
        filename: targetPath,
        samples: samples,
        sampleRate: sampleRate,
      );
    });
    if (!ok) {
      throw Exception('${errorPrefix ?? 'Failed to write VAD audio WAV file'}: $targetPath');
    }
    return targetPath;
  }

  /// Calculates total size in bytes of all files under this store's directory.
  Future<int> getStorageSize() async {
    final dir = await _baseDir();
    if (!await dir.exists()) return 0;
    int size = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File) {
        size += await entity.length();
      }
    }
    return size;
  }

  /// Clears all history sessions and audio files in this store.
  Future<void> clearAll() => _serialized(() async {
        final dir = await _baseDir();
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
}
