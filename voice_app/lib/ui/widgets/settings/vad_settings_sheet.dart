import 'package:flutter/material.dart';
import 'package:voice_app/services/vad_settings.dart';

void showVadSettingsBottomSheet(
  BuildContext context, {
  required VoidCallback onBackToGeneral,
}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheetState) {
        return Container(
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.only(
              topLeft: Radius.circular(24),
              topRight: Radius.circular(24),
            ),
          ),
          padding: EdgeInsets.only(
            left: 20,
            right: 20,
            top: 20,
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 24,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back_rounded,
                          color: Color(0xFF2D3748)),
                      onPressed: () {
                        Navigator.pop(sheetContext);
                        onBackToGeneral();
                      },
                    ),
                    const Expanded(
                      child: Text(
                        'VAD Settings (VAD 设置)',
                        style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF2D3748)),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () => Navigator.pop(sheetContext),
                    ),
                  ],
                ),
                const Divider(),
                const SizedBox(height: 8),
                _buildVadConfigSection(
                  title: 'General Mode VAD (一般模式 VAD 设置)',
                  config: VadSettings.generalMode,
                  setState: setSheetState,
                ),
                const Divider(height: 24),
                _buildVadConfigSection(
                  title: 'Simultaneous Interpretation VAD (同传模式 VAD 设置)',
                  config: VadSettings.simulstMode,
                  setState: setSheetState,
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

Widget _buildVadConfigSection({
  required String title,
  required VadConfig config,
  required StateSetter setState,
}) {
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.bold,
          color: Color(0xFF1E3C72),
        ),
      ),
      const SizedBox(height: 12),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            'Detection Threshold (检测阈值)',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF2D3748)),
          ),
          Text(
            config.threshold.toStringAsFixed(2),
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E3C72)),
          ),
        ],
      ),
      const SizedBox(height: 2),
      const Text(
        'Lower is more sensitive; higher is more strict (filters noise).',
        style: TextStyle(fontSize: 11, color: Colors.grey),
      ),
      Slider(
        value: config.threshold,
        min: 0.1,
        max: 0.9,
        divisions: 16,
        label: config.threshold.toStringAsFixed(2),
        activeColor: const Color(0xFF1E3C72),
        onChanged: (val) {
          setState(() {
            config.threshold = val;
          });
        },
        onChangeEnd: (_) {
          VadSettings.save();
        },
      ),
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            'Min Silence Duration (静音判定时长)',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF2D3748)),
          ),
          Text(
            '${config.minSilenceDuration.toStringAsFixed(2)}s',
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E3C72)),
          ),
        ],
      ),
      const SizedBox(height: 2),
      const Text(
        'Silence duration required to finalize speech segments.',
        style: TextStyle(fontSize: 11, color: Colors.grey),
      ),
      Slider(
        value: config.minSilenceDuration,
        min: 0.1,
        max: 2.0,
        divisions: 38,
        label: '${config.minSilenceDuration.toStringAsFixed(2)}s',
        activeColor: const Color(0xFF1E3C72),
        onChanged: (val) {
          setState(() {
            config.minSilenceDuration = val;
          });
        },
        onChangeEnd: (_) {
          VadSettings.save();
        },
      ),
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Text(
            'Min Speech Duration (最少发言时长)',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Color(0xFF2D3748)),
          ),
          Text(
            '${config.minSpeechDuration.toStringAsFixed(2)}s',
            style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E3C72)),
          ),
        ],
      ),
      const SizedBox(height: 2),
      const Text(
        'Minimum duration of speech to be considered valid.',
        style: TextStyle(fontSize: 11, color: Colors.grey),
      ),
      Slider(
        value: config.minSpeechDuration,
        min: 0.1,
        max: 2.0,
        divisions: 38,
        label: '${config.minSpeechDuration.toStringAsFixed(2)}s',
        activeColor: const Color(0xFF1E3C72),
        onChanged: (val) {
          setState(() {
            config.minSpeechDuration = val;
          });
        },
        onChangeEnd: (_) {
          VadSettings.save();
        },
      ),
    ],
  );
}
