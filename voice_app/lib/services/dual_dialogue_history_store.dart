import 'dart:typed_data';

import 'package:voice_app/models/subtitle_segment.dart';
import 'package:voice_app/services/audio_file_history_store.dart';
import 'package:voice_app/services/json_history_store.dart';

/// One spoken turn from speaker A or B.
class DualDialogueTurn {
  final String side; // 'A' | 'B'
  final String asr;
  final String mt;
  final DateTime at;
  final double start; // seconds in session audio
  final double end;

  const DualDialogueTurn({
    required this.side,
    required this.asr,
    required this.mt,
    required this.at,
    this.start = 0.0,
    this.end = 0.0,
  });

  DualDialogueTurn copyWith({String? asr, String? mt, double? start, double? end}) {
    return DualDialogueTurn(
      side: side,
      asr: asr ?? this.asr,
      mt: mt ?? this.mt,
      at: at,
      start: start ?? this.start,
      end: end ?? this.end,
    );
  }

  factory DualDialogueTurn.fromJson(Map<String, dynamic> json) {
    return DualDialogueTurn(
      side: (json['side'] as String?) ?? 'A',
      asr: (json['asr'] as String?) ?? '',
      mt: (json['mt'] as String?) ?? '',
      at: json['at'] != null
          ? (DateTime.tryParse(json['at'] as String) ?? DateTime.now())
          : DateTime.now(),
      start: (json['start'] as num?)?.toDouble() ?? 0.0,
      end: (json['end'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'side': side,
        'asr': asr,
        'mt': mt,
        'at': at.toIso8601String(),
        'start': start,
        'end': end,
      };
}

/// Lightweight index entry for the history list (AudioFileHistorySheet compatible).
class DualDialogueHistorySummary {
  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String title;
  final String langA;
  final String langB;
  final String mtMode;
  final int turnCount;
  final String preview;
  final String audioPath;
  final double duration;

  const DualDialogueHistorySummary({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    required this.title,
    required this.langA,
    required this.langB,
    required this.mtMode,
    required this.turnCount,
    required this.preview,
    this.audioPath = '',
    this.duration = 0.0,
  });

  AudioFileHistorySummary toAudioSummary() => AudioFileHistorySummary(
        id: id,
        createdAt: createdAt,
        updatedAt: updatedAt,
        fileName: title,
        sourceLang: langA,
        targetLang: langB,
        duration: duration,
        segmentCount: turnCount,
        audioPath: audioPath,
      );

  factory DualDialogueHistorySummary.fromJson(Map<String, dynamic> json) {
    return DualDialogueHistorySummary(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      title: (json['title'] as String?) ?? (json['fileName'] as String?) ?? '',
      langA: (json['langA'] as String?) ?? (json['sourceLang'] as String?) ?? '',
      langB: (json['langB'] as String?) ?? (json['targetLang'] as String?) ?? '',
      mtMode: (json['mtMode'] as String?) ?? 'llm',
      turnCount: (json['turnCount'] as num?)?.toInt() ??
          (json['segmentCount'] as num?)?.toInt() ??
          0,
      preview: (json['preview'] as String?) ?? '',
      audioPath: (json['audioPath'] as String?) ?? '',
      duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'title': title,
        'langA': langA,
        'langB': langB,
        'mtMode': mtMode,
        'turnCount': turnCount,
        'preview': preview,
        'audioPath': audioPath,
        'duration': duration,
      };
}

/// Full dual-dialogue session under `history/dual_dialogue/sessions/<id>.json`.
class DualDialogueSession {
  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String title;
  final String langA;
  final String langB;
  final String mtMode;
  final List<DualDialogueTurn> turns;
  final String audioPath;
  final double duration;

  const DualDialogueSession({
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    required this.title,
    required this.langA,
    required this.langB,
    required this.mtMode,
    required this.turns,
    this.audioPath = '',
    this.duration = 0.0,
  });

  int get turnCount => turns.length;

  DualDialogueHistorySummary toSummary() {
    String preview = '';
    for (final t in turns) {
      final text = t.asr.trim();
      if (text.isNotEmpty) {
        preview = text;
        break;
      }
    }
    return DualDialogueHistorySummary(
      id: id,
      createdAt: createdAt,
      updatedAt: updatedAt,
      title: title,
      langA: langA,
      langB: langB,
      mtMode: mtMode,
      turnCount: turnCount,
      preview: preview,
      audioPath: audioPath,
      duration: duration,
    );
  }

  /// Convert for [AudioFileHistorySheet] playback / export.
  AudioFileHistorySession toAudioFileSession() {
    final subs = <SubtitleSegment>[];
    for (int i = 0; i < turns.length; i++) {
      final t = turns[i];
      final end = t.end > t.start ? t.end : t.start + 1.0;
      subs.add(SubtitleSegment(
        index: i + 1,
        start: t.start,
        end: end,
        originalText: t.asr,
        translatedText: t.mt,
        side: t.side,
      ));
    }
    return AudioFileHistorySession(
      id: id,
      createdAt: createdAt,
      updatedAt: updatedAt,
      fileName: title,
      sourceLang: langA,
      targetLang: langB,
      duration: duration > 0
          ? duration
          : (subs.isNotEmpty ? subs.last.end : 0.0),
      audioPath: audioPath,
      subtitles: subs,
    );
  }

  DualDialogueSession copyWith({
    String? title,
    DateTime? updatedAt,
    List<DualDialogueTurn>? turns,
    String? audioPath,
    double? duration,
  }) {
    return DualDialogueSession(
      id: id,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      title: title ?? this.title,
      langA: langA,
      langB: langB,
      mtMode: mtMode,
      turns: turns ?? this.turns,
      audioPath: audioPath ?? this.audioPath,
      duration: duration ?? this.duration,
    );
  }

  factory DualDialogueSession.fromJson(Map<String, dynamic> json) {
    final turns = (json['turns'] as List<dynamic>? ?? [])
        .map((e) =>
            DualDialogueTurn.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    return DualDialogueSession(
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      title: (json['title'] as String?) ?? (json['fileName'] as String?) ?? '',
      langA: (json['langA'] as String?) ?? (json['sourceLang'] as String?) ?? '',
      langB: (json['langB'] as String?) ?? (json['targetLang'] as String?) ?? '',
      mtMode: (json['mtMode'] as String?) ?? 'llm',
      turns: turns,
      audioPath: (json['audioPath'] as String?) ?? '',
      duration: (json['duration'] as num?)?.toDouble() ?? 0.0,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'title': title,
        'langA': langA,
        'langB': langB,
        'mtMode': mtMode,
        'turns': turns.map((t) => t.toJson()).toList(),
        'audioPath': audioPath,
        'duration': duration,
      };
}

/// Persists dual-dialogue sessions under:
///   `<Application Support>/history/dual_dialogue/index.json`
///   `<Application Support>/history/dual_dialogue/sessions/<id>.json`
///   `<Application Support>/history/dual_dialogue/audio/<id>.wav`
class DualDialogueHistoryStore {
  static final _store =
      JsonHistoryStore<DualDialogueSession, DualDialogueHistorySummary>(
    subDir: 'dual_dialogue',
    idPrefix: 'dual',
    sessionId: (s) => s.id,
    summaryId: (s) => s.id,
    summaryUpdatedAt: (s) => s.updatedAt,
    toSummary: (s) => s.toSummary(),
    sessionFromJson: DualDialogueSession.fromJson,
    sessionToJson: (s) => s.toJson(),
    summaryFromJson: DualDialogueHistorySummary.fromJson,
    summaryToJson: (s) => s.toJson(),
    audioPathOf: (s) => s.audioPath,
    applyRename: (session, newName, now) =>
        session.copyWith(title: newName, updatedAt: now),
  );

  static String newId() => _store.newId();

  static String defaultTitle(DateTime dt) {
    String two(int n) => n.toString().padLeft(2, '0');
    final local = dt.toLocal();
    return '双人对话_${local.year}${two(local.month)}${two(local.day)}_'
        '${two(local.hour)}${two(local.minute)}${two(local.second)}';
  }

  static Future<List<DualDialogueHistorySummary>> list() => _store.list();

  static Future<List<AudioFileHistorySummary>> listAsAudioSummaries() async {
    final items = await list();
    return items.map((e) => e.toAudioSummary()).toList();
  }

  static Future<DualDialogueSession?> load(String id) => _store.load(id);

  static Future<AudioFileHistorySession?> loadAsAudioSession(String id) async {
    final session = await load(id);
    return session?.toAudioFileSession();
  }

  static Future<void> save(DualDialogueSession session) => _store.save(session);

  static Future<void> rename(String id, String newName) =>
      _store.rename(id, newName);

  static Future<void> delete(String id) => _store.delete(id);

  /// Saves Float32 PCM samples into a 16kHz WAV file. Returns absolute path.
  static Future<String> saveVadAudioWav({
    required String id,
    required Float32List samples,
    int sampleRate = 16000,
  }) =>
      _store.saveVadAudioWav(
        id: id,
        samples: samples,
        sampleRate: sampleRate,
        errorPrefix: 'Failed to write dual dialogue audio WAV',
      );

  /// Build a session from UI turns. [existingId]/[createdAt] keep continuity.
  static DualDialogueSession buildSession({
    required List<DualDialogueTurn> turns,
    required String langA,
    required String langB,
    required String mtMode,
    String? existingId,
    DateTime? createdAt,
    String? title,
    String audioPath = '',
    double duration = 0.0,
  }) {
    final now = DateTime.now();
    final created = createdAt ?? now;
    final id = existingId ?? newId();
    return DualDialogueSession(
      id: id,
      createdAt: created,
      updatedAt: now,
      title: title ?? defaultTitle(created),
      langA: langA,
      langB: langB,
      mtMode: mtMode,
      turns: turns,
      audioPath: audioPath,
      duration: duration,
    );
  }

  /// Calculates total size of all files in dual_dialogue history store.
  static Future<int> getStorageSize() => _store.getStorageSize();

  /// Clears all history sessions and audio files in dual_dialogue history store.
  static Future<void> clearAll() => _store.clearAll();
}
