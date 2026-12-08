import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// RAG 问答的一轮（持久化用；来源只存标签，重开后不可点击跳转）。
class RagChatTurn {
  const RagChatTurn({
    required this.question,
    required this.answer,
    required this.at,
    this.sources = const <String>[],
    this.queries = const <String>[],
  });

  final String question;
  final String answer;
  final DateTime at;
  final List<String> sources;
  final List<String> queries;

  Map<String, Object?> toJson() => <String, Object?>{
    'q': question,
    'a': answer,
    'at': at.toIso8601String(),
    'sources': sources,
    'queries': queries,
  };

  factory RagChatTurn.fromJson(Map<String, dynamic> json) => RagChatTurn(
    question: '${json['q'] ?? ''}',
    answer: '${json['a'] ?? ''}',
    at: DateTime.tryParse('${json['at'] ?? ''}') ?? DateTime.now(),
    sources: (json['sources'] is List)
        ? (json['sources'] as List).whereType<String>().toList()
        : const <String>[],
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
