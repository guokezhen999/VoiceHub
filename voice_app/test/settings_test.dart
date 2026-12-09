import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:voice_app/services/advanced_settings.dart';
import 'package:voice_app/services/vad_settings.dart';

void _resetDefaults() {
  VadSettings.generalMode
    ..threshold = 0.5
    ..minSilenceDuration = 0.3
    ..minSpeechDuration = 0.3;
  VadSettings.simulstMode
    ..threshold = 0.5
    ..minSilenceDuration = 0.5
    ..minSpeechDuration = 0.3;
  AdvancedSettings.repetitionPenalty = 1.0;
  AdvancedSettings.asrDecodingMethod = 'modified_beam_search';
}

void main() {
  late Directory tempDir;

  setUp(() {
    _resetDefaults();
    tempDir = Directory.systemTemp.createTempSync('voicehub_settings_test_');
  });

  tearDown(() {
    _resetDefaults();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('VadConfig & VadSettings', () {
    test('has expected default values', () {
      expect(VadSettings.generalMode.threshold, 0.5);
      expect(VadSettings.generalMode.minSilenceDuration, 0.3);
      expect(VadSettings.generalMode.minSpeechDuration, 0.3);

      expect(VadSettings.simulstMode.threshold, 0.5);
      expect(VadSettings.simulstMode.minSilenceDuration, 0.5);
      expect(VadSettings.simulstMode.minSpeechDuration, 0.3);
    });

    test('VadConfig JSON serialization round-trip ignores invalid types', () {
      final cfg = VadConfig(
        threshold: 0.65,
        minSilenceDuration: 0.8,
        minSpeechDuration: 0.2,
      );
      final json = cfg.toJson();
      expect(json, {
        'threshold': 0.65,
        'minSilenceDuration': 0.8,
        'minSpeechDuration': 0.2,
      });

      final restored = VadConfig(
        threshold: 0.1,
        minSilenceDuration: 0.1,
        minSpeechDuration: 0.1,
      );
      restored.applyFromJson(json);
      expect(restored.threshold, 0.65);
      expect(restored.minSilenceDuration, 0.8);
      expect(restored.minSpeechDuration, 0.2);

      // Invalid/non-numeric entries leave existing values untouched.
      restored.applyFromJson({
        'threshold': 'not-a-number',
        'minSilenceDuration': null,
        'minSpeechDuration': 0.4,
      });
      expect(restored.threshold, 0.65);
      expect(restored.minSilenceDuration, 0.8);
      expect(restored.minSpeechDuration, 0.4);
    });

    test('save and load persist both modes cleanly', () async {
      VadSettings.generalMode
        ..threshold = 0.72
        ..minSilenceDuration = 0.45
        ..minSpeechDuration = 0.15;
      VadSettings.simulstMode
        ..threshold = 0.6
        ..minSilenceDuration = 0.9
        ..minSpeechDuration = 0.25;

      await VadSettings.save(directory: tempDir);

      // Reset in-memory values before loading back from disk.
      _resetDefaults();
      await VadSettings.load(directory: tempDir);

      expect(VadSettings.generalMode.threshold, 0.72);
      expect(VadSettings.generalMode.minSilenceDuration, 0.45);
      expect(VadSettings.generalMode.minSpeechDuration, 0.15);

      expect(VadSettings.simulstMode.threshold, 0.6);
      expect(VadSettings.simulstMode.minSilenceDuration, 0.9);
      expect(VadSettings.simulstMode.minSpeechDuration, 0.25);
    });

    test('load gracefully keeps defaults on corrupt JSON', () async {
      File(p.join(tempDir.path, 'vad_settings.json'))
          .writeAsStringSync('{corrupt json');

      await VadSettings.load(directory: tempDir);
      expect(VadSettings.generalMode.threshold, 0.5);
      expect(VadSettings.simulstMode.minSilenceDuration, 0.5);
    });
  });

  group('AdvancedSettings', () {
    test('has expected default values', () {
      expect(AdvancedSettings.repetitionPenalty, 1.0);
      expect(AdvancedSettings.asrDecodingMethod, 'modified_beam_search');
    });

    test('save and load round-trip valid values', () async {
      AdvancedSettings.repetitionPenalty = 1.25;
      AdvancedSettings.asrDecodingMethod = 'greedy_search';

      await AdvancedSettings.save(directory: tempDir);

      _resetDefaults();
      await AdvancedSettings.load(directory: tempDir);

      expect(AdvancedSettings.repetitionPenalty, 1.25);
      expect(AdvancedSettings.asrDecodingMethod, 'greedy_search');
    });

    test('load ignores unsupported asrDecodingMethod and corrupt JSON',
        () async {
      File(p.join(tempDir.path, 'advanced_settings.json')).writeAsStringSync(
        '{"repetitionPenalty": 1.4, "asrDecodingMethod": "invalid_method"}',
      );

      await AdvancedSettings.load(directory: tempDir);
      expect(AdvancedSettings.repetitionPenalty, 1.4);
      expect(AdvancedSettings.asrDecodingMethod, 'modified_beam_search');

      _resetDefaults();
      File(p.join(tempDir.path, 'advanced_settings.json'))
          .writeAsStringSync('not-json');
      await AdvancedSettings.load(directory: tempDir);
      expect(AdvancedSettings.repetitionPenalty, 1.0);
      expect(AdvancedSettings.asrDecodingMethod, 'modified_beam_search');
    });
  });
}
