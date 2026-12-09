import 'dart:typed_data';

/// Assembles a silence-padded Float32 PCM buffer containing only the VAD speech
/// segments from [audioChunks], positioned at their original timestamps.
Float32List buildVadAudioSamples({
  required List<Float32List> audioChunks,
  required Iterable<({double start, double end})> segments,
  int sampleRate = 16000,
}) {
  int totalMicSamples = 0;
  for (final chunk in audioChunks) {
    totalMicSamples += chunk.length;
  }

  final segmentList = segments.toList(growable: false);
  if (totalMicSamples == 0 || segmentList.isEmpty) {
    return Float32List(sampleRate ~/ 10);
  }

  final allMicSamples = Float32List(totalMicSamples);
  int offset = 0;
  for (final chunk in audioChunks) {
    allMicSamples.setAll(offset, chunk);
    offset += chunk.length;
  }

  double maxEnd = 0.0;
  for (final seg in segmentList) {
    if (seg.end > maxEnd) maxEnd = seg.end;
  }
  if (maxEnd <= 0.0) {
    maxEnd = totalMicSamples / sampleRate;
  }

  final int totalVadSamples = (maxEnd * sampleRate).ceil();
  final vadSamples = Float32List(totalVadSamples);

  for (final seg in segmentList) {
    final int startIdx =
        (seg.start * sampleRate).floor().clamp(0, totalMicSamples);
    final int endIdx =
        (seg.end * sampleRate).ceil().clamp(startIdx, totalMicSamples);

    if (endIdx > startIdx) {
      final int targetStart =
          (seg.start * sampleRate).floor().clamp(0, vadSamples.length);
      final int lengthToCopy =
          (endIdx - startIdx).clamp(0, vadSamples.length - targetStart);

      for (int i = 0; i < lengthToCopy; i++) {
        vadSamples[targetStart + i] = allMicSamples[startIdx + i];
      }
    }
  }

  return vadSamples;
}
