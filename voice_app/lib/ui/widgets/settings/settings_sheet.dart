import 'package:flutter/material.dart';

import 'package:voice_app/ui/widgets/settings/about_settings_sheet.dart';
import 'package:voice_app/ui/widgets/settings/advanced_settings_sheet.dart';
import 'package:voice_app/ui/widgets/settings/cache_settings_sheet.dart';
import 'package:voice_app/ui/widgets/settings/language_settings_sheet.dart';
import 'package:voice_app/ui/widgets/settings/vad_settings_sheet.dart';

void showSettingsBottomSheet(
  BuildContext context, {
  required ValueNotifier<bool> showPerfMetricsNotifier,
}) {
  void reopenGeneral() => showSettingsBottomSheet(
        context,
        showPerfMetricsNotifier: showPerfMetricsNotifier,
      );

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => ValueListenableBuilder<bool>(
      valueListenable: showPerfMetricsNotifier,
      builder: (sheetContext, showPerfMetrics, _) {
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
                    const Expanded(
                      child: Text(
                        'General Settings (通用设置)',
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
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Show Performance Metrics',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF2D3748))),
                  subtitle: const Text(
                    'Display encoder time and decoder tokens/second for MT translation',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  value: showPerfMetrics,
                  onChanged: (val) {
                    showPerfMetricsNotifier.value = val;
                  },
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Language Settings (语言设置)',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2D3748)),
                  ),
                  subtitle: const Text(
                    'Choose which languages to show in the model repository',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded,
                      color: Colors.grey),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showLanguageSettingsBottomSheet(
                      context,
                      onBackToGeneral: reopenGeneral,
                    );
                  },
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'VAD Settings (VAD 参数设置)',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2D3748)),
                  ),
                  subtitle: const Text(
                    'Configure silence and speech durations for voice engines',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded,
                      color: Colors.grey),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showVadSettingsBottomSheet(
                      context,
                      onBackToGeneral: reopenGeneral,
                    );
                  },
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Advanced Settings (高级设置)',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2D3748)),
                  ),
                  subtitle: const Text(
                    'Fine-tune decoding parameters for simultaneous translation',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded,
                      color: Colors.grey),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showAdvancedSettingsBottomSheet(
                      context,
                      onBackToGeneral: reopenGeneral,
                    );
                  },
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Cache Statistics (缓存信息统计)',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2D3748)),
                  ),
                  subtitle: const Text(
                    'View model and mode history cache statistics, clear history',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded,
                      color: Colors.grey),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showCacheSettingsBottomSheet(
                      context,
                      onBackToGeneral: reopenGeneral,
                    );
                  },
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'About VoiceHub (关于 VoiceHub)',
                    style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2D3748)),
                  ),
                  subtitle: const Text(
                    'Developer info, open-source repo, and third-party licenses',
                    style: TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded,
                      color: Colors.grey),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showAboutSettingsBottomSheet(
                      context,
                      onBackToGeneral: reopenGeneral,
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
