import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

void showAboutSettingsBottomSheet(
  BuildContext context, {
  required VoidCallback onBackToGeneral,
}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _AboutSettingsSheet(
      onBack: () {
        Navigator.pop(sheetContext);
        onBackToGeneral();
      },
    ),
  );
}

class _AboutSettingsSheet extends StatelessWidget {
  final VoidCallback onBack;

  const _AboutSettingsSheet({required this.onBack});

  static const String _repoUrl = 'https://github.com/guokezhen999/VoiceHub.git';

  static final List<Map<String, String>> _thirdPartyLibraries = [
    {
      'name': 'sherpa-onnx',
      'description':
          'Next-generation Kaldi offline ASR, TTS, and VAD engine based on ONNX Runtime',
      'license': 'Apache-2.0',
    },
    {
      'name': 'onnxruntime',
      'description':
          'Microsoft high-performance cross-platform machine learning engine powering sherpa-onnx & VAD',
      'license': 'MIT',
    },
    {
      'name': 'espeak-ng',
      'description':
          'Open-source text-to-speech phonemizer used by sherpa-onnx for VITS & MeloTTS synthesis',
      'license': 'GPL-3.0',
    },
    {
      'name': 'Silero VAD',
      'description':
          'Pre-trained enterprise-grade voice activity detector for speech boundary detection',
      'license': 'MIT',
    },
    {
      'name': 'piper-phonemize',
      'description':
          'Fast phonemization library used by sherpa-onnx for speech synthesis token generation',
      'license': 'MIT',
    },
    {
      'name': 'Kaldi / K2 / Kaldifeat',
      'description':
          'Speech recognition algorithms, FST tools, and feature extraction framework',
      'license': 'Apache-2.0',
    },
    {
      'name': 'SentencePiece',
      'description':
          'Unsupervised text tokenizer & detokenizer for neural machine translation',
      'license': 'Apache-2.0',
    },
    {
      'name': 'Opus-MT / MarianMT',
      'description':
          'Fast neural machine translation framework and pre-trained translation models',
      'license': 'MIT',
    },
    {
      'name': 'llama.cpp',
      'description':
          'High-performance C/C++ LLM inference engine supporting GGUF quantizations',
      'license': 'MIT',
    },
    {
      'name': 'ggml',
      'description':
          'C/C++ machine learning tensor library powering llama.cpp backend',
      'license': 'MIT',
    },
    {
      'name': 'audioplayers',
      'description':
          'Flutter plugin for audio playback across iOS, Android, macOS, and Web',
      'license': 'MIT',
    },
    {
      'name': 'record',
      'description':
          'Audio recorder plugin supporting PCM, WAV, and AAC encoding',
      'license': 'MIT',
    },
    {
      'name': 'file_picker',
      'description':
          'Cross-platform native file picker library for desktop and mobile',
      'license': 'MIT',
    },
    {
      'name': 'flutter_markdown',
      'description':
          'Markdown renderer for Flutter supporting GitHub Flavored Markdown',
      'license': 'BSD-3-Clause',
    },
    {
      'name': 'archive',
      'description':
          'Dart library for zip, tar, gzip compression and model extraction',
      'license': 'MIT',
    },
    {
      'name': 'path_provider & path',
      'description':
          'Flutter filesystem path location utilities and directory locators',
      'license': 'BSD-3-Clause',
    },
    {
      'name': 'ffi',
      'description':
          'Dart Foreign Function Interface for native C/C++ bindings',
      'license': 'BSD-3-Clause',
    },
    {
      'name': 'Flutter SDK',
      'description':
          'Google open-source multi-platform application UI framework',
      'license': 'BSD-3-Clause',
    },
  ];

  void _copyRepoUrl(BuildContext context) {
    Clipboard.setData(const ClipboardData(text: _repoUrl));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('已复制 GitHub 开源仓库地址到剪贴板'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.of(context).size.height * 0.88;

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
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
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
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
                  onPressed: onBack,
                ),
                const Expanded(
                  child: Text(
                    'About VoiceHub (关于应用)',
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
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const Divider(),
            const SizedBox(height: 12),
            Center(
              child: Column(
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.15),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: Image.asset(
                        'assets/app_icon.png',
                        width: 76,
                        height: 76,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'VoiceHub',
                    style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF2D3748)),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    String.fromEnvironment('APP_VERSION',
                        defaultValue: 'v1.0.4 (Build 1)'),
                    style: TextStyle(
                        fontSize: 12,
                        color: Colors.grey,
                        fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    '跨平台离线语音转写、实时同传与 AI 助手',
                    style: TextStyle(fontSize: 12, color: Color(0xFF718096)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              '开发者信息 (Developer)',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF2D3748)),
            ),
            const SizedBox(height: 8),
            InkWell(
              onTap: () {
                Clipboard.setData(
                    const ClipboardData(text: 'guokezhen999@gmail.com'));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('已复制开发者邮箱 (guokezhen999@gmail.com) 到剪贴板'),
                    duration: Duration(seconds: 2),
                  ),
                );
              },
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7FAFC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E3C72).withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.person_rounded,
                          color: Color(0xFF1E3C72), size: 22),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '郭珂桢 (Kezhen Guo)',
                            style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF2D3748)),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'guokezhen999@gmail.com',
                            style: TextStyle(
                                fontSize: 12,
                                color: Color(0xFF2B6CB0),
                                fontWeight: FontWeight.w500),
                          ),
                          SizedBox(height: 2),
                          Text(
                            'Lead Developer & Project Maintainer',
                            style: TextStyle(
                                fontSize: 11, color: Color(0xFF718096)),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.email_outlined,
                        color: Colors.grey, size: 18),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              'Git 开源仓库 (Repository)',
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF2D3748)),
            ),
            const SizedBox(height: 8),
            InkWell(
              onTap: () => _copyRepoUrl(context),
              borderRadius: BorderRadius.circular(14),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7FAFC),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF27AE60).withValues(alpha: 0.1),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(Icons.code_rounded,
                          color: Color(0xFF27AE60), size: 22),
                    ),
                    const SizedBox(width: 12),
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'VoiceHub GitHub 仓库',
                            style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF2D3748)),
                          ),
                          SizedBox(height: 2),
                          Text(
                            _repoUrl,
                            style: TextStyle(
                                fontSize: 12,
                                color: Color(0xFF2B6CB0),
                                fontWeight: FontWeight.w500),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.copy_rounded,
                        color: Colors.grey, size: 18),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  '第三方开源库清单 (Third-Party Libraries)',
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF2D3748)),
                ),
                Text(
                  '${_thirdPartyLibraries.length} 项',
                  style: const TextStyle(
                      fontSize: 12,
                      color: Colors.grey,
                      fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: _thirdPartyLibraries.length,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final lib = _thirdPartyLibraries[index];
                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            lib['name']!,
                            style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.bold,
                                color: Color(0xFF2D3748)),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEDF2F7),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              lib['license']!,
                              style: const TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF4A5568)),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        lib['description']!,
                        style: const TextStyle(
                            fontSize: 12, color: Color(0xFF718096)),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
