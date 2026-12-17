import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/skills/skill_manifest.dart';
import 'package:mdiary/skills/skill_run.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('skill_script_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  SkillManifest scriptSkill({String cwd = '.', bool network = false}) =>
      SkillManifest(
        id: 'echoer',
        name: '草稿测试',
        description: '',
        kind: SkillKind.script,
        params: const <SkillParam>[],
        data: const <String>{},
        allowCloud: false,
        output: 'draft',
        command: const <String>[
          'powershell',
          '-NoProfile',
          '-ExecutionPolicy',
          'Bypass',
          '-File',
          'run.ps1',
        ],
        cwd: cwd,
        timeoutMs: 20000,
        network: network,
        writes: const <String>{'draft'},
        prompt: '',
        dirPath: tmp.path,
        source: SkillSource.global,
      );

  test('脚本产出草稿并按参数注入环境变量', () async {
    File('${tmp.path}/run.ps1').writeAsStringSync(
      '\uFEFF'
      r'''
$path = Join-Path $env:MDIARY_DRAFT_DIR 'draft.md'
Set-Content -Path $path -Value "# 周报`n`n正文 $env:MDIARY_PARAM_DAY" -Encoding UTF8
''',
    );
    final result = await runScriptSkill(
      skill: scriptSkill(),
      params: <String, Object?>{'day': '2026-12-11'},
      draftDir: '${tmp.path}/out',
      allowNetwork: false,
    );
    expect(result.ok, isTrue, reason: result.message);
    expect(result.drafts, hasLength(1));
    expect(result.drafts.single.title, '周报');
    expect(result.drafts.single.body, contains('2026-12-11'));
  }, skip: !Platform.isWindows);

  test('cwd 越界直接拒绝，不启动进程', () async {
    expect(
      () => runScriptSkill(
        skill: scriptSkill(cwd: '../outside'),
        params: const <String, Object?>{},
        draftDir: '${tmp.path}/out',
        allowNetwork: false,
      ),
      throwsA(isA<SkillException>()),
    );
  });

  test('声明联网但未授权时拒绝执行', () async {
    expect(
      () => runScriptSkill(
        skill: scriptSkill(network: true),
        params: const <String, Object?>{},
        draftDir: '${tmp.path}/out',
        allowNetwork: false,
      ),
      throwsA(isA<SkillException>()),
    );
  });

  test('模板占位符替换', () {
    expect(
      fillSkillTemplate('复盘 {{week}}，语气 {{tone}}', <String, Object?>{
        'week': '2026-12-11',
        'tone': '简洁',
      }),
      '复盘 2026-12-11，语气 简洁',
    );
    expect(
      fillSkillTemplate('关注 {{focus}}', <String, Object?>{
        'focus': <String>['工作', '学习'],
      }),
      '关注 工作、学习',
    );
    expect(
      fillSkillTemplate(
        '开头。{{#if emotion}}补一句本周状态。{{/if}}结尾',
        <String, Object?>{'emotion': false},
      ),
      '开头。结尾',
    );
    expect(
      fillSkillTemplate(
        '开头。{{#if emotion}}补一句本周状态。{{/if}}结尾',
        <String, Object?>{'emotion': true},
      ),
      '开头。补一句本周状态。结尾',
    );
  });
}
