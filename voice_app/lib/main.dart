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
import 'package:voice_app/ui/widgets/responsive_layout.dart';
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

  List<_HomeFeatureItem> _buildToolItems() {
    return [
      _HomeFeatureItem(
        title: 'ASR (STT)',
        description: 'Speech Recognition',
        icon: Icons.mic_rounded,
        gradientColors: const [Color(0xFF2193b0), Color(0xFF6dd5ed)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'ASR Speech Recognition',
          listenPerfMetrics: false,
          bodyBuilder: (_) => const AsrScreen(),
        ),
      ),
      _HomeFeatureItem(
        title: 'TTS (Speech)',
        description: 'Speech Synthesis',
        icon: Icons.record_voice_over_rounded,
        gradientColors: const [Color(0xFF11998e), Color(0xFF38ef7d)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'TTS Speech Synthesis',
          listenPerfMetrics: false,
          bodyBuilder: (_) => const TtsScreen(),
        ),
      ),
      _HomeFeatureItem(
        title: 'NMT (Translate)',
        description: 'Text Translation',
        icon: Icons.translate_rounded,
        gradientColors: const [Color(0xFFFF8C00), Color(0xFFFF0080)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'NMT Text Translation',
          bodyBuilder: (showPerf) =>
              TranslationScreen(showPerfMetrics: showPerf),
        ),
      ),
      _HomeFeatureItem(
        title: 'LLM Chat',
        description: 'Smart Dialogue',
        icon: Icons.forum_rounded,
        gradientColors: const [Color(0xFF654ea3), Color(0xFFeaafc8)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'LLM Smart Dialogue',
          bodyBuilder: (showPerf) => ChatScreen(showPerfMetrics: showPerf),
        ),
      ),
      _HomeFeatureItem(
        title: 'Full-Duplex AI Voice Chat (全双工 AI 对话)',
        description: 'Offline voice chat with hands-free interruption',
        columnSpan: 2,
        icon: Icons.spatial_audio_off_rounded,
        gradientColors: const [Color(0xFF005C97), Color(0xFF363795)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'Full-Duplex AI Voice Chat',
          listenPerfMetrics: false,
          bodyBuilder: (_) => const VoiceChatScreen(),
        ),
      ),
      _HomeFeatureItem(
        title: 'Cascade Translation (级联语音翻译)',
        description: 'End-to-end voice translation (ASR -> MT -> TTS)',
        columnSpan: 2,
        icon: Icons.layers_rounded,
        gradientColors: const [Color(0xFF1E3C72), Color(0xFF2A5298)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'Cascade Voice Translation',
          bodyBuilder: (showPerf) =>
              CascadeTranslationScreen(showPerfMetrics: showPerf),
        ),
      ),
      _HomeFeatureItem(
        title: 'Dual Dialogue (双人对话)',
        description: 'Two-sided ASR/MT/TTS with shared LLM translation',
        columnSpan: 2,
        icon: Icons.people_alt_rounded,
        gradientColors: const [Color(0xFF134E5E), Color(0xFF71B280)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'Dual Dialogue',
          bodyBuilder: (showPerf) =>
              DualDialogueScreen(showPerfMetrics: showPerf),
        ),
      ),
      _HomeFeatureItem(
        title: 'Simultaneous Interpretation (同声传译)',
        description: 'End-to-end streaming speech recognition & translation',
        columnSpan: 2,
        icon: Icons.hearing_rounded,
        gradientColors: const [Color(0xFF0F2027), Color(0xFF203A43)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'Simultaneous Interpretation',
          bodyBuilder: (showPerf) =>
              SimultaneousTranslationScreen(showPerfMetrics: showPerf),
        ),
      ),
      _HomeFeatureItem(
        title: 'Audio File Subtitles (音频文件转录翻译)',
        description:
            'Transcribe audio files & translate to timestamped subtitles',
        columnSpan: 2,
        icon: Icons.subtitles_rounded,
        gradientColors: const [Color(0xFF8E2DE2), Color(0xFF4A00E0)],
        onTap: () => _pushToolScreen(
          appBarTitle: 'Audio File Transcription',
          bodyBuilder: (showPerf) =>
              AudioFileTranscriptionScreen(showPerfMetrics: showPerf),
        ),
      ),
    ];
  }

  void _openModelRepository() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ModelManagementSheet(
        initialType: 'asr',
        onModelsChanged: () {},
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final toolItems = _buildToolItems();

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
        child: LayoutBuilder(
          builder: (context, constraints) {
            final metrics = ResponsiveMetrics.fromConstraints(constraints);
            final columns = metrics.homeColumns;
            final horizontalPad = columns >= 3 ? 28.0 : 20.0;
            final verticalPad = columns >= 3 ? 20.0 : 24.0;
            final spacing = columns >= 3 ? 16.0 : 14.0;

            return SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.symmetric(
                horizontal: horizontalPad,
                vertical: verticalPad,
              ),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1440),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildWelcomeBanner(wide: columns >= 3),
                      SizedBox(height: columns >= 3 ? 22 : 24),
                      _buildDynamicFeatureGrid(
                        columns: columns,
                        spacing: spacing,
                        toolItems: toolItems,
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildDynamicFeatureGrid({
    required int columns,
    required double spacing,
    required List<_HomeFeatureItem> toolItems,
  }) {
    final gridKey = ValueKey(
      columns == 1 ? 'home_grid_mobile_mixed' : 'home_grid_$columns',
    );
    final gridColumns = columns == 1 ? 2 : columns;
    final tileHeight = columns == 1 ? 95.0 : 104.0;
    final coreItems = toolItems.where((item) => item.columnSpan == 1).toList();
    final workflows = toolItems.where((item) => item.columnSpan == 2).toList();
    final stacked = gridColumns != 3;
    final coreSection = _buildFeatureSection(
      title: 'Core Tools',
      items: coreItems,
      cardsPerRow: stacked ? gridColumns : 1,
      spacing: spacing,
      tileHeight: tileHeight,
    );
    final workflowSection = _buildFeatureSection(
      title: 'Speech Workflows',
      items: workflows,
      cardsPerRow: gridColumns ~/ 2,
      spacing: spacing,
      tileHeight: tileHeight,
    );

    if (stacked) {
      return Column(
        key: gridKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          coreSection,
          const SizedBox(height: 20),
          workflowSection,
        ],
      );
    }

    return LayoutBuilder(
      key: gridKey,
      builder: (context, constraints) => Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: (constraints.maxWidth - 2 * spacing) / 3,
            child: coreSection,
          ),
          SizedBox(width: spacing),
          Expanded(child: workflowSection),
        ],
      ),
    );
  }

  Widget _buildFeatureSection({
    required String title,
    required List<_HomeFeatureItem> items,
    required int cardsPerRow,
    required double spacing,
    required double tileHeight,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: Color(0xFF2D3748),
          ),
        ),
        const SizedBox(height: 12),
        GridView.builder(
          shrinkWrap: true,
          primary: false,
          padding: EdgeInsets.zero,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: items.length,
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cardsPerRow,
            crossAxisSpacing: spacing,
            mainAxisSpacing: spacing,
            mainAxisExtent: tileHeight,
          ),
          itemBuilder: (context, index) {
            final item = items[index];
            return GridMenuCard(
              title: item.title,
              description: item.description,
              icon: item.icon,
              gradientColors: item.gradientColors,
              onTap: item.onTap,
            );
          },
        ),
      ],
    );
  }

  Widget _buildWelcomeBanner({required bool wide}) {
    return Container(
      key: const ValueKey('home_welcome_banner'),
      padding: EdgeInsets.symmetric(
        horizontal: wide ? 24 : 14,
        vertical: wide ? 20 : 14,
      ),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1E3C72), Color(0xFF2A5298)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF1E3C72).withValues(alpha: 0.28),
            blurRadius: 15,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            padding: EdgeInsets.all(wide ? 10 : 8),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.2),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.blur_on_rounded,
              color: Colors.white,
              size: wide ? 26 : 20,
            ),
          ),
          SizedBox(width: wide ? 16 : 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '离线语音与翻译',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: wide ? 22 : 16,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 4),
                const Text(
                  '100% Offline Processing',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          OutlinedButton.icon(
            onPressed: _openModelRepository,
            icon: const Icon(Icons.inventory_2_rounded, size: 16),
            label: const Text('模型仓库'),
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.white.withValues(alpha: 0.12),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.42)),
              minimumSize: const Size(0, 44),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeFeatureItem {
  const _HomeFeatureItem({
    required this.title,
    required this.description,
    required this.icon,
    required this.gradientColors,
    required this.onTap,
    this.columnSpan = 1,
  });

  final String title;
  final String description;
  final IconData icon;
  final List<Color> gradientColors;
  final VoidCallback onTap;
  final int columnSpan;
}
