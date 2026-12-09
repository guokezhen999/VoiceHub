import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'package:voice_app/ffi/voice_engine_ffi_bridge.dart';
import 'package:voice_app/models/subtitle_segment.dart';
import 'package:voice_app/services/subtitle_export_service.dart';

/// Shared UI helper for prompting save paths and exporting subtitles (SRT / ZIP)
/// with consistent SnackBar feedback.
class SubtitleExportHelper {
  static Future<void> exportSrt({
    required BuildContext context,
    required List<SubtitleSegment> subtitles,
    required String? audioFileName,
    required String sourceLang,
    required String targetLang,
  }) async {
    if (subtitles.isEmpty) return;
    try {
      final srtDefaultName = SubtitleExportService.buildDefaultExportFileName(
        audioFileName: audioFileName,
        sourceLang: sourceLang,
        targetLang: targetLang,
        extension: 'srt',
      );

      final savePath = await FilePicker.saveFile(
        dialogTitle: 'Export SRT File',
        fileName: srtDefaultName,
        type: FileType.custom,
        allowedExtensions: ['srt'],
      );

      if (savePath != null) {
        await SubtitleExportService.exportToSrtFile(subtitles, savePath);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content:
                  Text('SRT exported successfully to: ${p.basename(savePath)}'),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to export SRT: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// Exports a ZIP archive. Pass either pre-decoded [audioSamples] or
  /// [audioPath] (which will be decoded off the UI thread before export).
  static Future<void> exportZip({
    required BuildContext context,
    required List<SubtitleSegment> subtitles,
    required String? audioFileName,
    required String sourceLang,
    required String targetLang,
    Float32List? audioSamples,
    String? audioPath,
    void Function(bool exporting)? onExportingChanged,
  }) async {
    if (subtitles.isEmpty) return;
    if (audioSamples == null && (audioPath == null || audioPath.isEmpty)) return;

    try {
      Float32List? samples = audioSamples;
      if (samples == null) {
        if (!File(audioPath!).existsSync()) {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('Saved audio file not found on disk.'),
                backgroundColor: Colors.red,
              ),
            );
          }
          return;
        }
        onExportingChanged?.call(true);
        samples = await VoiceEngineBridge.decodeAudioFileAsync(audioPath);
        if (samples == null || samples.isEmpty) {
          throw Exception('Decoded samples are empty or null.');
        }
        onExportingChanged?.call(false);
      }

      final zipDefaultName = SubtitleExportService.buildDefaultExportFileName(
        audioFileName: audioFileName,
        sourceLang: sourceLang,
        targetLang: targetLang,
        extension: 'zip',
      );

      final savePath = await FilePicker.saveFile(
        dialogTitle: 'Export ZIP Archive',
        fileName: zipDefaultName,
        type: FileType.custom,
        allowedExtensions: ['zip'],
      );

      if (savePath != null) {
        onExportingChanged?.call(true);
        await SubtitleExportService.exportToZip(
          audioFileName: audioFileName ?? 'audio.wav',
          sourceLang: sourceLang,
          targetLang: targetLang,
          subtitles: subtitles,
          audioSamples: samples,
          targetZipPath: savePath,
        );
        onExportingChanged?.call(false);

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content:
                  Text('ZIP exported successfully to: ${p.basename(savePath)}'),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      onExportingChanged?.call(false);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to export ZIP: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }
}
