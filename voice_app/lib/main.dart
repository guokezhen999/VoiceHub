import 'dart:ui' show AppExitResponse;

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/services/advanced_settings.dart';
import 'package:voice_app/services/asr_service.dart';
import 'package:voice_app/services/llama_chat_service.dart';
import 'package:voice_app/services/llama_nmt_service.dart';
import 'package:voice_app/services/native_nmt_service.dart';
import 'package:voice_app/services/simulst_service.dart';
import 'package:voice_app/services/vad_settings.dart';
import 'package:voice_app/ui/screens/asr_screen.dart';
import 'package:voice_app/ui/screens/audio_file_transcription_screen.dart';
import 'package:voice_app/ui/screens/cascade_translation_screen.dart';
import 'package:voice_app/ui/screens/chat_screen.dart';
import 'package:voice_app/ui/screens/dual_dialogue_screen.dart';
import 'package:voice_app/ui/screens/simultaneous_translation_screen.dart';
import 'package:voice_app/ui/screens/translation_screen.dart';
import 'package:voice_app/ui/screens/tts_screen.dart';
import 'package:voice_app/ui/screens/voice_chat_screen.dart';
import 'package:voice_app/ui/widgets/grid_menu_card.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/ui/widgets/settings/settings_sheet.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await Future.wait([
      LanguageManager.load(),
      VadSettings.load(),
      AdvancedSettings.load(),
    ]);
  } catch (e) {
    debugPrint('Settings load failed: $e');
  }
  HardwareKeyboard.instance.clearState();

  try {
    await AudioPlayer.global.setGlobalAudioContext(AudioContext(
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.playback,
        options: const [
          AVAudioSessionOptions.mixWithOthers,
        ],
      ),
    ));
  } catch (e) {
    debugPrint('setGlobalAudioContext failed: $e');
  }

  try {
    await ModelManager.ensureEspeakDataExtractor();
  } catch (e) {
    debugPrint('ensureEspeakDataExtractor failed: $e');
  }
  try {
    await NativeNmtService.init();
  } catch (e) {
    debugPrint('NativeNmtService.init failed: $e');
  }
  try {
    await LlamaNmtService.init();
  } catch (e) {
    debugPrint('LlamaNmtService.init failed: $e');
  }
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({Key? key}) : super(key: key);

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final AppLifecycleListener _lifecycleListener;

  @override
  void initState() {
    super.initState();
    // Release all Metal/GPU native engines cleanly before process exit.
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        await Future.wait([
          LlamaNmtService.releaseAll(),
          LlamaChatService.releaseAll(),
          AsrService.releaseAll(),
          SimulstService.releaseAll(),
        ]);
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void dispose() {
    _lifecycleListener.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Voice Hub',
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      builder: (context, child) {
        final mediaQuery = MediaQuery.of(context);
        return MediaQuery(
          data: mediaQuery.copyWith(
            textScaler: mediaQuery.textScaler.clamp(
              minScaleFactor: 0.85,
              maxScaleFactor: 1.15,
            ),
          ),
          child: child!,
        );
      },
      home: const MyHomePage(title: 'Voice Hub'),
    );
  }
}

class MyHomePage extends StatefulWidget {
  const MyHomePage({Key? key, required this.title}) : super(key: key);

  final String title;
  static final ValueNotifier<bool> showPerfMetricsNotifier =
      ValueNotifier<bool>(false);

  @override
  State<MyHomePage> createState() => _MyHomePageState();
}

class _MyHomePageState extends State<MyHomePage> {
  void _openSettings(BuildContext ctx) {
    showSettingsBottomSheet(
      ctx,
      showPerfMetricsNotifier: MyHomePage.showPerfMetricsNotifier,
    );
  }

  void _pushToolScreen({
    required String appBarTitle,
    required Widget Function(bool showPerfMetrics) bodyBuilder,
    bool listenPerfMetrics = true,
  }) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (routeContext) {
          Widget buildScaffold(bool showPerfMetrics) => Scaffold(
                appBar: AppBar(
                  title: Text(appBarTitle),
                  centerTitle: true,
                  actions: [
                    IconButton(
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: () => _openSettings(routeContext),
                      tooltip: 'Settings',
                    ),
                    const SizedBox(width: 8),
                  ],
                ),
                body: bodyBuilder(showPerfMetrics),
              );

          if (!listenPerfMetrics) {
            return buildScaffold(false);
          }
          return ValueListenableBuilder<bool>(
            valueListenable: MyHomePage.showPerfMetricsNotifier,
            builder: (_, showPerfMetrics, __) => buildScaffold(showPerfMetrics),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8F9FA),
      appBar: AppBar(
        title: Text(
          widget.title,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        backgroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => _openSettings(context),
            tooltip: 'Settings',
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildWelcomeBanner(),
              const SizedBox(height: 28),
              const Text(
                'Speech & Language Services',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF2D3748),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 95,
                      child: GridMenuCard(
                        title: 'ASR (STT)',
                        description: 'Speech Recognition',
                        icon: Icons.mic_rounded,
                        gradientColors: const [
                          Color(0xFF2193b0),
                          Color(0xFF6dd5ed)
                        ],
                        onTap: () => _pushToolScreen(
                          appBarTitle: 'ASR Speech Recognition',
                          listenPerfMetrics: false,
                          bodyBuilder: (_) => const AsrScreen(),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: SizedBox(
                      height: 95,
                      child: GridMenuCard(
                        title: 'TTS (Speech)',
                        description: 'Speech Synthesis',
                        icon: Icons.record_voice_over_rounded,
                        gradientColors: const [
                          Color(0xFF11998e),
                          Color(0xFF38ef7d)
                        ],
                        onTap: () => _pushToolScreen(
                          appBarTitle: 'TTS Speech Synthesis',
                          listenPerfMetrics: false,
                          bodyBuilder: (_) => const TtsScreen(),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 95,
                      child: GridMenuCard(
                        title: 'NMT (Translate)',
                        description: 'Text Translation',
                        icon: Icons.translate_rounded,
                        gradientColors: const [
                          Color(0xFFFF8C00),
                          Color(0xFFFF0080)
                        ],
                        onTap: () => _pushToolScreen(
                          appBarTitle: 'NMT Text Translation',
                          bodyBuilder: (showPerf) =>
                              TranslationScreen(showPerfMetrics: showPerf),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: SizedBox(
                      height: 95,
                      child: GridMenuCard(
                        title: 'LLM Chat',
                        description: 'Smart Dialogue',
                        icon: Icons.forum_rounded,
                        gradientColors: const [
                          Color(0xFF654ea3),
                          Color(0xFFeaafc8)
                        ],
                        onTap: () => _pushToolScreen(
                          appBarTitle: 'LLM Smart Dialogue',
                          bodyBuilder: (showPerf) =>
                              ChatScreen(showPerfMetrics: showPerf),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 95,
                width: double.infinity,
                child: GridMenuCard(
                  title: 'Full-Duplex AI Voice Chat (全双工 AI 对话)',
                  description: 'Offline voice chat with hands-free interruption',
                  icon: Icons.spatial_audio_off_rounded,
                  gradientColors: const [Color(0xFF005C97), Color(0xFF363795)],
                  onTap: () => _pushToolScreen(
                    appBarTitle: 'Full-Duplex AI Voice Chat',
                    listenPerfMetrics: false,
                    bodyBuilder: (_) => const VoiceChatScreen(),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 95,
                width: double.infinity,
                child: GridMenuCard(
                  title: 'Cascade Translation (级联语音翻译)',
                  description:
                      'End-to-end voice translation (ASR -> MT -> TTS)',
                  icon: Icons.layers_rounded,
                  gradientColors: const [Color(0xFF1E3C72), Color(0xFF2A5298)],
                  onTap: () => _pushToolScreen(
                    appBarTitle: 'Cascade Voice Translation',
                    bodyBuilder: (showPerf) =>
                        CascadeTranslationScreen(showPerfMetrics: showPerf),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 95,
                width: double.infinity,
                child: GridMenuCard(
                  title: 'Dual Dialogue (双人对话)',
                  description:
                      'Two-sided ASR/MT/TTS with shared LLM translation',
                  icon: Icons.people_alt_rounded,
                  gradientColors: const [Color(0xFF134E5E), Color(0xFF71B280)],
                  onTap: () => _pushToolScreen(
                    appBarTitle: 'Dual Dialogue',
                    bodyBuilder: (showPerf) =>
                        DualDialogueScreen(showPerfMetrics: showPerf),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 95,
                width: double.infinity,
                child: GridMenuCard(
                  title: 'Simultaneous Interpretation (同声传译)',
                  description:
                      'End-to-end streaming speech recognition & translation',
                  icon: Icons.hearing_rounded,
                  gradientColors: const [Color(0xFF0F2027), Color(0xFF203A43)],
                  onTap: () => _pushToolScreen(
                    appBarTitle: 'Simultaneous Interpretation',
                    bodyBuilder: (showPerf) => SimultaneousTranslationScreen(
                        showPerfMetrics: showPerf),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 95,
                width: double.infinity,
                child: GridMenuCard(
                  title: 'Audio File Subtitles (音频文件转录翻译)',
                  description:
                      'Transcribe audio files & translate to timestamped subtitles',
                  icon: Icons.subtitles_rounded,
                  gradientColors: const [Color(0xFF8E2DE2), Color(0xFF4A00E0)],
                  onTap: () => _pushToolScreen(
                    appBarTitle: 'Audio File Transcription',
                    bodyBuilder: (showPerf) =>
                        AudioFileTranscriptionScreen(showPerfMetrics: showPerf),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 95,
                width: double.infinity,
                child: GridMenuCard(
                  title: 'Model Repository (模型仓库)',
                  description: 'Manage and download offline speech & LLM models',
                  icon: Icons.inventory_2_rounded,
                  gradientColors: const [Color(0xFF2C3E50), Color(0xFF4CA1AF)],
                  onTap: () {
                    showModalBottomSheet(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (context) => ModelManagementSheet(
                        initialType: 'asr',
                        onModelsChanged: () {},
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWelcomeBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1E3C72), Color(0xFF2A5298)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(24),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1E3C72).withOpacity(0.3),
            blurRadius: 15,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.2),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.blur_on_rounded,
                  color: Colors.white,
                  size: 24,
                ),
              ),
              const SizedBox(width: 12),
              const Text(
                'Voice Hub',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                  letterSpacing: 0.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          const Text(
            'High-Performance Offline Speech & Translation Engine',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: Colors.white70,
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.offline_bolt_rounded,
                  color: Colors.amberAccent,
                  size: 14,
                ),
                SizedBox(width: 4),
                Text(
                  '100% Offline Processing',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
