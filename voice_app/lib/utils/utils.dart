import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';

/// Copies a file from Flutter assets into the application support directory.
/// This is needed because sherpa-onnx C++ APIs require absolute filesystem paths to load models.
Future<String> copyAssetFile(String src, [String? dst]) async {
  final Directory directory = await getApplicationSupportDirectory();
  if (dst == null) {
    dst = basename(src);
  }
  final target = join(directory.path, dst);
  bool exists = await File(target).exists();

  final data = await rootBundle.load(src);

  if (!exists || File(target).lengthSync() != data.lengthInBytes) {
    final List<int> bytes =
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    await File(target).writeAsBytes(bytes);
  }

  return target;
}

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
