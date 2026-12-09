import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:voice_app/models/model_importer.dart';

void main() {
  group('ModelImporter.safeJoinWithin', () {
    late Directory rootDir;

    setUp(() {
      rootDir = Directory.systemTemp.createTempSync('voicehub_zipslip_test_');
    });

    tearDown(() {
      if (rootDir.existsSync()) {
        rootDir.deleteSync(recursive: true);
      }
    });

    test('allows valid nested relative paths inside rootDir', () {
      final resolved =
          ModelImporter.safeJoinWithin(rootDir.path, 'sub/dir/model.onnx');
      final expected = p.canonicalize(
        p.join(rootDir.path, 'sub', 'dir', 'model.onnx'),
      );
      expect(resolved, expected);
      expect(p.isWithin(p.canonicalize(rootDir.path), resolved), isTrue);
    });

    test('allows redundant internal traversal that stays within rootDir', () {
      final resolved =
          ModelImporter.safeJoinWithin(rootDir.path, 'a/b/../c/tokens.txt');
      expect(
        resolved,
        p.canonicalize(p.join(rootDir.path, 'a', 'c', 'tokens.txt')),
      );
    });

    test('rejects direct parent traversal (../escape)', () {
      expect(
        () => ModelImporter.safeJoinWithin(rootDir.path, '../escape.txt'),
        throwsException,
      );
    });

    test('rejects nested parent traversal (a/../../escape)', () {
      expect(
        () => ModelImporter.safeJoinWithin(rootDir.path, 'a/../../escape.txt'),
        throwsException,
      );
    });

    test('rejects absolute paths outside rootDir', () {
      expect(
        () => ModelImporter.safeJoinWithin(rootDir.path, '/etc/passwd'),
        throwsException,
      );
    });
  });

  group('ModelImporter.resolveImportFiles', () {
    test('ASR prefers int8 onnx weights and preserves tokens + tokenizer dir',
        () {
      final map = ModelImporter.resolveImportFiles([
        'encoder-epoch-99.onnx',
        'encoder-epoch-99.int8.onnx',
        'decoder-epoch-99.onnx',
        'decoder-epoch-99.int8.onnx',
        'joiner-epoch-99.onnx',
        'joiner-epoch-99.int8.onnx',
        'conv_frontend.onnx',
        'tokens.txt',
        'sub/tokenizer/vocab.json',
      ], 'asr');

      expect(map['encoder-epoch-99.int8.onnx'], 'encoder.onnx');
      expect(map['decoder-epoch-99.int8.onnx'], 'decoder.onnx');
      expect(map['joiner-epoch-99.int8.onnx'], 'joiner.onnx');
      expect(map['conv_frontend.onnx'], 'conv_frontend.onnx');
      expect(map['tokens.txt'], 'tokens.txt');
      expect(map['sub/tokenizer/vocab.json'], p.join('tokenizer', 'vocab.json'));
      expect(map.containsKey('encoder-epoch-99.onnx'), isFalse);
    });

    test('NMT maps encoder, decoder, decoder_init, external data, and spm files',
        () {
      final map = ModelImporter.resolveImportFiles([
        'encoder_model.onnx',
        'decoder_model.onnx',
        'decoder.onnx.data',
        'decoder_init.onnx',
        'vocab.json',
        'source.spm',
        'target.spm',
        'config.json',
      ], 'nmt');

      expect(map['encoder_model.onnx'], 'encoder.onnx');
      expect(map['decoder_model.onnx'], 'decoder.onnx');
      expect(map['decoder.onnx.data'], 'decoder.onnx.data');
      expect(map['decoder_init.onnx'], 'decoder_init.onnx');
      expect(map['vocab.json'], 'vocab.json');
      expect(map['source.spm'], 'source.spm');
      expect(map['target.spm'], 'target.spm');
      expect(map['config.json'], 'config.json');
    });

    test('TTS prefers non-int8 model and preserves espeak-ng-data & dict', () {
      final map = ModelImporter.resolveImportFiles([
        'vits-zh.int8.onnx',
        'vits-zh.onnx',
        'tokens.txt',
        'lexicon.txt',
        'bundle/espeak-ng-data/phontab',
        'bundle/dict/jieba.dict.utf8',
      ], 'tts');

      expect(map['vits-zh.onnx'], 'model.onnx');
      expect(map.containsKey('vits-zh.int8.onnx'), isFalse);
      expect(map['tokens.txt'], 'tokens.txt');
      expect(map['lexicon.txt'], 'lexicon.txt');
      expect(
        map['bundle/espeak-ng-data/phontab'],
        p.join('espeak-ng-data', 'phontab'),
      );
      expect(
        map['bundle/dict/jieba.dict.utf8'],
        p.join('dict', 'jieba.dict.utf8'),
      );
    });

    test('SimulST preserves gguf, onnx, npz, bin, and json assets by basename',
        () {
      final map = ModelImporter.resolveImportFiles([
        'export/speechllm_meta.json',
        'export/llm-q4.gguf',
        'export/encoder.onnx',
        'export/encoder.onnx.data',
        'export/special_token_input_patch.npz',
        'export/extra.bin',
        'export/README.md',
      ], 'simulst');

      expect(map['export/speechllm_meta.json'], 'speechllm_meta.json');
      expect(map['export/llm-q4.gguf'], 'llm-q4.gguf');
      expect(map['export/encoder.onnx'], 'encoder.onnx');
      expect(map['export/encoder.onnx.data'], 'encoder.onnx.data');
      expect(
        map['export/special_token_input_patch.npz'],
        'special_token_input_patch.npz',
      );
      expect(map['export/extra.bin'], 'extra.bin');
      expect(map.containsKey('export/README.md'), isFalse);
    });
  });
}
