import 'package:voice_app/models/subtitle_segment.dart';
import 'package:voice_app/services/json_history_store.dart';

/// Summary of an audio file transcription session to be listed in history.
class AudioFileHistorySummary {
  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String fileName;
  final String sourceLang;
  final String targetLang;
  final double duration;
  final int segmentCount;
  final String audioPath;

  const AudioFileHistorySummary({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    required this.fileName,
    required this.sourceLang,
    required this.targetLang,
    required this.duration,
    required this.segmentCount,
    required this.audioPath,
  });

  factory AudioFileHistorySummary.fromJson(Map<String, dynamic> json) {
    return AudioFileHistorySummary(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      fileName: json['fileName'] as String? ?? '',
      sourceLang: json['sourceLang'] as String? ?? '',
      targetLang: json['targetLang'] as String? ?? '',
      duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
      segmentCount: json['segmentCount'] as int? ?? 0,
      audioPath: json['audioPath'] as String? ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'fileName': fileName,
        'sourceLang': sourceLang,
        'targetLang': targetLang,
        'duration': duration,
        'segmentCount': segmentCount,
        'audioPath': audioPath,
      };
}

/// Full details of an audio file transcription session.
class AudioFileHistorySession {
  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String fileName;
  final String sourceLang;
  final String targetLang;
  final double duration;
  final String audioPath;
  final List<SubtitleSegment> subtitles;

  const AudioFileHistorySession({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    required this.fileName,
    required this.sourceLang,
    required this.targetLang,
    required this.duration,
    required this.audioPath,
    required this.subtitles,
  });

  int get segmentCount => subtitles.length;

  AudioFileHistorySession copyWith({
    String? fileName,
    DateTime? updatedAt,
  }) {
    return AudioFileHistorySession(
      id: id,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      fileName: fileName ?? this.fileName,
      sourceLang: sourceLang,
      targetLang: targetLang,
      duration: duration,
      audioPath: audioPath,
      subtitles: subtitles,
    );
  }

  AudioFileHistorySummary toSummary() => AudioFileHistorySummary(
        id: id,
        createdAt: createdAt,
        updatedAt: updatedAt,
        fileName: fileName,
        sourceLang: sourceLang,
        targetLang: targetLang,
        duration: duration,
        segmentCount: segmentCount,
        audioPath: audioPath,
      );

  factory AudioFileHistorySession.fromJson(Map<String, dynamic> json) {
    final subs = (json['subtitles'] as List<dynamic>? ?? [])
        .map((e) => SubtitleSegment(
              index: e['index'] as int,
              start: (e['start'] as num).toDouble(),
              end: (e['end'] as num).toDouble(),
              originalText: e['originalText'] as String,
              translatedText: e['translatedText'] as String? ?? '',
              side: e['side'] as String?,
            ))
        .toList();
    return AudioFileHistorySession(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      fileName: json['fileName'] as String? ?? '',
      sourceLang: json['sourceLang'] as String? ?? '',
      targetLang: json['targetLang'] as String? ?? '',
      duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
      audioPath: json['audioPath'] as String? ?? '',
      subtitles: subs,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'fileName': fileName,
        'sourceLang': sourceLang,
        'targetLang': targetLang,
        'duration': duration,
        'audioPath': audioPath,
        'subtitles': subtitles
            .map((s) => {
                  'index': s.index,
                  'start': s.start,
                  'end': s.end,
                  'originalText': s.originalText,
                  'translatedText': s.translatedText,
                  if (s.side != null) 'side': s.side,
                })
            .toList(),
      };
}

/// Helper to build a [JsonHistoryStore] for [AudioFileHistorySession] stores.
JsonHistoryStore<AudioFileHistorySession, AudioFileHistorySummary>
    createAudioFileSessionStore({
  required String subDir,
  required String idPrefix,
}) {
  return JsonHistoryStore<AudioFileHistorySession, AudioFileHistorySummary>(
    subDir: subDir,
    idPrefix: idPrefix,
    sessionId: (s) => s.id,
    summaryId: (s) => s.id,
    summaryUpdatedAt: (s) => s.updatedAt,
    toSummary: (s) => s.toSummary(),
    sessionFromJson: AudioFileHistorySession.fromJson,
    sessionToJson: (s) => s.toJson(),
    summaryFromJson: AudioFileHistorySummary.fromJson,
    summaryToJson: (s) => s.toJson(),
    audioPathOf: (s) => s.audioPath,
    applyRename: (session, newName, now) =>
        session.copyWith(fileName: newName, updatedAt: now),
  );
}

/// Persistent store manager for audio file transcription history.
class AudioFileHistoryStore {
  static final _store = createAudioFileSessionStore(
    subDir: 'audio_file',
    idPrefix: 'file',
  );

  static String newId() => _store.newId();

  /// Lists all transcription history summaries, sorted by [AudioFileHistorySummary.updatedAt] descending.
  static Future<List<AudioFileHistorySummary>> list() => _store.list();

  /// Loads full details of a session.
  static Future<AudioFileHistorySession?> load(String id) => _store.load(id);

  /// Saves a session and updates the index.
  static Future<void> save(AudioFileHistorySession session) =>
      _store.save(session);

  /// Renames a session and updates the index.
  static Future<void> rename(String id, String newName) =>
      _store.rename(id, newName);

  /// Deletes a session, its copied media file, and updates the index.
  static Future<void> delete(String id) => _store.delete(id);

  /// Copies the source media file to history folder.
  /// Returns the absolute path of the saved file.
  static Future<String> saveAudioFile(String id, String sourcePath) =>
      _store.saveAudioFile(id, sourcePath);

  /// Calculates total size of all files in audio_file history store.
  static Future<int> getStorageSize() => _store.getStorageSize();

  /// Clears all history sessions and audio files in audio_file history store.
  static Future<void> clearAll() => _store.clearAll();
}
