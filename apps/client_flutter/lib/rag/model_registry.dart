import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import 'rag_settings.dart';

/// 功能角色：配置一次，各功能按角色取模型。
enum ModelRole {
  chat,
  generate,
  segment,
  memory,
  embed,
  plan,
}

extension ModelRoleInfo on ModelRole {
  String get key => name;

  String get label => switch (this) {
    ModelRole.chat => '问答对话',
    ModelRole.generate => '摘要 / 日报 / soul',
    ModelRole.segment => '分词切分',
    ModelRole.memory => '记忆对话',
    ModelRole.embed => '向量索引',
    ModelRole.plan => '学习计划排期',
  };

  String get hint => switch (this) {
    ModelRole.chat => 'RAG 问答、对话生成',
    ModelRole.generate => '后台摘要、日报、灵魂档案、蒸馏',
    ModelRole.segment => '把文件夹资料切成日记',
    ModelRole.memory => '带 skill 的记忆对话',
    ModelRole.embed => '切片 embedding（仅本地）',
    ModelRole.plan => '学习资料排成按日期的学习计划',
  };
}

/// 一套模型配置（内置 llama.cpp 引擎或 OpenAI 兼容云端）。
class ModelProfile {
  const ModelProfile({
    required this.id,
    required this.name,
    required this.provider,
    required this.baseUrl,
    required this.model,
    this.apiKeyCipher = '',
    this.temperature = 0.3,
    this.numCtx = 0,
    this.maxTokens = 0,
    this.timeoutMs = 0,
  });

  final String id;
  final String name;

  /// `llama`（内置 llama.cpp 引擎，随程序分发）/ `openai`（OpenAI 兼容云端）。
  final String provider;
  final String baseUrl;
  final String model;

  /// DPAPI 加密后的 Key（仅云端）。
  final String apiKeyCipher;
  final double temperature;

  /// 0 = 用服务端默认。
  final int numCtx;

  /// 单次补全的输出上限；0 = 用运行时默认（4096）。
  final int maxTokens;

  /// 单次请求超时；0 = 用运行时默认（180 秒）。
  final int timeoutMs;

  bool get isCloud => provider == 'openai';

  /// 内置引擎：llama-server 随程序分发，地址由引擎动态分配。
  bool get isBuiltin => provider == 'llama';

  ModelProfile copyWith({
    String? name,
    String? provider,
    String? baseUrl,
    String? model,
    String? apiKeyCipher,
    double? temperature,
    int? numCtx,
    int? maxTokens,
    int? timeoutMs,
  }) => ModelProfile(
    id: id,
    name: name ?? this.name,
    provider: provider ?? this.provider,
    baseUrl: baseUrl ?? this.baseUrl,
    model: model ?? this.model,
    apiKeyCipher: apiKeyCipher ?? this.apiKeyCipher,
    temperature: temperature ?? this.temperature,
    numCtx: numCtx ?? this.numCtx,
    maxTokens: maxTokens ?? this.maxTokens,
    timeoutMs: timeoutMs ?? this.timeoutMs,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'provider': provider,
    'base_url': baseUrl,
    'model': model,
    'api_key': apiKeyCipher,
    'temperature': temperature,
    'num_ctx': numCtx,
    'max_tokens': maxTokens,
    'timeout_ms': timeoutMs,
  };

  factory ModelProfile.fromJson(Map<String, Object?> json) => ModelProfile(
    id: '${json['id'] ?? ''}',
    name: _text(json['name'], '未命名'),
    provider: _text(json['provider'], 'llama'),
    baseUrl: _text(json['base_url'], ''),
    model: _text(json['model'], 'qwen3-8b'),
    apiKeyCipher: json['api_key'] is String ? json['api_key']! as String : '',
    temperature: (json['temperature'] is num)
        ? (json['temperature']! as num).toDouble()
        : 0.3,
    numCtx: json['num_ctx'] is int ? json['num_ctx']! as int : 0,
    maxTokens: json['max_tokens'] is int ? json['max_tokens']! as int : 0,
    timeoutMs: json['timeout_ms'] is int ? json['timeout_ms']! as int : 0,
  );

  String get summary => isCloud ? '$model · 云端' : '$model · 内置引擎';
}

/// 模型配置 + 角色映射。存 `<数据目录>/models.json`。
class ModelRegistry {
  const ModelRegistry({
    this.profiles = const <ModelProfile>[],
    this.roleProfiles = const <ModelRole, String>{},
    this.fallbackRoles = const <ModelRole, String>{},
    this.version = currentVersion,
  });

  /// v2：默认引擎为内置 llama.cpp（旧文件读出来是 1）。
  static const int currentVersion = 2;

  final int version;
  final List<ModelProfile> profiles;
  final Map<ModelRole, String> roleProfiles;

  /// 角色 → 备用 profile：主模型瞬时失败重试耗尽后回退（云端备用需有 Key）。
  final Map<ModelRole, String> fallbackRoles;

  ModelProfile? byId(String? id) {
    if (id == null) return null;
    for (final profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }

  ModelProfile? profileFor(ModelRole role) {
    final direct = byId(roleProfiles[role]);
    if (direct != null) return direct;
    // plan 未配置时回退 segment（同为长材料结构化任务）。
    if (role == ModelRole.plan) return byId(roleProfiles[ModelRole.segment]);
    return null;
  }

  ModelProfile? fallbackFor(ModelRole role) => byId(fallbackRoles[role]);

  bool get isEmpty => profiles.isEmpty;

  ModelRegistry copyWith({
    List<ModelProfile>? profiles,
    Map<ModelRole, String>? roleProfiles,
    Map<ModelRole, String>? fallbackRoles,
    int? version,
  }) => ModelRegistry(
    profiles: profiles ?? this.profiles,
    roleProfiles: roleProfiles ?? this.roleProfiles,
    fallbackRoles: fallbackRoles ?? this.fallbackRoles,
    version: version ?? this.version,
  );

  ModelRegistry withProfile(ModelProfile profile) {
    final next = <ModelProfile>[
      for (final item in profiles)
        if (item.id != profile.id) item,
      profile,
    ];
    return copyWith(profiles: next);
  }

  ModelRegistry withoutProfile(String id) {
    final next = <ModelProfile>[
      for (final item in profiles)
        if (item.id != id) item,
    ];
    final roles = <ModelRole, String>{};
    for (final entry in roleProfiles.entries) {
      if (entry.value != id) roles[entry.key] = entry.value;
    }
    final fallbacks = <ModelRole, String>{};
    for (final entry in fallbackRoles.entries) {
      if (entry.value != id) fallbacks[entry.key] = entry.value;
    }
    return ModelRegistry(
      profiles: next,
      roleProfiles: roles,
      fallbackRoles: fallbacks,
      version: version,
    );
  }

  ModelRegistry withFallback(ModelRole role, String? profileId) {
    final next = <ModelRole, String>{...fallbackRoles};
    if (profileId == null || profileId.isEmpty) {
      next.remove(role);
    } else {
      next[role] = profileId;
    }
    return copyWith(fallbackRoles: next);
  }

  ModelRegistry withRole(ModelRole role, String? profileId) {
    final roles = <ModelRole, String>{...roleProfiles};
    if (profileId == null || profileId.isEmpty) {
      roles.remove(role);
    } else {
      roles[role] = profileId;
    }
    return copyWith(roleProfiles: roles);
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'version': version,
    'profiles': <Object?>[for (final profile in profiles) profile.toJson()],
    'roles': <String, String>{
      for (final entry in roleProfiles.entries) entry.key.name: entry.value,
    },
    'roles_fallback': <String, String>{
      for (final entry in fallbackRoles.entries) entry.key.name: entry.value,
    },
  };

  factory ModelRegistry.fromJson(Map<String, Object?> json) {
    final profiles = <ModelProfile>[];
    final rawProfiles = json['profiles'];
    if (rawProfiles is List) {
      for (final item in rawProfiles) {
        if (item is Map<String, dynamic>) {
          final profile = ModelProfile.fromJson(item);
          // 历史遗留的外部 Ollama 配置直接丢弃（该接入方式已移除）。
          if (profile.provider == 'ollama') continue;
          profiles.add(profile);
        }
      }
    }
    final ids = <String>{for (final profile in profiles) profile.id};
    final roles = <ModelRole, String>{};
    final rawRoles = json['roles'];
    if (rawRoles is Map) {
      for (final entry in rawRoles.entries) {
        final role = ModelRole.values.where((r) => r.name == entry.key);
        if (role.isNotEmpty &&
            entry.value is String &&
            ids.contains(entry.value)) {
          roles[role.first] = entry.value as String;
        }
      }
    }
    final fallbacks = <ModelRole, String>{};
    final rawFallbacks = json['roles_fallback'];
    if (rawFallbacks is Map) {
      for (final entry in rawFallbacks.entries) {
        final role = ModelRole.values.where((r) => r.name == entry.key);
        if (role.isNotEmpty &&
            entry.value is String &&
            ids.contains(entry.value)) {
          fallbacks[role.first] = entry.value as String;
        }
      }
    }
    return ModelRegistry(
      profiles: profiles,
      roleProfiles: roles,
      fallbackRoles: fallbacks,
      version: json['version'] is int ? json['version']! as int : 1,
    );
  }

  /// 内置引擎的三套默认配置（新装迁移与存量升级共用）。
  static List<ModelProfile> builtinProfiles() => const <ModelProfile>[
    ModelProfile(
      id: 'builtin-chat',
      name: '内置 · 对话',
      provider: 'llama',
      baseUrl: '',
      model: 'qwen3-8b',
    ),
    ModelProfile(
      id: 'builtin-generate',
      name: '内置 · 生成',
      provider: 'llama',
      baseUrl: '',
      model: 'qwen3-8b',
    ),
    ModelProfile(
      id: 'builtin-embed',
      name: '内置 · 向量',
      provider: 'llama',
      baseUrl: '',
      model: 'bge-m3',
    ),
  ];

  static const Map<ModelRole, String> _builtinRoles = <ModelRole, String>{
    ModelRole.chat: 'builtin-chat',
    ModelRole.generate: 'builtin-generate',
    ModelRole.segment: 'builtin-generate',
    ModelRole.memory: 'builtin-chat',
    ModelRole.embed: 'builtin-embed',
  };

  /// 存量升级（v1 → v2）：补上内置配置；丢弃已移除的外部 Ollama 配置，
  /// 把指向它们或未设置的角色切到内置，用户自建/云端配置一律不动。
  ModelRegistry withBuiltinDefaults() {
    var next = copyWith(
      profiles: <ModelProfile>[
        for (final profile in profiles)
          if (profile.provider != 'ollama') profile,
      ],
    );
    for (final profile in builtinProfiles()) {
      if (next.byId(profile.id) == null) next = next.withProfile(profile);
    }
    final roles = <ModelRole, String>{};
    for (final entry in next.roleProfiles.entries) {
      if (next.byId(entry.value) != null) roles[entry.key] = entry.value;
    }
    for (final entry in _builtinRoles.entries) {
      roles.putIfAbsent(entry.key, () => entry.value);
    }
    final fallbacks = <ModelRole, String>{};
    for (final entry in next.fallbackRoles.entries) {
      if (next.byId(entry.value) != null) fallbacks[entry.key] = entry.value;
    }
    return next.copyWith(
      roleProfiles: roles,
      fallbackRoles: fallbacks,
      version: currentVersion,
    );
  }

  /// 从旧 `settings.json` 迁出一套默认配置（新装：默认内置引擎）。
  static ModelRegistry migration(RagSettings settings) {
    final profiles = builtinProfiles();
    if (settings.cloudEnabled && settings.cloudApiKeyCipher.isNotEmpty) {
      return ModelRegistry(
        profiles: <ModelProfile>[
          ...profiles,
          ModelProfile(
            id: 'cloud-generate',
            name: '云端 · 生成',
            provider: 'openai',
            baseUrl: settings.cloudBaseUrl,
            model: settings.cloudModel,
            apiKeyCipher: settings.cloudApiKeyCipher,
          ),
        ],
        roleProfiles: _builtinRoles,
      );
    }
    return ModelRegistry(profiles: profiles, roleProfiles: _builtinRoles);
  }
}

/// 读写 `models.json`。
class ModelRegistryStore {
  // ignore: prefer_initializing_formals
  ModelRegistryStore({String? path}) : _path = path;

  final String? _path;

  String? get path => _path ?? _defaultPath();

  static String? _defaultPath() {
    if (!AppPaths.isInitialized) return null;
    final file = File(AppPaths.settingsFile);
    return p.join(file.parent.path, 'models.json');
  }

  ModelRegistry load() {
    final file = path;
    if (file == null) return const ModelRegistry();
    final handle = File(file);
    if (!handle.existsSync()) return const ModelRegistry();
    try {
      final decoded = jsonDecode(handle.readAsStringSync());
      if (decoded is Map<String, dynamic>) {
        return ModelRegistry.fromJson(decoded);
      }
    } on Object {
      // 坏文件当没有，启动时再迁移
    }
    return const ModelRegistry();
  }

  void save(ModelRegistry registry) {
    final file = path;
    if (file == null) return;
    final handle = File(file);
    handle.parent.createSync(recursive: true);
    handle.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(registry.toJson()),
      flush: true,
    );
  }
}

String _text(Object? value, String fallback) {
  final text = value is String ? value.trim() : '';
  return text.isEmpty ? fallback : text;
}
