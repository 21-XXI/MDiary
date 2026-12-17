import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 助手对话消息：user / assistant 文本，或 card（工具卡片，payload 可更新）。
class AssistantMessage {
  AssistantMessage({
    required this.role,
    this.text = '',
    this.card,
    DateTime? at,
  }) : at = at ?? DateTime.now();

  final String role;
  String text;
  Map<String, Object?>? card;
  final DateTime at;

  Map<String, Object?> toJson() => <String, Object?>{
    'role': role,
    'text': text,
    'card': card,
    'at': at.toIso8601String(),
  };

  static AssistantMessage fromJson(Map<String, dynamic> json) =>
      AssistantMessage(
        role: '${json['role'] ?? 'assistant'}',
        text: '${json['text'] ?? ''}',
        card: json['card'] is Map<String, dynamic>
            ? json['card']! as Map<String, dynamic>
            : null,
        at: DateTime.tryParse('${json['at'] ?? ''}') ?? DateTime.now(),
      );
}

class AssistantSession {
  const AssistantSession({
    required this.id,
    required this.title,
    required this.updatedAt,
  });

  final String id;
  final String title;
  final DateTime updatedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'updatedAt': updatedAt.toIso8601String(),
  };

  static AssistantSession fromJson(Map<String, dynamic> json) =>
      AssistantSession(
        id: '${json['id'] ?? ''}',
        title: '${json['title'] ?? '会话'}',
        updatedAt:
            DateTime.tryParse('${json['updatedAt'] ?? ''}') ?? DateTime.now(),
      );
}

/// 多会话持久化：`agent/sessions.jsonl` 索引 + `agent/session-<id>.jsonl`。
/// 旧 `agent/chat.jsonl`（记忆对话）幂等迁移为默认会话。
class AssistantStore {
  AssistantStore(this.libraryRoot);

  final String libraryRoot;

  String get dir => p.join(libraryRoot, 'agent');
  String get sessionsPath => p.join(dir, 'sessions.jsonl');
  String sessionPath(String id) => p.join(dir, 'session-$id.jsonl');
  String archivePath(String id) => p.join(dir, 'session-$id.archive.jsonl');
  String get legacyChatPath => p.join(dir, 'chat.jsonl');

  List<AssistantSession> loadSessions() {
    final file = File(sessionsPath);
    if (!file.existsSync()) return <AssistantSession>[];
    final sessions = <AssistantSession>[];
    for (final line in file.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) {
          sessions.add(AssistantSession.fromJson(decoded));
        }
      } on FormatException {
        // 坏行跳过
      }
    }
    sessions.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return sessions;
  }

  AssistantSession createSession({String title = '新会话'}) {
    final session = AssistantSession(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      title: title,
      updatedAt: DateTime.now(),
    );
    final sessions = <AssistantSession>[session, ...loadSessions()];
    _writeSessions(sessions);
    return session;
  }

  void touch(String id) {
    final sessions = loadSessions();
    final next = <AssistantSession>[
      for (final s in sessions)
        if (s.id == id)
          AssistantSession(id: s.id, title: s.title, updatedAt: DateTime.now())
        else
          s,
    ];
    _writeSessions(next);
  }

  void rename(String id, String title) {
    final sessions = loadSessions();
    _writeSessions(<AssistantSession>[
      for (final s in sessions)
        if (s.id == id)
          AssistantSession(id: s.id, title: title, updatedAt: DateTime.now())
        else
          s,
    ]);
  }

  void _writeSessions(List<AssistantSession> sessions) {
    final file = File(sessionsPath);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      sessions.map((s) => jsonEncode(s.toJson())).join('\n'),
      flush: true,
    );
  }

  List<AssistantMessage> loadMessages(String id) {
    final file = File(sessionPath(id));
    if (!file.existsSync()) return <AssistantMessage>[];
    final messages = <AssistantMessage>[];
    for (final line in file.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) {
          messages.add(AssistantMessage.fromJson(decoded));
        }
      } on FormatException {
        // 坏行跳过
      }
    }
    return messages;
  }

  void append(String id, AssistantMessage message) {
    final messages = <AssistantMessage>[...loadMessages(id), message];
    replaceAll(id, messages);
  }

  /// 卡片状态更新等：整会话重写（超过 200 条的部分归档，不丢消息）。
  void replaceAll(String id, List<AssistantMessage> messages) {
    final overflow = messages.length <= 200
        ? const <AssistantMessage>[]
        : messages.sublist(0, messages.length - 200);
    final trimmed = overflow.isEmpty
        ? messages
        : messages.sublist(messages.length - 200);
    if (overflow.isNotEmpty) _archive(id, overflow);
    final file = File(sessionPath(id));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      trimmed.map((m) => jsonEncode(m.toJson())).join('\n'),
      flush: true,
    );
    touch(id);
  }

  /// 溢出消息追加到归档文件；按「时间 + 角色 + 正文」去重，重复调用不会写多份。
  void _archive(String id, List<AssistantMessage> messages) {
    final file = File(archivePath(id));
    final seen = <String>{};
    if (file.existsSync()) {
      for (final line in file.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        try {
          final decoded = jsonDecode(line);
          if (decoded is Map<String, dynamic>) {
            final m = AssistantMessage.fromJson(decoded);
            seen.add('${m.at.toIso8601String()}|${m.role}|${m.text}');
          }
        } on FormatException {
          // 坏行跳过
        }
      }
    }
    final buffer = StringBuffer();
    for (final message in messages) {
      final key = '${message.at.toIso8601String()}|${message.role}|${message.text}';
      if (!seen.add(key)) continue;
      buffer.writeln(jsonEncode(message.toJson()));
    }
    if (buffer.isEmpty) return;
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      buffer.toString(),
      mode: FileMode.append,
      flush: true,
    );
  }

  /// 删除会话（连同归档）；至少保留一个会话由调用方保证。
  void deleteSession(String id) {
    for (final path in <String>[sessionPath(id), archivePath(id)]) {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    }
    _writeSessions(<AssistantSession>[
      for (final session in loadSessions())
        if (session.id != id) session,
    ]);
  }

  /// 旧记忆对话 chat.jsonl → 默认会话（幂等：迁移后改名 .migrated）。
  void migrateLegacyChat() {
    final legacy = File(legacyChatPath);
    if (!legacy.existsSync()) return;
    if (loadSessions().isNotEmpty) return;
    final session = createSession(title: '记忆对话（迁移）');
    final messages = <AssistantMessage>[];
    for (final line in legacy.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) {
          messages.add(
            AssistantMessage(
              role: decoded['from_user'] == true ? 'user' : 'assistant',
              text: '${decoded['text'] ?? ''}',
              at: DateTime.tryParse('${decoded['at'] ?? ''}') ?? DateTime.now(),
            ),
          );
        }
      } on FormatException {
        // 坏行跳过
      }
    }
    replaceAll(session.id, messages);
    legacy.renameSync('$legacyChatPath.migrated');
  }
}
