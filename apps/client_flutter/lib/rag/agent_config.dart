import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Agent 配置：预算 + 能力域 + 导出目录 + 确认策略 + 日志开关。
///
/// v2（2.10.0）在 v1 的扁平字段上增量扩展，旧文件直接可读：
/// 缺字段用默认值，旧版本读新文件也只是忽略不认识的键。
class AgentConfig {
  const AgentConfig({
    this.maxSteps = 6,
    this.maxTokens = 30000,
    this.maxMs = 180000,
    this.allowReadFolder = true,
    this.allowCreateLibrary = true,
    this.allowWriteDiary = true,
    this.allowReadSkill = true,
    this.allowSearchDiary = false,
    this.allowWebSearch = false,
    this.allowAppCommands = false,
    this.allowFsExport = true,
    this.confirmBeforeWrite = true,
    this.exportRoots = const <String>[],
    this.logEnabled = true,
  });

  final int maxSteps;
  final int maxTokens;
  final int maxMs;
  final bool allowReadFolder;
  final bool allowCreateLibrary;
  final bool allowWriteDiary;
  final bool allowReadSkill;
  final bool allowSearchDiary;

  /// 允许 agent 工具循环联网搜索（web_search/save_material），默认关。
  final bool allowWebSearch;

  /// 允许 agent 调用软件自身命令（重建索引/日报/摘要/soul/蒸馏），默认关。
  final bool allowAppCommands;

  /// 允许把材料写到 [exportRoots] 里（没有根目录时等于没有权限）。
  final bool allowFsExport;

  /// 写操作前必须出预览卡片确认。
  final bool confirmBeforeWrite;
  final List<String> exportRoots;
  final bool logEnabled;

  AgentConfig copyWith({
    int? maxSteps,
    int? maxTokens,
    int? maxMs,
    bool? allowReadFolder,
    bool? allowCreateLibrary,
    bool? allowWriteDiary,
    bool? allowReadSkill,
    bool? allowSearchDiary,
    bool? allowWebSearch,
    bool? allowAppCommands,
    bool? allowFsExport,
    bool? confirmBeforeWrite,
    List<String>? exportRoots,
    bool? logEnabled,
  }) => AgentConfig(
    maxSteps: maxSteps ?? this.maxSteps,
    maxTokens: maxTokens ?? this.maxTokens,
    maxMs: maxMs ?? this.maxMs,
    allowReadFolder: allowReadFolder ?? this.allowReadFolder,
    allowCreateLibrary: allowCreateLibrary ?? this.allowCreateLibrary,
    allowWriteDiary: allowWriteDiary ?? this.allowWriteDiary,
    allowReadSkill: allowReadSkill ?? this.allowReadSkill,
    allowSearchDiary: allowSearchDiary ?? this.allowSearchDiary,
    allowWebSearch: allowWebSearch ?? this.allowWebSearch,
    allowAppCommands: allowAppCommands ?? this.allowAppCommands,
    allowFsExport: allowFsExport ?? this.allowFsExport,
    confirmBeforeWrite: confirmBeforeWrite ?? this.confirmBeforeWrite,
    exportRoots: exportRoots ?? this.exportRoots,
    logEnabled: logEnabled ?? this.logEnabled,
  );

  /// 追加一个导出根目录（规范化、去重）。
  AgentConfig withExportRoot(String path) {
    final normalized = p.normalize(path);
    if (exportRoots.contains(normalized)) return this;
    return copyWith(exportRoots: <String>[...exportRoots, normalized]);
  }

  AgentConfig withoutExportRoot(String path) => copyWith(
    exportRoots: <String>[
      for (final root in exportRoots)
        if (root != path) root,
    ],
  );

  /// 目标路径是否落在授权根内（防 `..` 与同前缀兄弟目录）。
  bool canExportTo(String path) {
    if (!allowFsExport) return false;
    final target = p.normalize(p.absolute(path));
    for (final root in exportRoots) {
      final base = p.normalize(p.absolute(root));
      if (target == base || p.isWithin(base, target)) return true;
    }
    return false;
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 2,
    'max_steps': maxSteps,
    'max_tokens': maxTokens,
    'max_ms': maxMs,
    'allow_read_folder': allowReadFolder,
    'allow_create_library': allowCreateLibrary,
    'allow_write_diary': allowWriteDiary,
    'allow_read_skill': allowReadSkill,
    'allow_search_diary': allowSearchDiary,
    'allow_web_search': allowWebSearch,
    'allow_app_commands': allowAppCommands,
    'allow_fs_export': allowFsExport,
    'confirm_before_write': confirmBeforeWrite,
    'export_roots': exportRoots,
    'log_enabled': logEnabled,
  };

  factory AgentConfig.fromJson(Map<String, Object?> json) {
    final roots = <String>[];
    final rawRoots = json['export_roots'];
    if (rawRoots is List) {
      for (final item in rawRoots) {
        if (item is String && item.trim().isNotEmpty) roots.add(item.trim());
      }
    }
    int number(Object? value, int fallback, int min, int max) {
      if (value is! num) return fallback;
      return value.toInt().clamp(min, max);
    }

    return AgentConfig(
      maxSteps: number(json['max_steps'], 6, 1, 12),
      maxTokens: number(json['max_tokens'], 30000, 2000, 200000),
      maxMs: number(json['max_ms'], 180000, 10000, 1800000),
      allowReadFolder: json['allow_read_folder'] != false,
      allowCreateLibrary: json['allow_create_library'] != false,
      allowWriteDiary: json['allow_write_diary'] != false,
      allowReadSkill: json['allow_read_skill'] != false,
      allowSearchDiary: json['allow_search_diary'] == true,
      allowWebSearch: json['allow_web_search'] == true,
      allowAppCommands: json['allow_app_commands'] == true,
      allowFsExport: json['allow_fs_export'] != false,
      confirmBeforeWrite: json['confirm_before_write'] != false,
      exportRoots: roots,
      logEnabled: json['log_enabled'] != false,
    );
  }
}

class AgentConfigStore {
  // ignore: prefer_initializing_formals
  AgentConfigStore({String? path}) : _path = path;

  final String? _path;

  String? get path => _path;

  AgentConfig load() {
    final file = path;
    if (file == null) return const AgentConfig();
    final handle = File(file);
    if (!handle.existsSync()) return const AgentConfig();
    try {
      final decoded = jsonDecode(handle.readAsStringSync());
      if (decoded is Map<String, dynamic>) return AgentConfig.fromJson(decoded);
    } on Object {
      // 坏文件用默认
    }
    return const AgentConfig();
  }

  void save(AgentConfig config) {
    final file = path;
    if (file == null) return;
    final handle = File(file);
    handle.parent.createSync(recursive: true);
    handle.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(config.toJson()),
      flush: true,
    );
  }
}

/// 一次 Agent 运行的记录（v2 增加 trace/工具/错误码；旧行仍可读）。
class AgentRun {
  const AgentRun({
    required this.kind,
    required this.startedAt,
    required this.steps,
    required this.ok,
    required this.message,
    this.traceId = '',
    this.model = '',
    this.tools = '',
    this.errorCode = '',
    this.stepsDetail = const <Map<String, Object?>>[],
  });

  final String kind;
  final DateTime startedAt;
  final int steps;
  final bool ok;
  final String message;
  final String traceId;
  final String model;
  final String tools;
  final String errorCode;
  final List<Map<String, Object?>> stepsDetail;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind,
    'at': startedAt.toIso8601String(),
    'steps': steps,
    'ok': ok,
    'message': message,
    if (traceId.isNotEmpty) 'trace_id': traceId,
    if (model.isNotEmpty) 'model': model,
    if (tools.isNotEmpty) 'tools': tools,
    if (errorCode.isNotEmpty) 'error_code': errorCode,
    if (stepsDetail.isNotEmpty) 'steps_detail': stepsDetail,
  };

  factory AgentRun.fromJson(Map<String, dynamic> json) {
    final detail = <Map<String, Object?>>[];
    final rawDetail = json['steps_detail'];
    if (rawDetail is List) {
      for (final item in rawDetail) {
        if (item is Map) detail.add(Map<String, Object?>.from(item));
      }
    }
    return AgentRun(
      kind: '${json['kind'] ?? 'agent'}',
      startedAt: DateTime.tryParse('${json['at'] ?? ''}') ?? DateTime.now(),
      steps: json['steps'] is int ? json['steps']! as int : 0,
      ok: json['ok'] == true,
      message: '${json['message'] ?? ''}',
      traceId: '${json['trace_id'] ?? ''}',
      model: '${json['model'] ?? ''}',
      tools: '${json['tools'] ?? ''}',
      errorCode: '${json['error_code'] ?? ''}',
      stepsDetail: detail,
    );
  }
}

/// 运行日志（按库）：`<库>/agent/runs.jsonl`。
class AgentRunLog {
  const AgentRunLog(this.path);

  final String path;

  List<AgentRun> load({int limit = 100}) {
    final file = File(path);
    if (!file.existsSync()) return const <AgentRun>[];
    final runs = <AgentRun>[];
    for (final line in file.readAsLinesSync()) {
      if (line.trim().isEmpty) continue;
      try {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic>) runs.add(AgentRun.fromJson(decoded));
      } on FormatException {
        // 坏行跳过
      }
    }
    if (runs.length > limit) {
      return runs.sublist(runs.length - limit);
    }
    return runs;
  }

  void append(AgentRun run) {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${jsonEncode(run.toJson())}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  void clear() {
    final file = File(path);
    if (file.existsSync()) file.deleteSync();
  }

  static String pathFor(String libraryDir) =>
      p.join(libraryDir, 'agent', 'runs.jsonl');
}
