// Agent harness 的离线评测：不联网、不碰真实日记库，验证 2.10.0 的边界行为。
//
// 用法：
//   dart run tool/agent_eval.dart [--json] [--only <case>]
//
// 覆盖：越权工具自纠、坏 JSON 自纠、参数校验自纠、步数/字数预算、
// 取消、空正文、导出目录越界、软件命令幂等、401 不降级。
// 退出码：0 全过；1 有失败用例；2 参数错误。
import 'dart:convert';
import 'dart:io';

import 'package:mdiary/agent/app_commands.dart';
import 'package:mdiary/agent/tool_registry.dart';
import 'package:mdiary/rag/agent_config.dart';
import 'package:mdiary/rag/agent_loop.dart';
import 'package:mdiary/rag/agent_run.dart';
import 'package:mdiary/rag/cloud_client.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/model_runtime.dart';
import 'package:mdiary/rag/rag_settings.dart';

Future<void> main(List<String> args) async {
  var json = false;
  String? only;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--json':
        json = true;
      case '--only':
        if (i + 1 >= args.length) {
          stderr.writeln('--only 缺少用例名');
          exitCode = 2;
          return;
        }
        only = args[++i];
      case '--help':
      case '-h':
        stdout.writeln(_usage);
        return;
      default:
        stderr.writeln('未知参数：${args[i]}\n$_usage');
        exitCode = 2;
        return;
    }
  }

  final cases = <_Case>[
    _Case('tool_denied_repair', '模型先用越权工具，被回灌后改口回答', _toolDeniedRepair),
    _Case('bad_json_repair', '模型先输出非 JSON，第二次给合法 JSON', _badJsonRepair),
    _Case('bad_args_repair', '参数不合法 → 回灌 → 修正后继续', _badArgsRepair),
    _Case('budget_steps', '模型一直调工具不出答案 → E_BUDGET 且带 partial', _budgetSteps),
    _Case('budget_tokens', '单轮提示词超字数预算 → E_BUDGET', _budgetTokens),
    _Case('cancel', '取消令牌已触发 → 立刻 E_CANCELLED', _cancel),
    _Case('empty_model', '模型连续返回空正文 → E_BAD_OUTPUT', _emptyModel),
    _Case('export_boundary', '导出目录越界（.. / 前缀目录）被拒', _exportBoundary),
    _Case('command_idempotent', '同一软件命令跑两次结果一致', _commandIdempotent),
    _Case('cloud_401_no_fallback', '云端 401 不降级到备用模型', _cloud401),
  ];

  final selected = only == null
      ? cases
      : cases.where((item) => item.name == only).toList();
  if (selected.isEmpty) {
    stderr.writeln('没有这个用例：$only');
    exitCode = 2;
    return;
  }

  final results = <Map<String, Object?>>[];
  var failed = 0;
  for (final item in selected) {
    final watch = Stopwatch()..start();
    String? error;
    try {
      await item.run();
    } on Object catch (e) {
      error = '$e';
    }
    watch.stop();
    if (error != null) failed++;
    final result = <String, Object?>{
      'case': item.name,
      'ok': error == null,
      'ms': watch.elapsedMilliseconds,
      'title': item.title,
      'error': ?error,
    };
    results.add(result);
    if (!json) {
      stdout.writeln(
        '${error == null ? 'PASS' : 'FAIL'}  ${item.name}  '
        '(${watch.elapsedMilliseconds}ms)  ${item.title}',
      );
      if (error != null) stdout.writeln('      $error');
    }
  }

  if (json) {
    stdout.writeln(
      const JsonEncoder.withIndent('  ').convert(<String, Object?>{
        'total': results.length,
        'failed': failed,
        'cases': results,
      }),
    );
  } else {
    stdout.writeln(
      '\n${results.length - failed}/${results.length} 通过'
      '${failed == 0 ? '' : '，$failed 个失败'}',
    );
  }
  exitCode = failed == 0 ? 0 : 1;
}

class _Case {
  const _Case(this.name, this.title, this.run);

  final String name;
  final String title;
  final Future<void> Function() run;
}

Future<void> _expect(bool condition, String message) async {
  if (!condition) throw StateError(message);
}

// ───────────────────────────── 用例 ─────────────────────────────

Future<void> _toolDeniedRepair() async {
  var calls = 0;
  final answer = await runAgentLoop(
    complete: (prompt) async {
      calls++;
      if (calls == 1) return '{"tool":"web_search","args":{"query":"x"}}';
      return '{"answer":"改成直接回答"}';
    },
    dispatch: (tool, args) async => '不应该被调用',
    allowedTools: <String>{'search_diary'},
    question: '测试越权工具',
  );
  await _expect(answer == '改成直接回答', '应改口给最终回答，实际：$answer');
  await _expect(calls == 2, '应只多花一轮自纠，实际 $calls 轮');
}

Future<void> _badJsonRepair() async {
  var calls = 0;
  final steps = <TraceStep>[];
  final answer = await runAgentLoop(
    complete: (prompt) async {
      calls++;
      if (calls == 1) return '我想想……先看看日记吧';
      return '{"answer":"好"}';
    },
    dispatch: (tool, args) async => '{}',
    allowedTools: <String>{'search_diary'},
    question: '测试坏 JSON',
    onStep: steps.add,
  );
  await _expect(answer == '好', '应拿到回答');
  await _expect(steps.isEmpty, '坏 JSON 不应产生工具步骤');
}

Future<void> _badArgsRepair() async {
  final registry = ToolRegistry.standard();
  var calls = 0;
  var dispatched = 0;
  final answer = await runAgentLoop(
    complete: (prompt) async {
      calls++;
      if (calls == 1) return '{"tool":"search_diary","args":{"query":123}}';
      if (calls == 2) return '{"tool":"search_diary","args":{"query":"杭州"}}';
      return '{"answer":"找到 1 条"}';
    },
    dispatch: (tool, args) async {
      dispatched++;
      return '[{"label":"杭州"}]';
    },
    allowedTools: <String>{'search_diary'},
    validate: registry.validate,
    question: '测试参数校验',
  );
  await _expect(dispatched == 1, '不合法参数不应真正执行，实际执行 $dispatched 次');
  await _expect(answer == '找到 1 条', '应给出回答');
}

Future<void> _budgetSteps() async {
  Object? thrown;
  try {
    await runAgentLoop(
      complete: (prompt) async => '{"tool":"search_diary","args":{"query":"a"}}',
      dispatch: (tool, args) async => '命中 1 条日记',
      allowedTools: <String>{'search_diary'},
      question: '测试步数预算',
      maxSteps: 3,
    );
  } on AgentError catch (error) {
    thrown = error;
    await _expect(error.code == 'E_BUDGET', '错误码应为 E_BUDGET，实际 ${error.code}');
    await _expect(
      (error.partial ?? '').contains('命中 1 条日记'),
      '应带上已有观察作为 partial',
    );
  }
  await _expect(thrown != null, '应抛 E_BUDGET');
}

Future<void> _budgetTokens() async {
  var thrown = false;
  var steps = 0;
  try {
    await runAgentLoop(
      complete: (prompt) async {
        steps++;
        return '{"tool":"search_diary","args":{"query":"长材料"}}';
      },
      dispatch: (tool, args) async => '命中：${'长' * 3000}',
      allowedTools: <String>{'search_diary'},
      question: '测试字数预算',
      budget: AgentBudget(maxSteps: 8, maxTokens: 500),
      maxSteps: 8,
    );
  } on AgentError catch (error) {
    thrown = error.code == 'E_BUDGET';
  }
  await _expect(thrown, '累计超字数应在下一步前抛 E_BUDGET');
  await _expect(steps >= 1, '至少应跑过一轮');
}

Future<void> _cancel() async {
  final token = AgentCancelToken()..cancel();
  var thrown = false;
  try {
    await runAgentLoop(
      complete: (prompt) async => '{"answer":"不会跑到这里"}',
      dispatch: (tool, args) async => '{}',
      allowedTools: <String>{'search_diary'},
      question: '测试取消',
      cancel: token,
    );
  } on AgentError catch (error) {
    thrown = error.code == 'E_CANCELLED';
  }
  await _expect(thrown, '取消应立即抛 E_CANCELLED');
}

Future<void> _emptyModel() async {
  var thrown = false;
  try {
    await runAgentLoop(
      complete: (prompt) async => '',
      dispatch: (tool, args) async => '{}',
      allowedTools: <String>{'search_diary'},
      question: '测试空正文',
    );
  } on AgentError catch (error) {
    thrown = error.code == 'E_BAD_OUTPUT';
  }
  await _expect(thrown, '连续空正文应抛 E_BAD_OUTPUT');
}

Future<void> _exportBoundary() async {
  final config = const AgentConfig(
    allowFsExport: true,
  ).withExportRoot(r'D:\学习\数学');
  await _expect(config.canExportTo(r'D:\学习\数学'), '授权目录自身应放行');
  await _expect(
    config.canExportTo(r'D:\学习\数学\第一章'),
    '子目录应放行',
  );
  await _expect(
    !config.canExportTo(r'D:\学习\数学\..\..\Windows'),
    '用 .. 穿越必须拒绝',
  );
  await _expect(
    !config.canExportTo(r'D:\学习\数学系'),
    '同前缀的兄弟目录必须拒绝',
  );
  await _expect(!config.canExportTo(r'E:\别处'), '未授权盘符必须拒绝');
}

Future<void> _commandIdempotent() async {
  final host = _CountingHost();
  final commands = AppCommands(host);
  final first = await commands.run('app_reindex', <String, Object?>{});
  final second = await commands.run('app_reindex', <String, Object?>{});
  await _expect(first.ok && second.ok, '两次都应成功');
  await _expect(first.summary == second.summary, '同一命令两次摘要应一致');
  await _expect(host.reindexCalls == 2, '命令应真的执行两次（幂等由实现保证）');
}

Future<void> _cloud401() async {
  final primary = await _OneShotCloud.start(401);
  final backup = await _OneShotCloud.start(200);
  final dir = Directory.systemTemp.createTempSync('mdiary_eval_');
  try {
    final runtime = ModelRuntime(
      registry: ModelRegistry(
        profiles: <ModelProfile>[
          _profile('p1', primary.baseUrl),
          _profile('p2', backup.baseUrl),
        ],
        roleProfiles: const <ModelRole, String>{ModelRole.chat: 'p1'},
        fallbackRoles: const <ModelRole, String>{ModelRole.chat: 'p2'},
      ),
      settings: const RagSettings(),
      decrypt: (cipher) => cipher.isEmpty ? null : 'sk-eval',
      statsPath: '${dir.path}${Platform.pathSeparator}model_stats.jsonl',
    );
    var threw = false;
    try {
      await runtime.complete(ModelRole.chat, '你好');
    } on CloudUnavailable {
      threw = true;
    }
    await _expect(threw, '401 应直接失败');
    await _expect(backup.hits == 0, '401 不该请求备用模型，实际 ${backup.hits} 次');
  } finally {
    await primary.close();
    await backup.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }
}

ModelProfile _profile(String id, String baseUrl) => ModelProfile(
  id: id,
  name: id,
  provider: 'openai',
  baseUrl: baseUrl,
  model: 'eval-model',
  apiKeyCipher: 'cipher',
);

class _CountingHost implements AppCommandHost {
  int reindexCalls = 0;

  @override
  Future<Map<String, Object?>> commandReindex({bool force = false}) async {
    reindexCalls++;
    return <String, Object?>{'ok': true, 'summary': '重建完成（增量）'};
  }

  @override
  Future<Map<String, Object?>> commandDaily({bool force = false}) async =>
      <String, Object?>{'ok': true, 'summary': '整理完成'};

  @override
  Future<Map<String, Object?>> commandReport({
    DateTime? date,
    bool force = false,
  }) async => <String, Object?>{'ok': true, 'summary': '日报已生成'};

  @override
  Future<Map<String, Object?>> commandSoul({bool force = false}) async =>
      <String, Object?>{'ok': true, 'summary': 'soul 已更新'};

  @override
  Future<Map<String, Object?>> commandSkillPreview() async =>
      <String, Object?>{'ok': true, 'summary': 'skill 预览'};

  @override
  Future<Map<String, Object?>> commandStatus() async =>
      <String, Object?>{'ok': true, 'summary': '自检 OK'};

  @override
  Future<List<Map<String, Object?>>> commandSearch(
    String query, {
    int k = 8,
  }) async => <Map<String, Object?>>[];
}

/// 只回一次固定状态码的假云端（够 401 用例）。
class _OneShotCloud {
  _OneShotCloud._(this._server, this.status);

  final HttpServer _server;
  final int status;
  int hits = 0;

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  static Future<_OneShotCloud> start(int status) async {
    late _OneShotCloud cloud;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    cloud = _OneShotCloud._(server, status);
    server.listen((request) async {
      cloud.hits++;
      await request.drain<void>();
      request.response.statusCode = cloud.status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        status == 200
            ? jsonEncode(<String, Object?>{
                'choices': <Object?>[
                  <String, Object?>{
                    'message': <String, Object?>{'content': '备用'},
                  },
                ],
              })
            : '{"error":{"message":"unauthorized"}}',
      );
      await request.response.close();
    });
    return cloud;
  }

  Future<void> close() => _server.close(force: true);
}

const String _usage = '''
Agent harness 离线评测

  dart run tool/agent_eval.dart [--json] [--only <case>]

  --json         以 JSON 输出（CI/归档用）
  --only <case>  只跑一个用例
''';
