import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/agent/app_commands.dart';
import 'package:mdiary/agent/tool_registry.dart';
import 'package:mdiary/rag/agent_config.dart';
import 'package:mdiary/rag/agent_run.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/model_runtime.dart';
import 'package:path/path.dart' as p;

/// 假主机：记录调用，返回固定结构。
class _FakeHost implements AppCommandHost {
  final List<String> calls = <String>[];
  final Map<String, Object?> lastArgs = <String, Object?>{};
  bool failReindex = false;

  @override
  Future<List<Map<String, Object?>>> commandSearch(
    String query, {
    int k = 8,
  }) async {
    calls.add('search');
    lastArgs['query'] = query;
    lastArgs['k'] = k;
    return <Map<String, Object?>>[
      <String, Object?>{'entry_id': 'e1', 'label': '1'},
    ];
  }

  @override
  Future<Map<String, Object?>> commandReindex({bool force = false}) async {
    calls.add('reindex');
    lastArgs['force'] = force;
    if (failReindex) throw StateError('索引坏了');
    return <String, Object?>{'ok': true, 'summary': '索引已更新'};
  }

  @override
  Future<Map<String, Object?>> commandDaily({bool force = false}) async {
    calls.add('daily');
    lastArgs['force'] = force;
    return <String, Object?>{'ok': true, 'summary': '整理 3 篇'};
  }

  @override
  Future<Map<String, Object?>> commandReport({
    DateTime? date,
    bool force = false,
  }) async {
    calls.add('report');
    lastArgs['date'] = date?.toIso8601String();
    return <String, Object?>{'ok': true, 'summary': '日报已生成'};
  }

  @override
  Future<Map<String, Object?>> commandSoul({bool force = false}) async {
    calls.add('soul');
    return <String, Object?>{'ok': true, 'summary': 'soul 已更新'};
  }

  @override
  Future<Map<String, Object?>> commandSkillPreview() async {
    calls.add('skill');
    return <String, Object?>{'ok': true, 'summary': '预览 2 段'};
  }

  @override
  Future<Map<String, Object?>> commandStatus() async {
    calls.add('status');
    return <String, Object?>{'ok': true, 'summary': '12 篇 / 34 切片'};
  }
}

void main() {
  group('ToolRegistry', () {
    test('权限域决定可用工具，破坏性工具永不进循环', () {
      final registry = ToolRegistry.standard();
      const off = AgentConfig(allowSearchDiary: true, allowAppCommands: false);
      final offAllowed = registry.allowedFor(off);
      expect(offAllowed, contains('search_diary'));
      expect(offAllowed, contains('get_soul'));
      expect(offAllowed, isNot(contains('app_daily')), reason: '软件命令显式关');
      expect(offAllowed, isNot(contains('save_material')), reason: '有副作用');

      const on = AgentConfig(
        allowSearchDiary: true,
        allowAppCommands: true,
        allowWebSearch: true,
      );
      final onAllowed = registry.allowedFor(on);
      expect(onAllowed, contains('app_daily'));
      expect(onAllowed, contains('web_search'));
      expect(onAllowed, contains('web_fetch'));
      expect(onAllowed, isNot(contains('save_material')));
    });

    test('protocolHint：签名由注册表生成，新增工具不会漏写', () {
      final registry = ToolRegistry.standard();
      const config = AgentConfig(
        allowSearchDiary: true,
        allowAppCommands: true,
        allowWebSearch: true,
      );
      final hint = registry.protocolHint(registry.allowedFor(config));
      expect(hint, startsWith(' / '), reason: '可直接拼进协议句');
      expect(hint, contains('web_search{"query","k"}'));
      expect(hint, contains('web_fetch{"url","max_chars"}'));
      expect(hint, contains('app_status{}'));
      expect(hint, isNot(contains('search_diary')), reason: '基础三件套单独写');
      expect(hint, isNot(contains('save_material')));

      const readonly = AgentConfig(
        allowSearchDiary: true,
        allowAppCommands: false,
      );
      final readonlyHint = registry.protocolHint(registry.allowedFor(readonly));
      expect(readonlyHint, isNot(contains('web_')));
      expect(readonlyHint, isNot(contains('app_daily')), reason: '写命令显式关');
    });

    test('schema 校验：必填、类型、范围', () {
      final registry = ToolRegistry.standard();
      expect(
        registry.validate('search_diary', <String, Object?>{}),
        '缺少参数 query',
      );
      expect(
        registry.validate('search_diary', <String, Object?>{'query': 1}),
        '参数 query 应为 string',
      );
      expect(
        registry.validate('search_diary', <String, Object?>{
          'query': 'x',
          'k': 99,
        }),
        '参数 k 不能大于 20',
      );
      expect(
        registry.validate('search_diary', <String, Object?>{
          'query': 'x',
          'k': 5,
        }),
        isNull,
      );
      expect(
        registry.validate('app_daily', <String, Object?>{'force': 'yes'}),
        '参数 force 应为 boolean',
      );
      expect(registry.validate('none', <String, Object?>{}), '没有这个工具：none');
    });

    test('descriptor 带 inputSchema 与 readOnlyHint', () {
      final registry = ToolRegistry.standard();
      final search = registry.descriptors.firstWhere(
        (d) => d['name'] == 'search_diary',
      );
      expect(search['inputSchema'], isA<Map<String, Object?>>());
      expect(
        (search['annotations']! as Map<String, Object?>)['readOnlyHint'],
        isTrue,
      );
    });
  });

  group('AgentBudget / 取消 / 追踪', () {
    test('步数、token、墙钟各自触发 E_BUDGET', () {
      final steps = AgentBudget(maxSteps: 1);
      steps.allowStep();
      expect(
        () => steps.allowStep(),
        throwsA(isA<AgentError>().having((e) => e.code, 'code', 'E_BUDGET')),
      );

      final tokens = AgentBudget(maxSteps: 9, maxTokens: 100);
      tokens.charge(400);
      expect(
        () => tokens.allowStep(),
        throwsA(
          isA<AgentError>().having(
            (e) => e.message,
            'message',
            contains('tokens'),
          ),
        ),
      );

      var now = DateTime(2026, 12, 10, 9);
      final clocked = AgentBudget(maxSteps: 9, maxMs: 5000, clock: () => now);
      now = now.add(const Duration(seconds: 6));
      expect(
        () => clocked.allowStep(),
        throwsA(
          isA<AgentError>().having((e) => e.message, 'message', contains('秒')),
        ),
      );
    });

    test('取消令牌下一步就抛 E_CANCELLED', () {
      final token = AgentCancelToken();
      token.throwIfCancelled();
      token.cancel();
      expect(
        () => token.throwIfCancelled(),
        throwsA(isA<AgentError>().having((e) => e.code, 'code', 'E_CANCELLED')),
      );
    });

    test('追踪器：trace id、摘要、工具集合', () {
      final trace = AgentTrace(clock: () => DateTime(2026, 12, 10, 10, 30));
      trace.add(
        const TraceStep(
          step: 1,
          tool: 'search_diary',
          argsSummary: 'query=西湖',
          ok: true,
          ms: 120,
        ),
      );
      trace.add(
        const TraceStep(
          step: 2,
          tool: 'app_report',
          argsSummary: '',
          ok: false,
          ms: 30,
          errorCode: 'E_COMMAND',
        ),
      );
      expect(trace.traceId, isNotEmpty);
      expect(trace.startedAt, DateTime(2026, 12, 10, 10, 30));
      expect(trace.summary, contains('#1 search_diary ok'));
      expect(trace.summary, contains('E_COMMAND'));
      expect(trace.toolsUsed, 'search_diary,app_report');
    });
  });

  group('AppCommands', () {
    test('名字映射到主机方法，参数透传', () async {
      final host = _FakeHost();
      final commands = AppCommands(host);

      final search = await commands.run('app_search', <String, Object?>{
        'query': '西湖',
        'k': 3,
      });
      expect(search.ok, isTrue);
      expect(search.summary, '检索到 1 条');
      expect(host.lastArgs['k'], 3);

      await commands.run('app_reindex', <String, Object?>{'force': true});
      expect(host.lastArgs['force'], isTrue);
      await commands.run('app_daily', <String, Object?>{});
      await commands.run('app_report', <String, Object?>{'date': '2026-12-09'});
      expect(
        (host.lastArgs['date']! as String).startsWith('2026-12-09'),
        isTrue,
      );
      await commands.run('app_soul', <String, Object?>{});
      await commands.run('app_skill', <String, Object?>{});
      await commands.run('app_status', <String, Object?>{});
      expect(host.calls, <String>[
        'search',
        'reindex',
        'daily',
        'report',
        'soul',
        'skill',
        'status',
      ]);
    });

    test('搜索缺 query / 未知命令报 E_BAD_ARGS，主机异常包成 E_COMMAND', () async {
      final host = _FakeHost();
      final commands = AppCommands(host);
      await expectLater(
        commands.run('app_search', <String, Object?>{}),
        throwsA(isA<AgentError>().having((e) => e.code, 'code', 'E_BAD_ARGS')),
      );
      await expectLater(
        commands.run('app_drop', <String, Object?>{}),
        throwsA(isA<AgentError>().having((e) => e.code, 'code', 'E_BAD_ARGS')),
      );
      host.failReindex = true;
      await expectLater(
        commands.run('app_reindex', <String, Object?>{}),
        throwsA(
          isA<AgentError>()
              .having((e) => e.code, 'code', 'E_COMMAND')
              .having((e) => e.message, 'message', contains('索引坏了')),
        ),
      );
    });

    test('结果 JSON 是 headless 的输出形状', () async {
      final result = await AppCommands(_FakeHost())
          .run('app_status', <String, Object?>{});
      final json = result.toJson();
      expect(json['command'], 'app_status');
      expect(json['ok'], isTrue);
      expect(json['summary'], '12 篇 / 34 切片');
      expect(jsonDecode(jsonEncode(json)), isA<Map<String, dynamic>>());
    });
  });

  group('AgentConfig v2', () {
    test('导出根：去重、防目录穿越、可撤销', () {
      final root = p.join(Directory.systemTemp.path, 'export_root');
      final config = const AgentConfig()
          .withExportRoot(root)
          .withExportRoot(root);
      expect(config.exportRoots.length, 1);
      expect(config.canExportTo(p.join(root, 'a', 'b.md')), isTrue);
      expect(config.canExportTo(root), isTrue);
      expect(config.canExportTo(p.join(root, '..', 'outside.md')), isFalse);
      expect(config.canExportTo(p.join('${root}_bak', 'x.md')), isFalse);
      expect(config.withoutExportRoot(root).exportRoots, isEmpty);
      expect(
        const AgentConfig(allowFsExport: false)
            .withExportRoot(root)
            .canExportTo(p.join(root, 'a.md')),
        isFalse,
      );
    });

    test('旧 v1 文件可读，v2 字段有默认值', () {
      final legacy = AgentConfig.fromJson(<String, Object?>{
        'max_steps': 4,
        'allow_web_search': true,
      });
      expect(legacy.maxSteps, 4);
      expect(legacy.allowWebSearch, isTrue);
      expect(legacy.maxTokens, 30000);
      expect(legacy.maxMs, 180000);
      expect(
        legacy.allowAppCommands,
        isTrue,
        reason: '缺键按标准助手默认（2026-12-17 起）',
      );
      expect(legacy.exportRoots, isEmpty);
      expect(legacy.toJson()['version'], 2);
    });

    test('AgentRun v2 往返保留 trace/工具/错误码', () {
      final run = AgentRun(
        kind: 'ask',
        startedAt: DateTime(2026, 12, 10, 9),
        steps: 2,
        ok: false,
        message: '预算用完',
        traceId: 'abc',
        model: 'hy4-flash',
        tools: 'search_diary',
        errorCode: 'E_BUDGET',
        stepsDetail: const <Map<String, Object?>>[
          <String, Object?>{'step': 1, 'tool': 'search_diary', 'ok': true},
        ],
      );
      final back = AgentRun.fromJson(
        jsonDecode(jsonEncode(run.toJson())) as Map<String, dynamic>,
      );
      expect(back.traceId, 'abc');
      expect(back.model, 'hy4-flash');
      expect(back.errorCode, 'E_BUDGET');
      expect(back.stepsDetail.single['tool'], 'search_diary');
    });
  });

  group('ModelRuntime 统计', () {
    test('health 按角色聚合并算失败率', () async {
      final dir = Directory.systemTemp.createTempSync('mdiary_stats');
      addTearDown(() => dir.deleteSync(recursive: true));
      final stats = File(p.join(dir.path, 'model_stats.jsonl'));
      final now = DateTime.now().toUtc();
      stats.writeAsStringSync(
        <String>[
          jsonEncode(<String, Object?>{
            'at': now.toIso8601String(),
            'role': 'chat',
            'profile': 'p1',
            'model': 'hy4-flash',
            'ms': 100,
            'ok': true,
          }),
          jsonEncode(<String, Object?>{
            'at': now.toIso8601String(),
            'role': 'chat',
            'profile': 'p1',
            'model': 'hy4-flash',
            'ms': 300,
            'ok': false,
            'error_code': 'empty_content',
          }),
          'not json',
        ].join('\n'),
      );
      final runtime = ModelRuntime(
        registry: ModelRegistry(),
        statsPath: stats.path,
      );
      final health = runtime.health();
      expect(health.length, 1);
      expect(health.single.calls, 2);
      expect(health.single.failures, 1);
      expect(health.single.avgMs, 200);
      expect(health.single.healthy, isFalse, reason: '一半失败超过 20% 容忍线');
      expect(health.single.label, '50% · 200ms · 2 次');
    });
  });
}
