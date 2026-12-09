import 'package:flutter/foundation.dart';

import '../core/secret_store.dart';
import '../rag/answer.dart';
import '../rag/cloud_client.dart';
import '../rag/model_registry.dart';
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
    }
  }

  final RagSettingsStore _ragSettingsStore;
  final ModelRegistryStore _modelRegistryStore;

  /// 向量模型/baseUrl 变化：宿主负责关闭旧索引连接。
  final VoidCallback? onEmbedChanged;

  /// 测试注入的摘要/问答生成器。
  final Summarizer? summarizerOverride;
  final Answerer? answererOverride;

  late RagSettings _ragSettings;
  ModelRegistry _modelRegistry = const ModelRegistry();

  RagSettings get ragSettings => _ragSettings;
  ModelRegistry get modelRegistry => _modelRegistry;
  String? get modelsPath => _modelRegistryStore.path;

  ModelProfile? profileFor(ModelRole role) => _modelRegistry.profileFor(role);

  /// 备用模型名：仅同地址的本地 profile 生效（云端/跨地址不回退）。
  String? _fallbackModelFor(ModelRole role, ModelProfile primary) {
    final fallback = _modelRegistry.fallbackFor(role);
    if (fallback == null ||
        fallback.isCloud ||
        fallback.id == primary.id ||
        fallback.baseUrl != primary.baseUrl) {
      return null;
    }
    return fallback.model;
  }

  void saveModelRegistry(ModelRegistry next) {
    _modelRegistry = next;
    _modelRegistryStore.save(next);
    // 向量模型可能变了：通知宿主关闭旧索引连接，下次检索重建。
    onEmbedChanged?.call();
    notifyListeners();
  }

  void upsertModelProfile(ModelProfile profile) =>
      saveModelRegistry(_modelRegistry.withProfile(profile));

  void removeModelProfile(String id) =>
      saveModelRegistry(_modelRegistry.withoutProfile(id));

  void setRoleProfile(ModelRole role, String? profileId) =>
      saveModelRegistry(_modelRegistry.withRole(role, profileId));

  void setRoleFallback(ModelRole role, String? profileId) =>
      saveModelRegistry(_modelRegistry.withFallback(role, profileId));

  void updateRagSettings(RagSettings next) {
    final embedChanged =
        next.embedModel != _ragSettings.embedModel ||
        next.baseUrl != _ragSettings.baseUrl;
    _ragSettings = next;
    _ragSettingsStore.save(next);
    if (embedChanged) onEmbedChanged?.call();
    notifyListeners();
  }

  /// 测试某个模型配置是否可用；成功返回 null。
  Future<String?> testModelProfile(ModelProfile profile) async {
    if (!profile.isCloud) {
      final models = await listOllamaModels(baseUrl: profile.baseUrl);
      final found = models.any(
        (name) => name == profile.model || name.startsWith('${profile.model}:'),
      );
      return found ? null : '没有找到模型 ${profile.model}';
    }
    final key = SecretStore.unprotect(profile.apiKeyCipher);
    if (key == null || key.trim().isEmpty) return '还没有配置 API Key';
    final available = await CloudAnswerer(
      CloudConfig(
        baseUrl: profile.baseUrl,
        model: profile.model,
        apiKey: key.trim(),
        temperature: profile.temperature,
      ),
    ).isAvailable();
    return available ? null : '连不上 ${profile.baseUrl} 或 Key 无效';
  }

  /// 用某个角色的模型做一次非流式补全（分词 / 记忆对话等）。
  Future<String> completeForRole(ModelRole role, String prompt) async {
    final profile = _modelRegistry.profileFor(role);
    if (profile != null) {
      if (profile.isCloud) {
        final key = SecretStore.unprotect(profile.apiKeyCipher);
        if (key != null && key.isNotEmpty) {
          return CloudCompleter(
            CloudConfig(
              baseUrl: profile.baseUrl,
              model: profile.model,
              apiKey: key,
            ),
          ).complete(prompt);
        }
      } else {
        return OllamaAnswerer(
          model: profile.model,
          baseUrl: profile.baseUrl,
          fallbackModel: _fallbackModelFor(role, profile),
        ).complete(prompt);
      }
    }
    return OllamaAnswerer(
      model: _ragSettings.generateModel,
      baseUrl: _ragSettings.baseUrl,
    ).complete(prompt);
  }

  /// 按角色流式补全；与 completeForRole 同一套 profile 回退链。
  Stream<String> streamForRole(ModelRole role, String prompt) {
    final profile = _modelRegistry.profileFor(role);
    if (profile != null) {
      if (profile.isCloud) {
        final key = SecretStore.unprotect(profile.apiKeyCipher);
        if (key != null && key.isNotEmpty) {
          return CloudAnswerer(
            CloudConfig(
              baseUrl: profile.baseUrl,
              model: profile.model,
              apiKey: key,
            ),
          ).streamPrompt(prompt);
        }
      } else {
        return OllamaAnswerer(
          model: profile.model,
          baseUrl: profile.baseUrl,
          fallbackModel: _fallbackModelFor(role, profile),
        ).streamPrompt(prompt);
      }
    }
    return OllamaAnswerer(
      model: _ragSettings.generateModel,
      baseUrl: _ragSettings.baseUrl,
    ).streamPrompt(prompt);
  }

  /// 当前云端的配置（优先「模型」里的云端配置）。
  ModelProfile? get cloudProfile {
    final generate = _modelRegistry.profileFor(ModelRole.generate);
    if (generate != null && generate.isCloud) return generate;
    for (final profile in _modelRegistry.profiles) {
      if (profile.isCloud) return profile;
    }
    return null;
  }

  /// 云端配置；未开启或没有 Key 时为 null（走本地）。
  CloudConfig? get cloudConfig {
    if (!_ragSettings.cloudEnabled) return null;
    final profile = cloudProfile;
    if (profile != null) {
      final key = SecretStore.unprotect(profile.apiKeyCipher);
      if (key != null && key.trim().isNotEmpty) {
        return CloudConfig(
          baseUrl: profile.baseUrl,
          model: profile.model,
          apiKey: key.trim(),
        );
      }
    }
    // 兼容旧 settings.json 里的 Key（迁移后会写进模型配置）。
    final legacy = SecretStore.unprotect(_ragSettings.cloudApiKeyCipher);
    if (legacy == null || legacy.trim().isEmpty) return null;
    return CloudConfig(
      baseUrl: _ragSettings.cloudBaseUrl,
      model: _ragSettings.cloudModel,
      apiKey: legacy.trim(),
    );
  }

  bool get cloudEnabled => cloudConfig != null;

  /// 保存云端 API Key（DPAPI 加密后写模型配置）。
  void setCloudApiKey(String plain) {
    final cipher = plain.trim().isEmpty ? '' : SecretStore.protect(plain.trim());
    final existing = cloudProfile;
    final next = (existing ??
            ModelProfile(
              id: 'cloud-generate',
              name: '云端 · 生成',
              provider: 'openai',
              baseUrl: _ragSettings.cloudBaseUrl,
              model: _ragSettings.cloudModel,
            ))
        .copyWith(apiKeyCipher: cipher);
    saveModelRegistry(_modelRegistry.withProfile(next));
  }

  /// 测试云端连通性；成功返回 null，失败返回原因。
  Future<String?> testCloud() async {
    final config = cloudConfig;
    if (config == null) return '还没有开启云端或没填 API Key';
    final answerer = CloudAnswerer(config);
    if (await answerer.isAvailable()) return null;
    return '连不上 ${config.baseUrl} 或 Key 无效';
  }

  /// 本机 Ollama 已安装的模型（设置页下拉用）。
  Future<List<String>> installedModels() =>
      listOllamaModels(baseUrl: _ragSettings.baseUrl);

  Summarizer get ragSummarizer {
    final override = summarizerOverride;
    if (override != null) return override;
    final profile = _modelRegistry.profileFor(ModelRole.generate);
    if (profile != null) {
      if (profile.isCloud) {
        final key = SecretStore.unprotect(profile.apiKeyCipher);
        if (key != null && key.isNotEmpty) {
          return CloudSummarizer(
            CloudConfig(
              baseUrl: profile.baseUrl,
              model: profile.model,
              apiKey: key,
            ),
          );
        }
      } else {
        return OllamaSummarizer(
          model: profile.model,
          baseUrl: profile.baseUrl,
          fallbackModel: _fallbackModelFor(ModelRole.generate, profile),
        );
      }
    }
    return cloudConfig != null
        ? CloudSummarizer(cloudConfig!)
        : OllamaSummarizer(
            model: _ragSettings.generateModel,
            baseUrl: _ragSettings.baseUrl,
          );
  }

  Answerer get ragAnswerer {
    final override = answererOverride;
    if (override != null) return override;
    final profile = _modelRegistry.profileFor(ModelRole.chat);
    if (profile != null) {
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
      } else {
        return OllamaAnswerer(
          model: profile.model,
          baseUrl: profile.baseUrl,
          temperature: profile.temperature,
          numCtx: profile.numCtx,
          fallbackModel: _fallbackModelFor(ModelRole.chat, profile),
        );
      }
    }
    return cloudConfig != null
        ? CloudAnswerer(cloudConfig!)
        : OllamaAnswerer(
            model: _ragSettings.askModel,
            baseUrl: _ragSettings.baseUrl,
          );
  }
}
