import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:voice_app/services/json_history_store.dart';

class _TestSession {
  final String id;
  final String title;
  final DateTime updatedAt;
  final String? audioPath;

  _TestSession({
    required this.id,
    required this.title,
    required this.updatedAt,
    this.audioPath,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updatedAt': updatedAt.toIso8601String(),
        if (audioPath != null) 'audioPath': audioPath,
      };

  factory _TestSession.fromJson(Map<String, dynamic> json) => _TestSession(
        id: json['id'] as String,
        title: json['title'] as String,
        updatedAt: DateTime.parse(json['updatedAt'] as String),
        audioPath: json['audioPath'] as String?,
      );
}

class _TestSummary {
  final String id;
  final String title;
  final DateTime updatedAt;

  _TestSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory _TestSummary.fromJson(Map<String, dynamic> json) => _TestSummary(
        id: json['id'] as String,
        title: json['title'] as String,
        updatedAt: DateTime.parse(json['updatedAt'] as String),
      );
}

JsonHistoryStore<_TestSession, _TestSummary> _createStore(Directory root) {
  return JsonHistoryStore<_TestSession, _TestSummary>(
    subDir: 'test_sessions',
    idPrefix: 'tst',
    baseDirProvider: () async => root,
    sessionId: (s) => s.id,
    summaryId: (s) => s.id,
    summaryUpdatedAt: (s) => s.updatedAt,
    toSummary: (s) => _TestSummary(
      id: s.id,
      title: s.title,
      updatedAt: s.updatedAt,
    ),
    sessionFromJson: _TestSession.fromJson,
    sessionToJson: (s) => s.toJson(),
    summaryFromJson: _TestSummary.fromJson,
    summaryToJson: (s) => s.toJson(),
    audioPathOf: (s) => s.audioPath,
    applyRename: (s, newName, now) => _TestSession(
      id: s.id,
      title: newName,
      updatedAt: now,
      audioPath: s.audioPath,
    ),
  );
}

void main() {
  late Directory tempDir;
  late JsonHistoryStore<_TestSession, _TestSummary> store;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('voicehub_history_test_');
    store = _createStore(tempDir);
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('CRUD lifecycle: save, list, load, rename, delete, getStorageSize, clearAll',
      () async {
    expect(await store.list(), isEmpty);
    expect(await store.load('missing'), isNull);
    expect(store.newId(), startsWith('tst-'));

    final t1 = DateTime.utc(2026, 1, 1, 10, 0, 0);
    final t2 = DateTime.utc(2026, 1, 1, 12, 0, 0);

    final srcAudio = File(p.join(tempDir.path, 'sample.wav'))
      ..writeAsBytesSync([1, 2, 3, 4, 5, 6, 7, 8]);
    final copiedAudioPath = await store.saveAudioFile('s1', srcAudio.path);
    expect(File(copiedAudioPath).existsSync(), isTrue);

    await store.save(_TestSession(
      id: 's1',
      title: 'First',
      updatedAt: t1,
      audioPath: copiedAudioPath,
    ));
    await store.save(_TestSession(
      id: 's2',
      title: 'Second',
      updatedAt: t2,
    ));

    // Sorted by updatedAt descending.
    final list = await store.list();
    expect(list.map((e) => e.id).toList(), ['s2', 's1']);

    final loaded = await store.load('s1');
    expect(loaded, isNotNull);
    expect(loaded!.title, 'First');
    expect(loaded.audioPath, copiedAudioPath);

    // Rename trims whitespace and updates both session and index.
    await store.rename('s1', '  Renamed First  ');
    final renamed = await store.load('s1');
    expect(renamed!.title, 'Renamed First');
    final afterRename = await store.list();
    expect(afterRename.firstWhere((e) => e.id == 's1').title, 'Renamed First');

    // Storage size reflects persisted json + audio files.
    final sizeBeforeDelete = await store.getStorageSize();
    expect(sizeBeforeDelete, greaterThan(0));

    // Delete removes session file, audio file, and index entry.
    await store.delete('s1');
    expect(await store.load('s1'), isNull);
    expect(File(copiedAudioPath).existsSync(), isFalse);
    expect((await store.list()).map((e) => e.id).toList(), ['s2']);

    // Clear all removes everything.
    await store.clearAll();
    expect(await store.list(), isEmpty);
    expect(await store.getStorageSize(), 0);
  });

  test('concurrent Future.wait parallel saves lose zero entries in index.json',
      () async {
    const count = 20;
    final baseTime = DateTime.utc(2026, 6, 1, 0, 0, 0);

    await Future.wait(
      List.generate(count, (i) {
        return store.save(_TestSession(
          id: 'session_$i',
          title: 'Concurrent Session $i',
          updatedAt: baseTime.add(Duration(seconds: i)),
        ));
      }),
    );

    final summaries = await store.list();
    expect(summaries.length, count);

    final ids = summaries.map((e) => e.id).toSet();
    for (var i = 0; i < count; i++) {
      expect(ids.contains('session_$i'), isTrue);
      final loaded = await store.load('session_$i');
      expect(loaded, isNotNull);
      expect(loaded!.title, 'Concurrent Session $i');
    }

    // Verify descending timestamp order.
    expect(summaries.first.id, 'session_${count - 1}');
    expect(summaries.last.id, 'session_0');
  });
}
