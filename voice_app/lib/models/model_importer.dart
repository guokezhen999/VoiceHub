import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:voice_app/models/model_info.dart';

/// Background isolate importers for directory, archive, and single-GGUF models,
/// plus safe zip-slip path containment checks and file selection rules.
class ModelImporter {
  /// Ensures [relativePath] resolves strictly inside [rootDir] to guard
  /// against Zip-Slip (`../`) traversal attacks.
  static String safeJoinWithin(String rootDir, String relativePath) {
    final canonicalRoot = p.canonicalize(rootDir);
    final candidate = p.canonicalize(p.join(canonicalRoot, relativePath));
    if (candidate != canonicalRoot && !p.isWithin(canonicalRoot, candidate)) {
      throw Exception('Unsafe archive path outside target directory: $relativePath');
    }
    return candidate;
  }

  /// Extracts a zipped byte buffer into [destRootPath] on a background isolate,
  /// validating every entry against zip-slip traversal and writing [sentinelPath]
  /// on completion.
  static Future<void> extractZipBytesInIsolate({
    required Uint8List archiveBytes,
    required String destRootPath,
    required String sentinelPath,
  }) {
    return Isolate.run(() async {
      final archive = ZipDecoder().decodeBytes(archiveBytes);

      for (final file in archive) {
        final outPath = safeJoinWithin(destRootPath, file.name);
        if (file.isFile) {
          final data = file.content as List<int>;
          final outFile = File(outPath);
          await outFile.create(recursive: true);
          await outFile.writeAsBytes(data);
        } else {
          final outDir = Directory(outPath);
          await outDir.create(recursive: true);
        }
      }

      final sentinelFile = File(sentinelPath);
      await sentinelFile.create(recursive: true);
      await sentinelFile.writeAsString('extracted');
    });
  }

  static Future<void> _runImportIsolate<T>({
    required Future<void> Function(T) entryPoint,
    required T Function(SendPort sendPort) buildParam,
    required String fallbackError,
    Function(double)? onProgress,
  }) async {
    final receivePort = ReceivePort();
    final errorPort = ReceivePort();
    final exitPort = ReceivePort();
    final completer = Completer<void>();

    late final StreamSubscription<dynamic> msgSub;
    late final StreamSubscription<dynamic> errSub;
    late final StreamSubscription<dynamic> exitSub;

    msgSub = receivePort.listen((msg) {
      if (msg is Map) {
        if (msg['type'] == 'progress') {
          onProgress?.call((msg['value'] as num).toDouble());
        } else if (msg['type'] == 'success') {
          if (!completer.isCompleted) completer.complete();
        } else if (msg['type'] == 'error') {
          if (!completer.isCompleted) {
            completer.completeError(Exception(msg['message'] ?? fallbackError));
          }
        }
      }
    });

    errSub = errorPort.listen((err) {
      if (!completer.isCompleted) {
        final detail = err is List && err.isNotEmpty
            ? err.first.toString()
            : err.toString();
        completer.completeError(Exception('$fallbackError: $detail'));
      }
    });

    exitSub = exitPort.listen((_) {
      Future<void>.delayed(const Duration(milliseconds: 50), () {
        if (!completer.isCompleted) {
          completer.completeError(
            Exception('$fallbackError: worker isolate exited unexpectedly'),
          );
        }
      });
    });

    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(
        entryPoint,
        buildParam(receivePort.sendPort),
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
      );
      await completer.future;
    } finally {
      await msgSub.cancel();
      await errSub.cancel();
      await exitSub.cancel();
      receivePort.close();
      errorPort.close();
      exitPort.close();
      isolate?.kill(priority: Isolate.immediate);
    }
  }

  static Future<void> importDirectory({
    required String srcPath,
    required String destPath,
    required String type,
    Function(double)? onProgress,
  }) {
    return _runImportIsolate<_DirectoryIsolateParam>(
      entryPoint: _importDirectoryWorker,
      buildParam: (sendPort) => _DirectoryIsolateParam(
        sendPort: sendPort,
        srcPath: srcPath,
        destPath: destPath,
        type: type,
      ),
      fallbackError: 'Directory import failed',
      onProgress: onProgress,
    );
  }

  static Future<void> importArchive({
    required String archivePath,
    required String destPath,
    required String type,
    Function(double)? onProgress,
  }) {
    return _runImportIsolate<_ArchiveIsolateParam>(
      entryPoint: _importArchiveWorker,
      buildParam: (sendPort) => _ArchiveIsolateParam(
        sendPort: sendPort,
        archivePath: archivePath,
        destPath: destPath,
        type: type,
      ),
      fallbackError: 'Archive import failed',
      onProgress: onProgress,
    );
  }

  static Future<void> importLlmGguf({
    required String sourceFilePath,
    required String destPath,
    Function(double)? onProgress,
  }) {
    return _runImportIsolate<_LlmGgufIsolateParam>(
      entryPoint: _importLlmGgufWorker,
      buildParam: (sendPort) => _LlmGgufIsolateParam(
        sendPort: sendPort,
        sourceFilePath: sourceFilePath,
        destPath: destPath,
      ),
      fallbackError: 'GGUF import failed',
      onProgress: onProgress,
    );
  }

  static Future<void> _importDirectoryWorker(
      _DirectoryIsolateParam param) async {
    final sendPort = param.sendPort;
    final srcPath = param.srcPath;
    final destPath = param.destPath;
    final type = param.type;

    try {
      final destDir = Directory(destPath);
      if (destDir.existsSync()) {
        destDir.deleteSync(recursive: true);
      }
      destDir.createSync(recursive: true);

      final srcDir = Directory(srcPath);
      final files = srcDir.listSync(recursive: true);

      String? basePath;
      for (var entity in files) {
        if (entity is File) {
          final pathLower = entity.path.toLowerCase();
          final nameLower = p.basename(entity.path).toLowerCase();
          if (pathLower.contains('__macosx') ||
              nameLower.startsWith('._') ||
              nameLower == '.ds_store') {
            continue;
          }
          if (entity.path.endsWith('.onnx') || entity.path.endsWith('.gguf')) {
            basePath = p.dirname(entity.path);
            break;
          }
        }
      }
      basePath ??= srcPath;

      final relativePaths = <String>[];
      final fileEntities = <String, File>{};

      for (var entity in files) {
        if (entity is File) {
          final normalizedPath = p.normalize(entity.path);
          final pathLower = normalizedPath.toLowerCase();
          final nameLower = p.basename(normalizedPath).toLowerCase();
          if (pathLower.contains('__macosx') ||
              nameLower.startsWith('._') ||
              nameLower == '.ds_store') {
            continue;
          }
          final normalizedBase = p.normalize(basePath);

          if (normalizedPath.startsWith(normalizedBase)) {
            var sub = normalizedPath.substring(normalizedBase.length);
            if (sub.startsWith('/') || sub.startsWith('\\')) {
              sub = sub.substring(1);
            }
            if (sub.isNotEmpty) {
              relativePaths.add(sub);
              fileEntities[sub] = entity;
            }
          }
        }
      }

      final importMap = resolveImportFiles(relativePaths, type);

      int completed = 0;
      int total = importMap.length;

      for (var entry in importMap.entries) {
        final srcRelPath = entry.key;
        final destRelPath = entry.value;
        final entity = fileEntities[srcRelPath];

        if (entity != null) {
          final destEntityPath = safeJoinWithin(destPath, destRelPath);
          File(destEntityPath).createSync(recursive: true);
          entity.copySync(destEntityPath);
        }

        completed++;
        if (total > 0) {
          sendPort.send({'type': 'progress', 'value': completed / total});
        }
      }

      final tokensFile = File(p.join(destPath, 'tokens.txt'));
      if (tokensFile.existsSync()) {
        final casing = ModelInfo.detectTokensCasing(tokensFile);
        final metaFile = File(p.join(destPath, 'metadata.json'));
        Map<String, dynamic> metaData = {};
        if (metaFile.existsSync()) {
          try {
            metaData =
                Map<String, dynamic>.from(jsonDecode(metaFile.readAsStringSync()));
          } catch (_) {}
        }
        metaData['casing'] = casing;
        metaFile.writeAsStringSync(jsonEncode(metaData));
      }

      sendPort.send({'type': 'success'});
    } catch (e) {
      sendPort.send({'type': 'error', 'message': e.toString()});
    }
  }

  /// Opens an archive from disk using file streams to avoid loading the whole
  /// compressed file into memory (critical on iOS with multi-GB model bundles).
  static Future<Archive> _decodeArchiveFromPath(
    String archivePath, {
    required List<Directory> tempDirs,
    required List<InputFileStream> openStreams,
  }) async {
    final pathLower = archivePath.toLowerCase();
    var decodePath = archivePath;

    Future<void> decompressToTempTar(
      void Function(InputStream input, OutputStream output) decodeStream,
    ) async {
      final tempDir = await Directory.systemTemp.createTemp('voice_archive_');
      tempDirs.add(tempDir);
      decodePath = p.join(tempDir.path, 'temp.tar');
      final input = InputFileStream(archivePath);
      final output = OutputFileStream(decodePath);
      try {
        decodeStream(input, output);
      } finally {
        await input.close();
        await output.close();
      }
    }

    if (pathLower.endsWith('.tar.gz') ||
        pathLower.endsWith('.tgz') ||
        (pathLower.endsWith('.gz') && !pathLower.endsWith('.tar.gz'))) {
      await decompressToTempTar(GZipDecoder().decodeStream);
    } else if (pathLower.endsWith('.tar.bz2') ||
        pathLower.endsWith('.tbz2') ||
        (pathLower.endsWith('.bz2') && !pathLower.endsWith('.tar.bz2'))) {
      await decompressToTempTar(BZip2Decoder().decodeStream);
    }

    final input = InputFileStream(decodePath);
    openStreams.add(input);

    if (pathLower.endsWith('.zip')) {
      return ZipDecoder().decodeStream(input);
    }
    if (pathLower.endsWith('.tar') ||
        pathLower.endsWith('.tar.gz') ||
        pathLower.endsWith('.tgz') ||
        pathLower.endsWith('.tar.bz2') ||
        pathLower.endsWith('.tbz2') ||
        pathLower.endsWith('.gz') ||
        pathLower.endsWith('.bz2')) {
      return TarDecoder().decodeStream(input);
    }
    await input.close();
    openStreams.remove(input);
    throw Exception('Unsupported archive format: ${p.extension(archivePath)}');
  }

  static Future<void> _writeArchiveFile(ArchiveFile file, String outPath) async {
    await File(outPath).parent.create(recursive: true);
    final output = OutputFileStream(outPath);
    try {
      file.writeContent(output, freeMemory: true);
    } finally {
      await output.close();
    }
  }

  static Future<void> _importArchiveWorker(_ArchiveIsolateParam param) async {
    final sendPort = param.sendPort;
    final archivePath = param.archivePath;
    final destPath = param.destPath;
    final type = param.type;

    if (type == 'llm') {
      final parentDir = Directory(p.dirname(destPath));
      if (!parentDir.existsSync()) {
        parentDir.createSync(recursive: true);
      }
    } else {
      final destDir = Directory(destPath);
      if (destDir.existsSync()) {
        destDir.deleteSync(recursive: true);
      }
      destDir.createSync(recursive: true);
    }

    final tempDirs = <Directory>[];
    final openStreams = <InputFileStream>[];
    Archive? archive;
    try {
      archive = await _decodeArchiveFromPath(
        archivePath,
        tempDirs: tempDirs,
        openStreams: openStreams,
      );

      String? basePath;
      for (final file in archive) {
        if (file.isFile) {
          final pathLower = file.name.toLowerCase();
          final nameLower = p.basename(file.name).toLowerCase();
          if (pathLower.contains('__macosx') ||
              nameLower.startsWith('._') ||
              nameLower == '.ds_store') {
            continue;
          }
          if (file.name.endsWith('.onnx') || file.name.endsWith('.gguf')) {
            basePath = p.dirname(file.name);
            break;
          }
        }
      }

      if (basePath == '.' || basePath == null) {
        basePath = '';
      } else {
        basePath = p.normalize(basePath);
        if (basePath == '.') {
          basePath = '';
        }
      }

      final relativePaths = <String>[];
      final archiveFiles = <String, ArchiveFile>{};

      for (final file in archive) {
        if (file.isFile) {
          final normalizedFilePath = p.normalize(file.name);
          final pathLower = normalizedFilePath.toLowerCase();
          final nameLower = p.basename(normalizedFilePath).toLowerCase();
          if (pathLower.contains('__macosx') ||
              nameLower.startsWith('._') ||
              nameLower == '.ds_store') {
            continue;
          }
          String relativePath = '';
          if (basePath.isEmpty) {
            relativePath = normalizedFilePath;
          } else {
            if (normalizedFilePath.startsWith(basePath)) {
              var sub = normalizedFilePath.substring(basePath.length);
              if (sub.startsWith('/') || sub.startsWith('\\')) {
                sub = sub.substring(1);
              }
              relativePath = sub;
            }
          }
          if (relativePath.isNotEmpty) {
            relativePaths.add(relativePath);
            archiveFiles[relativePath] = file;
          }
        }
      }

      final importMap = resolveImportFiles(relativePaths, type);

      if (type == 'llm') {
        final ggufEntry = importMap.entries.firstWhere(
          (e) => e.value.toLowerCase().endsWith('.gguf'),
          orElse: () => const MapEntry('', ''),
        );
        if (ggufEntry.key.isEmpty || archiveFiles[ggufEntry.key] == null) {
          throw Exception('No .gguf file found in archive.');
        }
        await _writeArchiveFile(archiveFiles[ggufEntry.key]!, destPath);
        sendPort.send({'type': 'progress', 'value': 1.0});
      } else {
        int completed = 0;
        int total = importMap.length;

        for (var entry in importMap.entries) {
          final srcRelPath = entry.key;
          final destRelPath = entry.value;
          final file = archiveFiles[srcRelPath];

          if (file != null) {
            final outPath = safeJoinWithin(destPath, destRelPath);
            await _writeArchiveFile(file, outPath);
          }

          completed++;
          if (total > 0) {
            sendPort.send({'type': 'progress', 'value': completed / total});
          }
        }
      }

      if (type != 'llm') {
        final tokensFile = File(p.join(destPath, 'tokens.txt'));
        if (tokensFile.existsSync()) {
          final casing = ModelInfo.detectTokensCasing(tokensFile);
          final metaFile = File(p.join(destPath, 'metadata.json'));
          Map<String, dynamic> metaData = {};
          if (metaFile.existsSync()) {
            try {
              metaData = Map<String, dynamic>.from(
                  jsonDecode(metaFile.readAsStringSync()));
            } catch (_) {}
          }
          metaData['casing'] = casing;
          metaFile.writeAsStringSync(jsonEncode(metaData));
        }
      }

      sendPort.send({'type': 'success'});
    } catch (e) {
      sendPort.send({'type': 'error', 'message': e.toString()});
    } finally {
      if (archive != null) {
        await archive.clear();
      }
      for (final stream in openStreams) {
        await stream.close();
      }
      for (final dir in tempDirs) {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      }
    }
  }

  static Future<void> _importLlmGgufWorker(_LlmGgufIsolateParam param) async {
    final sendPort = param.sendPort;
    final sourceFilePath = param.sourceFilePath;
    final destPath = param.destPath;

    try {
      final srcFile = File(sourceFilePath);
      if (!srcFile.existsSync()) {
        throw Exception('Source .gguf file not found: $sourceFilePath');
      }

      final destFile = File(destPath);
      if (destFile.existsSync()) {
        destFile.deleteSync();
      }
      destFile.createSync(recursive: true);

      final totalBytes = srcFile.lengthSync();
      if (totalBytes == 0) {
        srcFile.copySync(destPath);
        sendPort.send({'type': 'progress', 'value': 1.0});
      } else {
        final reader = srcFile.openRead();
        final sink = destFile.openWrite();
        int copied = 0;
        await for (final chunk in reader) {
          sink.add(chunk);
          copied += chunk.length;
          sendPort.send({'type': 'progress', 'value': copied / totalBytes});
        }
        await sink.close();
      }

      sendPort.send({'type': 'success'});
    } catch (e) {
      sendPort.send({'type': 'error', 'message': e.toString()});
    }
  }

  static Map<String, String> resolveImportFiles(
      List<String> srcPaths, String type) {
    final result = <String, String>{};

    final onnxFiles =
        srcPaths.where((path) => path.toLowerCase().endsWith('.onnx')).toList();

    List<String> encoders = [];
    List<String> decoders = [];
    List<String> joiners = [];
    List<String> convFrontends = [];
    List<String> models = [];

    for (final path in onnxFiles) {
      final name = p.basename(path).toLowerCase();
      if (name.startsWith('conv_frontend') ||
          name.startsWith('conv-frontend') ||
          name.startsWith('convfrontend')) {
        convFrontends.add(path);
      } else if (name.startsWith('encoder')) {
        encoders.add(path);
      } else if (name.startsWith('decoder')) {
        decoders.add(path);
      } else if (name.startsWith('joiner')) {
        joiners.add(path);
      } else if (name.startsWith('model') || type == 'tts') {
        models.add(path);
      }
    }

    String? selectBest(List<String> files, String type) {
      if (files.isEmpty) return null;
      if (type == 'tts') {
        final nonInt8Files = files.where((f) {
          final base = p.basename(f).toLowerCase();
          return !base.contains('.int8') && !base.contains('int8');
        }).toList();
        if (nonInt8Files.isNotEmpty) {
          return nonInt8Files.first;
        }
        return files.first;
      } else {
        final int8Files = files.where((f) {
          final base = p.basename(f).toLowerCase();
          return base.contains('.int8') || base.contains('int8');
        }).toList();
        if (int8Files.isNotEmpty) {
          return int8Files.first;
        }
        return files.first;
      }
    }

    final bestEncoder = selectBest(encoders, type);
    final bestDecoder = selectBest(decoders, type);
    final bestJoiner = selectBest(joiners, type);
    final bestConvFrontend = selectBest(convFrontends, type);

    if (type == 'asr') {
      if (bestConvFrontend != null) {
        result[bestConvFrontend] = 'conv_frontend.onnx';
      }
      if (bestEncoder != null) result[bestEncoder] = 'encoder.onnx';
      if (bestDecoder != null) result[bestDecoder] = 'decoder.onnx';
      if (bestJoiner != null) result[bestJoiner] = 'joiner.onnx';
    } else if (type == 'nmt') {
      if (bestEncoder != null) result[bestEncoder] = 'encoder.onnx';
      if (bestDecoder != null) {
        result[bestDecoder] = 'decoder.onnx';
        final decoderDataFile = srcPaths.firstWhere(
          (sp) => p.basename(sp) == 'decoder.onnx.data',
          orElse: () => '',
        );
        if (decoderDataFile.isNotEmpty) {
          result[decoderDataFile] = 'decoder.onnx.data';
        }
        final initFile = srcPaths.firstWhere(
          (sp) => p.basename(sp) == 'decoder_init.onnx',
          orElse: () => '',
        );
        if (initFile.isNotEmpty) {
          result[initFile] = 'decoder_init.onnx';
        }
      }
    } else if (type == 'tts') {
      if (bestEncoder != null && bestDecoder != null) {
        result[bestEncoder] = 'encoder.onnx';
        result[bestDecoder] = 'decoder.onnx';
      } else {
        final bestTtsModel = selectBest(onnxFiles, type);
        if (bestTtsModel != null) {
          result[bestTtsModel] = 'model.onnx';
        }
      }
    } else if (type == 'simulst') {
      for (final path in srcPaths) {
        final name = p.basename(path);
        final lower = name.toLowerCase();
        if (lower.endsWith('.json') ||
            lower.endsWith('.npz') ||
            lower.endsWith('.gguf') ||
            lower.endsWith('.onnx') ||
            lower.endsWith('.bin') ||
            lower.endsWith('.onnx.data')) {
          result[path] = name;
        }
      }
    }

    // Keep other resource files
    for (final path in srcPaths) {
      final name = p.basename(path).toLowerCase();
      final segments = p.split(p.normalize(path));

      if (segments.contains('tokenizer')) {
        final idx = segments.indexOf('tokenizer');
        final subPath = p.joinAll(segments.sublist(idx));
        result[path] = subPath;
      } else if (name == 'merges.txt' ||
          name == 'tokenizer_config.json' ||
          name == 'tokenizer.json') {
        result[path] = name;
      } else if (name == 'tokens.txt') {
        result[path] = 'tokens.txt';
      } else if (name == 'vocab.json') {
        result[path] = 'vocab.json';
      } else if (name == 'source.spm') {
        result[path] = 'source.spm';
      } else if (name == 'target.spm') {
        result[path] = 'target.spm';
      } else if (name == 'config.json') {
        result[path] = 'config.json';
      } else if (name == 'chat_template.json') {
        result[path] = 'chat_template.json';
      } else if (name.endsWith('.gguf')) {
        result[path] = name;
      } else if (name == 'lexicon.txt') {
        result[path] = 'lexicon.txt';
      } else if (name.endsWith('.fst')) {
        result[path] = name;
      } else if (segments.contains('dict')) {
        final idx = segments.indexOf('dict');
        final subPath = p.joinAll(segments.sublist(idx));
        result[path] = subPath;
      } else if (segments.contains('espeak-ng-data')) {
        final idx = segments.indexOf('espeak-ng-data');
        final subPath = p.joinAll(segments.sublist(idx));
        result[path] = subPath;
      }
    }

    return result;
  }
}

class _ArchiveIsolateParam {
  final SendPort sendPort;
  final String archivePath;
  final String destPath;
  final String type;

  _ArchiveIsolateParam({
    required this.sendPort,
    required this.archivePath,
    required this.destPath,
    required this.type,
  });
}

class _DirectoryIsolateParam {
  final SendPort sendPort;
  final String srcPath;
  final String destPath;
  final String type;

  _DirectoryIsolateParam({
    required this.sendPort,
    required this.srcPath,
    required this.destPath,
    required this.type,
  });
}

class _LlmGgufIsolateParam {
  final SendPort sendPort;
  final String sourceFilePath;
  final String destPath;

  _LlmGgufIsolateParam({
    required this.sendPort,
    required this.sourceFilePath,
    required this.destPath,
  });
}
