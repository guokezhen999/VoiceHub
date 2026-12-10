# voice_app

A new Flutter project.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.

## Acoustic echo cancellation (AEC)

On iOS and macOS, Cascade Translation and Dual Dialogue use the local
`voice_duplex_audio` plugin when TTS is enabled. It plays synthesized WAVs
through the same voice-processing engine that captures the microphone, and sends
16 kHz mono PCM16LE to ASR and recording history. If the audio route is
interrupted, start a new recording. If echo-cancelled recording cannot start,
turn off TTS to continue with text-only translation.

To verify AEC, use the built-in speaker on a physical iPhone and Mac. At the
same speaker volume and mic distance, compare a debug run with voice processing
bypassed against a normal run. With the speaker playing translated speech and
no one talking, verify that no new ASR segment or TTS loop appears. Then speak
during playback and check that ASR still captures your speech. Also check that
switching dialogue sides preserves the old side's final words, that stopping the
mic lets playback finish, and that changing routes or leaving the screen
releases the microphone.
