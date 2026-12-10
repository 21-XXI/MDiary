import 'dart:math' as math;

/// Agent 统一错误码：卡片和日志都按这个展示，不再是一句自由文本。
class AgentError implements Exception {
  const AgentError(this.code, this.message, {this.partial});

  static const String toolDenied = 'E_TOOL_DENIED';
  static const String toolNotAllowed = 'E_TOOL_DENIED';
  static const String badArgs = 'E_BAD_ARGS';
  static const String budget = 'E_BUDGET';
  static const String cancelled = 'E_CANCELLED';
  static const String modelEmpty = 'E_MODEL_EMPTY';

  /// E_TOOL_DENIED / E_BAD_ARGS / E_BUDGET / E_CANCELLED / E_MODEL_EMPTY / E_AUTH …
  final String code;
  final String message;

  /// 出错前已经拿到的观察/回答（预算不足、取消时给用户看）。
  final String? partial;

  @override
  String toString() => message;
}

/// 取消令牌：关面板、切库、新会话时 cancel，循环下一步就退出。
class AgentCancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;

  void throwIfCancelled() {
    if (_cancelled) {
      throw const AgentError('E_CANCELLED', '已取消');
    }
  }
}

/// 一次运行的预算：步数、token（按字符估算）、墙钟。
class AgentBudget {
  AgentBudget({
    this.maxSteps = 6,
    this.maxTokens = 30000,
    this.maxMs = 180000,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    _started = _clock();
  }

  final int maxSteps;
  final int maxTokens;
  final int maxMs;
  final DateTime Function() _clock;
  late DateTime _started;

  int steps = 0;
  int tokens = 0;

  int get elapsedMs => _clock().difference(_started).inMilliseconds;

  void charge(int chars) {
    tokens += math.max(1, (chars / 1.6).ceil());
  }

  /// 每步开始前调用：超步数/超 token/超时都抛 E_BUDGET，附上已完成部分。
  void allowStep({String? partial}) {
    if (steps >= maxSteps) {
      throw AgentError(
        'E_BUDGET',
        '已用完 $maxSteps 步预算',
        partial: partial,
      );
    }
    if (tokens >= maxTokens) {
      throw AgentError(
        'E_BUDGET',
        '已用完 $maxTokens tokens 预算',
        partial: partial,
      );
    }
    if (elapsedMs >= maxMs) {
      throw AgentError('E_BUDGET', '已超过 ${maxMs ~/ 1000} 秒预算', partial: partial);
    }
    steps++;
  }
}

/// 一步工具调用的追踪记录（写 runs.jsonl v2 的 steps_detail）。
class TraceStep {
  const TraceStep({
    required this.step,
    required this.tool,
    required this.argsSummary,
    required this.ok,
    required this.ms,
    this.errorCode = '',
    this.resultChars = 0,
  });

  final int step;
  final String tool;
  final String argsSummary;
  final bool ok;
  final int ms;
  final String errorCode;
  final int resultChars;

  Map<String, Object?> toJson() => <String, Object?>{
    'step': step,
    'tool': tool,
    'args': argsSummary,
    'ok': ok,
    'ms': ms,
    if (errorCode.isNotEmpty) 'error': errorCode,
    if (resultChars > 0) 'chars': resultChars,
  };

  @override
  String toString() =>
      '#$step $tool ${ok ? 'ok' : 'fail'} ${ms}ms${errorCode.isEmpty ? '' : ' $errorCode'}';
}

/// 一次运行的追踪器：trace id + 逐步记录。
class AgentTrace {
  AgentTrace({String? id, DateTime Function()? clock})
    : traceId = id ?? _newId((clock ?? DateTime.now)()),
      startedAt = (clock ?? DateTime.now)();

  final String traceId;
  final DateTime startedAt;
  final List<TraceStep> steps = <TraceStep>[];

  void add(TraceStep step) => steps.add(step);

  /// 一行摘要：`#1 web_search ok 820ms → #2 app_plan ok 1200ms`。
  String get summary => steps.map((step) => step.toString()).join(' → ');

  String get toolsUsed => steps.map((step) => step.tool).toSet().join(',');

  static String _newId(DateTime now) =>
      '${now.millisecondsSinceEpoch.toRadixString(36)}'
      '${math.Random().nextInt(1 << 20).toRadixString(36)}';
}

/// 参数摘要：进日志但不留全文（避免把日记正文写进 runs.jsonl）。
String summarizeArgs(Map<String, Object?> args, {int limit = 120}) {
  final parts = <String>[];
  for (final entry in args.entries) {
    final value = '${entry.value}';
    final short = value.length <= limit ? value : '${value.substring(0, limit)}…';
    parts.add('${entry.key}=$short');
  }
  return parts.join('&');
}
