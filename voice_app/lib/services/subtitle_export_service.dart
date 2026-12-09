import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:archive/archive_io.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;
import 'package:voice_app/models/subtitle_segment.dart';

/// Service to handle SRT formatting, audio slicing, and ZIP package export for offline file transcriptions.
class SubtitleExportService {
  /// Builds the default timestamped export filename (`<base>_<src>_<tgt>_<ts>.<ext>`).
  static String buildDefaultExportFileName({
    required String? audioFileName,
    required String sourceLang,
    required String targetLang,
    required String extension,
  }) {
    final baseAudioName = audioFileName != null && audioFileName.isNotEmpty
        ? p.basenameWithoutExtension(audioFileName)
        : 'audio';
    final srcLang = sourceLang.replaceAll(' ', '');
    final tgtLang = targetLang.replaceAll(' ', '');
    final now = DateTime.now();
    final timeStr =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}'
        '${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}${now.second.toString().padLeft(2, '0')}';
    return '${baseAudioName}_${srcLang}_${tgtLang}_$timeStr.$extension';
  }

  /// Generates the SRT format string from a list of subtitle segments.
  static String generateSrtContent(List<SubtitleSegment> subtitles) {
    final buffer = StringBuffer();
    for (final seg in subtitles) {
      buffer.write(seg.toSrtString());
    }
    return buffer.toString();
  }

  /// Exports SRT content to a file at [targetPath].
  static Future<void> exportToSrtFile(
      List<SubtitleSegment> subtitles, String targetPath) async {
    final srtContent = generateSrtContent(subtitles);
    final file = File(targetPath);
    await file.writeAsString(srtContent);
  }

  /// Exports the transcript as a ZIP archive containing a markdown transcript
  /// and sliced WAV segments. Runs WAV slicing and ZIP encoding off the UI thread.
  static Future<void> exportToZip({
    required String audioFileName,
    required String sourceLang,
    required String targetLang,
    required List<SubtitleSegment> subtitles,
    required Float32List audioSamples,
    required String targetZipPath,
  }) {
    // Copy subtitle fields into plain sendable records for isolate safety.
    final segData = subtitles
        .map((s) => (
              index: s.index,
              start: s.start,
              end: s.end,
              startFmt: s.formatTime(s.start),
              endFmt: s.formatTime(s.end),
              originalText: s.originalText,
              translatedText: s.translatedText,
            ))
        .toList(growable: false);

    return Isolate.run(() async {
      sherpa_onnx.initBindings();

      final tempDir = await Directory.systemTemp.createTemp('voice_export_');
      try {
        final wavDir = Directory(p.join(tempDir.path, 'wav'));
        await wavDir.create();

        final mdBuffer = StringBuffer();
        mdBuffer.writeln('# Audio Transcription & Translation');
        mdBuffer.writeln();
        mdBuffer.writeln('- **Original File**: $audioFileName');
        mdBuffer.writeln('- **Source Language**: $sourceLang');
        mdBuffer.writeln('- **Target Language**: $targetLang');
        mdBuffer
            .writeln('- **Export Date**: ${DateTime.now().toLocal().toString()}');
        mdBuffer.writeln();
        mdBuffer.writeln('---');
        mdBuffer.writeln();

        for (final seg in segData) {
          final int startSample =
              (seg.start * 16000).round().clamp(0, audioSamples.length);
          final int endSample =
              (seg.end * 16000).round().clamp(0, audioSamples.length);

          if (endSample > startSample) {
            final Float32List segmentSamples =
                Float32List.sublistView(audioSamples, startSample, endSample);
            final segmentWavName = 'segment_${seg.index}.wav';
            final segmentWavPath = p.join(wavDir.path, segmentWavName);

            final ok = sherpa_onnx.writeWave(
              filename: segmentWavPath,
              samples: segmentSamples,
              sampleRate: 16000,
            );
            if (!ok) {
              throw Exception(
                  'Failed to write segment audio wave file: $segmentWavPath');
            }
          }

          mdBuffer.writeln(
              '### Segment #${seg.index} (${seg.startFmt} --> ${seg.endFmt})');
          mdBuffer.writeln('[Play Audio](wav/segment_${seg.index}.wav)');
          mdBuffer.writeln();
          mdBuffer.writeln('- **$sourceLang (src)**: ${seg.originalText}');
          if (seg.translatedText.isNotEmpty) {
            mdBuffer.writeln('- **$targetLang (tgt)**: ${seg.translatedText}');
          }
          mdBuffer.writeln();
          mdBuffer.writeln('---');
          mdBuffer.writeln();
        }

        final mdFile = File(p.join(tempDir.path, 'transcript.md'));
        await mdFile.writeAsString(mdBuffer.toString());

        final encoder = ZipFileEncoder();
        encoder.create(targetZipPath);
        try {
          await encoder.addFile(mdFile, 'transcript.md');

          final wavFiles = wavDir.listSync();
          for (final entity in wavFiles) {
            if (entity is File) {
              await encoder.addFile(entity, 'wav/${p.basename(entity.path)}');
            }
          }
        } finally {
          await encoder.close();
        }
      } finally {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    });
  }
}
