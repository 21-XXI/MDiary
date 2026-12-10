import '../rag/agent_run.dart';

/// 软件命令的实际执行者：应用状态实现它，测试用假实现。
///
/// 命令与 `tool/*.dart` 的 CLI 一一对应（reindex / daily / report / soul / search），
/// 应用内、MCP、headless 都调这一层，避免三份实现。
abstract class AppCommandHost {
  Future<List<Map<String, Object?>>> commandSearch(String query, {int k = 8});

  Future<Map<String, Object?>> commandReindex({bool force = false});

  Future<Map<String, Object?>> commandDaily({bool force = false});

  Future<Map<String, Object?>> commandReport({DateTime? date, bool force = false});

  Future<Map<String, Object?>> commandSoul({bool force = false});

  Future<Map<String, Object?>> commandSkillPreview();

  Future<Map<String, Object?>> commandStatus();
}

/// 命令执行结果：给卡片/日志/headless JSON 共用。
class AppCommandResult {
  const AppCommandResult({
    required this.name,
    required this.ok,
    required this.summary,
    this.data = const <String, Object?>{},
  });

  final String name;
  final bool ok;
  final String summary;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => <String, Object?>{
    'command': name,
    'ok': ok,
    'summary': summary,
    'data': data,
  };
}

/// 软件命令表（名字与 ToolRegistry 的 `app_*` 对齐）。
class AppCommands {
  AppCommands(this.host);

  final AppCommandHost host;

  static const Set<String> names = <String>{
    'app_search',
    'app_reindex',
    'app_daily',
    'app_report',
    'app_soul',
    'app_skill',
    'app_status',
  };

  /// 有副作用的命令：headless 直接跑，agent 循环里要权限域 + 用户显式触发。
  static const Set<String> writes = <String>{
    'app_reindex',
    'app_daily',
    'app_report',
    'app_soul',
  };

  Future<AppCommandResult> run(
    String name,
    Map<String, Object?> args,
  ) async {
    if (!names.contains(name)) {
      throw AgentError('E_BAD_ARGS', '没有这个软件命令：$name');
    }
    try {
      final data = await switch (name) {
        'app_search' => _search(args),
        'app_reindex' => host.commandReindex(force: _bool(args['force'])),
        'app_daily' => host.commandDaily(force: _bool(args['force'])),
        'app_report' => host.commandReport(
          date: _date(args['date']),
          force: _bool(args['force']),
        ),
        'app_soul' => host.commandSoul(force: _bool(args['force'])),
        'app_skill' => host.commandSkillPreview(),
        _ => host.commandStatus(),
      };
      return AppCommandResult(
        name: name,
        ok: data['ok'] != false,
        summary: '${data['summary'] ?? ''}',
        data: data,
      );
    } on AgentError {
      rethrow;
    } on Object catch (error) {
      throw AgentError('E_COMMAND', '$name 失败：$error');
    }
  }

  Future<Map<String, Object?>> _search(Map<String, Object?> args) async {
    final query = args['query'];
    if (query is! String || query.trim().isEmpty) {
      throw const AgentError('E_BAD_ARGS', 'search 需要 query');
    }
    final k = args['k'] is num ? (args['k']! as num).toInt().clamp(1, 20) : 8;
    final hits = await host.commandSearch(query.trim(), k: k);
    return <String, Object?>{
      'ok': true,
      'summary': '检索到 ${hits.length} 条',
      'hits': hits,
    };
  }

  static bool _bool(Object? value) => value == true;

  static DateTime? _date(Object? value) {
    if (value is! String || value.trim().isEmpty) return null;
    return DateTime.tryParse(value.trim());
  }
}
