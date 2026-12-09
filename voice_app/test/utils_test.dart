import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voice_app/utils/audio_utils.dart';
import 'package:voice_app/utils/utils.dart';

Uint8List _encodePcm16(List<int> samples, [Endian endian = Endian.little]) {
  final byteData = ByteData(samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    byteData.setInt16(i * 2, samples[i], endian);
  }
  return byteData.buffer.asUint8List();
}

void main() {
  group('convertBytesToFloat32', () {
    test('converts normal little-endian PCM16 samples accurately', () {
      final bytes = _encodePcm16([0, 16384, -16384, 8192, -8192]);
      final floats = convertBytesToFloat32(bytes);

      expect(floats.length, 5);
      expect(floats[0], closeTo(0.0, 1e-6));
      expect(floats[1], closeTo(0.5, 1e-6));
      expect(floats[2], closeTo(-0.5, 1e-6));
      expect(floats[3], closeTo(0.25, 1e-6));
      expect(floats[4], closeTo(-0.25, 1e-6));
    });

    test('handles extreme int16 boundary values', () {
      final bytes = _encodePcm16([-32768, 32767, 1, -1]);
      final floats = convertBytesToFloat32(bytes);

      expect(floats.length, 4);
      expect(floats[0], closeTo(-1.0, 1e-6));
      expect(floats[1], closeTo(32767 / 32768.0, 1e-6));
      expect(floats[2], closeTo(1 / 32768.0, 1e-6));
      expect(floats[3], closeTo(-1 / 32768.0, 1e-6));
    });

    test('respects non-zero offsetInBytes on Uint8List.sublistView', () {
      final backing = _encodePcm16([1111, 2222, 16384, -32768, 3333]);
      // Slice starting at sample index 2 (byte offset 4) for 2 samples (4 bytes).
      final view = Uint8List.sublistView(backing, 4, 8);
      expect(view.offsetInBytes, 4);

      final floats = convertBytesToFloat32(view);
      expect(floats.length, 2);
      expect(floats[0], closeTo(0.5, 1e-6));
      expect(floats[1], closeTo(-1.0, 1e-6));
    });

    test('ignores trailing orphan byte for odd byte lengths', () {
      final pcm = _encodePcm16([16384, -16384]);
      final oddBytes = Uint8List(pcm.length + 1)
        ..setRange(0, pcm.length, pcm)
        ..[pcm.length] = 0xFF;

      final floats = convertBytesToFloat32(oddBytes);
      expect(floats.length, 2);
      expect(floats[0], closeTo(0.5, 1e-6));
      expect(floats[1], closeTo(-0.5, 1e-6));
    });

    test('supports big-endian PCM16 and empty input', () {
      expect(convertBytesToFloat32(Uint8List(0)), isEmpty);

      final beBytes = _encodePcm16([16384, -32768], Endian.big);
      final floats = convertBytesToFloat32(beBytes, Endian.big);
      expect(floats.length, 2);
      expect(floats[0], closeTo(0.5, 1e-6));
      expect(floats[1], closeTo(-1.0, 1e-6));
    });
  });

  group('buildVadAudioSamples', () {
    test('returns 0.1s silence when audioChunks or segments are empty', () {
      final noChunks = buildVadAudioSamples(
        audioChunks: const [],
        segments: const [(start: 0.0, end: 0.5)],
        sampleRate: 16000,
      );
      expect(noChunks.length, 1600);
      expect(noChunks.every((s) => s == 0.0), isTrue);

      final noSegments = buildVadAudioSamples(
        audioChunks: [Float32List.fromList([0.5, 0.5])],
        segments: const [],
        sampleRate: 1000,
      );
      expect(noSegments.length, 100);
      expect(noSegments.every((s) => s == 0.0), isTrue);
    });

    test('copies only active VAD speech segments and zero-fills gaps', () {
      // 10 samples at 10 Hz (1.0s total) split across two chunks.
      final chunk1 = Float32List.fromList([0.1, 0.2, 0.3, 0.4, 0.5]);
      final chunk2 = Float32List.fromList([0.6, 0.7, 0.8, 0.9, 1.0]);

      final result = buildVadAudioSamples(
        audioChunks: [chunk1, chunk2],
        segments: const [
          (start: 0.2, end: 0.4), // indices 2..4 -> 0.3, 0.4
          (start: 0.7, end: 0.9), // indices 7..9 -> 0.8, 0.9
        ],
        sampleRate: 10,
      );

      expect(result.length, 9);
      expect(result[0], closeTo(0.0, 1e-6));
      expect(result[1], closeTo(0.0, 1e-6));
      expect(result[2], closeTo(0.3, 1e-6));
      expect(result[3], closeTo(0.4, 1e-6));
      expect(result[4], closeTo(0.0, 1e-6));
      expect(result[5], closeTo(0.0, 1e-6));
      expect(result[6], closeTo(0.0, 1e-6));
      expect(result[7], closeTo(0.8, 1e-6));
      expect(result[8], closeTo(0.9, 1e-6));
    });

    test('clamps segment bounds beyond available audio length', () {
      final chunk = Float32List.fromList([0.25, 0.5, 0.75, 1.0]);
      final result = buildVadAudioSamples(
        audioChunks: [chunk],
        segments: const [(start: 0.2, end: 0.6)],
        sampleRate: 10,
      );

      expect(result.length, 6);
      expect(result[2], closeTo(0.75, 1e-6));
      expect(result[3], closeTo(1.0, 1e-6));
      expect(result[4], closeTo(0.0, 1e-6));
      expect(result[5], closeTo(0.0, 1e-6));
    });
  });
}
