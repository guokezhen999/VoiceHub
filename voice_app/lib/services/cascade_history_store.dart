import 'dart:typed_data';

import 'package:voice_app/services/audio_file_history_store.dart';

/// Persistent store manager for Cascade Translation history.
class CascadeHistoryStore {
  static final _store = createAudioFileSessionStore(
    subDir: 'cascade',
    idPrefix: 'cascade',
  );

  static String newId() => _store.newId();

  /// Lists all cascade translation history summaries, sorted by updatedAt descending.
  static Future<List<AudioFileHistorySummary>> list() => _store.list();

  /// Loads full details of a session.
  static Future<AudioFileHistorySession?> load(String id) => _store.load(id);

  /// Saves a session and updates index.
  static Future<void> save(AudioFileHistorySession session) =>
      _store.save(session);

  /// Renames a session and updates the index.
  static Future<void> rename(String id, String newName) =>
      _store.rename(id, newName);

  /// Deletes a session, its saved audio file, and updates index.
  static Future<void> delete(String id) => _store.delete(id);

  /// Saves VAD detected Float32 audio samples into a 16kHz WAV file.
  /// Returns the absolute path of the saved file.
  static Future<String> saveVadAudioWav({
    required String id,
    required Float32List samples,
    int sampleRate = 16000,
  }) =>
      _store.saveVadAudioWav(
        id: id,
        samples: samples,
        sampleRate: sampleRate,
      );

  /// Calculates total size of all files in cascade history store.
  static Future<int> getStorageSize() => _store.getStorageSize();

  /// Clears all history sessions and audio files in cascade history store.
  static Future<void> clearAll() => _store.clearAll();
}
