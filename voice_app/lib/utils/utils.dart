import 'dart:typed_data';

/// Converts PCM 16-bit integer bytes into Float32 samples scaled between [-1.0, 1.0].
Float32List convertBytesToFloat32(Uint8List bytes, [Endian endian = Endian.little]) {
  final sampleCount = bytes.length ~/ 2;
  final values = Float32List(sampleCount);
  final data = ByteData.sublistView(bytes);

  for (var i = 0; i < sampleCount; i++) {
    final short = data.getInt16(i * 2, endian);
    values[i] = short / 32768.0;
  }

  return values;
}
