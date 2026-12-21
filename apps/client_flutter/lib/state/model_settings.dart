import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/secret_store.dart';
import '../rag/answer.dart';
import '../rag/cloud_client.dart';
import '../rag/embedder.dart';
import '../rag/llama_client.dart';
import '../rag/llama_engine.dart';
import '../rag/model_registry.dart';
import '../rag/model_runtime.dart';
import '../rag/rag_settings.dart';
import '../rag/summarizer.dart';

/// 模型与 RAG 设置：独立 ChangeNotifier（AppState 委托 + 转发 notify）。
///
/// 全局文件态（settings.json / models.json），不持有数据库连接，
/// 因此切换库不需要重绑。向量模型变化通过 [onEmbedChanged] 通知宿主关索引。
class ModelSettingsController extends ChangeNotifier {
  ModelSettingsController({
    RagSettingsStore? ragSettingsStore,
    ModelRegistryStore? modelRegistryStore,
    this.onEmbedChanged,
    this.summarizerOverride,
    this.answererOverride,
  }) : _ragSettingsStore = ragSettingsStore ?? RagSettingsStore(),
       _modelRegistryStore = modelRegistryStore ?? ModelRegistryStore() {
    _ragSettings = _ragSettingsStore.load();
    _modelRegistry = _modelRegistryStore.load();
    if (_modelRegistry.isEmpty) {
      _modelRegistry = ModelRegistry.migration(_ragSettings);
      _modelRegistryStore.save(_modelRegistry);
    } else if (_modelRegistry.version < ModelRegistry.currentVersion) {
      // v2.18：外部 Ollama 接入已移除，存量配置清理并切到内置引擎。
      _modelRegistry = _modelRegistry.withBuiltinDefaults();
      _modelRegistryStore.save(_modelRegistry);
    }
    _rebuildRuntime();
    // 平台抽象层：存量 dpapi:/b64: 旧密文迁移为 fss:（flutter_secure_storage）。
    unawaited(_migrateLegacyKeys());
  }

  final RagSettingsStore _ragSettingsStore;
  final ModelRegistryStore _modelRegistryStore;

  /// 向量模型/baseUrl 变化：宿主负责关闭旧索引连接。
  final VoidCallback? onEmbedChanged;

  /// 测试注入的摘要/问答生成器。
  final Summarizer? summarizerOverride;
  final Answerer? answererOverride;

  late RagSettings _ragSettings;
  late ModelRegistry _modelRegistry;
  late ModelRuntime _runtime;

  RagSettings get ragSettings => _ragSettings;
  ModelRegistry get modelRegistry => _modelRegistry;
  String? get modelsPath => _modelRegistryStore.path;

  /// 统一运行时：角色参数、降级、统计、探测都在这一层。
  ModelRuntime get runtime => _runtime;

  ModelProfile? profileFor(ModelRole role) => _modelRegistry.profileFor(role);

  void _rebuildRuntime() {
    _runtime = ModelRuntime(
      registry: _modelRegistry,
      decrypt: SecretStore.unprotect,
    );
  }

  List<ModelHealth> modelHealth({int days = 7}) => _runtime.health(days: days);

  void saveModelRegistry(ModelRegistry next) {
    _modelRegistry = next;
    _modelRegistryStore.save(next);
    _rebuildRuntime();
    // 向量模型可能变了：通知宿主关闭旧索引连接，下次检索重建。
    onEmbedChanged?.call();
    notifyListeners();
  }

  void upsertModelProfile(ModelProfile profile) {
    final old = _modelRegistry.byId(profile.id);
    if (old != null &&
        old.apiKeyCipher.isNotEmpty &&
        old.apiKeyCipher != profile.apiKeyCipher) {
      // 换了 Key：释放旧密钥，避免孤儿密钥滞留平台安全存储。
      unawaited(SecretStore.release(old.apiKeyCipher));
    }
    saveModelRegistry(_modelRegistry.withProfile(profile));
  }

  void removeModelProfile(String id) {
    final old = _modelRegistry.byId(id);
    if (old != null && old.apiKeyCipher.isNotEmpty) {
      unawaited(SecretStore.release(old.apiKeyCipher));
    }
    saveModelRegistry(_modelRegistry.withoutProfile(id));
  }

  /// 把旧格式密文（dpapi:/b64:）迁移为 fss: 引用。
  /// 解不开的旧密文原样保留（换机/换用户场景），下次启动再试。
  Future<void> _migrateLegacyKeys() async {
    var next = _modelRegistry;
    var changed = false;
    for (final profile in _modelRegistry.profiles) {
      final cipher = profile.apiKeyCipher;
      if (!cipher.startsWith('dpapi:') && !cipher.startsWith('b64:')) continue;
      final plain = SecretStore.unprotect(cipher);
      if (plain == null || plain.isEmpty) continue;
      try {
        final upgraded = await SecretStore.protect(plain);
        next = next.withProfile(profile.copyWith(apiKeyCipher: upgraded));
        changed = true;
      } on Object {
        // 平台写入失败：保留旧密文，功能不受影响，下次启动重试。
      }
    }
    if (!changed) return;
    _modelRegistry = next;
    _modelRegistryStore.save(next);
    _rebuildRuntime();
    notifyListeners();
  }

  void setRoleProfile(ModelRole role, String? profileId) =>
      saveModelRegistry(_modelRegistry.withRole(role, profileId));

  void setRoleFallback(ModelRole role, String? profileId) =>
      saveModelRegistry(_modelRegistry.withFallback(role, profileId));

  void updateRagSettings(RagSettings next) {
    _ragSettings = next;
    _ragSettingsStore.save(next);
    _rebuildRuntime();
    notifyListeners();
  }

  /// 测试某个模型配置是否可用；成功返回 null。
  /// v2.10：真探测（列表 + 1 token 补全 + JSON），能区分 Key/模型/空正文。
  Future<String?> testModelProfile(ModelProfile profile) async {
    final probe = await _runtime.probe(profile);
    return probe.ok ? null : probe.message;
  }

  /// 向量角色可用的 embedder；未配置或选了云端（默认禁止）时返回 null。
  Embedder? get roleEmbedder {
    final profile = _modelRegistry.profileFor(ModelRole.embed);
    if (profile == null || profile.isCloud) return null;
    return LlamaEmbedder(model: profile.model);
  }

  /// 用某个角色的模型做一次非流式补全（分词 / 记忆对话等）。
  Future<String> completeForRole(
    ModelRole role,
    String prompt, {
    bool json = false,
    int? maxTokens,
  }) => _runtime.complete(
    role,
    prompt,
    json: json,
    maxTokens: maxTokens,
    tag: 'role',
  );

  /// 按角色流式补全；与 completeForRole 同一套 profile/参数/降级。
  Stream<String> streamForRole(ModelRole role, String prompt) =>
      _runtime.stream(role, prompt, tag: 'role');

  /// 当前云端的模型配置（优先「生成」角色，其次任意云端配置）。
  ModelProfile? get cloudProfile {
    final generate = _modelRegistry.profileFor(ModelRole.generate);
    if (generate != null && generate.isCloud) return generate;
    for (final profile in _modelRegistry.profiles) {
      if (profile.isCloud) return profile;
    }
    return null;
  }

  /// 云端配置；未开启隐私开关或没有带 Key 的云端模型配置时为 null（走本地）。
  /// v2.18+：只认「模型」里的统一配置，不再回退旧 settings.json 的云端字段。
  CloudConfig? get cloudConfig {
    if (!_ragSettings.cloudEnabled) return null;
    final profile = cloudProfile;
    if (profile == null) return null;
    final key = SecretStore.unprotect(profile.apiKeyCipher);
    if (key == null || key.trim().isEmpty) return null;
    return CloudConfig(
      baseUrl: profile.baseUrl,
      model: profile.model,
      apiKey: key.trim(),
    );
  }

  bool get cloudEnabled => cloudConfig != null;

  /// 测试云端连通性；成功返回 null，失败返回原因。
  Future<String?> testCloud() async {
    final config = cloudConfig;
    if (config == null) return '还没有开启云端或没填 API Key';
    final answerer = CloudAnswerer(config);
    if (await answerer.isAvailable()) return null;
    return '连不上 ${config.baseUrl} 或 Key 无效';
  }

  /// 内置引擎已就位的 GGUF 模型（设置页下拉用）。
  List<String> builtinInstalledModels() => LlamaEngine.shared.installedModels();

  /// 应用退出：停掉内置引擎的全部 llama-server 子进程。
  @override
  void dispose() {
    unawaited(LlamaEngine.shared.stopAll());
    super.dispose();
  }

  Summarizer get ragSummarizer {
    final override = summarizerOverride;
    if (override != null) return override;
    final profile = _modelRegistry.profileFor(ModelRole.generate);
    if (profile != null) {
      if (profile.isBuiltin) {
        return LlamaSummarizer(
          model: profile.model,
          temperature: profile.temperature,
          numCtx: profile.numCtx,
          maxTokens: profile.maxTokens,
        );
      }
      if (profile.isCloud) {
        final key = SecretStore.unprotect(profile.apiKeyCipher);
        if (key != null && key.isNotEmpty) {
          return CloudSummarizer(
            CloudConfig(
              baseUrl: profile.baseUrl,
              model: profile.model,
              apiKey: key,
              temperature: profile.temperature,
            ),
          );
        }
      }
    }
    return cloudConfig != null
        ? CloudSummarizer(cloudConfig!)
        : LlamaSummarizer(model: 'qwen3-8b');
  }

  Answerer get ragAnswerer {
    final override = answererOverride;
    if (override != null) return override;
    final profile = _modelRegistry.profileFor(ModelRole.chat);
    if (profile != null) {
      if (profile.isBuiltin) {
        return LlamaAnswerer(
          model: profile.model,
          temperature: profile.temperature,
          numCtx: profile.numCtx,
        );
      }
      if (profile.isCloud) {
        final key = SecretStore.unprotect(profile.apiKeyCipher);
        if (key != null && key.isNotEmpty) {
          return CloudAnswerer(
            CloudConfig(
              baseUrl: profile.baseUrl,
              model: profile.model,
              apiKey: key,
              temperature: profile.temperature,
            ),
          );
        }
      }
    }
    return cloudConfig != null
        ? CloudAnswerer(cloudConfig!)
        : LlamaAnswerer(model: 'qwen3-8b');
  }
}
