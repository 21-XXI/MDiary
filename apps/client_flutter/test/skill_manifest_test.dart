import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/skills/mini_yaml.dart';
import 'package:mdiary/skills/skill_manifest.dart';
import 'package:mdiary/skills/skill_registry.dart';

void main() {
  group('MiniYaml', () {
    test('解析 frontmatter 子集：标量、行内列表、参数列表', () {
      final map = MiniYaml.parse('''
id: weekly-review
name: 周复盘
kind: prompt
params:
  - key: week
    label: 哪一周
    type: date
    required: true
  - { key: tone, label: 语气, type: select, options: [简洁, 详细] }
data: [diary, soul]
allow_cloud: false
timeout_ms: 60000
''');
      expect(map['id'], 'weekly-review');
      expect(map['params'], isA<List>());
      final params = (map['params']! as List).cast<Map>();
      expect(params, hasLength(2));
      expect(params.first['required'], isTrue);
      expect(params[1]['options'], <Object?>['简洁', '详细']);
      expect(map['data'], <Object?>['diary', 'soul']);
      expect(map['allow_cloud'], isFalse);
      expect(map['timeout_ms'], 60000);
    });
  });

  group('SkillManifest', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('skill_manifest_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    SkillParseResult parse(String content, {String dir = 'weekly-review'}) {
      final folder = Directory('${tmp.path}/$dir')..createSync(recursive: true);
      final file = File('${folder.path}/SKILL.md')
        ..writeAsStringSync(content);
      return SkillManifest.parseFile(file, source: SkillSource.global);
    }

    test('提示词技能：参数、数据域、正文模板', () {
      final result = parse('''---
id: weekly-review
name: 周复盘
description: 按周汇总
kind: prompt
params:
  - key: week
    label: 哪一周
    type: date
    required: true
data: [diary, soul]
output: card
---
请复盘 {{week}} 的日记。
''');
      expect(result.ok, isTrue, reason: result.error);
      final skill = result.skill!;
      expect(skill.kind, SkillKind.prompt);
      expect(skill.params.single.key, 'week');
      expect(skill.data, contains('diary'));
      expect(skill.prompt, contains('{{week}}'));
    });

    test('多选参数与布尔开关', () {
      final result = parse('''---
id: weekly-review
name: 周复盘
kind: prompt
params:
  - key: focus
    label: 关注领域
    type: multi
    options: [工作, 学习]
    default: [工作, 学习]
    required: true
  - key: emotion
    label: 分析情绪
    type: bool
    default: true
---
复盘 {{focus}} {{emotion}}
''', dir: 'weekly-review');
      expect(result.ok, isTrue, reason: result.error);
      final params = result.skill!.params;
      expect(params.first.type, 'multi');
      expect(params.first.defaultValue, <Object?>['工作', '学习']);
      expect(params.last.defaultValue, isTrue);
    });

    test('拒绝字符串 command 与越界 cwd', () {
      final stringCommand = parse('''---
id: x
name: 脚本
kind: script
command: "pwsh -File run.ps1"
---
''');
      expect(stringCommand.ok, isFalse);
      expect(stringCommand.error, contains('数组'));

      final escape = parse('''---
id: y
name: 越界
kind: script
command: [pwsh, -File, run.ps1]
cwd: ../outside
---
''', dir: 'y');
      expect(escape.ok, isFalse);
      expect(escape.error, contains('cwd'));
    });

    test('拒绝 writes: db', () {
      final result = parse('''---
id: z
name: 写库
kind: script
command: [pwsh, -File, run.ps1]
writes: [db]
---
''', dir: 'z');
      expect(result.ok, isFalse);
      expect(result.error, contains('db'));
    });
  });

  group('SkillRegistry', () {
    late Directory tmp;
    late SkillRegistry registry;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('skill_registry_');
      registry = SkillRegistry(
        dataRoot: '${tmp.path}/data',
        libraryDir: '${tmp.path}/lib',
      );
      Directory('${tmp.path}/data/skills/global-demo')
        ..createSync(recursive: true)
        ..listSync();
      File('${tmp.path}/data/skills/global-demo/SKILL.md')
          .writeAsStringSync('''---
id: demo
name: 全局版
kind: prompt
---
你好
''');
      Directory('${tmp.path}/lib/skills/lib-demo').createSync(recursive: true);
      File('${tmp.path}/lib/skills/lib-demo/SKILL.md')
          .writeAsStringSync('''---
id: demo
name: 库内版
kind: prompt
---
你好
''');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('库内同名覆盖全局', () {
      registry.refresh(createDirs: false);
      expect(registry.skills, hasLength(1));
      expect(registry.skills.single.name, '库内版');
      expect(registry.skills.single.source, SkillSource.library);
    });

    test('脚本默认未启用，信任后才启用；记住上次参数', () {
      File('${tmp.path}/lib/skills/lib-demo/SKILL.md')
          .writeAsStringSync('''---
id: demo
name: 脚本版
kind: script
command: [pwsh, -File, run.ps1]
params:
  - { key: day, label: 日期, type: text }
---
''');
      registry.refresh(createDirs: false);
      final skill = registry.skills.single;
      expect(skill.isScript, isTrue);
      expect(registry.isEnabled(skill), isFalse);
      registry.trust(skill.id);
      expect(registry.isEnabled(skill), isTrue);

      registry.saveLastParams(skill.id, <String, Object?>{'day': '2026-12-11'});
      expect(registry.lastParams(skill.id)['day'], '2026-12-11');
    });
    test('旧版示例会被升级，非示例文件不动', () {
      final data = '${tmp.path}/d2';
      final sample = File('$data/skills/weekly-review/SKILL.md')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '---\nid: weekly-review\nname: 周复盘\n'
          'description: 按周汇总日记，输出做成的事、没做成的事与下周调整\n'
          'kind: prompt\n---\n旧模板',
        );
      SkillRegistry(dataRoot: data, libraryDir: '${tmp.path}/l2').ensureSample();
      expect(sample.readAsStringSync(), contains('{{focus}}'));

      final edited = File('$data/skills/mine/SKILL.md')
        ..createSync(recursive: true)
        ..writeAsStringSync('---\nid: mine\nname: 我的\nkind: prompt\n---\n别动');
      SkillRegistry(dataRoot: data, libraryDir: '${tmp.path}/l2').ensureSample();
      expect(edited.readAsStringSync(), contains('别动'));
    });
  });
}
