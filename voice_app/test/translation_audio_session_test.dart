import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/translation_audio_session.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('voicehub/duplex_audio');
  const codec = StandardMethodCodec();

  Future<void> emit(String type, Map<Object?, Object?> arguments) async {
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall(type, arguments)),
      (_) {},
    );
  }

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('drains PCM16LE tail before switching and ignores previous-turn events',
      () async {
    final ids = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final idsForCall = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'startCapture':
          ids.add(idsForCall);
          break;
        case 'stopCapture':
          await emit('pcm', {
            ...idsForCall,
            'data': Uint8List.fromList([0x00, 0x80, 0x00, 0x40]),
          });
          await emit('captureEnded', idsForCall);
          break;
      }
      return null;
    });

    final session = TranslationAudioSession();
    addTearDown(session.close);
    final leftSamples = <double>[];
    final rightSamples = <double>[];
    Future<TranslationRecording> startTurn(List<double> samples) =>
        session.startRecording(
          useTts: true,
          asr: AsrService(),
          onPoll: (_) {},
          onSamples: samples.addAll,
        );

    final left = await startTurn(leftSamples);
    await left.finish(drain: true);
    expect(leftSamples, [-1.0, 0.5]);

    final right = await startTurn(rightSamples);
    await emit('pcm', {
      ...ids.first,
      'data': Uint8List.fromList([0x00, 0xc0]),
    });
    await emit('captureEnded', {...ids.first, 'error': 'Old event'});
    await emit('pcm', {
      ...ids.last,
      'data': Uint8List.fromList([0x00, 0x20]),
    });
    await right.finish(drain: true);

    expect(leftSamples, [-1.0, 0.5]);
    expect(rightSamples, [0.25, -1.0, 0.5]);
    expect(await right.ended, isNull);
  });

  test('reports a route interruption and finishes without another stop call',
      () async {
    final methods = <String>[];
    late Map<Object?, Object?> ids;
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      ids = Map<Object?, Object?>.from(call.arguments as Map);
      return null;
    });

    final session = TranslationAudioSession();
    addTearDown(session.close);
    final recording = await session.startRecording(
      useTts: true,
      asr: AsrService(),
      onPoll: (_) {},
      onSamples: (_) {},
    );
    await emit('captureEnded', {...ids, 'error': 'Route changed'});
    expect(await recording.ended, 'Route changed');
    await recording.finish(drain: true);
    expect(methods, ['startCapture']);
  });
}
