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
import 'package:mdiary/rag/answer.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/rag_service.dart';
import 'package:mdiary/rag/rag_settings.dart';
import 'package:mdiary/rag/skill_job.dart';
import 'package:mdiary/rag/summarizer.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;

/// 2.0.2：问答生成（流式）与「交互 / 生成模型」设置。
void main() {
  late Directory sandbox;
  late File settingsFile;
  late AppDatabase db;
  late AppState state;

  setUp(() async {
    sandbox = Directory.systemTemp.createTempSync('mdiary_ask_');
    settingsFile = File(p.join(sandbox.path, 'settings.json'));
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
      ragSettingsStore: RagSettingsStore(path: settingsFile.path),
      ragAnswererOverride: FakeAnswerer(),
      ragSummarizerOverride: FakeSummarizer(),
      skillDistillerOverride: FakeSkillDistiller(),
    );
    await state.bootstrap();
  });

  tearDown(() {
    state.dispose();
    db.dispose();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  test('模型设置：角色配置决定摘要/问答模型 id，未配置回退内置默认', () async {
    // 覆盖版（测试注入）优先
    expect(state.ragSummarizer.modelId, 'fake:fake');
    expect(state.ragAnswerer.modelId, 'fake:fake-answer');

    // 显式写一份绑定了内置角色的 models.json：模型 id 跟着角色配置走
    final modelsFile = File(p.join(sandbox.path, 'models.json'));
    modelsFile.writeAsStringSync(
      '{"version":2,"profiles":['
      '{"id":"c","name":"c","provider":"llama","base_url":"","model":"qwen3-4b"},'
      '{"id":"g","name":"g","provider":"llama","base_url":"","model":"qwen3-14b"}],'
      '"roles":{"chat":"c","generate":"g"}}',
    );
    final plain = AppState(
      db: db,
      entryRepo: state.entryRepo,
      attachmentRepo: state.attachmentRepo,
      metaRepo: state.metaRepo,
      tagRepository: state.tagRepo,
      store: state.store,
      markdownIo: state.markdownIo,
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: sandbox.path,
      ragSettingsStore: RagSettingsStore(path: settingsFile.path),
      modelRegistryStore: ModelRegistryStore(path: modelsFile.path),
    );
    expect(plain.ragSummarizer.modelId, 'llama:qwen3-14b');
    expect(plain.ragAnswerer.modelId, 'llama:qwen3-4b');
    plain.dispose();

    // 没有任何角色配置 → 内置默认模型
    modelsFile.writeAsStringSync('{"version":2,"profiles":[],"roles":{}}');
    final bare = AppState(
      db: db,
      entryRepo: state.entryRepo,
      attachmentRepo: state.attachmentRepo,
      metaRepo: state.metaRepo,
      tagRepository: state.tagRepo,
      store: state.store,
      markdownIo: state.markdownIo,
      filePicker: () async => null,
      directoryPicker: (title) async => null,
      dataRootPath: sandbox.path,
      ragSettingsStore: RagSettingsStore(path: settingsFile.path),
      modelRegistryStore: ModelRegistryStore(path: modelsFile.path),
    );
    expect(bare.ragSummarizer.modelId, 'llama:qwen3-8b');
    expect(bare.ragAnswerer.modelId, 'llama:qwen3-8b');
    bare.dispose();
  }, skip: false);

  test('问答：FakeAnswerer 流式输出，带 [日期-标题] 引用', () async {
    final hits = <RagHit>[
      RagHit(
        chunkId: 'c1',
        kind: 'entry',
        label: '杭州出差',
        text: '去了西湖，风很大。',
        snippet: '去了西湖，风很大。',
        date: DateTime(2026, 11, 1),
        score: 0.9,
        entryId: 'e1',
      ),
    ];
    final chunks = await state.streamAnswer('去年在杭州做了什么？', hits).toList();
    final text = chunks.join();
    expect(chunks.length, greaterThan(1), reason: '应该是流式多片');
    expect(text, contains('[2026-11-01-杭州出差]'));
  }, skip: false);

  test('多轮追问：带上之前的问答上下文', () async {
    final hits = <RagHit>[
      RagHit(
        chunkId: 'c1',
        kind: 'entry',
        label: '杭州出差',
        text: '去了西湖，风很大。',
        snippet: '去了西湖，风很大。',
        date: DateTime(2026, 11, 1),
        score: 0.9,
        entryId: 'e1',
      ),
    ];
    final chunks = await state
        .streamAnswer(
          '那晚饭吃了什么？',
          hits,
          history: <AnswerTurn>[
            const AnswerTurn(question: '去年去哪了？', answer: '去杭州出差了。'),
          ],
        )
        .toList();
    expect(chunks.join(), startsWith('（继续）'));

    final prompt = buildAnswerPrompt(
      question: '那晚饭吃了什么？',
      sources: <AnswerSource>[
        AnswerSource(
          label: '杭州出差',
          date: DateTime(2026, 11, 1),
          text: '晚上吃了片儿川。',
          kind: 'entry',
        ),
      ],
      history: <AnswerTurn>[
        const AnswerTurn(question: '去年去哪了？', answer: '去杭州出差了。'),
      ],
    );
    expect(prompt, contains('之前的对话'));
    expect(prompt, contains('去年去哪了？'));
    expect(prompt, contains('去杭州出差了。'));
  });

  test('提示词包含来源与引用要求', () {
    final prompt = buildAnswerPrompt(
      question: '去年去了哪里？',
      sources: <AnswerSource>[
        AnswerSource(
          label: '杭州出差',
          date: DateTime(2026, 11, 1),
          text: '去了西湖。',
          kind: 'entry',
        ),
      ],
    );
    expect(prompt, contains('只根据'));
    expect(prompt, contains('[日期-标题]'));
    expect(prompt, contains('2026-11-01-杭州出差'));
    expect(prompt, contains('去了西湖'));
  });

  test('蒸馏开关持久化，生成后写到 db/skill/', () async {
    expect(state.skillEnabled, isFalse);
    state.setSkillEnabled(true);
    expect(RagSettingsStore(path: settingsFile.path).load().skillEnabled, isTrue);

    final skill = await state.distillSkill();
    expect(File(skill.file).existsSync(), isTrue);
    expect(state.listSkills(), hasLength(1));

    state.setSkillEnabled(false);
    await expectLater(
      state.distillSkill(),
      throwsA(isA<SkillUnavailable>()),
    );
  });

  test('Fake 回答在没有任何来源时给出兜底话术', () async {
    final chunks = await FakeAnswerer()
        .streamAnswer(question: '随便问问', sources: const <AnswerSource>[])
        .toList();
    expect(chunks.join(), contains('没有在日记里找到'));
  });
}
