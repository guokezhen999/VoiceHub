class VoiceReplyChunker {
  static final _thinking = RegExp(r'<think>[\s\S]*?(?:</think>|$)');
  static final _leadingClose = RegExp(r'^\s*</think>\s*');
  static final _trailingInvalid = RegExp(r'\uFFFD+$', unicode: true);
  static final _whitespace = RegExp(r'\s');
  static const _sentenceEnds = '。！？!?；;\n';
  static const _clauseEnds = '，、,';
  static const _maxLength = 64;

  String _consumed = '';

  static String visibleText(String snapshot) {
    var text = snapshot
        .replaceAll(_thinking, '')
        .replaceFirst(_leadingClose, '')
        .replaceFirst(_trailingInvalid, '');
    final tagStart = text.lastIndexOf('<');
    if (tagStart >= 0) {
      final suffix = text.substring(tagStart);
      if ('<think>'.startsWith(suffix) || '</think>'.startsWith(suffix)) {
        text = text.substring(0, tagStart);
      }
    }
    return text;
  }

  List<String> take(String text, {bool isFinal = false}) {
    if (!text.startsWith(_consumed)) return const [];
    final chunks = <String>[];
    var start = _consumed.length;
    while (start < text.length) {
      final end = _nextEnd(text, start, isFinal);
      if (end == null) break;
      final chunk = text.substring(start, end).trim();
      if (chunk.isNotEmpty) chunks.add(chunk);
      start = end;
    }
    _consumed = text.substring(0, start);
    return chunks;
  }

  static int? _nextEnd(String text, int start, bool isFinal) {
    int? wordBreak;
    var end = start;
    var count = 0;
    for (final rune in text.substring(start).runes) {
      end += rune > 0xffff ? 2 : 1;
      count++;
      final character = String.fromCharCode(rune);
      if (_sentenceEnds.contains(character) ||
          (count >= 12 && _clauseEnds.contains(character))) {
        return end;
      }
      if (character == '.' &&
          (end < text.length ? _whitespace.hasMatch(text[end]) : isFinal)) {
        return end;
      }
      if (count >= _maxLength ~/ 2 && _whitespace.hasMatch(character)) {
        wordBreak = end;
      }
      if (count >= _maxLength) return wordBreak ?? end;
    }
    return isFinal ? text.length : null;
  }
}
