import 'package:flutter/material.dart';
import 'package:voice_app/services/advanced_settings.dart';

void showAdvancedSettingsBottomSheet(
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
                        'Advanced Settings (高级设置)',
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
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'Repetition Penalty (重复惩罚)',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFF2D3748)),
                    ),
                    Text(
                      AdvancedSettings.repetitionPenalty.toStringAsFixed(2),
                      style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF1E3C72)),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                const Text(
                  'Higher values discourage repeated tokens in simultaneous translation. 1.0 disables the penalty.',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
                Slider(
                  value: AdvancedSettings.repetitionPenalty,
                  min: 1.0,
                  max: 2.0,
                  divisions: 20,
                  label: AdvancedSettings.repetitionPenalty.toStringAsFixed(2),
                  activeColor: const Color(0xFF1E3C72),
                  onChanged: (val) {
                    setSheetState(() {
                      AdvancedSettings.repetitionPenalty = val;
                    });
                  },
                  onChangeEnd: (_) {
                    AdvancedSettings.save();
                  },
                ),
                const Divider(),
                const SizedBox(height: 8),
                const Text(
                  'ASR Decoding Method (ASR 解码方式)',
                  style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF2D3748)),
                ),
                const SizedBox(height: 2),
                const Text(
                  'Beam Search is the default and yields better accuracy. Greedy Search is faster but less precise.',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('Beam Search (束搜索)'),
                      selected: AdvancedSettings.asrDecodingMethod ==
                          'modified_beam_search',
                      selectedColor:
                          const Color(0xFF1E3C72).withValues(alpha: 0.15),
                      labelStyle: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: AdvancedSettings.asrDecodingMethod ==
                                'modified_beam_search'
                            ? const Color(0xFF1E3C72)
                            : const Color(0xFF718096),
                      ),
                      checkmarkColor: const Color(0xFF1E3C72),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: AdvancedSettings.asrDecodingMethod ==
                                  'modified_beam_search'
                              ? const Color(0xFF1E3C72)
                              : const Color(0xFFE2E8F0),
                        ),
                      ),
                      onSelected: (selected) {
                        if (selected) {
                          setSheetState(() {
                            AdvancedSettings.asrDecodingMethod =
                                'modified_beam_search';
                          });
                          AdvancedSettings.save();
                        }
                      },
                    ),
                    const SizedBox(width: 10),
                    ChoiceChip(
                      label: const Text('Greedy Search (贪心搜索)'),
                      selected:
                          AdvancedSettings.asrDecodingMethod == 'greedy_search',
                      selectedColor:
                          const Color(0xFF1E3C72).withValues(alpha: 0.15),
                      labelStyle: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        color: AdvancedSettings.asrDecodingMethod ==
                                'greedy_search'
                            ? const Color(0xFF1E3C72)
                            : const Color(0xFF718096),
                      ),
                      checkmarkColor: const Color(0xFF1E3C72),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: AdvancedSettings.asrDecodingMethod ==
                                  'greedy_search'
                              ? const Color(0xFF1E3C72)
                              : const Color(0xFFE2E8F0),
                        ),
                      ),
                      onSelected: (selected) {
                        if (selected) {
                          setSheetState(() {
                            AdvancedSettings.asrDecodingMethod =
                                'greedy_search';
                          });
                          AdvancedSettings.save();
                        }
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        );
      },
    ),
  );
}
