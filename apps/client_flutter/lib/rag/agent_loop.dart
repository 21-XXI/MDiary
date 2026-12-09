import 'dart:convert';

/// 受限 ReAct 工具循环：模型每步输出 {"tool","args"} 或 {"answer"}；
/// 只允许 [allowedTools]，步数上限 [maxSteps]。MCP agent_ask 与应用内助手共用。
Future<String> runAgentLoop({
  required Future<String> Function(String prompt) complete,
  required Future<String> Function(String tool, Map<String, Object?> args)
  dispatch,
  required Set<String> allowedTools,
  required String question,
  int maxSteps = 3,
  String extraToolsProtocol = '',
  void Function(String tool, Map<String, Object?> args, String result)? onTool,
}) async {
  final protocol =
      '你是日记库 agent。可用工具：search_diary{"query","k"} / '
      'get_entry{"id"或"date"} / get_soul{}$extraToolsProtocol。'
      '每步只输出一个 JSON：{"tool":"工具名","args":{...}} 或 '
      '{"answer":"最终中文回答"}。不要输出其它内容。';
  final observations = StringBuffer();
  for (var step = 0; step < maxSteps; step++) {
    final raw = await complete(
      '$protocol\n\n问题：$question\n'
      '${observations.isEmpty ? '' : '已有观察：\n$observations'}',
    );
    final decoded = _firstJson(raw);
    if (decoded == null) {
      throw StateError('agent 模型没有返回合法 JSON');
    }
    final answer = decoded['answer'];
    if (answer is String && answer.trim().isNotEmpty) return answer.trim();
    final tool = decoded['tool'];
    if (tool is! String || !allowedTools.contains(tool)) {
      throw StateError('agent 请求了不可用工具：$tool');
    }
    final args = decoded['args'] is Map<String, Object?>
        ? decoded['args']! as Map<String, Object?>
        : <String, Object?>{};
    final result = await dispatch(tool, args);
    onTool?.call(tool, args, result);
    observations.writeln(
      '[$tool] ${result.length > 1500 ? result.substring(0, 1500) : result}',
    );
  }
  throw StateError('agent 在 $maxSteps 步内没有给出最终回答');
}

Map<String, dynamic>? _firstJson(String raw) {
  final start = raw.indexOf('{');
  final end = raw.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  try {
    final decoded = jsonDecode(raw.substring(start, end + 1));
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}
