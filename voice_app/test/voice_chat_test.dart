import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_app/controllers/voice_chat_controller.dart';
import 'package:voice_app/ffi/voice_engine_ffi_bridge.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/chat_history_store.dart';
import 'package:voice_app/services/llama_chat_service.dart';
import 'package:voice_app/services/nmt_service_common.dart';
import 'package:voice_app/services/translation_audio_session.dart';
import 'package:voice_app/services/tts_playback_queue.dart';
import 'package:voice_app/services/tts_service.dart';
import 'package:voice_app/services/voice_reply_chunker.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final ggufPath = Platform.environment['VOICEHUB_TEST_GGUF'];

  test('native chat worker acknowledges cancellation and reuses the model',
      () async {
    final chat = LlamaChatService();
    addTearDown(chat.release);
    await chat.loadModel(
      ModelInfo(
          name: 'Test GGUF', language: 'en', path: ggufPath!, type: 'llm'),
      enableThinking: false,
      requireCancellable: true,
    );
    final reply = chat.startCancellableReply(const [
      ChatMessage(role: 'user', content: 'Write a detailed story about a fox.'),
    ]);
    await reply.partials.first;
    reply.cancel();
    expect((await reply.done).cancelled, isTrue);
    expect(chat.isLoaded, isTrue);

    final next = chat.startCancellableReply(const [
      ChatMessage(role: 'user', content: 'Say hello in one sentence.'),
    ]);
    await next.partials.drain<void>();
    final result = await next.done;
    expect(result.error, isNull);
    expect(result.text, isNotEmpty);
  }, skip: !Platform.isMacOS || ggufPath == null);

  test('voice chunks stream once, omit thinking, and flush the tail', () {
    final chunker = VoiceReplyChunker();
    String clean(String snapshot) => VoiceReplyChunker.visibleText(snapshot);
    expect(clean('<think>Internal. No'), isEmpty);
    expect(clean('<thi'), isEmpty);
    expect(clean('</think>'), isEmpty);
    expect(chunker.take(clean('<think>Internal.</think>Hello!')), ['Hello!']);
    expect(chunker.take(clean('Hello! The value is 3.')), isEmpty);
    expect(chunker.take(clean('Hello! The value is 3.14. ')),
        ['The value is 3.14.']);
    expect(
        chunker.take(clean('Hello! The value is 3.14. Last words'),
            isFinal: true),
        ['Last words']);
    expect(VoiceReplyChunker().take(List.filled(64, '🎙').join()).single.runes,
        hasLength(64));
  });

  test(
      'VAD onset interrupts playback and waits for native cancellation acknowledgement',
      () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.start();
    rig.audio
        .poll(speaking: true, partial: 'first draft', finalized: ['first']);
    expect(rig.chat.requests, isEmpty);
    rig.audio.poll(finalized: ['question']);
    final old = rig.chat.requests.single;
    old.partials.add('First sentence! More will follow');
    await _settle();
    expect(rig.tts.jobs.single.text, 'First sentence!');
    rig.tts.jobs.single.complete();
    await _settle();
    expect(rig.audio.backend.paths, ['First sentence!']);
    expect(rig.controller.isListening, isTrue);
    expect(rig.controller.isPlaying, isTrue);
    expect(old.done.isCompleted, isFalse);

    rig.audio.poll(speaking: true, partial: 'changing the topic');
    expect(rig.audio.backend.stops, 1);
    expect(old.cancelled, isTrue);
    expect(rig.audio.closed, isFalse);
    rig.audio.poll(finalized: ['second question']);
    rig.audio.poll(speaking: true);
    rig.audio.poll(finalized: ['more detail']);
    old.partials.add('This late sentence must not play!');
    await _settle();
    expect(rig.chat.requests, hasLength(1));
    expect(rig.tts.jobs, hasLength(1));

    old.finish('The old reply must not become context.');
    await _settle();
    expect(rig.chat.requests, hasLength(2));
    expect(rig.chat.contexts.last.map((message) => message.content),
        ['first question\nsecond question\nmore detail']);
    expect(rig.controller.messages[1].isInterrupted, isTrue);

    rig.chat.requests.last.finish('New answer without punctuation');
    await _settle();
    rig.tts.jobs.last.complete();
    await _settle();
    expect(rig.audio.backend.paths,
        ['First sentence!', 'New answer without punctuation']);
    rig.audio.backend.playbacks.last.complete();
    await _settle();
    expect(rig.controller.messages.last.text, 'New answer without punctuation');
    expect(rig.history.last.kind, ChatHistoryKind.voice);
    expect(rig.history.last.messages[1].isInterrupted, isTrue);
  });

  test('an interruption during synthesis discards late WAV and queued chunks',
      () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.start();
    rig.audio.poll(finalized: ['old user']);
    final old = rig.chat.requests.single;
    old.partials.add('One! Two!');
    await _settle();
    expect(rig.tts.jobs.single.text, 'One!');
    rig.audio.poll(speaking: true);
    rig.audio.poll(finalized: ['new user']);
    old.finish('One! Two!');
    await _settle();

    rig.chat.requests.last.finish('New!');
    await _settle();
    expect(rig.tts.jobs.map((job) => job.text), ['One!']);
    rig.tts.jobs.first.complete();
    await _settle();
    expect(rig.tts.discarded, ['One!']);
    expect(rig.tts.jobs.map((job) => job.text), ['One!', 'New!']);
    expect(rig.audio.backend.paths, isEmpty);
    rig.tts.jobs.last.complete();
    await _settle();
    expect(rig.audio.backend.paths, ['New!']);
  });

  test('noise can cut off generation without creating a turn or resuming it',
      () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.start();
    rig.audio.poll(finalized: ['hello']);
    final reply = rig.chat.requests.single;
    rig.audio.poll(speaking: true, partial: 'not final');
    expect(reply.cancelled, isTrue);
    expect(rig.controller.isListening, isTrue);
    rig.audio.poll(finalized: [' ', '']);
    reply.finish('Late!');
    await _settle();
    expect(rig.chat.requests, hasLength(1));
    expect(rig.tts.jobs, isEmpty);
    expect(rig.controller.messages.map((message) => message.text), ['hello']);
  });

  test('route interruption stops the session and ignores stale capture events',
      () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.start();
    rig.audio.poll(finalized: ['hello']);
    final reply = rig.chat.requests.single;
    rig.audio.capture.end.complete('Audio route changed');
    await _settle();
    expect(rig.audio.closed, isTrue);
    expect(rig.controller.isListening, isFalse);
    expect(reply.cancelled, isTrue);
    reply.finish('Late!');
    await rig.controller.stop();
    expect(rig.controller.state, VoiceChatState.idle);
    expect(rig.controller.error, 'Audio route changed');
    rig.audio.poll(finalized: ['stale']);
    expect(rig.chat.requests, hasLength(1));
  });

  test('stop during model loading closes audio without ever starting capture',
      () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    rig.chat.loading = Completer<void>();
    final starting = rig.start();
    await _settle();
    final stopping = rig.controller.stop();
    expect(rig.audio.closed, isTrue);
    rig.chat.loading!.complete();
    await Future.wait([starting, stopping]);
    expect(rig.audio.captureStarts, 0);
    expect(rig.controller.state, VoiceChatState.idle);
  });

  test('voice history is separate and existing history defaults to text',
      () async {
    final root =
        await Directory.systemTemp.createTemp('voicehub_voice_history_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await root.delete(recursive: true);
    });
    final now = DateTime.now().toUtc();
    final legacy = ChatHistorySession.fromJson({
      'id': 'legacy',
      'createdAt': now.toIso8601String(),
      'updatedAt': now.toIso8601String(),
      'messages': [
        {'role': 'assistant', 'text': 'Complete'}
      ],
    });
    final voice = ChatHistorySession(
      id: 'voice',
      kind: ChatHistoryKind.voice,
      createdAt: now,
      updatedAt: now,
      firstUserMessage: 'Hello',
      messages: const [
        ChatHistoryMessage(
            role: 'assistant', text: 'Partial', isInterrupted: true)
      ],
    );
    await ChatHistoryStore.save(legacy);
    await ChatHistoryStore.save(voice);
    expect((await ChatHistoryStore.list(kind: ChatHistoryKind.text)).single.id,
        'legacy');
    expect((await ChatHistoryStore.list(kind: ChatHistoryKind.voice)).single.id,
        'voice');
    expect(
        (await ChatHistoryStore.load('voice'))!.messages.single.isInterrupted,
        isTrue);
    expect(
        (await ChatHistoryStore.load('legacy'))!.messages.single.isInterrupted,
        isFalse);
  });
}

Future<void> _settle() => Future<void>.delayed(Duration.zero);

class _Rig {
  final audio = _TestAudio();
  final chat = _TestChat();
  final tts = _TestTts();
  final history = <ChatHistorySession>[];
  late final controller = VoiceChatController(
    asr: _TestAsr(),
    chat: chat,
    tts: tts,
    createAudio: () => audio,
    saveHistory: (session) async => history.add(session),
  );

  Future<void> start() => controller.start(
        language: 'en',
        asrModel: _TestAsrModel(),
        chatModel:
            ModelInfo(name: 'Chat', language: 'en', path: '', type: 'llm'),
        ttsModel: ModelInfo(name: 'TTS', language: 'en', path: '', type: 'tts'),
      );

  Future<void> dispose() async {
    for (final request in chat.requests) {
      if (!request.done.isCompleted) request.finish('');
    }
    for (final job in tts.jobs) {
      if (!job.result.isCompleted) job.complete();
    }
    await controller.stop();
    controller.dispose();
  }
}

class _TestAsrModel extends ModelInfo {
  _TestAsrModel()
      : super(name: 'Streaming', language: 'en', path: '', type: 'asr');

  @override
  bool get isStreamingASR => true;
}

class _TestAsr extends AsrService {
  @override
  Future<void> initialize(ModelInfo model) async {}
}

class _TestAudio extends TranslationAudioSession {
  final capture = _TestRecording();
  final backend = _TestPlayback();
  void Function(VoiceEnginePollResult)? onPoll;
  bool closed = false;
  int captureStarts = 0;

  @override
  bool get supportsDuplex => true;

  @override
  TtsPlaybackBackend get playbackBackend => backend;

  @override
  Future<bool> requestPermission({required bool useTts}) async => useTts;

  @override
  Future<TranslationRecording> startRecording({
    required bool useTts,
    required AsrService asr,
    required void Function(VoiceEnginePollResult) onPoll,
    required void Function(Float32List) onSamples,
  }) async {
    this.onPoll = onPoll;
    captureStarts++;
    return capture;
  }

  void poll(
      {bool speaking = false,
      String partial = '',
      List<String> finalized = const []}) {
    onPoll?.call(VoiceEnginePollResult(
      speaking: speaking,
      partial: partial,
      finalized: finalized,
      segments: const [],
    ));
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!capture.end.isCompleted) capture.end.complete(null);
    await super.close();
  }
}

class _TestRecording implements TranslationRecording {
  final end = Completer<String?>();

  @override
  Future<String?> get ended => end.future;

  @override
  Future<void> cancel() async {}

  @override
  Future<void> finish({required bool drain}) => cancel();
}

class _TestChat extends LlamaChatService {
  final requests = <_TestRequest>[];
  final contexts = <List<ChatMessage>>[];
  Completer<void>? loading;

  @override
  Future<void> loadModel(
    ModelInfo modelInfo, {
    String systemPrompt = '',
    int nCtx = 2048,
    int maxTokens = 1024,
    int numThreads = 4,
    int nGpuLayers = -1,
    bool enableThinking = true,
    bool requireCancellable = false,
  }) async =>
      loading?.future;

  @override
  CancellableChatReply startCancellableReply(List<ChatMessage> messages) {
    final request = _TestRequest();
    requests.add(request);
    contexts.add(messages);
    return request.reply;
  }
}

class _TestRequest {
  final partials = StreamController<String>();
  final done = Completer<ChatReplyResult>();
  bool cancelled = false;

  CancellableChatReply get reply =>
      CancellableChatReply(partials.stream, done.future, () {
        if (!done.isCompleted) cancelled = true;
      });

  void finish(String text) {
    unawaited(partials.close());
    done.complete((text: text, error: null, cancelled: false));
  }
}

class _TestPlayback implements TtsPlaybackBackend {
  final paths = <String>[];
  final playbacks = <Completer<void>>[];
  int stops = 0;

  @override
  Future<void> playWav(String path) {
    paths.add(path);
    final playback = Completer<void>();
    playbacks.add(playback);
    return playback.future;
  }

  @override
  Future<void> stop() async => stops++;
}

class _TestTts extends TtsService {
  final jobs = <_TestTtsJob>[];
  final discarded = <String>[];

  @override
  bool get isInitialized => true;

  @override
  Future<void> initialize(ModelInfo model) async {}

  @override
  Future<void> discardTemporaryWav(String path) async => discarded.add(path);

  @override
  Future<TtsSynthesisResult> synthesize({
    required String text,
    required ModelInfo model,
    required int speakerId,
    required double speed,
    String prefix = 'tts',
    String suffix = '',
    int Function(Float32List, double)? onProgress,
  }) {
    final job = _TestTtsJob(text);
    jobs.add(job);
    return job.result.future;
  }
}

class _TestTtsJob {
  _TestTtsJob(this.text);

  final String text;
  final result = Completer<TtsSynthesisResult>();

  void complete() => result.complete(TtsSynthesisResult(
        wavPath: text,
        elapsedSec: 0,
        audioDurationSec: 1,
        rtf: 0,
      ));
}
