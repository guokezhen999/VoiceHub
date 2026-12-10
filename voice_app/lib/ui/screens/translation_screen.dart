import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:voice_app/models/model_manager.dart';
import 'package:voice_app/ui/widgets/model_management_sheet.dart';
import 'package:voice_app/services/native_nmt_service.dart';
import 'package:voice_app/services/llama_nmt_service.dart';
import 'package:voice_app/services/nmt_service_common.dart';
import 'package:voice_app/ui/widgets/responsive_bilingual_text.dart';
import 'package:voice_app/ui/widgets/responsive_layout.dart';

class TranslationScreen extends StatefulWidget {
  final bool showPerfMetrics;
  const TranslationScreen({Key? key, this.showPerfMetrics = false}) : super(key: key);

  @override
  State<TranslationScreen> createState() => _TranslationScreenState();
}

class _TranslationScreenState extends State<TranslationScreen> {
  final TextEditingController _sourceController = TextEditingController();
  final TextEditingController _targetController = TextEditingController();

  NmtBackend? _nmtBackend;
  bool _isTranslating = false;

  // Backend selection
  String _backendType = 'nmt'; // 'nmt' = Marian ONNX, 'llm' = Llama GGUF
  static const _backendLabels = {'nmt': 'Marian', 'llm': 'Llama'};

  // Model selection and language pairs
  List<ModelInfo> _nmtModels = [];
  ModelInfo? _selectedNmtModel;
  bool _loadingModels = true;
  bool _isConfigExpanded = true;

  String _selectedSourceLang = 'Chinese';
  String _selectedTargetLang = 'English';

  // Last translation performance metrics.
  int? _lastInputTokens;
  double? _lastEncoderMs;
  int? _lastDecoderTokens;
  double? _lastDecoderTokensPerSec;

  @override
  void initState() {
    super.initState();
    _loadModels();
    ModelManager.changeNotifier.addListener(_loadModels);
  }

  Future<void> _loadModels() async {
    if (!mounted) return;
    setState(() {
      _loadingModels = true;
    });

    final nmtList = await ModelManager.getModels(_backendType);
    if (!mounted) return;

    setState(() {
      _nmtModels = nmtList;
      _loadingModels = false;

      // Check if current pair is available in the new models list
      final currentPair = '$_selectedSourceLang-$_selectedTargetLang';
      final hasCurrentPair = _isLlamaBackend
          ? _nmtModels.isNotEmpty  // LLM: any model works for any pair
          : _nmtModels.any((m) => m.language == currentPair);

      // If current selected pair is not available, but we have some models,
      // auto-select the language pair of the first available model.
      if (!hasCurrentPair && _nmtModels.isNotEmpty) {
        if (_nmtModels.first.language == 'multi') {
          // LLM model: keep current language selection
        } else {
          final parts = _nmtModels.first.language.split('-');
          if (parts.length == 2) {
            _selectedSourceLang = parts[0];
            _selectedTargetLang = parts[1];
          }
        }
      }
      _updateSelectedNmtModel();
    });
  }

  void _updateSelectedNmtModel() {
    if (_isLlamaBackend) {
      // LLM: any model works for all pairs
      _selectedNmtModel = _nmtModels.isNotEmpty ? _nmtModels.first : null;
      return;
    }

    final targetPair = '$_selectedSourceLang-$_selectedTargetLang';
    final matchingModels = _nmtModels.where((m) => m.language == targetPair).toList();

    if (matchingModels.isNotEmpty) {
      // Pick first matching model or preserve current selection if still valid
      if (_selectedNmtModel != null && matchingModels.contains(_selectedNmtModel)) {
        // Keep selected
      } else {
        _selectedNmtModel = matchingModels.first;
      }
    } else {
      _selectedNmtModel = null;
    }
    _deinitializeEngine();
  }

  bool get _isLlamaBackend => _backendType == 'llm';

  Future<void> _deinitializeEngine() async {
    await _nmtBackend?.release();
    _nmtBackend = null;
    if (!mounted) return;
    setState(() {
      _isConfigExpanded = true;
    });
  }

  void _applyLlmLanguages() {
    final backend = _nmtBackend;
    if (backend is LlamaNmtService && backend.isLoaded) {
      backend.setLanguages(_selectedSourceLang, _selectedTargetLang);
    }
  }

  void _onLlmLanguageChanged({String? sourceLang, String? targetLang}) {
    setState(() {
      if (sourceLang != null) _selectedSourceLang = sourceLang;
      if (targetLang != null) _selectedTargetLang = targetLang;
    });
    _applyLlmLanguages();
  }

  void _swapLanguages() {
    setState(() {
      final temp = _selectedSourceLang;
      _selectedSourceLang = _selectedTargetLang;
      _selectedTargetLang = temp;
      if (_isLlamaBackend) {
        _applyLlmLanguages();
      } else {
        _updateSelectedNmtModel();
      }
    });
  }

  Future<void> _initializeEngine() async {
    if (_selectedNmtModel == null) return;
    try {
      await _nmtBackend?.release();
      _nmtBackend = null;
      if (!mounted) return;

      if (_isLlamaBackend) {
        final backend = LlamaNmtService();
        _nmtBackend = backend;
        await backend.loadModel(
          _selectedNmtModel!,
          sourceLang: _selectedSourceLang,
          targetLang: _selectedTargetLang,
        );
      } else {
        final backend = NativeNmtService();
        _nmtBackend = backend;
        await backend.loadModel(_selectedNmtModel!);
      }
      if (!mounted) {
        await _nmtBackend?.release();
        _nmtBackend = null;
        return;
      }
      setState(() {
        _isConfigExpanded = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('NMT Engine initialized: ${_selectedNmtModel!.name}')),
      );
    } catch (e) {
      await _nmtBackend?.release();
      _nmtBackend = null;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to initialize NMT: $e')),
        );
      }
    }
  }

  Future<void> _translate() async {
    if (!(_nmtBackend?.isLoaded ?? false)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please initialize the NMT engine first.')),
      );
      return;
    }

    final text = _sourceController.text.trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter text to translate.')),
      );
      return;
    }

    setState(() {
      _isTranslating = true;
      _targetController.text = '';
    });

    try {
      final backend = _nmtBackend!;
      await for (final partial in backend.translateStream(text)) {
        if (!mounted) break;
        setState(() {
          _targetController.text = partial;
        });
      }
      if (!mounted) return;
      // Stream complete — capture timing from the final result.
      final timing = backend.lastStreamTiming;
      if (timing != null) {
        setState(() {
          _lastInputTokens = timing.inputTokens;
          _lastEncoderMs = timing.encoderMs;
          _lastDecoderTokens = timing.decoderTokens;
          _lastDecoderTokensPerSec = timing.decoderTokensPerSecond >= 0
              ? timing.decoderTokensPerSecond
              : null;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Translation error: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isTranslating = false;
        });
      }
    }
  }

  void _openModelManagement() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => ModelManagementSheet(
        initialType: _backendType,
        onModelsChanged: () {
          _loadModels();
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final targetPair = '$_selectedSourceLang-$_selectedTargetLang';
    final currentPairModels = _isLlamaBackend
        ? _nmtModels // LLM: show all models regardless of pair
        : _nmtModels.where((m) => m.language == targetPair).toList();

    return Scaffold(
      backgroundColor: const Color(0xFFF1F3F9),
      body: SafeArea(
        child: ResponsiveTwoColumnLayout(
          sidebarRatio: 0.35,
          leftColumnBuilder: (context, metrics) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildTitleCard(),
              const SizedBox(height: 14),
              _buildBackendSelectorCard(),
              const SizedBox(height: 14),
              _buildConfigCard(
                currentPairModels: currentPairModels,
                alwaysExpanded: true,
              ),
              if (widget.showPerfMetrics && _lastEncoderMs != null) ...[
                const SizedBox(height: 14),
                _buildPerfMetricsCard(),
              ],
              const SizedBox(height: 16),
            ],
          ),
          rightColumnBuilder: (context, metrics) => LayoutBuilder(
            builder: (context, rightConstraints) => _buildTranslationWorkspace(
              isTwoColumn: true,
              availableWidth: rightConstraints.maxWidth,
            ),
          ),
          singleColumnBuilder: (context, metrics) => SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.all(16.0),
            child: CenteredSingleColumn(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTitleCard(),
                  const SizedBox(height: 16),
                  _buildBackendSelectorCard(),
                  const SizedBox(height: 16),
                  _buildConfigCard(
                    currentPairModels: currentPairModels,
                    alwaysExpanded: false,
                  ),
                  const SizedBox(height: 16),
                  _buildTranslationWorkspace(
                    isTwoColumn: false,
                    availableWidth: metrics.width,
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTitleCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFFFF8C00), Color(0xFFFF0080)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFFFF8C00).withOpacity(0.3),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.translate_rounded,
                        size: 24, color: Colors.white),
                    const SizedBox(width: 8),
                    Flexible(
                      child: ResponsiveBilingualText(
                        english: 'NMT Text Translation',
                        chinese: '文本翻译',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                const Text(
                  'Fast offline neural machine translation',
                  style: TextStyle(fontSize: 11, color: Colors.white70),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBackendSelectorCard() {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          const Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                'Backend Engine:',
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF2D3748)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Align(
              alignment: Alignment.centerRight,
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'nmt', label: Text('Marian')),
                  ButtonSegment(value: 'llm', label: Text('Llama')),
                ],
                selected: {_backendType},
                onSelectionChanged: (selected) {
                  setState(() {
                    _backendType = selected.first;
                    _deinitializeEngine();
                    _loadModels();
                  });
                },
                style: SegmentedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  textStyle: const TextStyle(
                      fontSize: 12, fontWeight: FontWeight.bold),
                  selectedBackgroundColor: const Color(0xFF1E3C72),
                  selectedForegroundColor: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildConfigCard({
    required List<ModelInfo> currentPairModels,
    required bool alwaysExpanded,
  }) {
    final isLoaded = _nmtBackend?.isLoaded ?? false;
    final isExpanded = alwaysExpanded || _isConfigExpanded;

    return Container(
      padding: const EdgeInsets.all(16.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: alwaysExpanded
                ? null
                : () {
                    setState(() {
                      _isConfigExpanded = !_isConfigExpanded;
                    });
                  },
            child: Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      const Flexible(
                        child: Text(
                          'Language Settings',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: Color(0xFF2D3748),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (!alwaysExpanded) ...[
                        const SizedBox(width: 6),
                        Icon(
                          _isConfigExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          color: Colors.grey.shade600,
                          size: 20,
                        ),
                      ],
                      if (alwaysExpanded || !_isConfigExpanded) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: isLoaded
                                  ? Colors.green.shade50
                                  : Colors.grey.shade100,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                  color: isLoaded
                                      ? Colors.green.shade200
                                      : Colors.grey.shade300),
                            ),
                            child: Text(
                              isLoaded
                                  ? (alwaysExpanded
                                      ? 'Ready'
                                      : 'Initialized: ${_selectedNmtModel?.name ?? ""}')
                                  : 'Not Initialized',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: isLoaded
                                    ? Colors.green.shade700
                                    : Colors.grey.shade600,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                IconButton(
                  onPressed: _openModelManagement,
                  icon: const Icon(Icons.inventory_2_outlined,
                      color: Color(0xFF1E3C72)),
                  tooltip: 'Model Repository',
                ),
              ],
            ),
          ),
          if (isExpanded) ...[
            const SizedBox(height: 10),
            if (_loadingModels)
              const Center(child: CircularProgressIndicator())
            else ...[
              if (_isLlamaBackend) ...[
                if (_nmtModels.isEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.orange.shade200),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            color: Colors.orange.shade600),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'No GGUF model installed.\nPlease click the model repository icon to import a model.',
                            style: TextStyle(
                                color: Color(0xFFC05621), fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final isWide = constraints.maxWidth > 450;

                      final modelField = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Select LLM Model:',
                            style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                                fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          DropdownButtonFormField<ModelInfo>(
                            value: _selectedNmtModel,
                            isExpanded: true,
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: Colors.grey.shade50,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 12),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(
                                    color: Colors.grey.shade200, width: 1.5),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(
                                    color: Color(0xFF1E3C72), width: 2),
                              ),
                              isDense: true,
                            ),
                            items: _nmtModels.map((model) {
                              return DropdownMenuItem(
                                value: model,
                                child: Text(model.name,
                                    overflow: TextOverflow.ellipsis),
                              );
                            }).toList(),
                            onChanged: (val) {
                              setState(() {
                                _selectedNmtModel = val;
                                _deinitializeEngine();
                              });
                            },
                          ),
                        ],
                      );

                      final langField = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Target Language:',
                            style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey,
                                fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          DropdownButtonFormField<String>(
                            value: _selectedTargetLang,
                            isExpanded: true,
                            decoration: InputDecoration(
                              filled: true,
                              fillColor: Colors.grey.shade50,
                              contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16, vertical: 12),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(
                                    color: Colors.grey.shade200, width: 1.5),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: const BorderSide(
                                    color: Color(0xFF1E3C72), width: 2),
                              ),
                              isDense: true,
                            ),
                            items: LanguageManager.languages.map((lang) {
                              return DropdownMenuItem(
                                value: lang,
                                child:
                                    Text(lang, overflow: TextOverflow.ellipsis),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                _onLlmLanguageChanged(targetLang: val);
                              }
                            },
                          ),
                        ],
                      );

                      if (isWide) {
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: modelField),
                            const SizedBox(width: 12),
                            Expanded(child: langField),
                          ],
                        );
                      }
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          modelField,
                          const SizedBox(height: 12),
                          langField,
                        ],
                      );
                    },
                  ),
                ],
              ] else ...[
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _selectedSourceLang,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: 'Source',
                          filled: true,
                          fillColor: Colors.grey.shade50,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 12),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(
                                color: Colors.grey.shade200, width: 1.5),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(
                                color: Color(0xFF1E3C72), width: 2),
                          ),
                          isDense: true,
                        ),
                        items: LanguageManager.languages.map((lang) {
                          return DropdownMenuItem(
                            value: lang,
                            child: Text(lang, overflow: TextOverflow.ellipsis),
                          );
                        }).toList(),
                        onChanged: (val) {
                          if (val != null) {
                            setState(() {
                              _selectedSourceLang = val;
                              _updateSelectedNmtModel();
                            });
                          }
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2.0),
                      child: IconButton(
                        icon: const Icon(Icons.swap_horiz_rounded,
                            color: Color(0xFF1E3C72)),
                        onPressed: _swapLanguages,
                        tooltip: 'Swap languages',
                      ),
                    ),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _selectedTargetLang,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: 'Target',
                          filled: true,
                          fillColor: Colors.grey.shade50,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 12),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: BorderSide(
                                color: Colors.grey.shade200, width: 1.5),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(
                                color: Color(0xFF1E3C72), width: 2),
                          ),
                          isDense: true,
                        ),
                        items: LanguageManager.languages.map((lang) {
                          return DropdownMenuItem(
                            value: lang,
                            child: Text(lang, overflow: TextOverflow.ellipsis),
                          );
                        }).toList(),
                        onChanged: (val) {
                          if (val != null) {
                            setState(() {
                              _selectedTargetLang = val;
                              _updateSelectedNmtModel();
                            });
                          }
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (_selectedNmtModel == null) ...[
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade50,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.orange.shade200),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.warning_amber_rounded,
                            color: Colors.orange.shade600),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'No local NMT model installed for $_selectedSourceLang to $_selectedTargetLang.\n'
                            'Please click the model repository icon above to import a model.',
                            style: const TextStyle(
                                color: Color(0xFFC05621), fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ),
                ] else ...[
                  if (currentPairModels.length > 1) ...[
                    const Text(
                      'Select NMT Model:',
                      style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                          fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 6),
                    DropdownButtonFormField<ModelInfo>(
                      value: _selectedNmtModel,
                      isExpanded: true,
                      decoration: InputDecoration(
                        filled: true,
                        fillColor: Colors.grey.shade50,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 12),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide(
                              color: Colors.grey.shade200, width: 1.5),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(
                              color: Color(0xFF1E3C72), width: 2),
                        ),
                        isDense: true,
                      ),
                      items: currentPairModels.map((model) {
                        return DropdownMenuItem(
                          value: model,
                          child:
                              Text(model.name, overflow: TextOverflow.ellipsis),
                        );
                      }).toList(),
                      onChanged: (val) {
                        setState(() {
                          _selectedNmtModel = val;
                          _deinitializeEngine();
                        });
                      },
                    ),
                    const SizedBox(height: 12),
                  ] else ...[
                    Row(
                      children: [
                        const Icon(Icons.check_circle_outline,
                            color: Colors.green, size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Active Model: ${_selectedNmtModel!.name}',
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.bold,
                                color: Colors.green),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                  ],
                ],
              ],
            ],
            const SizedBox(height: 12),
            if (_selectedNmtModel != null)
              SizedBox(
                width: double.infinity,
                child: ElevatedButton.icon(
                  onPressed: isLoaded ? _deinitializeEngine : _initializeEngine,
                  icon: Icon(
                    isLoaded
                        ? Icons.power_settings_new_rounded
                        : Icons.flash_on_rounded,
                    color: Colors.white,
                  ),
                  label: Text(
                    isLoaded
                        ? 'Deinitialize NMT Engine'
                        : 'Initialize NMT Engine',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: isLoaded
                        ? Colors.red.shade600
                        : const Color(0xFF1E3C72),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                    elevation: 2,
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildPerfMetricsCard() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: _buildPerfMetricsInner(),
    );
  }

  Widget _buildPerfMetricsInner() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E3C72).withOpacity(0.06),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFF1E3C72).withOpacity(0.15)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Performance Metrics',
            style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.bold,
                color: Color(0xFF1E3C72)),
          ),
          const SizedBox(height: 8),
          _buildMetricRow(
            _isLlamaBackend ? 'Prompt:' : 'Encode:',
            '$_lastInputTokens tokens, ${_lastEncoderMs!.toStringAsFixed(1)} ms',
          ),
          if (_lastDecoderTokensPerSec != null)
            _buildMetricRow(
              'Decode:',
              '$_lastDecoderTokens tokens, ${_lastDecoderTokensPerSec!.toStringAsFixed(1)} tokens/s',
            ),
        ],
      ),
    );
  }

  Widget _buildTranslateActionButton() {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: (_isTranslating || !(_nmtBackend?.isLoaded ?? false))
            ? null
            : _translate,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFF1E3C72),
          padding: const EdgeInsets.symmetric(vertical: 14),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          elevation: 2,
        ),
        icon: _isTranslating
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2.5, color: Colors.white),
              )
            : const Icon(Icons.translate_rounded, color: Colors.white),
        label: const Text(
          'Translate Text',
          style: TextStyle(
              fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
        ),
      ),
    );
  }

  Widget _buildSourceSection({required bool fillHeight}) {
    final field = TextField(
      controller: _sourceController,
      expands: fillHeight,
      minLines: fillHeight ? null : 5,
      maxLines: fillHeight ? null : 8,
      textAlignVertical: TextAlignVertical.top,
      style: const TextStyle(
          fontSize: 15, height: 1.4, color: Color(0xFF2D3748)),
      decoration: InputDecoration(
        hintText: 'Type text here to translate...',
        hintStyle: TextStyle(color: Colors.grey.shade400),
        filled: true,
        fillColor: Colors.grey.shade50,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200, width: 1.5),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200, width: 1.5),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 36,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _isLlamaBackend
                      ? 'Source Text'
                      : 'Source Text ($_selectedSourceLang)',
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF2D3748)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        if (fillHeight) Expanded(child: field) else field,
      ],
    );
  }

  Widget _buildTargetSection({required bool fillHeight}) {
    final field = TextField(
      controller: _targetController,
      expands: fillHeight,
      minLines: fillHeight ? null : 5,
      maxLines: fillHeight ? null : 8,
      textAlignVertical: TextAlignVertical.top,
      readOnly: true,
      style: const TextStyle(
          fontSize: 15, height: 1.4, color: Color(0xFF2D3748)),
      decoration: InputDecoration(
        hintText: 'Translation output will appear here...',
        hintStyle: TextStyle(color: Colors.grey.shade400),
        filled: true,
        fillColor: Colors.grey.shade100,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200, width: 1.5),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade200, width: 1.5),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 36,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  'Translation ($_selectedTargetLang)',
                  style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF2D3748)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (_targetController.text.isNotEmpty)
                IconButton(
                  icon: const Icon(Icons.copy_rounded,
                      color: Color(0xFF1E3C72), size: 20),
                  visualDensity: VisualDensity.compact,
                  onPressed: () {
                    Clipboard.setData(
                        ClipboardData(text: _targetController.text));
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                          content: Text('Copied translation to clipboard')),
                    );
                  },
                  tooltip: 'Copy translation',
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        if (fillHeight) Expanded(child: field) else field,
      ],
    );
  }

  Widget _buildTranslationWorkspace({
    required bool isTwoColumn,
    required double availableWidth,
  }) {
    final isLoaded = _nmtBackend?.isLoaded ?? false;
    if (!isLoaded) {
      return Container(
        height: isTwoColumn ? null : 120,
        alignment: Alignment.center,
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: const Text(
          'Please initialize the engine first to start translation.',
          style: TextStyle(color: Colors.grey),
          textAlign: TextAlign.center,
        ),
      );
    }

    if (!isTwoColumn) {
      return Container(
        padding: const EdgeInsets.all(16.0),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSourceSection(fillHeight: false),
            const SizedBox(height: 16),
            _buildTranslateActionButton(),
            const SizedBox(height: 18),
            _buildTargetSection(fillHeight: false),
            if (widget.showPerfMetrics && _lastEncoderMs != null) ...[
              const SizedBox(height: 16),
              _buildPerfMetricsInner(),
            ],
          ],
        ),
      );
    }

    final sideBySideEditors = availableWidth >= 540;
    return Container(
      padding: const EdgeInsets.all(18.0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: sideBySideEditors
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _buildSourceSection(fillHeight: true)),
                      const SizedBox(width: 16),
                      Expanded(child: _buildTargetSection(fillHeight: true)),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _buildSourceSection(fillHeight: true)),
                      const SizedBox(height: 14),
                      Expanded(child: _buildTargetSection(fillHeight: true)),
                    ],
                  ),
          ),
          const SizedBox(height: 16),
          _buildTranslateActionButton(),
        ],
      ),
    );
  }

  Widget _buildMetricRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF2D3748)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                value,
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace', color: Colors.grey),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    ModelManager.changeNotifier.removeListener(_loadModels);
    _sourceController.dispose();
    _targetController.dispose();
    _nmtBackend?.release();
    super.dispose();
  }
}
