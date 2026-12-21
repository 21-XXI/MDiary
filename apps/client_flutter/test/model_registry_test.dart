@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/secret_store.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/markdown_io.dart';
import 'package:mdiary/data/meta_repository.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:mdiary/rag/model_registry.dart';
import 'package:mdiary/rag/rag_settings.dart';
import 'package:mdiary/state/app_state.dart';
import 'package:path/path.dart' as p;

/// v2.7 第一步：统一模型管理（配置 + 角色）。
/// v2.18：外部 Ollama 接入移除，默认引擎为内置 llama.cpp（新装迁移 + 存量升级）。
void main() {
  test('新装迁移默认内置引擎', () {
    const settings = RagSettings();
    final registry = ModelRegistry.migration(settings);
    expect(registry.profiles, isNotEmpty);
    expect(registry.version, ModelRegistry.currentVersion);
    final chat = registry.profileFor(ModelRole.chat);
    expect(chat?.isBuiltin, isTrue);
    expect(chat?.model, 'qwen3-8b');
    expect(registry.profileFor(ModelRole.embed)?.model, 'bge-m3');
    expect(registry.profileFor(ModelRole.memory)?.isBuiltin, isTrue);
  });

  test('存量升级：清掉 Ollama 配置并切内置，自建/云端配置不动', () {
    const old = ModelRegistry(
      version: 1,
      profiles: <ModelProfile>[
        ModelProfile(id: 'local-chat', name: '本地 · 对话', provider: 'ollama', baseUrl: 'http://127.0.0.1:11434', model: 'qwen3:8b'),
        ModelProfile(id: 'local-generate', name: '本地 · 生成', provider: 'ollama', baseUrl: 'http://127.0.0.1:11434', model: 'qwen3:8b'),
        ModelProfile(id: 'local-embed', name: '本地 · 向量', provider: 'ollama', baseUrl: 'http://127.0.0.1:11434', model: 'bge-m3'),
        ModelProfile(id: 'my-cloud', name: '我的云端', provider: 'openai', baseUrl: 'https://x/v1', model: 'hy4-flash', apiKeyCipher: 'dpapi:x'),
      ],
      roleProfiles: <ModelRole, String>{
        ModelRole.chat: 'local-chat',
        ModelRole.generate: 'my-cloud',
        ModelRole.segment: 'local-generate',
        ModelRole.memory: 'my-cloud',
        ModelRole.embed: 'local-embed',
      },
    );
    final next = old.withBuiltinDefaults();
    expect(next.version, ModelRegistry.currentVersion);
    // 默认角色切到内置
    expect(next.profileFor(ModelRole.chat)?.isBuiltin, isTrue);
    expect(next.profileFor(ModelRole.segment)?.isBuiltin, isTrue);
    expect(next.profileFor(ModelRole.embed)?.isBuiltin, isTrue);
    // 用户自定义角色不动
    expect(next.profileFor(ModelRole.generate)?.id, 'my-cloud');
    expect(next.profileFor(ModelRole.memory)?.id, 'my-cloud');
    // 旧 Ollama 配置已移除，不可切回
    expect(next.byId('local-chat'), isNull);
    expect(next.byId('local-generate'), isNull);
    expect(next.byId('local-embed'), isNull);
  });

  test('fromJson 丢弃遗留 Ollama 配置与悬空角色引用', () {
    final loaded = ModelRegistry.fromJson(<String, Object?>{
      'version': 2,
      'profiles': <Object?>[
        <String, Object?>{
          'id': 'old',
          'name': '旧本地',
          'provider': 'ollama',
          'base_url': 'http://127.0.0.1:11434',
          'model': 'qwen3:8b',
        },
        <String, Object?>{
          'id': 'b',
          'name': '内置',
          'provider': 'llama',
          'base_url': '',
          'model': 'qwen3-8b',
        },
      ],
      'roles': <String, String>{'chat': 'old', 'generate': 'b'},
      'roles_fallback': <String, String>{'chat': 'old'},
    });
    expect(loaded.profiles, hasLength(1));
    expect(loaded.byId('old'), isNull);
    expect(loaded.profileFor(ModelRole.chat), isNull);
    expect(loaded.profileFor(ModelRole.generate)?.id, 'b');
    expect(loaded.fallbackFor(ModelRole.chat), isNull);
  });

  test('旧 models.json（无 version 字段）读出来是 v1', () {
    final loaded = ModelRegistry.fromJson(<String, Object?>{
      'profiles': <Object?>[],
      'roles': <String, String>{},
    });
    expect(loaded.version, 1);
  });

  test('JSON 往返保留配置与角色', () {
    const registry = ModelRegistry(
      profiles: <ModelProfile>[
        ModelProfile(
          id: 'a',
          name: '内置',
          provider: 'llama',
          baseUrl: '',
          model: 'qwen3-8b',
        ),
        ModelProfile(
          id: 'b',
          name: '云端',
          provider: 'openai',
          baseUrl: 'https://api.openai.com/v1',
          model: 'gpt-4o-mini',
          apiKeyCipher: 'dpapi:x',
        ),
      ],
      roleProfiles: <ModelRole, String>{
        ModelRole.chat: 'a',
        ModelRole.memory: 'b',
      },
    );
    final decoded = jsonDecode(jsonEncode(registry.toJson()));
    final loaded = ModelRegistry.fromJson(decoded as Map<String, dynamic>);
    expect(loaded.profiles, hasLength(2));
    expect(loaded.profileFor(ModelRole.chat)?.name, '内置');
    expect(loaded.profileFor(ModelRole.memory)?.isCloud, isTrue);
  });

  test('删除配置会清掉引用它的角色', () {
    const registry = ModelRegistry(
      profiles: <ModelProfile>[
        ModelProfile(
          id: 'a',
          name: 'A',
          provider: 'llama',
          baseUrl: '',
          model: 'm',
        ),
      ],
      roleProfiles: <ModelRole, String>{ModelRole.chat: 'a'},
    );
    final next = registry.withoutProfile('a');
    expect(next.profiles, isEmpty);
    expect(next.profileFor(ModelRole.chat), isNull);
  });

  group('AppState 持久化', () {
    late Directory sandbox;
    late AppDatabase db;
    late File modelsFile;
    late AppState state;

    setUp(() async {
      sandbox = Directory.systemTemp.createTempSync('mdiary_models_');
      modelsFile = File(p.join(sandbox.path, 'models.json'));
      db = AppDatabase.inMemory();
      state = _stateFor(db, sandbox, modelsFile);
      await state.bootstrap();
    });

    tearDown(() {
      state.dispose();
      db.dispose();
      if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
    });

    test('首次启动自动迁移并写入 models.json', () {
      expect(modelsFile.existsSync(), isTrue);
      expect(state.modelRegistry.profiles, isNotEmpty);
      expect(state.profileFor(ModelRole.chat), isNotNull);
    });

    test('云端 Key 统一存到模型配置，cloudConfig 能取到', () async {
      state.upsertModelProfile(
        ModelProfile(
          id: 'cloud-generate',
          name: '云端 · 生成',
          provider: 'openai',
          baseUrl: 'https://api.openai.com/v1',
          model: 'test-model',
          apiKeyCipher: await SecretStore.protect('sk-test'),
        ),
      );
      final profile = state.cloudProfile;
      expect(profile, isNotNull);
      expect(profile!.isCloud, isTrue);
      expect(profile.apiKeyCipher, isNotEmpty);
      expect(state.ragSettings.cloudApiKeyCipher, isEmpty);

      state.updateRagSettings(state.ragSettings.copyWith(cloudEnabled: true));
      final config = state.cloudConfig;
      expect(config, isNotNull);
      expect(config!.apiKey, 'sk-test');
    });

    test('旧 settings.json 云端字段不再是运行时入口', () async {
      state.updateRagSettings(
        state.ragSettings.copyWith(
          cloudEnabled: true,
          cloudApiKeyCipher: await SecretStore.protect('sk-legacy'),
        ),
      );
      // 没有云端模型配置时，即使旧 Key 还在也不回退旧入口（gpt-4o-mini 详答链路已清理）。
      expect(state.cloudProfile, isNull);
      expect(state.cloudConfig, isNull);
    });

    test('改角色/新增配置后重新打开仍在', () async {
      final profile = ModelProfile(
        id: 'custom',
        name: '自定义',
        provider: 'openai',
        baseUrl: 'https://example.com/v1',
        model: 'm',
        apiKeyCipher: 'dpapi:x',
      );
      state.upsertModelProfile(profile);
      state.setRoleProfile(ModelRole.memory, 'custom');
      expect(state.profileFor(ModelRole.memory)?.id, 'custom');

      final second = _stateFor(db, sandbox, modelsFile);
      await second.bootstrap();
      expect(second.modelRegistry.byId('custom')?.name, '自定义');
      expect(second.profileFor(ModelRole.memory)?.id, 'custom');
      second.dispose();
    });
  });
}

AppState _stateFor(AppDatabase db, Directory sandbox, File modelsFile) {
  final entries = EntryRepository(db);
  final attachments = AttachmentRepository(db);
  final store = AttachmentStore(
    Directory(p.join(sandbox.path, 'attachments')),
    blobs: attachments,
  );
  return AppState(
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
    ragSettingsStore: RagSettingsStore(path: p.join(sandbox.path, 'settings.json')),
    modelRegistryStore: ModelRegistryStore(path: modelsFile.path),
  );
}
