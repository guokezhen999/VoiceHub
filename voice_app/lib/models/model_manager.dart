import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:voice_app/models/model_importer.dart';
import 'package:voice_app/models/model_info.dart';

export 'language_manager.dart';
export 'model_info.dart';

class ModelManager {
  static final ValueNotifier<int> changeNotifier = ValueNotifier<int>(0);

  static void notifyChange() {
    changeNotifier.value++;
  }

  static Future<Directory> getModelsRoot() async {
    final appSupport = await getApplicationSupportDirectory();
    final root = Directory(p.join(appSupport.path, 'models'));
    if (!root.existsSync()) {
      root.createSync(recursive: true);
    }
    return root;
  }

  static Future<Directory> getTypeRoot(String type) async {
    final root = await getModelsRoot();
    final typeRoot = Directory(p.join(root.path, type));
    if (!typeRoot.existsSync()) {
      typeRoot.createSync(recursive: true);
    }
    return typeRoot;
  }

  static Future<List<ModelInfo>> getModels(String type) async {
    final typeRoot = await getTypeRoot(type);
    final List<ModelInfo> models = [];

    if (!typeRoot.existsSync()) return models;

    try {
      if (type == 'simulst') {
        final modelEntities = typeRoot.listSync(recursive: false);
        for (var modelEntity in modelEntities) {
          if (modelEntity is Directory) {
            final modelName = p.basename(modelEntity.path);
            final modelInfo = ModelInfo(
              name: modelName,
              language: 'multi',
              path: modelEntity.path,
              type: type,
            );
            if (modelInfo.isValid) {
              models.add(modelInfo);
            }
          }
        }
      } else if (type == 'llm') {
        final modelEntities = typeRoot.listSync(recursive: false);
        final Set<String> seenModelNames = {};

        for (var modelEntity in modelEntities) {
          if (modelEntity is File && modelEntity.path.endsWith('.gguf')) {
            final modelName = p.basenameWithoutExtension(modelEntity.path);
            if (!seenModelNames.contains(modelName)) {
              seenModelNames.add(modelName);
              final modelInfo = ModelInfo(
                name: modelName,
                language: 'multi',
                path: modelEntity.path,
                type: type,
              );
              if (modelInfo.isValid) {
                models.add(modelInfo);
              }
            }
          }
        }

        for (var modelEntity in modelEntities) {
          if (modelEntity is Directory) {
            final modelName = p.basename(modelEntity.path);
            if (!seenModelNames.contains(modelName)) {
              seenModelNames.add(modelName);
              final modelInfo = ModelInfo(
                name: modelName,
                language: 'multi',
                path: modelEntity.path,
                type: type,
              );
              if (modelInfo.isValid) {
                models.add(modelInfo);
              }
            }
          }
        }
      } else {
        final langEntities = typeRoot.listSync(recursive: false);
        for (var langEntity in langEntities) {
          if (langEntity is Directory) {
            final language = p.basename(langEntity.path);
            final modelEntities = langEntity.listSync(recursive: false);
            for (var modelEntity in modelEntities) {
              if (modelEntity is Directory) {
                final modelName = p.basename(modelEntity.path);
                final modelInfo = ModelInfo(
                  name: modelName,
                  language: language,
                  path: modelEntity.path,
                  type: type,
                );
                if (modelInfo.isValid) {
                  models.add(modelInfo);
                }
              }
            }
          }
        }
      }
    } catch (e) {
      print('Error scanning models: $e');
    }

    return models;
  }

  static Future<void> importModelFromDirectory({
    required String srcPath,
    required String type,
    required String language,
    required String modelName,
    Function(double)? onProgress,
  }) async {
    final typeRoot = await getTypeRoot(type);
    final destPath = (type == 'llm' || type == 'simulst')
        ? p.join(typeRoot.path, modelName)
        : p.join(typeRoot.path, language, modelName);

    await ModelImporter.importDirectory(
      srcPath: srcPath,
      destPath: destPath,
      type: type,
      onProgress: onProgress,
    );

    ModelInfo.invalidateCache(destPath);
    notifyChange();
  }

  static Future<void> importModelFromArchive({
    required String archivePath,
    required String type,
    required String language,
    required String modelName,
    Function(double)? onProgress,
  }) async {
    final typeRoot = await getTypeRoot(type);
    final String destPath = type == 'llm'
        ? p.join(
            typeRoot.path,
            modelName.toLowerCase().endsWith('.gguf')
                ? modelName
                : '$modelName.gguf',
          )
        : type == 'simulst'
            ? p.join(typeRoot.path, modelName)
            : p.join(typeRoot.path, language, modelName);

    await ModelImporter.importArchive(
      archivePath: archivePath,
      destPath: destPath,
      type: type,
      onProgress: onProgress,
    );

    ModelInfo.invalidateCache(destPath);
    notifyChange();
  }

  /// Import a single .gguf file as an LLM model.
  /// Copies the source file to models/llm/{modelName}.gguf.
  static Future<void> importLlmGgufFile({
    required String sourceFilePath,
    required String modelName,
    Function(double)? onProgress,
  }) async {
    final typeRoot = await getTypeRoot('llm');
    final fileName = modelName.toLowerCase().endsWith('.gguf')
        ? modelName
        : '$modelName.gguf';
    final destPath = p.join(typeRoot.path, fileName);

    await ModelImporter.importLlmGguf(
      sourceFilePath: sourceFilePath,
      destPath: destPath,
      onProgress: onProgress,
    );

    ModelInfo.invalidateCache(destPath);
    notifyChange();
  }

  static Future<void> deleteModel(ModelInfo model) async {
    final file = File(model.path);
    if (file.existsSync()) {
      await file.delete();
    } else {
      final dir = Directory(model.path);
      if (dir.existsSync()) {
        await dir.delete(recursive: true);
      }
    }
    ModelInfo.invalidateCache(model.path);
    notifyChange();
  }

  static Future<void> renameModel(ModelInfo model, String newName) async {
    if (model.type == 'llm' && model.path.endsWith('.gguf')) {
      final file = File(model.path);
      if (!file.existsSync()) {
        throw Exception('Model file does not exist.');
      }
      final parentPath = p.dirname(model.path);
      final newPath = p.join(parentPath, '$newName.gguf');
      final newFile = File(newPath);
      if (newFile.existsSync()) {
        throw Exception('A model named "$newName" already exists.');
      }
      await file.rename(newPath);
      ModelInfo.invalidateCache(model.path);
      ModelInfo.invalidateCache(newPath);
      notifyChange();
      return;
    }

    final oldDir = Directory(model.path);
    if (!oldDir.existsSync()) {
      throw Exception('Model directory does not exist.');
    }

    final parentPath = p.dirname(model.path);
    final newPath = p.join(parentPath, newName);
    final newDir = Directory(newPath);

    if (newDir.existsSync()) {
      throw Exception('A model named "$newName" already exists.');
    }

    await oldDir.rename(newPath);
    ModelInfo.invalidateCache(model.path);
    ModelInfo.invalidateCache(newPath);
    notifyChange();
  }

  static Future<void> ensureEspeakDataExtractor() async {
    final appSupport = await getApplicationSupportDirectory();
    final espeakDir = Directory(p.join(appSupport.path, 'espeak-ng-data'));
    final sentinelFile = File(p.join(espeakDir.path, '.complete'));

    if (espeakDir.existsSync() && sentinelFile.existsSync()) {
      return; // Already extracted successfully
    }

    if (espeakDir.existsSync()) {
      try {
        await espeakDir.delete(recursive: true);
      } catch (e) {
        print('Failed to delete incomplete espeak-ng-data directory: $e');
      }
    }

    try {
      final bytes = await rootBundle.load('assets/espeak-ng-data.zip');
      final archiveBytes = bytes.buffer
          .asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
      // Extract ZIP archive on a background isolate so cold start never stalls UI.
      await ModelImporter.extractZipBytesInIsolate(
        archiveBytes: archiveBytes,
        destRootPath: appSupport.path,
        sentinelPath: sentinelFile.path,
      );
      print('espeak-ng-data extracted successfully to ${espeakDir.path}');
    } catch (e) {
      print('Failed to extract espeak-ng-data: $e');
    }
  }

  static Future<String> ensureSileroVad() async {
    final appSupport = await getApplicationSupportDirectory();
    final file = File(p.join(appSupport.path, 'silero_vad.onnx'));
    if (file.existsSync()) {
      return file.path;
    }

    try {
      final bytes = await rootBundle.load('assets/silero_vad.onnx');
      final list =
          bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
      await file.create(recursive: true);
      await file.writeAsBytes(list);
      print('silero_vad.onnx extracted successfully to ${file.path}');
    } catch (e) {
      print('Failed to extract silero_vad.onnx: $e');
    }
    return file.path;
  }
}
