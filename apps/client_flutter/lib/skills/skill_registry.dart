import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'skill_manifest.dart';

/// 技能目录 + 状态：扫描 `<数据目录>/skills` 与 `<库>/skills`，库内同名覆盖全局。
class SkillRegistry {
  SkillRegistry({required this.dataRoot, required this.libraryDir});

  final String dataRoot;
  final String libraryDir;

  final List<SkillManifest> _skills = <SkillManifest>[];
  final List<SkillParseResult> _errors = <SkillParseResult>[];
  Map<String, Object?> _state = <String, Object?>{};
  bool _loaded = false;

  String get globalSkillsDir => p.join(dataRoot, 'skills');
  String get librarySkillsDir => p.join(libraryDir, 'skills');
  File get stateFile => File(p.join(dataRoot, 'skills_state.json'));

  List<SkillManifest> get skills => List<SkillManifest>.unmodifiable(_skills);
  List<SkillParseResult> get errors =>
      List<SkillParseResult>.unmodifiable(_errors);

  SkillManifest? byId(String id) {
    for (final skill in _skills) {
      if (skill.id == id) return skill;
    }
    return null;
  }

  void refresh({bool createDirs = true}) {
    if (createDirs) {
      Directory(globalSkillsDir).createSync(recursive: true);
      Directory(librarySkillsDir).createSync(recursive: true);
    }
    _loadState();
    _skills.clear();
    _errors.clear();
    final merged = <String, SkillManifest>{};
    for (final entry in <(String, SkillSource)>[
      (globalSkillsDir, SkillSource.global),
      (librarySkillsDir, SkillSource.library),
    ]) {
      final dir = Directory(entry.$1);
      if (!dir.existsSync()) continue;
      for (final child in dir.listSync()) {
        if (child is! Directory) continue;
        final file = File(p.join(child.path, 'SKILL.md'));
        if (!file.existsSync()) continue;
        final parsed = SkillManifest.parseFile(file, source: entry.$2);
        if (parsed.ok) {
          merged[parsed.skill!.id] = parsed.skill!;
        } else {
          _errors.add(parsed);
        }
      }
    }
    final list = merged.values.toList()
      ..sort((a, b) {
        final byKind = a.kind.index.compareTo(b.kind.index);
        return byKind != 0 ? byKind : a.name.compareTo(b.name);
      });
    _skills.addAll(list);
    _loaded = true;
  }

  void _loadState() {
    final file = stateFile;
    if (!file.existsSync()) {
      _state = <String, Object?>{};
      return;
    }
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      _state = decoded is Map<String, dynamic>
          ? decoded.cast<String, Object?>()
          : <String, Object?>{};
    } on Object {
      _state = <String, Object?>{};
    }
  }

  void _saveState() {
    stateFile.parent.createSync(recursive: true);
    stateFile.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(_state),
      flush: true,
    );
  }

  Map<String, Object?> _map(String key) {
    final value = _state[key];
    return value is Map ? value.cast<String, Object?>() : <String, Object?>{};
  }

  bool isTrusted(String id) => (_state['trusted'] is List)
      ? (_state['trusted']! as List).contains(id)
      : false;

  void trust(String id) {
    final list = <String>{
      for (final item
          in (_state['trusted'] is List)
              ? _state['trusted']! as List
              : const <Object?>[])
        '$item',
      id,
    }.toList();
    _state['trusted'] = list;
    _saveState();
  }

  /// 默认：提示词/命令启用；脚本未信任前不启用。
  bool isEnabled(SkillManifest skill) {
    final enabled = _map('enabled');
    final value = enabled[skill.id];
    if (value is bool) return value;
    return !skill.isScript || isTrusted(skill.id);
  }

  void setEnabled(SkillManifest skill, bool enabled) {
    final map = <String, Object?>{..._map('enabled'), skill.id: enabled};
    _state['enabled'] = map;
    _saveState();
  }

  Map<String, Object?> lastParams(String id) => Map<String, Object?>.from(
    _map('last_params')[id] is Map
        ? (_map('last_params')[id]! as Map).cast<String, Object?>()
        : const <String, Object?>{},
  );

  void saveLastParams(String id, Map<String, Object?> params) {
    final all = <String, Object?>{..._map('last_params'), id: params};
    _state['last_params'] = all;
    _saveState();
  }

  DateTime? lastRun(String id) {
    final value = _map('recent')[id];
    return value is String ? DateTime.tryParse(value) : null;
  }

  void markRun(String id) {
    final all = <String, Object?>{
      ..._map('recent'),
      id: DateTime.now().toIso8601String(),
    };
    _state['recent'] = all;
    _saveState();
  }

  // ───────────────────────── 脚本授权（可记住） ─────────────────────────

  /// 技能目录内容哈希：SKILL.md 与全部附带文件（脚本等）。
  /// 任一文件改动都会使已记住的授权失效，需重新确认。
  static String contentHash(SkillManifest skill) {
    final dir = Directory(skill.dirPath);
    final files = <File>[];
    if (dir.existsSync()) {
      for (final entity in dir.listSync(recursive: true)) {
        if (entity is File) files.add(entity);
      }
    }
    files.sort((a, b) => a.path.compareTo(b.path));
    final builder = BytesBuilder();
    for (final file in files) {
      builder.add(utf8.encode(p.relative(file.path, from: skill.dirPath)));
      builder.add(file.readAsBytesSync());
    }
    return sha256.convert(builder.takeBytes()).toString();
  }

  Map<String, Object?> _grants() {
    final value = _state['grants'];
    return value is Map ? value.cast<String, Object?>() : <String, Object?>{};
  }

  int get grantCount => _grants().length;

  /// 已记住且内容未变才算有授权。
  bool isGranted(SkillManifest skill) {
    final entry = _grants()[skill.id];
    if (entry is! Map) return false;
    return entry['hash'] == contentHash(skill);
  }

  void grant(SkillManifest skill) {
    final all = <String, Object?>{
      ..._grants(),
      skill.id: <String, Object?>{
        'hash': contentHash(skill),
        'at': DateTime.now().toIso8601String(),
      },
    };
    _state['grants'] = all;
    _saveState();
  }

  void clearGrants() {
    _state.remove('grants');
    _saveState();
  }

  /// 首次启动放一个示例，省得用户面对空目录。
  void ensureSample() {
    final dir = Directory(globalSkillsDir);
    dir.createSync(recursive: true);
    final sampleFile = File(
      p.join(globalSkillsDir, 'weekly-review', 'SKILL.md'),
    );
    final hasAny = dir.listSync().any((item) {
      return item is Directory &&
          File(p.join(item.path, 'SKILL.md')).existsSync();
    });
    if (!hasAny) {
      sampleFile.parent.createSync(recursive: true);
      sampleFile.writeAsStringSync(_weeklyReviewSample, flush: true);
      return;
    }
    // 示例模板升级：只替换仍是旧版原文的文件，用户改过就不动。
    if (sampleFile.existsSync()) {
      final raw = sampleFile.readAsStringSync();
      if (raw.contains(_weeklyReviewSampleV1Mark) ||
          raw.contains('情绪开关：{{emotion}}')) {
        sampleFile.writeAsStringSync(_weeklyReviewSample, flush: true);
      }
    }
  }

  static const String _weeklyReviewSampleV1Mark = '按周汇总日记，输出做成的事、没做成的事与下周调整';

  static const String _weeklyReviewSample = '''---
id: weekly-review
name: 周复盘
description: 按周汇总日记，围绕关注领域做三段式复盘
kind: prompt
params:
  - key: week
    label: 哪一周
    type: date
    required: true
  - key: focus
    label: 关注领域
    type: multi
    options: [工作, 学习, 健康, 关系]
    default: [工作, 学习]
    required: true
    help: 可多选，复盘只围绕选中的领域展开
  - key: tone
    label: 语气
    type: select
    options: [简洁, 详细]
    default: 简洁
  - key: emotion
    label: 分析情绪
    type: bool
    default: true
    help: 开启时在开头补一句本周状态
data: [diary, soul]
allow_cloud: true
output: card
---
请阅读 {{week}} 所在周的日记，围绕「{{focus}}」做一次{{tone}}的周复盘。

{{#if emotion}}在复盘开头补一句「本周状态：……」（不超过 30 字）。{{/if}}

输出三段，每段最多 3 条，结论先行：
1. 做成的事：每条带日期与出处；
2. 没做成的事：说清卡在哪里，不要泛泛而谈；
3. 下周只调整一件事：给一个能立刻执行的动作。

日记里没有依据的地方直说「日记里没有提到」，不要编造，不要输出分析过程。
''';

  /// 导入一个 `SKILL.md`：校验通过后复制到全局技能目录。
  SkillParseResult importMarkdown(String sourcePath) {
    final file = File(sourcePath);
    if (!file.existsSync()) {
      return SkillParseResult.failed(sourcePath, '文件不存在');
    }
    final parsed = SkillManifest.parseFile(file, source: SkillSource.global);
    if (!parsed.ok) return parsed;
    final target = Directory(p.join(globalSkillsDir, parsed.skill!.id))
      ..createSync(recursive: true);
    final copy = File(p.join(target.path, 'SKILL.md'));
    copy.writeAsStringSync(file.readAsStringSync(), flush: true);
    // 同目录旁的脚本一起复制，方便脚本技能导入。
    for (final sibling in file.parent.listSync()) {
      if (sibling is File && p.basename(sibling.path) != 'SKILL.md') {
        sibling.copySync(p.join(target.path, p.basename(sibling.path)));
      }
    }
    refresh();
    return SkillParseResult.ok(byId(parsed.skill!.id) ?? parsed.skill!);
  }

  /// 导出技能文件夹到目标目录（不压缩，避免引入平台相关打包器）。
  String exportFolder(SkillManifest skill, String destinationDir) {
    final target = Directory(p.join(destinationDir, skill.id));
    if (target.existsSync()) target.deleteSync(recursive: true);
    target.createSync(recursive: true);
    for (final entity in Directory(skill.dirPath).listSync()) {
      final name = p.basename(entity.path);
      if (entity is File) {
        entity.copySync(p.join(target.path, name));
      } else if (entity is Directory) {
        _copyDir(entity, Directory(p.join(target.path, name)));
      }
    }
    return target.path;
  }

  void _copyDir(Directory from, Directory to) {
    to.createSync(recursive: true);
    for (final entity in from.listSync()) {
      final name = p.basename(entity.path);
      if (entity is File) {
        entity.copySync(p.join(to.path, name));
      } else if (entity is Directory) {
        _copyDir(entity, Directory(p.join(to.path, name)));
      }
    }
  }

  bool get loaded => _loaded;
}
