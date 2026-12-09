import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class AdvancedSettings {
  /// Penalty for repeated tokens in simultaneous translation (1.0 = off).
  static double repetitionPenalty = 1.0;

  /// Decoding method for ASR: 'modified_beam_search' (default/Beam Search) or 'greedy_search'.
  static String asrDecodingMethod = 'modified_beam_search';

  static Future<File> _configFile({Directory? directory}) async {
    final appSupport = directory ?? await getApplicationSupportDirectory();
    return File(p.join(appSupport.path, 'advanced_settings.json'));
  }

  /// Loads persisted advanced settings from disk.
  static Future<void> load({Directory? directory}) async {
    try {
      final file = await _configFile(directory: directory);
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return;
      final penalty = decoded['repetitionPenalty'];
      if (penalty is num) {
        repetitionPenalty = penalty.toDouble();
      }
      final method = decoded['asrDecodingMethod'];
      if (method is String &&
          (method == 'modified_beam_search' || method == 'greedy_search')) {
        asrDecodingMethod = method;
      }
    } catch (_) {
      // Fall back to defaults silently.
    }
  }

  /// Persists current advanced settings to disk.
  static Future<void> save({Directory? directory}) async {
    try {
      final file = await _configFile(directory: directory);
      if (!await file.parent.exists()) {
        await file.parent.create(recursive: true);
      }
      final payload = {
        'repetitionPenalty': repetitionPenalty,
        'asrDecodingMethod': asrDecodingMethod,
      };
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
      );
    } catch (_) {
      // Ignore write failures.
    }
  }
}
