@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/rag/memory_chat.dart';
import 'package:mdiary/rag/rag_chat_store.dart';
import 'package:mdiary/rag/rag_database.dart';
import 'package:mdiary/rag/rag_settings.dart';
import 'package:mdiary/rag/skill_job.dart';
import 'package:mdiary/rag/soul_job.dart';
import 'package:mdiary/rag/summarizer.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// P1：问答持久化 / 记忆滚动摘要 / soul 稀疏触发 / 本地蒸馏。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory sandbox;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mdiary_ai_p1_');
  });

  tearDown(() {
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('RagChatStore：往返 / 坏行跳过 / 清空', () {
    final store = RagChatStore(p.join(sandbox.path, 'rag', 'chat.jsonl'));
    expect(store.load(), isEmpty);
    store.append(
      RagChatTurn(
        question: '问',
        answer: '答',
        at: DateTime(2026, 12, 8),
        sources: <String>['[2026-12-07-标题]'],
        queries: <String>['检索词'],
      ),
    );
    File(store.path).writeAsStringSync('{bad json\n', mode: FileMode.append);
    final loaded = store.load();
    expect(loaded.length, 1);
    expect(loaded.single.question, '问');
    expect(loaded.single.sources.single, '[2026-12-07-标题]');
    store.clear();
    expect(store.load(), isEmpty);
  });

  test('buildMemoryPrompt：滚动摘要进入提示词', () {
    final prompt = buildMemoryPrompt(
      skill: '',
      history: const <MemoryMessage>[],
      question: '你好',
      summary: ' earlier 要点 ',
    );
    expect(prompt, contains('滚动摘要'));
    expect(prompt, contains('earlier 要点'));
  });

  test('LocalSkillDistiller：去围栏 / 空内容报错', () async {
    final distiller = LocalSkillDistiller(
      modelId: 'ollama:test',
      complete: (prompt) async => '```\n# Skill\n内容\n```',
    );
    final skill = await distiller.distill(soul: 's', digest: 'd');
    expect(skill, '# Skill\n内容');

    final empty = LocalSkillDistiller(
      modelId: 'ollama:test',
      complete: (prompt) async => '  ',
    );
    await expectLater(
      empty.distill(soul: 's', digest: 'd'),
      throwsA(isA<SkillUnavailable>()),
    );
  });

  test('RagSettings：skillLocalEnabled 往返', () {
    const settings = RagSettings();
    expect(settings.skillLocalEnabled, isFalse);
    final next = settings.copyWith(skillLocalEnabled: true);
    final round = RagSettings.fromJson(next.toJson());
    expect(round.skillLocalEnabled, isTrue);
    expect(RagSettings.fromJson(const <String, Object?>{}).skillLocalEnabled,
        isFalse);
  });

  test('soul 稀疏触发：新增 3 篇隔一天即到期，2 篇不到期', () async {
    final db = AppDatabase.inMemory();
    final entries = EntryRepository(db);
    final rag = RagDatabase.open(p.join(sandbox.path, 'rag', 'index.sqlite'));
    final job = SoulJob(
      rag: rag,
      entries: entries,
      tags: TagRepository(db),
      attachments: AttachmentRepository(db),
      summarizer: FakeSummarizer(),
      clock: () => DateTime(2026, 12, 8),
    );
    File(job.filePath).writeAsStringSync('# soul');
    rag.setMeta('soul_generated_at', DateTime(2026, 12, 7).toIso8601String());
    rag.setMeta('soul_entry_count', '0');

    entries.create(deviceId: 'd', date: DateTime(2026, 12, 7), title: '一');
    entries.create(deviceId: 'd', date: DateTime(2026, 12, 7), title: '二');
    expect(await job.isDue(), isFalse, reason: '只新增 2 篇且未满 7 天');
    entries.create(deviceId: 'd', date: DateTime(2026, 12, 8), title: '三');
    expect(await job.isDue(), isTrue, reason: '新增 3 篇隔一天应刷新');
    rag.close();
    db.dispose();
  }, skip: skip);
}

String? _locateSqlite3() {
  final fromEnv = Platform.environment['MDIARY_SQLITE_DLL'];
  if (fromEnv != null && File(fromEnv).existsSync()) return fromEnv;
  for (final candidate in <String>[
    'build/windows/x64/runner/Release/sqlite3.dll',
    'build/windows/x64/runner/Debug/sqlite3.dll',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }
  return null;
}
