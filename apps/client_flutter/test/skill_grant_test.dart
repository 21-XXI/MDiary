@TestOn('windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/rag/agent_config.dart';
import 'package:mdiary/skills/skill_registry.dart';
import 'package:mdiary/skills/skill_run.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;

/// 2026-12-17：脚本技能「允许并记住」授权——内容哈希失效、folder 参数每次确认。
void main() {
  test('记住授权：技能内容变更后失效，可一键清除', () {
    final sandbox = Directory.systemTemp.createTempSync('mdiary_grant_');
    addTearDown(() => sandbox.deleteSync(recursive: true));
    final skillDir = Directory(p.join(sandbox.path, 'skills', 'grant-demo'))
      ..createSync(recursive: true);
    File(p.join(skillDir.path, 'SKILL.md')).writeAsStringSync(_folderManifest);
    File(p.join(skillDir.path, 'run.ps1')).writeAsStringSync('echo hi');

    final registry = SkillRegistry(
      dataRoot: sandbox.path,
      libraryDir: p.join(sandbox.path, 'lib'),
    );
    registry.refresh();
    final skill = registry.byId('grant-demo');
    expect(skill, isNotNull);
    expect(registry.isGranted(skill!), isFalse);

    registry.grant(skill);
    expect(registry.isGranted(skill), isTrue);
    expect(registry.grantCount, 1);

    File(p.join(skillDir.path, 'run.ps1')).writeAsStringSync('echo changed');
    expect(registry.isGranted(skill), isFalse, reason: '脚本内容变更后授权失效');

    registry.grant(skill);
    registry.clearGrants();
    expect(registry.grantCount, 0);
    expect(registry.isGranted(skill), isFalse);
  });

  group('runSkill 确认链路', () {
    late Directory sandbox;
    late AppDatabase db;
    late AppState state;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('mdiary_grant_run_');
      db = AppDatabase.inMemory();
      final entries = EntryRepository(db);
      final attachments = AttachmentRepository(db);
      final store = AttachmentStore(
        Directory(p.join(sandbox.path, 'attachments')),
        blobs: attachments,
      );
      state = AppState(
        db: db,
        entryRepo: entries,
        attachmentRepo: attachments,
        metaRepo: MetaRepository(db),
        tagRepository: TagRepository(db),
        store: store,
        markdownIo: MarkdownIo(
          entries: entries,
          attachments: attachments,
          store: store,
          tags: TagRepository(db),
        ),
        filePicker: () async => null,
        directoryPicker: (title) async => null,
        dataRootPath: sandbox.path,
        agentConfigStore: AgentConfigStore(
          path: p.join(sandbox.path, 'agents.json'),
        ),
      );
      await state.bootstrap();
      state.setAgentConfig(const AgentConfig(allowRunSkillScripts: true));
      final skillDir = Directory(p.join(sandbox.path, 'skills', 'grant-plain'))
        ..createSync(recursive: true);
      File(p.join(skillDir.path, 'SKILL.md')).writeAsStringSync(_plainManifest);
      final folderDir = Directory(p.join(sandbox.path, 'skills', 'grant-demo'))
        ..createSync(recursive: true);
      File(p.join(folderDir.path, 'SKILL.md'))
          .writeAsStringSync(_folderManifest);
      state.refreshSkills(createDirs: false);
    });

    tearDown(() {
      state.dispose();
      db.dispose();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    test('已记住授权的脚本免确认直接执行', () async {
      final skill = state.skillRegistry.byId('grant-plain')!;
      state.skillRegistry.grant(skill);
      var confirmed = false;
      await expectLater(
        state.runSkill(
          skill,
          const <String, Object?>{},
          confirm: (request) async {
            confirmed = true;
            return const SkillConfirmReply(approved: false);
          },
        ),
        // 命令不存在 → 启动失败；关键是没走确认、也没报「已取消」。
        throwsA(
          isA<SkillException>().having(
            (e) => e.message,
            'message',
            contains('启动失败'),
          ),
        ),
      );
      expect(confirmed, isFalse, reason: '已记住授权不应再弹确认');
    });

    test('带 folder 参数的技能每次都重新确认', () async {
      final skill = state.skillRegistry.byId('grant-demo')!;
      state.skillRegistry.grant(skill);
      var confirmed = false;
      await expectLater(
        state.runSkill(
          skill,
          const <String, Object?>{'dest': 'C:\\somewhere'},
          confirm: (request) async {
            confirmed = true;
            return const SkillConfirmReply(approved: false);
          },
        ),
        throwsA(
          isA<SkillException>().having(
            (e) => e.message,
            'message',
            contains('已取消'),
          ),
        ),
      );
      expect(confirmed, isTrue, reason: 'folder 是路径授权，不能一劳永逸');
    });

    test('确认时勾「允许并记住」会写入授权', () async {
      final skill = state.skillRegistry.byId('grant-plain')!;
      expect(state.skillRegistry.isGranted(skill), isFalse);
      await expectLater(
        state.runSkill(
          skill,
          const <String, Object?>{},
          confirm: (request) async =>
              const SkillConfirmReply(approved: true, remember: true),
        ),
        throwsA(isA<SkillException>()),
      );
      expect(state.skillRegistry.isGranted(skill), isTrue);
    });
  });
}

const String _plainManifest = '''
---
id: grant-plain
name: 授权演示
kind: script
command: [mdiary-no-such-exe-xyz]
---
正文
''';

const String _folderManifest = '''
---
id: grant-demo
name: 授权演示（带目录）
kind: script
command: [mdiary-no-such-exe-xyz]
params:
  - key: dest
    label: 目标目录
    type: folder
---
正文
''';
