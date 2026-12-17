/// 问答引用的一条来源。
class AnswerSource {
  const AnswerSource({
    required this.label,
    required this.date,
    required this.text,
    required this.kind,
  });

  final String label;
  final DateTime date;
  final String text;

  /// `entry` 或 `attachment`。
  final String kind;

  String get citation =>
      '[${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}-$label]';
}

class AnswererUnavailable implements Exception {
  AnswererUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一轮已完成的问答（多轮追问用）。
class AnswerTurn {
  const AnswerTurn({required this.question, required this.answer});

  final String question;
  final String answer;
}

/// 问答生成器（流式）。内置引擎 / 云端；测试用 [FakeAnswerer]。
abstract class Answerer {
  String get modelId;

  Future<bool> isAvailable();

  Stream<String> streamAnswer({
    required String question,
    required List<AnswerSource> sources,
    List<AnswerTurn> history = const <AnswerTurn>[],
  });

  /// 非流式补全：用于把追问改写成检索词（对话模式）。
  Future<String> complete(String prompt);

  /// 流式补全任意提示词（记忆对话等不带检索来源的场景）。
  Stream<String> streamPrompt(String prompt);
}

/// RAG 问答提示词：各传输实现（内置引擎 / 云端）共用。
String buildAnswerPrompt({
  required String question,
  required List<AnswerSource> sources,
  int maxSourceChars = 900,
  List<AnswerTurn> history = const <AnswerTurn>[],
}) {
  final buffer = StringBuffer()
    ..writeln('你是一个日记助手。只根据下面的日记片段回答问题，不要编造。')
    ..writeln('每条事实后面用方括号标注来源，格式：[日期-标题]。')
    ..writeln(
      '如果片段不足以回答，第一句必须说「日记里没有提到」；'
      '然后从片段里挑最接近的 2–3 条列出来（日期 + 一句话），'
      '并说明它们只是相近、不能当答案，不要编造。',
    )
    ..writeln('用中文简洁回答，控制在 200 字以内。');
  if (history.isNotEmpty) {
    buffer
      ..writeln()
      ..writeln('之前的对话（可以结合上下文，但事实仍只能来自片段）：');
    for (final turn in history.take(3)) {
      final answer = turn.answer.trim();
      buffer
        ..writeln('问：${turn.question.trim()}')
        ..writeln(
          '答：${answer.length <= 200 ? answer : '${answer.substring(0, 200)}…'}',
        );
    }
  }
  buffer
    ..writeln()
    ..writeln('问题：$question')
    ..writeln()
    ..writeln('日记片段：');
  for (var i = 0; i < sources.length; i++) {
    final source = sources[i];
    final text = source.text.length <= maxSourceChars
        ? source.text
        : '${source.text.substring(0, maxSourceChars)}…';
    buffer
      ..writeln('--- 片段 ${i + 1} ${source.citation} ---')
      ..writeln(text)
      ..writeln();
  }
  return buffer.toString();
}

/// 测试 / 离线：立刻给出确定性答案。
class FakeAnswerer implements Answerer {
  FakeAnswerer({this.model = 'fake-answer'});

  final String model;

  @override
  String get modelId => 'fake:$model';

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<String> complete(String prompt) async => '{"queries":["杭州"]}';

  @override
  Stream<String> streamPrompt(String prompt) async* {
    yield await complete(prompt);
  }

  @override
  Stream<String> streamAnswer({
    required String question,
    required List<AnswerSource> sources,
    List<AnswerTurn> history = const <AnswerTurn>[],
  }) async* {
    if (sources.isEmpty) {
      yield '没有在日记里找到相关内容。';
      return;
    }
    if (history.isNotEmpty) yield '（继续）';
    yield '根据记录，';
    for (final source in sources.take(3)) {
      yield '${source.citation} 提到「${source.text.characters}」；'.replaceAll(
        'Characters(…)',
        '',
      );
    }
    yield '以上是示范回答。';
  }
}

extension on String {
  String get characters {
    final flat = replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 24 ? flat : '${flat.substring(0, 24)}…';
  }
}