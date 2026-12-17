import 'dart:io';

import 'package:path/path.dart' as p;

import 'mini_yaml.dart';

enum SkillKind {
  prompt('prompt', '提示词'),
  script('script', '脚本'),
  cli('cli', '应用命令');

  const SkillKind(this.wire, this.label);

  final String wire;
  final String label;

  static SkillKind? parse(Object? value) {
    for (final kind in SkillKind.values) {
      if (kind.wire == '$value') return kind;
    }
    return null;
  }
}

enum SkillSource {
  global('本地'),
  library('库内');

  const SkillSource(this.label);

  final String label;
}

/// 询问单里的一个字段。
class SkillParam {
  const SkillParam({
    required this.key,
    required this.label,
    required this.type,
    this.required = false,
    this.defaultValue,
    this.options = const <String>[],
    this.help = '',
  });

  final String key;
  final String label;

  /// text / number / date / select / folder / bool
  final String type;
  final bool required;
  final Object? defaultValue;
  final List<String> options;
  final String help;

  factory SkillParam.fromJson(Map<String, Object?> json) => SkillParam(
    key: '${json['key'] ?? ''}'.trim(),
    label: '${json['label'] ?? json['key'] ?? ''}'.trim(),
    type: '${json['type'] ?? 'text'}'.trim(),
    required: json['required'] == true,
    defaultValue: json['default'],
    options: json['options'] is List
        ? <String>[for (final item in json['options']! as List) '$item']
        : const <String>[],
    help: '${json['help'] ?? ''}'.trim(),
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'key': key,
    'label': label,
    'type': type,
    if (required) 'required': true,
    if (defaultValue != null) 'default': defaultValue,
    if (options.isNotEmpty) 'options': options,
    if (help.isNotEmpty) 'help': help,
  };
}

/// 一个技能：内置不在这里（走代码），外部技能都从 `SKILL.md` 来。
class SkillManifest {
  const SkillManifest({
    required this.id,
    required this.name,
    required this.description,
    required this.kind,
    required this.params,
    required this.data,
    required this.allowCloud,
    required this.output,
    required this.command,
    required this.cwd,
    required this.timeoutMs,
    required this.network,
    required this.writes,
    required this.prompt,
    required this.dirPath,
    required this.source,
    this.version = 1,
  });

  final String id;
  final String name;
  final String description;
  final SkillKind kind;
  final int version;
  final List<SkillParam> params;

  /// 允许注入的数据域：diary / soul / skill。
  final Set<String> data;
  final bool allowCloud;

  /// card：只出卡片；draft：产出草稿，确认后入库。
  final String output;
  final List<String> command;
  final String cwd;
  final int timeoutMs;
  final bool network;
  final Set<String> writes;
  final String prompt;
  final String dirPath;
  final SkillSource source;

  bool get isScript => kind == SkillKind.script;
  bool get isPrompt => kind == SkillKind.prompt;
  bool get isCli => kind == SkillKind.cli;
  bool get wantsDraft => output == 'draft';

  String get commandPreview => command.isEmpty ? '' : command.join(' ');

  /// 解析 `SKILL.md`；任何校验失败返回 null 并给出原因。
  static SkillParseResult parseFile(File file, {required SkillSource source}) {
    final dirPath = file.parent.path;
    final dirId = p.basename(dirPath);
    String raw;
    try {
      raw = file.readAsStringSync();
    } on Object catch (error) {
      return SkillParseResult.failed(dirPath, '读取失败：$error');
    }
    final normalized = raw.replaceFirst('\uFEFF', '');
    final match = RegExp(
      r'^---\s*\r?\n([\s\S]*?)\r?\n---\s*\r?\n?([\s\S]*)$',
    ).firstMatch(normalized);
    if (match == null) {
      return SkillParseResult.failed(dirPath, '缺少 frontmatter（首尾 ---）');
    }
    Map<String, Object?> meta;
    try {
      meta = MiniYaml.parse(match.group(1)!);
    } on Object catch (error) {
      return SkillParseResult.failed(dirPath, 'frontmatter 解析失败：$error');
    }
    final body = match.group(2)!.trim();
    final id = '${meta['id'] ?? dirId}'.trim();
    if (!RegExp(r'^[a-z0-9][a-z0-9-]*$').hasMatch(id)) {
      return SkillParseResult.failed(dirPath, 'id 只能是小写字母/数字/短横线');
    }
    final name = '${meta['name'] ?? ''}'.trim();
    if (name.isEmpty) return SkillParseResult.failed(dirPath, '缺少 name');
    final kind = SkillKind.parse(meta['kind'] ?? 'prompt');
    if (kind == null) {
      return SkillParseResult.failed(
        dirPath,
        'kind 只能是 prompt / script / cli',
      );
    }
    final rawParams = meta['params'];
    final params = <SkillParam>[];
    if (rawParams is List) {
      for (final item in rawParams) {
        if (item is! Map) continue;
        final param = SkillParam.fromJson(
          item.map((key, value) => MapEntry('$key', value)),
        );
        if (param.key.isEmpty) continue;
        if (params.any((existing) => existing.key == param.key)) {
          return SkillParseResult.failed(dirPath, '参数重复：${param.key}');
        }
        if (!const <String>{
          'text',
          'number',
          'date',
          'select',
          'multi',
          'folder',
          'bool',
        }.contains(param.type)) {
          return SkillParseResult.failed(
            dirPath,
            '参数 ${param.key} 的类型不支持：${param.type}',
          );
        }
        params.add(param);
      }
    }
    final command = <String>[];
    final rawCommand = meta['command'];
    if (rawCommand is String) {
      return SkillParseResult.failed(dirPath, 'command 必须是数组，不能是字符串');
    }
    if (rawCommand is List) {
      for (final item in rawCommand) {
        final part = '$item'.trim();
        if (part.isEmpty) continue;
        command.add(part);
      }
    }
    if ((kind == SkillKind.script || kind == SkillKind.cli) &&
        command.isEmpty) {
      return SkillParseResult.failed(dirPath, '脚本/命令技能必须声明 command');
    }
    final cwd = '${meta['cwd'] ?? '.'}'.trim();
    if (p.isAbsolute(cwd) || p.split(cwd).contains('..')) {
      return SkillParseResult.failed(dirPath, 'cwd 必须是技能目录内的相对路径');
    }
    final writes = <String>{
      for (final item in (meta['writes'] is List)
          ? meta['writes']! as List
          : const <Object?>[])
        '$item',
    };
    if (writes.contains('db')) {
      return SkillParseResult.failed(dirPath, 'writes 不允许 db，脚本只能写草稿');
    }
    if (writes.any((item) => item != 'draft' && item != 'none')) {
      return SkillParseResult.failed(dirPath, 'writes 只能是 draft / none');
    }
    final data = <String>{
      for (final item in (meta['data'] is List)
          ? meta['data']! as List
          : const <Object?>[])
        '$item',
    };
    final unknownData = data.difference(const <String>{
      'diary',
      'soul',
      'skill',
    });
    if (unknownData.isNotEmpty) {
      return SkillParseResult.failed(
        dirPath,
        'data 不支持：${unknownData.join(' / ')}',
      );
    }
    final output = '${meta['output'] ?? 'card'}'.trim();
    if (output != 'card' && output != 'draft') {
      return SkillParseResult.failed(dirPath, 'output 只能是 card / draft');
    }
    final timeoutMs = (meta['timeout_ms'] is num)
        ? (meta['timeout_ms']! as num).toInt().clamp(5000, 300000)
        : 60000;
    return SkillParseResult.ok(
      SkillManifest(
        id: id,
        name: name,
        description: '${meta['description'] ?? ''}'.trim(),
        kind: kind,
        version: meta['version'] is num
            ? (meta['version']! as num).toInt()
            : 1,
        params: params,
        data: data,
        allowCloud: meta['allow_cloud'] == true,
        output: output,
        command: command,
        cwd: cwd,
        timeoutMs: timeoutMs,
        network: meta['network'] == true,
        writes: writes,
        prompt: body,
        dirPath: dirPath,
        source: source,
      ),
    );
  }
}

class SkillParseResult {
  const SkillParseResult({this.skill, this.dirPath = '', this.error});

  final SkillManifest? skill;
  final String dirPath;
  final String? error;

  bool get ok => skill != null;

  factory SkillParseResult.ok(SkillManifest skill) =>
      SkillParseResult(skill: skill, dirPath: skill.dirPath);

  factory SkillParseResult.failed(String dirPath, String error) =>
      SkillParseResult(dirPath: dirPath, error: error);
}
