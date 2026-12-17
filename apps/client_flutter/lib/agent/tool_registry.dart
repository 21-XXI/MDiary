import '../rag/agent_config.dart';

/// 工具能力域：权限按域开关，不再是一堆布尔。
enum ToolDomain {
  diaryRead('read_diary', '读日记/检索'),
  diaryWrite('write_diary', '写日记'),
  web('web', '联网'),
  appCommand('app_commands', '软件命令'),
  fsExport('fs_export', '导出到目录'),
  skill('skills', '外部技能');

  const ToolDomain(this.key, this.label);

  final String key;
  final String label;
}

/// 一个工具的定义：名字、说明、入参 schema、能力域、是否有副作用。
class ToolSpec {
  const ToolSpec({
    required this.name,
    required this.description,
    required this.domain,
    this.schema = const <String, Object?>{'type': 'object'},
    this.destructive = false,
  });

  final String name;
  final String description;
  final ToolDomain domain;
  final Map<String, Object?> schema;

  /// 会建库/批量写条目：agent 循环不直接调用，只走预览卡片。
  final bool destructive;

  Map<String, Object?> toDescriptor() => <String, Object?>{
    'name': name,
    'description': description,
    'inputSchema': schema,
    'annotations': <String, Object?>{
      'readOnlyHint': !destructive && domain != ToolDomain.diaryWrite,
    },
  };
}

/// 工具注册表：应用内循环、MCP、设置页共用一张表。
class ToolRegistry {
  ToolRegistry(List<ToolSpec> specs)
    : specs = List<ToolSpec>.unmodifiable(specs),
      _byName = <String, ToolSpec>{
        for (final spec in specs) spec.name: spec,
      };

  /// 软件自带的默认工具集（不含 MCP 存量只读工具，那些由 mcp_server 提供）。
  factory ToolRegistry.standard() => ToolRegistry(const <ToolSpec>[
    ToolSpec(
      name: 'search_diary',
      description: '混合检索日记与附件，返回片段与分数。',
      domain: ToolDomain.diaryRead,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'query': <String, Object?>{'type': 'string'},
          'k': <String, Object?>{'type': 'integer', 'minimum': 1, 'maximum': 20},
        },
        'required': <String>['query'],
      },
    ),
    ToolSpec(
      name: 'get_entry',
      description: '按 id 或日期取一篇日记全文。',
      domain: ToolDomain.diaryRead,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'id': <String, Object?>{'type': 'string'},
          'date': <String, Object?>{'type': 'string'},
        },
      },
    ),
    ToolSpec(
      name: 'get_soul',
      description: '读 soul.md（灵魂档案）。',
      domain: ToolDomain.diaryRead,
    ),
    ToolSpec(
      name: 'web_search',
      description: '联网搜索，返回标题/链接/摘要（只读，需开启联网）。',
      domain: ToolDomain.web,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'query': <String, Object?>{'type': 'string'},
          'k': <String, Object?>{'type': 'integer', 'minimum': 1, 'maximum': 20},
        },
        'required': <String>['query'],
      },
    ),
    ToolSpec(
      name: 'web_fetch',
      description: '抓一个 http/https 网页的正文（去脚本样式，按字数截断；只读）。',
      domain: ToolDomain.web,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'url': <String, Object?>{'type': 'string'},
          'max_chars': <String, Object?>{
            'type': 'integer',
            'minimum': 500,
            'maximum': 20000,
          },
        },
        'required': <String>['url'],
      },
    ),
    ToolSpec(
      name: 'save_material',
      description: '把一段学习材料写成 .md 到已授权目录（需开启导出）。',
      domain: ToolDomain.fsExport,
      destructive: true,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'name': <String, Object?>{'type': 'string'},
          'text': <String, Object?>{'type': 'string'},
        },
        'required': <String>['name', 'text'],
      },
    ),
    ToolSpec(
      name: 'app_search',
      description: '软件检索命令：在当前库检索（只读）。',
      domain: ToolDomain.diaryRead,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'query': <String, Object?>{'type': 'string'},
          'k': <String, Object?>{'type': 'integer', 'minimum': 1, 'maximum': 20},
        },
        'required': <String>['query'],
      },
    ),
    ToolSpec(
      name: 'app_reindex',
      description: '软件命令：增量重建检索索引（写索引，幂等）。',
      domain: ToolDomain.appCommand,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'force': <String, Object?>{'type': 'boolean'},
        },
      },
    ),
    ToolSpec(
      name: 'app_daily',
      description: '软件命令：跑一次每日语义整理（摘要+标签建议）。',
      domain: ToolDomain.appCommand,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'force': <String, Object?>{'type': 'boolean'},
        },
      },
    ),
    ToolSpec(
      name: 'app_report',
      description: '软件命令：生成某日日报（缺省昨天）。',
      domain: ToolDomain.appCommand,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'date': <String, Object?>{'type': 'string'},
          'force': <String, Object?>{'type': 'boolean'},
        },
      },
    ),
    ToolSpec(
      name: 'app_soul',
      description: '软件命令：重新生成 soul.md。',
      domain: ToolDomain.appCommand,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'force': <String, Object?>{'type': 'boolean'},
        },
      },
    ),
    ToolSpec(
      name: 'app_skill',
      description: '软件命令：预览蒸馏 skill（不落盘）。',
      domain: ToolDomain.appCommand,
    ),
    ToolSpec(
      name: 'app_status',
      description: '软件自检：库/索引/模型配置/最近运行/模型健康度摘要。',
      domain: ToolDomain.diaryRead,
    ),
    ToolSpec(
      name: 'run_skill',
      description: '执行一个已启用的外部技能（提示词/脚本/应用命令）；每次执行都会让用户确认。',
      domain: ToolDomain.skill,
      schema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'id': <String, Object?>{'type': 'string'},
          'params': <String, Object?>{'type': 'object'},
        },
        'required': <String>['id'],
      },
    ),
  ]);

  final List<ToolSpec> specs;
  final Map<String, ToolSpec> _byName;

  ToolSpec? byName(String name) => _byName[name];

  bool contains(String name) => _byName.containsKey(name);

  Set<String> get names => _byName.keys.toSet();

  /// MCP 进程能真正执行的工具名：`app_*` 依赖应用内命令宿主，技能执行需要
  /// 询问单确认；无头进程里这两类都调不动，因此不暴露（避免“列得出来却用不了”）。
  Set<String> get mcpNames => <String>{
    for (final spec in specs)
      if (spec.domain != ToolDomain.skill &&
          !spec.name.startsWith('app_'))
        spec.name,
  };

  List<Map<String, Object?>> get descriptors =>
      <Map<String, Object?>>[for (final spec in specs) spec.toDescriptor()];

  /// 按配置筛出本轮允许的工具（破坏性工具永远不进自由循环）。
  Set<String> allowedFor(AgentConfig config) {
    final out = <String>{};
    for (final spec in specs) {
      if (spec.destructive) continue;
      final allowed = switch (spec.domain) {
        ToolDomain.diaryRead => config.allowSearchDiary || config.allowReadFolder,
        ToolDomain.diaryWrite => config.allowWriteDiary,
        ToolDomain.web => config.allowWebSearch,
        ToolDomain.appCommand => config.allowAppCommands,
        ToolDomain.fsExport => false,
        ToolDomain.skill => config.allowReadSkill,
      };
      if (allowed) out.add(spec.name);
    }
    return out;
  }

  /// 提示词里的工具签名（`name{"a","b"}`）：只列 [names] 中、且不在 [skip] 里的工具。
  ///
  /// 之前这段是手写常量，加了新工具忘了写就永远调不到（web_search 就漏过一轮）；
  /// 现在由同一张表生成，返回串已含前导 ` / `，可直接拼进协议句。
  String protocolHint(
    Set<String> names, {
    Set<String> skip = const <String>{'search_diary', 'get_entry', 'get_soul'},
  }) {
    final parts = <String>[];
    for (final spec in specs) {
      if (!names.contains(spec.name) || skip.contains(spec.name)) continue;
      parts.add('${spec.name}${_argHint(spec.schema)}');
    }
    return parts.isEmpty ? '' : ' / ${parts.join(' / ')}';
  }

  static String _argHint(Map<String, Object?> schema) {
    final properties = schema['properties'];
    if (properties is! Map || properties.isEmpty) return '{}';
    return '{${properties.keys.map((key) => '"$key"').join(',')}}';
  }

  /// 极简 JSON Schema 校验：只认 type/required/enum/minimum/maximum/properties。
  /// 返回 null 表示通过，否则是可回灌给模型的中文错误。
  String? validate(String name, Map<String, Object?> args) {
    final spec = _byName[name];
    if (spec == null) return '没有这个工具：$name';
    final schema = spec.schema;
    final required = schema['required'];
    if (required is List) {
      for (final key in required) {
        if (!args.containsKey('$key')) return '缺少参数 $key';
      }
    }
    final props = schema['properties'];
    if (props is Map) {
      for (final entry in args.entries) {
        final rule = props[entry.key];
        if (rule is! Map) continue;
        final type = '${rule['type'] ?? ''}';
        final value = entry.value;
        final ok = switch (type) {
          'string' => value is String,
          'integer' => value is int || (value is num && value == value.roundToDouble()),
          'number' => value is num,
          'boolean' => value is bool,
          'object' => value is Map,
          'array' => value is List,
          '' => true,
          _ => true,
        };
        if (!ok) return '参数 ${entry.key} 应为 $type';
        if (rule['enum'] is List && !(rule['enum']! as List).contains(value)) {
          return '参数 ${entry.key} 只能是 ${(rule['enum']! as List).join('/')}';
        }
        if (value is num) {
          final min = rule['minimum'];
          final max = rule['maximum'];
          if (min is num && value < min) return '参数 ${entry.key} 不能小于 $min';
          if (max is num && value > max) return '参数 ${entry.key} 不能大于 $max';
        }
      }
    }
    return null;
  }
}
