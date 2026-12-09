import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class VadConfig {
  double threshold;
  double minSilenceDuration;
  double minSpeechDuration;

  VadConfig({
    required this.threshold,
    required this.minSilenceDuration,
    required this.minSpeechDuration,
  });

  Map<String, dynamic> toJson() => {
        'threshold': threshold,
        'minSilenceDuration': minSilenceDuration,
        'minSpeechDuration': minSpeechDuration,
      };

  void applyFromJson(Map<String, dynamic> json) {
    final t = json['threshold'];
    final s = json['minSilenceDuration'];
    final sp = json['minSpeechDuration'];
    if (t is num) threshold = t.toDouble();
    if (s is num) minSilenceDuration = s.toDouble();
    if (sp is num) minSpeechDuration = sp.toDouble();
  }
}

class VadSettings {
  static final VadConfig generalMode = VadConfig(
    threshold: 0.5,
    minSilenceDuration: 0.3,
    minSpeechDuration: 0.3,
  );

  static final VadConfig simulstMode = VadConfig(
    threshold: 0.5,
    minSilenceDuration: 0.5,
    minSpeechDuration: 0.3,
  );

  static Future<File> _configFile({Directory? directory}) async {
    final appSupport = directory ?? await getApplicationSupportDirectory();
    return File(p.join(appSupport.path, 'vad_settings.json'));
  }

  /// Loads persisted VAD settings from disk, keeping defaults on missing/corrupt data.
  static Future<void> load({Directory? directory}) async {
    try {
      final file = await _configFile(directory: directory);
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      final general = decoded['generalMode'];
      if (general is Map) {
        generalMode.applyFromJson(Map<String, dynamic>.from(general));
      }
      final simulst = decoded['simulstMode'];
      if (simulst is Map) {
        simulstMode.applyFromJson(Map<String, dynamic>.from(simulst));
      }
    } catch (_) {
      // Fall back to defaults silently.
    }
  }

  /// Persists current VAD settings to disk.
  static Future<void> save({Directory? directory}) async {
    try {
      final file = await _configFile(directory: directory);
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final payload = {
        'generalMode': generalMode.toJson(),
        'simulstMode': simulstMode.toJson(),
      };
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
      );
    } catch (_) {
      // Ignore write failures.
    }
  }
}
