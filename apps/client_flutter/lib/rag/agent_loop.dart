import 'dart:convert';

import 'agent_run.dart';

/// 受限 ReAct 工具循环：模型每步输出 {"tool","args"} 或 {"answer"}；
/// 只允许 [allowedTools]，预算由 [budget] 控制。MCP agent_ask 与应用内助手共用。
///
/// v2（2.10.0）：参数先按注册表校验，不合法时把错误回灌给模型自纠一次；
/// 支持取消、逐步追踪、预算耗尽时带 partial 抛错。
Future<String> runAgentLoop({
  required Future<String> Function(String prompt) complete,
  required Future<String> Function(String tool, Map<String, Object?> args)
  dispatch,
  required Set<String> allowedTools,
  required String question,
  int maxSteps = 6,
  String extraToolsProtocol = '',
  void Function(String tool, Map<String, Object?> args, String result)? onTool,
  String? Function(String tool, Map<String, Object?> args)? validate,
  AgentCancelToken? cancel,
  AgentBudget? budget,
  void Function(TraceStep step)? onStep,
}) async {
  final protocol =
      '你是日记库 agent。可用工具：search_diary{"query","k"} / '
      'get_entry{"id"或"date"} / get_soul{}$extraToolsProtocol。'
      '每步只输出一个 JSON：{"tool":"工具名","args":{...}} 或 '
      '{"answer":"最终中文回答"}。不要输出其它内容。';
  final observations = StringBuffer();
  final clock = Stopwatch();
  var repairs = 0;
  final effectiveBudget = budget ?? AgentBudget(maxSteps: maxSteps);

  String partial() => observations.isEmpty ? '' : observations.toString();

  for (var step = 0; step < maxSteps; step++) {
    cancel?.throwIfCancelled();
    effectiveBudget.allowStep(partial: partial());
    final prompt =
        '$protocol\n\n问题：$question\n'
        '${observations.isEmpty ? '' : '已有观察：\n$observations'}';
    final raw = await complete(prompt);
    cancel?.throwIfCancelled();
    effectiveBudget.charge(prompt.length + raw.length);

    final decoded = _firstJson(raw);
    if (decoded == null) {
      if (repairs < 2) {
        repairs++;
        observations.writeln('[格式错误] 上一轮不是合法 JSON，请只输出一个 JSON。');
        continue;
      }
      throw AgentError(
        'E_BAD_OUTPUT',
        'agent 模型连续返回非 JSON',
        partial: partial(),
      );
    }
    final answer = decoded['answer'];
    if (answer is String && answer.trim().isNotEmpty) return answer.trim();

    final tool = decoded['tool'];
    if (tool is! String || !allowedTools.contains(tool)) {
      if (repairs < 2) {
        repairs++;
        observations.writeln(
          '[工具不可用] ${tool ?? '（空）'} 不在本轮允许列表：'
          '${allowedTools.join('/')}。请改用允许的工具或直接回答。',
        );
        continue;
      }
      throw AgentError(
        'E_TOOL_DENIED',
        'agent 请求了不可用工具：$tool',
        partial: partial(),
      );
    }
    final args = decoded['args'] is Map
        ? Map<String, Object?>.from(decoded['args']! as Map)
        : <String, Object?>{};

    final invalid = validate?.call(tool, args);
    if (invalid != null) {
      if (repairs < 2) {
        repairs++;
        observations.writeln('[参数不合法] $tool：$invalid。请修正后重新输出。');
        continue;
      }
      throw AgentError('E_BAD_ARGS', '$tool 参数不合法：$invalid', partial: partial());
    }

    clock
      ..reset()
      ..start();
    String result;
    var ok = true;
    var errorCode = '';
    try {
      result = await dispatch(tool, args);
    } on AgentError catch (error) {
      if (error.code == 'E_CANCELLED' || error.code == 'E_BUDGET') rethrow;
      ok = false;
      errorCode = error.code;
      result = error.message;
    } on Object catch (error) {
      ok = false;
      errorCode = 'E_TOOL_FAILED';
      result = '$error';
    }
    clock.stop();
    cancel?.throwIfCancelled();

    onStep?.call(
      TraceStep(
        step: step + 1,
        tool: tool,
        argsSummary: summarizeArgs(args),
        ok: ok,
        ms: clock.elapsedMilliseconds,
        errorCode: errorCode,
        resultChars: result.length,
      ),
    );
    onTool?.call(tool, args, result);
    // 结构化截断：头 1100 + 尾 400 + 显式标记，避免硬切 JSON 让模型误判重试。
    final clipped = result.length > 1500
        ? '${result.substring(0, 1100)}\n'
              '…[已截断 ${result.length - 1500} 字符]…\n'
              '${result.substring(result.length - 400)}'
        : result;
    observations.writeln(
      '[${ok ? tool : '$tool 失败($errorCode)'}] $clipped',
    );
  }
  throw AgentError('E_BUDGET', 'agent 在 $maxSteps 步内没有给出最终回答', partial: partial());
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
