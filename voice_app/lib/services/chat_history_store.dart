import 'package:voice_app/services/json_history_store.dart';

enum ChatHistoryKind {
  text,
  voice;

  static ChatHistoryKind fromJson(Object? value) =>
      value == 'voice' ? voice : text;
}

/// Lightweight index entry shown in the history list.
class ChatHistorySummary {
  final ChatHistoryKind kind;
  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String firstUserMessage;
  final int messageCount;
  final String? modelName;

  const ChatHistorySummary({
    this.kind = ChatHistoryKind.text,
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    required this.firstUserMessage,
    required this.messageCount,
    this.modelName,
  });

  factory ChatHistorySummary.fromJson(Map<String, dynamic> json) {
    return ChatHistorySummary(
      kind: ChatHistoryKind.fromJson(json['kind']),
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      firstUserMessage: (json['firstUserMessage'] as String?) ?? '',
      messageCount: (json['messageCount'] as num?)?.toInt() ?? 0,
      modelName: json['modelName'] as String?,
    );
  }

  Map<String, dynamic> toJson() => {
        if (kind != ChatHistoryKind.text) 'kind': kind.name,
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'firstUserMessage': firstUserMessage,
        'messageCount': messageCount,
        if (modelName != null) 'modelName': modelName,
      };
}

class ChatHistoryMessage {
  final String role; // 'user' | 'assistant'
  final String text;
  final DateTime? timestamp;
  final bool isError;
  final bool isInterrupted;

  const ChatHistoryMessage({
    required this.role,
    required this.text,
    this.timestamp,
    this.isError = false,
    this.isInterrupted = false,
  });

  factory ChatHistoryMessage.fromJson(Map<String, dynamic> json) {
    return ChatHistoryMessage(
      role: json['role'] as String,
      text: (json['text'] as String?) ?? '',
      timestamp:
          json['ts'] != null ? DateTime.tryParse(json['ts'] as String) : null,
      isError: json['isError'] == true,
      isInterrupted: json['isInterrupted'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'role': role,
        'text': text,
        if (timestamp != null) 'ts': timestamp!.toIso8601String(),
        if (isError) 'isError': true,
        if (isInterrupted) 'isInterrupted': true,
      };
}

/// Full chat session persisted under `history/chat/sessions/<id>.json`.
class ChatHistorySession {
  final ChatHistoryKind kind;
  final String id;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String firstUserMessage;
  final String? modelName;
  final List<ChatHistoryMessage> messages;

  const ChatHistorySession({
    this.kind = ChatHistoryKind.text,
    required this.id,
    required this.createdAt,
    required this.updatedAt,
    required this.firstUserMessage,
    required this.messages,
    this.modelName,
  });

  int get messageCount => messages.length;

  ChatHistorySummary toSummary() => ChatHistorySummary(
        kind: kind,
        id: id,
        createdAt: createdAt,
        updatedAt: updatedAt,
        firstUserMessage: firstUserMessage,
        messageCount: messageCount,
        modelName: modelName,
      );

  factory ChatHistorySession.fromJson(Map<String, dynamic> json) {
    final msgs = (json['messages'] as List<dynamic>? ?? [])
        .map((e) =>
            ChatHistoryMessage.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    return ChatHistorySession(
      kind: ChatHistoryKind.fromJson(json['kind']),
      id: json['id'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String),
      firstUserMessage: (json['firstUserMessage'] as String?) ?? '',
      modelName: json['modelName'] as String?,
      messages: msgs,
    );
  }

  Map<String, dynamic> toJson() => {
        if (kind != ChatHistoryKind.text) 'kind': kind.name,
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'firstUserMessage': firstUserMessage,
        if (modelName != null) 'modelName': modelName,
        'messages': messages.map((m) => m.toJson()).toList(),
      };
}

/// Persists LLM chat sessions under:
///   `<Application Support>/history/chat/index.json`
///   `<Application Support>/history/chat/sessions/<id>.json`
class ChatHistoryStore {
  static final _store =
      JsonHistoryStore<ChatHistorySession, ChatHistorySummary>(
    subDir: 'chat',
    sessionId: (s) => s.id,
    summaryId: (s) => s.id,
    summaryUpdatedAt: (s) => s.updatedAt,
    toSummary: (s) => s.toSummary(),
    sessionFromJson: ChatHistorySession.fromJson,
    sessionToJson: (s) => s.toJson(),
    summaryFromJson: ChatHistorySummary.fromJson,
    summaryToJson: (s) => s.toJson(),
  );

  static String newId() => _store.newId();

  /// Returns summaries sorted by [ChatHistorySummary.updatedAt] descending.
  static Future<List<ChatHistorySummary>> list({ChatHistoryKind? kind}) async {
    final sessions = await _store.list();
    return kind == null
        ? sessions
        : sessions.where((session) => session.kind == kind).toList();
  }

  static Future<ChatHistorySession?> load(String id) => _store.load(id);

  /// Creates or overwrites a session and upserts its index entry.
  static Future<void> save(ChatHistorySession session) => _store.save(session);

  static Future<void> delete(String id) => _store.delete(id);

  /// Build a session from UI bubbles. [existingId]/[createdAt] keep continuity when updating.
  static ChatHistorySession buildSession({
    required List<({String role, String text, bool isError})> messages,
    String? existingId,
    DateTime? createdAt,
    String? modelName,
  }) {
    final now = DateTime.now().toUtc();
    final id = existingId ?? newId();
    final created = createdAt ?? now;
    String firstUser = '';
    for (final m in messages) {
      if (m.role == 'user' && m.text.trim().isNotEmpty) {
        firstUser = m.text.trim();
        break;
      }
    }
    return ChatHistorySession(
      id: id,
      createdAt: created,
      updatedAt: now,
      firstUserMessage: firstUser,
      modelName: modelName,
      messages: messages
          .map((m) => ChatHistoryMessage(
                role: m.role,
                text: m.text,
                timestamp: now,
                isError: m.isError,
              ))
          .toList(),
    );
  }

  /// Calculates total size of all files in chat history store.
  static Future<int> getStorageSize() => _store.getStorageSize();

  /// Clears all history sessions in chat history store.
  static Future<void> clearAll() => _store.clearAll();
}
