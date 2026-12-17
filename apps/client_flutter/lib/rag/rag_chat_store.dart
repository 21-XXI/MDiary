import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// 一条来源快照：重开页面后仍能显示 chip、点开片段与原文。
class RagSourceSnapshot {
  const RagSourceSnapshot({
    required this.label,
    required this.date,
    this.entryId,
    this.attachmentId,
    this.kind = 'entry',
    this.text = '',
    this.snippet = '',
  });

  final String label;
  final DateTime date;
  final String? entryId;
  final String? attachmentId;
  final String kind;
  final String text;
  final String snippet;

  Map<String, Object?> toJson() => <String, Object?>{
    'label': label,
    'date': date.toIso8601String(),
    'entryId': entryId,
    'attachmentId': attachmentId,
    'kind': kind,
    'text': text,
    'snippet': snippet,
  };

  factory RagSourceSnapshot.fromJson(Map<String, dynamic> json) =>
      RagSourceSnapshot(
        label: '${json['label'] ?? ''}',
        date: DateTime.tryParse('${json['date'] ?? ''}') ?? DateTime.now(),
        entryId: json['entryId'] is String ? json['entryId']! as String : null,
        attachmentId: json['attachmentId'] is String
            ? json['attachmentId']! as String
            : null,
        kind: '${json['kind'] ?? 'entry'}',
        text: '${json['text'] ?? ''}',
        snippet: '${json['snippet'] ?? ''}',
      );
}

/// RAG 问答的一轮（持久化用；来源同时存标签与快照，重开后仍可点击）。
class RagChatTurn {
  const RagChatTurn({
    required this.question,
    required this.answer,
    required this.at,
    this.sources = const <String>[],
    this.sourceItems = const <RagSourceSnapshot>[],
    this.queries = const <String>[],
  });

  final String question;
  final String answer;
  final DateTime at;
  final List<String> sources;
  final List<RagSourceSnapshot> sourceItems;
  final List<String> queries;

  Map<String, Object?> toJson() => <String, Object?>{
    'q': question,
    'a': answer,
    'at': at.toIso8601String(),
    'sources': sources,
    'source_items': <Object?>[for (final item in sourceItems) item.toJson()],
    'queries': queries,
  };

  factory RagChatTurn.fromJson(Map<String, dynamic> json) => RagChatTurn(
    question: '${json['q'] ?? ''}',
    answer: '${json['a'] ?? ''}',
    at: DateTime.tryParse('${json['at'] ?? ''}') ?? DateTime.now(),
    sources: (json['sources'] is List)
        ? (json['sources'] as List).whereType<String>().toList()
        : const <String>[],
    sourceItems: (json['source_items'] is List)
        ? <RagSourceSnapshot>[
            for (final item in json['source_items']! as List)
              if (item is Map<String, dynamic>)
                RagSourceSnapshot.fromJson(item),
          ]
        : const <RagSourceSnapshot>[],
    queries: (json['queries'] is List)
        ? (json['queries'] as List).whereType<String>().toList()
        : const <String>[],
  );
}

/// 按库持久化 RAG 问答（JSONL），刷新/重开不丢上下文。
class RagChatStore {
  const RagChatStore(this.path);

  final String path;

  List<RagChatTurn> load() {
    final file = File(path);
    if (!file.existsSync()) return const <RagChatTurn>[];
    final turns = <RagChatTurn>[];
    for (final line in file.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) {
          turns.add(RagChatTurn.fromJson(decoded));
        }
      } on FormatException {
        // 坏行跳过
      }
    }
    return turns;
  }

  void append(RagChatTurn turn) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${jsonEncode(turn.toJson())}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  void clear() {
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
  }

  static String pathFor(String libraryDir) =>
      p.join(libraryDir, 'rag', 'chat.jsonl');
}
