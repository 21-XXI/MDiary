import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_lock.dart';
import '../core/app_paths.dart';
import '../core/biometric_lock.dart';
import '../core/camera_capture.dart';
import '../core/mobile_files.dart';
import '../core/platform_keys.dart';
import '../core/share_receiver.dart';
import '../core/bigram.dart';
import '../core/clipboard_image.dart';
import '../core/ids.dart';
import '../core/system_open.dart';
import '../core/emoji.dart';
import '../agent/app_commands.dart';
import '../rag/answer.dart';
import '../rag/agent_config.dart';
import '../rag/agent_run.dart';
import '../rag/chat.dart';
import '../rag/diary_segmenter.dart';
import '../rag/cloud_client.dart';
import '../rag/embedder.dart';
import '../rag/memory_chat.dart';
import '../rag/model_registry.dart';
import '../rag/model_runtime.dart';
import '../rag/rag_chat_store.dart';
import '../rag/rag_settings.dart';
import '../rag/rag_service.dart';
import '../rag/report_job.dart';
import '../rag/semantic_indexer.dart';
import '../rag/soul_job.dart';
import '../rag/skill_job.dart';
import '../rag/study_planner.dart';
import '../rag/summarizer.dart';
import '../skills/skill_manifest.dart';
import '../skills/skill_registry.dart';
import '../skills/skill_run.dart';
import '../data/attachment_repository.dart';
import '../data/attachment_store.dart';
import '../data/database.dart';
import '../data/entry_repository.dart';
import '../data/markdown_io.dart';
import '../data/meta_repository.dart';
import '../data/models.dart';
import '../data/note_links.dart';
import '../data/revision_repository.dart';
import '../data/tag_repository.dart';
import '../ui/md_fix/md_link_store.dart';
import '../ui/md_fix/md_links.dart';
import 'appearance.dart';
import 'library_controller.dart';
import 'model_settings.dart';
import 'rag_controller.dart';

export 'library_controller.dart' show DatabaseImportResult, LibraryMergeResult;

enum SaveStatus { idle, dirty, saving, saved, error }

/// 新建附件完成后返回给编辑器插入 Markdown 链接。
class AttachedFile {
  const AttachedFile({
    required this.attachment,
    required this.blob,
    required this.isImage,
  });

  final Attachment attachment;
  final StoredBlob blob;
  final bool isImage;

  /// 写进正文的引用：**文件名始终写在 Markdown 里**（图片用 alt 文本），
  /// 这样导出的 .md 纯文本也能看出附件叫什么；预览里再把它渲染成彩色可点标签。
  String get markdownLink => isImage
      ? '![${_label(attachment.filename)}](assets/${blob.sha256}${blob.ext})'
      : '[${_label(attachment.filename)}](assets/${blob.sha256}${blob.ext})';

  /// 文件名里的 `[`/`]` 会破坏 Markdown 链接语法，按 CommonMark 的转义写。
  static String _label(String filename) => filename
      .replaceAll('\\', r'\\')
      .replaceAll('[', r'\[')
      .replaceAll(']', r'\]')
      .replaceAll('\r', ' ')
      .replaceAll('\n', ' ');
}

/// 一次文件选择的产物（与 file_picker 解耦，便于测试注入）。
class PickedFile {
  const PickedFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

typedef SingleFilePicker = Future<PickedFile?> Function();
typedef DirectoryPicker = Future<String?> Function(String title);

/// 全局应用状态：界面态（列表/选中/草稿/日历/标签/回收站）+ 组装根。
///
/// 刻意不用状态管理框架：单窗口、单用户，ChangeNotifier + InheritedNotifier
/// 足够，且少一个依赖就少一类版本兼容问题。
///
///  cohesive 簇已拆为独立 notifier（本类委托 + 转发 notify，页面调用点不变）：
/// - [ModelSettingsController]：模型/RAG 设置/云端/生成器（全局文件态）；
/// - [RagController]：索引/问答/日报/档案/蒸馏/记忆/agent 权限（按库重绑）；
/// - [LibraryController]：切换/导入/合并/备份/压缩/缓存（编排，宿主回调换绑）；
/// - [AppearanceSettings]：外观（MaterialApp 只监听它）。
/// 本类保留数据库连接与界面态复位（[rebind]/[bootstrap]），即 LibraryHost。
class AppState extends ChangeNotifier implements LibraryHost {
  AppState({
    required this.db,
    required this.entryRepo,
    required this.attachmentRepo,
    required this.metaRepo,
    required this.store,
    required this.markdownIo,
    SingleFilePicker? filePicker,
    DirectoryPicker? directoryPicker,
    this.dataRootPath = '',
    this.dataRootNotice,
    TagRepository? tagRepository,
    RevisionRepository? revisionRepository,
    this.revisionBucket = const Duration(minutes: 10),
    this.revisionClock,
    ClipboardImageReader? clipboardImageReader,
    CameraCapture? cameraCapture,
    BiometricCheck? biometricCheck,
    BiometricAvailability? biometricAvailable,
    SafDirectoryExporter? safDirectoryExporter,
    SafDirectoryImporter? safDirectoryImporter,
    SystemFileSharer? systemFileSharer,
    this.ragEmbedder,
    this.ragSummarizerOverride,
    this.ragAnswererOverride,
    this.skillDistillerOverride,
    RagSettingsStore? ragSettingsStore,
    ModelRegistryStore? modelRegistryStore,
    AgentConfigStore? agentConfigStore,
    this.memoryCompleterOverride,
    this.segmentCompleterOverride,
    this.planCompleterOverride,
  }) : _filePicker = filePicker ?? _defaultFilePicker,
       _directoryPicker = directoryPicker ?? _defaultDirectoryPicker,
       _clipboardImageReader = clipboardImageReader ?? ClipboardImage.read,
       _cameraCapture = cameraCapture ?? captureImageFromCamera,
       _biometricCheck = biometricCheck ?? authenticateBiometricPrompt,
       _biometricAvailable = biometricAvailable ?? deviceBiometricAvailable,
       _safDirectoryExporter = safDirectoryExporter ?? exportDirectoryToSaf,
       _safDirectoryImporter = safDirectoryImporter ?? importDirectoryFromSaf,
       _systemFileSharer = systemFileSharer ?? shareFileWithSystem,
       revisionRepo = revisionRepository ?? RevisionRepository(db),
       tagRepo = tagRepository ?? TagRepository(db) {
    appearance = AppearanceSettings();
    models = ModelSettingsController(
      ragSettingsStore: ragSettingsStore,
      modelRegistryStore: modelRegistryStore,
      onEmbedChanged: _invalidateRag,
      summarizerOverride: ragSummarizerOverride,
      answererOverride: ragAnswererOverride,
    );
    libraries = LibraryController(this);
    ragController = RagController(
      models: models,
      libraryRoot: libraries.libraryPath,
      entries: entryRepo,
      attachments: attachmentRepo,
      tags: tagRepo,
      store: store,
      metaRepo: metaRepo,
      ragEmbedder: ragEmbedder,
      skillDistillerOverride: skillDistillerOverride,
      memoryCompleterOverride: memoryCompleterOverride,
      segmentCompleterOverride: segmentCompleterOverride,
      planCompleterOverride: planCompleterOverride,
      agentConfigStore: agentConfigStore,
    );
    // 子控制器的变化仍要驱动页面（页面经 AppScope 监听 AppState）。
    models.addListener(notifyListeners);
    ragController.addListener(notifyListeners);
    libraries.addListener(notifyListeners);
    mdLinks = MdLinkStore(db.raw);
    _ensureLinkSchema();
  }

  @override
  AppDatabase db;
  @override
  EntryRepository entryRepo;
  @override
  AttachmentRepository attachmentRepo;
  MetaRepository metaRepo;
  TagRepository tagRepo;
  RevisionRepository revisionRepo;
  @override
  AttachmentStore store;
  MarkdownIo markdownIo;

  /// 库级 wiki 链接索引（`note_link` 表），反链/断链/跨日记 `[[ ]]` 都走它。
  late MdLinkStore mdLinks;

  /// 历史快照的时间桶：同一目标两次快照至少间隔这么久（切换/关窗前不受限）。
  Duration revisionBucket;

  /// 测试可注入的时钟，用来跨时间桶/跨天验证保留策略。
  final DateTime Function()? revisionClock;

  /// 内容被外部改写（目前只有「恢复历史版本」）的版本号；
  /// 编辑器监听它，变了就把输入框内容整体换成库里的最新内容。
  int _contentEpoch = 0;
  int get contentEpoch => _contentEpoch;

  /// 外观独立 notifier：MaterialApp 只监听它，高频 notify 不重建整树。
  late final AppearanceSettings appearance;

  /// 模型 / RAG 设置 / 云端 / 生成器。
  late final ModelSettingsController models;

  /// 索引 / 问答 / 日报 / 档案 / 蒸馏 / 记忆 / agent。
  late final RagController ragController;

  /// 库切换 / 导入 / 合并 / 备份 / 压缩 / 缓存。
  late final LibraryController libraries;

  /// 测试可注入的 RAG 依赖（默认走内置引擎）。
  final Embedder? ragEmbedder;
  final Summarizer? ragSummarizerOverride;
  final Answerer? ragAnswererOverride;
  final SkillDistiller? skillDistillerOverride;

  /// 测试用：替代记忆对话的模型调用。
  final Future<String> Function(String prompt)? memoryCompleterOverride;

  /// 测试用：替代分词模型的调用。
  final Future<String> Function(String prompt)? segmentCompleterOverride;
  final Future<String> Function(String prompt)? planCompleterOverride;

  void _invalidateRag() => ragController.invalidate();

  // ───────────────────────────── 委托：模型设置 ─────────────────────────────

  RagSettings get ragSettings => models.ragSettings;
  ModelRegistry get modelRegistry => models.modelRegistry;
  String? get modelsPath => models.modelsPath;
  ModelProfile? profileFor(ModelRole role) => models.profileFor(role);
  void saveModelRegistry(ModelRegistry next) => models.saveModelRegistry(next);
  void upsertModelProfile(ModelProfile profile) =>
      models.upsertModelProfile(profile);
  void removeModelProfile(String id) => models.removeModelProfile(id);
  void setRoleProfile(ModelRole role, String? profileId) =>
      models.setRoleProfile(role, profileId);
  void setRoleFallback(ModelRole role, String? profileId) =>
      models.setRoleFallback(role, profileId);
  Future<String?> testModelProfile(ModelProfile profile) =>
      models.testModelProfile(profile);
  Future<String> completeForRole(
    ModelRole role,
    String prompt, {
    int? maxTokens,
  }) => models.completeForRole(role, prompt, maxTokens: maxTokens);
  void updateRagSettings(RagSettings next) => models.updateRagSettings(next);
  ModelProfile? get cloudProfile => models.cloudProfile;
  CloudConfig? get cloudConfig => models.cloudConfig;
  bool get cloudEnabled => models.cloudEnabled;
  Future<String?> testCloud() => models.testCloud();
  Summarizer get ragSummarizer => models.ragSummarizer;
  Answerer get ragAnswerer => models.ragAnswerer;

  // ───────────────────────────── 委托：RAG / agent / 记忆 ─────────────────────────────

  RagService get rag => ragController.rag;
  AgentConfig get agentConfig => ragController.agentConfig;
  void setAgentConfig(AgentConfig next) => ragController.setAgentConfig(next);
  String get agentRunsPath => ragController.agentRunsPath;
  List<AgentRun> loadAgentRuns() => ragController.loadAgentRuns();
  void clearAgentRuns() => ragController.clearAgentRuns();
  void appendAgentRun(AgentRun run) => ragController.appendAgentRun(run);

  /// 软件命令（与 tool/*.dart、MCP `app_*` 同一实现）。
  AppCommands get appCommands => AppCommands(ragController);
  Future<AppCommandResult> runAppCommand(
    String name, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) => appCommands.run(name, args);

  /// 近 7 天各角色模型健康度（设置卡片/自检用）。
  List<ModelHealth> get modelHealth => models.modelHealth();
  String get memoryChatPath => ragController.memoryChatPath;

  /// 滚动摘要文件（2.10.3 起按角色分文件，切角色不会串人设）。
  String get memorySummaryPath => ragController.memorySummaryPath;
  List<MemoryMessage> loadMemoryChat() => ragController.loadMemoryChat();
  static const String memoryModelPreset = RagController.memoryModelPreset;
  static const String memoryLatestSkill = RagController.memoryLatestSkill;
  static const String memoryPlain = RagController.memoryPlain;
  String get memorySkillSelection => ragController.memorySkillSelection;
  void setMemorySkill(String value) => ragController.setMemorySkill(value);
  String? get memorySkillName => ragController.memorySkillName;
  bool get memoryUsesSkill => ragController.memoryUsesSkill;
  List<String> get skillNames => <String>[
    for (final skill in ragController.listSkills()) skill.name,
  ];
  Future<MemoryMessage> askMemory(String question) =>
      ragController.askMemory(question);
  Stream<String> streamMemory(
    String question, {
    List<MemoryMessage>? history,
  }) => ragController.streamMemory(question, history: history);
  Future<String> runToolTurn({
    required String question,
    required Future<String> Function(String tool, Map<String, Object?> args)
    dispatch,
    Set<String>? allowedTools,
    AgentCancelToken? cancel,
    void Function(TraceStep step)? onStep,
  }) => ragController.runToolTurn(
    question: question,
    dispatch: dispatch,
    allowedTools: allowedTools,
    cancel: cancel,
    onStep: onStep,
  );
  void clearMemoryChat() => ragController.clearMemoryChat();
  String get ragChatPath => ragController.ragChatPath;
  List<RagChatTurn> loadRagChat() => ragController.loadRagChat();
  void appendRagChat(RagChatTurn turn) => ragController.appendRagChat(turn);
  void clearRagChat() => ragController.clearRagChat();
  bool get skillEnabled => ragController.skillEnabled;
  bool get skillLocalEnabled => ragController.skillLocalEnabled;
  void setSkillLocalEnabled(bool enabled) =>
      ragController.setSkillLocalEnabled(enabled);
  bool get canDistill => ragController.canDistill;
  void setSkillEnabled(bool enabled) => ragController.setSkillEnabled(enabled);
  Future<DistilledSkill> distillSkill() => ragController.distillSkill();
  Future<String> previewSkill() => ragController.previewSkill();
  Future<DistilledSkill> saveSkill(String markdown) =>
      ragController.saveSkill(markdown);
  List<SkillEntry> listSkills() => ragController.listSkills();
  Future<ChatReply> chatAsk(
    String question, {
    List<AnswerTurn> history = const <AnswerTurn>[],
  }) => ragController.chatAsk(question, history: history);
  Stream<String> streamAnswer(
    String question,
    List<RagHit> hits, {
    List<AnswerTurn> history = const <AnswerTurn>[],
  }) => ragController.streamAnswer(question, hits, history: history);
  DailyReportJob get reportJob => ragController.reportJob;
  SoulJob get soulJob => ragController.soulJob;
  Future<List<RagHit>> ragSearch(String query, {int k = 8}) =>
      ragController.ragSearch(query, k: k);
  Future<IndexReport> reindexRag({
    bool force = false,
    void Function(IndexProgress progress)? onProgress,
  }) => ragController.reindexRag(force: force, onProgress: onProgress);
  RagStats get ragStats => ragController.ragStats;
  List<DateTime> ragReportDates() => ragController.ragReportDates();
  String? ragReportMarkdown(DateTime date) =>
      ragController.ragReportMarkdown(date);
  Future<DailyReportRun> backfillReports({
    bool force = false,
    void Function(int done, int total, DateTime day)? onProgress,
    bool Function()? shouldCancel,
  }) => ragController.backfillReports(
    force: force,
    onProgress: onProgress,
    shouldCancel: shouldCancel,
  );
  Future<DailyReportResult> generateReport(
    DateTime date, {
    bool force = false,
  }) => ragController.generateReport(date, force: force);
  String? soulMarkdown() => ragController.soulMarkdown();

  /// 工具循环按 id / 日期取日记；只读，找不到返回 null。
  Entry? entryById(String id) => entryRepo.findById(id);

  Entry? entryByDate(DateTime date) => entryRepo.findLatestOn(date);

  SkillRegistry? _skillRegistry;
  String _skillRegistryLibrary = '';
  String _skillRegistryRoot = '';

  /// 技能注册表：数据目录与库目录变化时自动重建。
  SkillRegistry get skillRegistry {
    final root = dataRootPath.isEmpty ? libraries.libraryPath : dataRootPath;
    if (_skillRegistry == null ||
        _skillRegistryLibrary != libraries.libraryPath ||
        _skillRegistryRoot != root) {
      _skillRegistry = SkillRegistry(
        dataRoot: root,
        libraryDir: libraries.libraryPath,
      )..refresh(createDirs: true);
      if (dataRootPath.isNotEmpty) {
        _skillRegistry!.ensureSample();
        _skillRegistry!.refresh();
      }
      _skillRegistryLibrary = libraries.libraryPath;
      _skillRegistryRoot = root;
    }
    return _skillRegistry!;
  }

  void refreshSkills({bool createDirs = true}) {
    skillRegistry.refresh(createDirs: createDirs);
    notifyListeners();
  }

  /// 执行一个外部技能：提示词 / 脚本 / 应用命令。副作用统一走 confirm。
  Future<SkillRunResult> runSkill(
    SkillManifest skill,
    Map<String, Object?> params, {
    required SkillConfirm confirm,
  }) async {
    final config = agentConfig;
    if (skill.isScript && !config.allowRunSkillScripts) {
      throw const SkillException('脚本技能权限没开：设置 → 助手 → 允许执行技能脚本');
    }
    if (skill.isScript && skill.network && !config.allowSkillNetwork) {
      throw const SkillException('该技能需要联网：先打开「允许技能联网」');
    }
    final dataLabels = <String>[
      if (skill.data.contains('diary')) '日记片段',
      if (skill.data.contains('soul')) '灵魂档案',
      if (skill.data.contains('skill')) '当前角色 skill',
    ];
    final argv = skill.isScript ? skill.command : <String>[];
    final profile = skill.isPrompt ? models.profileFor(ModelRole.chat) : null;
    final modelLabel = profile == null
        ? ''
        : '${profile.isCloud ? '云端' : '本地'} · ${profile.name}';
    // 已记住授权的脚本免确认；但带 folder 参数（路径授权）时每次都重新确认。
    final hasFolderParam = skill.params.any(
      (param) =>
          param.type == 'folder' &&
          '${params[param.key] ?? ''}'.trim().isNotEmpty,
    );
    final granted =
        skill.isScript && !hasFolderParam && skillRegistry.isGranted(skill);
    if (!granted) {
      final reply = await confirm(
        SkillConfirmRequest(
          skill: skill,
          params: params,
          argv: argv,
          cwd: skill.isScript
              ? p.normalize(p.join(skill.dirPath, skill.cwd))
              : skill.dirPath,
          dataLabels: dataLabels,
          writesDraft: skill.wantsDraft || skill.writes.contains('draft'),
          network: skill.network,
          modelLabel: modelLabel,
        ),
      );
      if (!reply.approved) throw const SkillException('已取消');
      if (reply.remember && skill.isScript) skillRegistry.grant(skill);
    }
    skillRegistry.saveLastParams(skill.id, params);
    skillRegistry.markRun(skill.id);
    final started = DateTime.now();
    late final SkillRunResult result;
    if (skill.isPrompt) {
      result = await _runPromptSkill(skill, params, dataLabels);
    } else if (skill.isScript) {
      final draftDir = p.join(
        libraries.libraryPath,
        'agent',
        'skill_drafts',
        '${skill.id}-${started.millisecondsSinceEpoch}',
      );
      result = await runScriptSkill(
        skill: skill,
        params: params,
        draftDir: draftDir,
        allowNetwork: config.allowSkillNetwork,
      );
    } else {
      result = await _runCliSkill(skill, params);
    }
    appendAgentRun(
      AgentRun(
        kind: 'skill',
        startedAt: started,
        steps: 1,
        ok: result.ok,
        message: '${skill.id}: ${result.message}',
        tools: skill.id,
      ),
    );
    return result;
  }

  Future<SkillRunResult> _runPromptSkill(
    SkillManifest skill,
    Map<String, Object?> params,
    List<String> dataLabels,
  ) async {
    final profile = models.profileFor(ModelRole.chat);
    if (profile != null && profile.isCloud && !skill.allowCloud) {
      throw const SkillException('该技能没授权云端模型；换本地模型或给技能加 allow_cloud');
    }
    final data = await _skillDataBlock(skill, params);
    final prompt = StringBuffer()
      ..writeln(fillSkillTemplate(skill.prompt, params))
      ..writeln()
      ..writeln('=== 可用资料 ===')
      ..writeln(data.isEmpty ? '（没有注入资料）' : data)
      ..writeln()
      ..writeln('只输出可直接使用的结果，不要解释过程，不要重复资料原文。');
    final stopwatch = Stopwatch()..start();
    final output = await completeForRole(
      ModelRole.chat,
      prompt.toString(),
      maxTokens: 4000,
    );
    stopwatch.stop();
    if (output.trim().isEmpty) {
      throw const SkillException('模型返回空内容');
    }
    return SkillRunResult(
      ok: true,
      message: '生成 ${output.length} 字',
      output: output.trim(),
      drafts: skill.wantsDraft
          ? <SkillDraft>[draftFromText(skill.name, output)]
          : const <SkillDraft>[],
      durationMs: stopwatch.elapsedMilliseconds,
    );
  }

  Future<SkillRunResult> _runCliSkill(
    SkillManifest skill,
    Map<String, Object?> params,
  ) async {
    final rawName = skill.command.first.replaceFirst(RegExp(r'^app_'), '');
    final tool = 'app_$rawName';
    final result = await runAppCommand(tool, params);
    return SkillRunResult(
      ok: result.ok,
      message: result.summary,
      output: jsonEncode(result.toJson()),
    );
  }

  /// 按 manifest 声明的数据域注入：日记检索、soul、角色名。
  Future<String> _skillDataBlock(
    SkillManifest skill,
    Map<String, Object?> params,
  ) async {
    final buffer = StringBuffer();
    if (skill.data.contains('soul')) {
      final soul = soulMarkdown();
      if (soul != null && soul.trim().isNotEmpty) {
        buffer
          ..writeln('【灵魂档案】')
          ..writeln(soul.length > 6000 ? soul.substring(0, 6000) : soul)
          ..writeln();
      }
    }
    if (skill.data.contains('skill')) {
      final name = memorySkillName;
      if (name != null && name.isNotEmpty) {
        buffer
          ..writeln('【当前角色】$name')
          ..writeln();
      }
    }
    if (skill.data.contains('diary')) {
      final query = <String>[
        for (final value in params.values)
          if ('$value'.trim().isNotEmpty) '$value',
      ].join(' ');
      final hits = await ragSearch(query.isEmpty ? skill.name : query, k: 5);
      if (hits.isNotEmpty) {
        buffer.writeln('【日记片段】');
        for (final hit in hits) {
          buffer
            ..writeln(
              '[${hit.date.year}-${hit.date.month}-${hit.date.day}-${hit.label}]',
            )
            ..writeln(
              hit.text.length > 900 ? hit.text.substring(0, 900) : hit.text,
            )
            ..writeln();
        }
      }
    }
    return buffer.toString().trim();
  }

  /// 技能草稿入库：只写一条，日期可在预览里改。
  Future<int> importSkillDraft(SkillDraft draft, {DateTime? date}) {
    if (!agentConfig.allowSkillDraftWrite) {
      throw const SkillException('「允许技能草稿写入日记」没开');
    }
    if (!agentConfig.allowWriteDiary) {
      throw const SkillException('「写入日记」权限没开');
    }
    final title = draft.title.trim().isEmpty ? '技能草稿' : draft.title.trim();
    final semantic = title.contains('复盘')
        ? 'ai-review'
        : (title.contains('计划') ? 'ai-plan' : 'ai');
    return importPlanDays(
      <SegmentDay>[
        SegmentDay(
          date: date ?? draft.date ?? DateTime.now(),
          title: title,
          body: _aiCallout(
            title.trim().isEmpty ? 'AI 生成' : title,
            draft.body,
            type: semantic,
          ),
          tags: const <String>[],
          attachments: const <String>[],
        ),
      ],
      sourceDirectory: 'skill:${draft.title}',
      asPlanCallout: false,
      mergeSameDate: false,
    );
  }

  /// 技能/模型产出统一包成 AI 便签，和手写正文分开。
  static String _aiCallout(String title, String body, {String type = 'ai'}) {
    final text = body.trim();
    if (text.startsWith('> [!ai')) return text;
    final quoted = text
        .split('\n')
        .map((line) => line.trim().isEmpty ? '>' : '> $line')
        .join('\n');
    return '> [!$type] $title\n$quoted';
  }

  /// 导入一个 SKILL.md（连同同目录脚本）。
  Future<String> importSkillFromPicker() async {
    final picked = await _filePicker();
    if (picked == null) throw const SkillException('没有选择文件');
    final tmpDir = Directory(p.join(libraries.libraryPath, 'agent', 'tmp'))
      ..createSync(recursive: true);
    final tmp = File(p.join(tmpDir.path, picked.name))
      ..writeAsBytesSync(picked.bytes, flush: true);
    final parsed = skillRegistry.importMarkdown(tmp.path);
    if (!parsed.ok) throw SkillException(parsed.error ?? '导入失败');
    notifyListeners();
    return parsed.skill!.id;
  }

  /// 导出技能文件夹到用户选的目录。
  Future<String> exportSkillToPicker(SkillManifest skill) async {
    final dir = await pickDirectory(title: '导出技能到目录');
    if (dir == null) throw const SkillException('没有选择目录');
    final path = skillRegistry.exportFolder(skill, dir);
    return path;
  }

  Future<SoulReport> regenerateSoul({bool force = true}) =>
      ragController.regenerateSoul(force: force);
  Future<SegmentPlan> planSegmentation(String directory) =>
      ragController.planSegmentation(directory);
  Future<SegmentPlan> planStudy(String directory, StudyPlanParams params) =>
      ragController.planStudy(directory, params);

  /// 计划便签「顺延未完成」：写到目标日，返回实际落点日期。
  Future<DateTime> rolloverPlanTasks({
    required List<String> tasks,
    required DateTime fromDate,
    DateTime? targetDate,
  }) => ragController.rolloverPlanTasks(
    tasks: tasks,
    fromDate: fromDate,
    targetDate: targetDate,
  );

  Future<int> importPlanDays(
    List<SegmentDay> days, {
    required String sourceDirectory,
    bool asPlanCallout = true,
    bool mergeSameDate = true,
  }) => ragController.importPlanDays(
    days,
    sourceDirectory: sourceDirectory,
    asPlanCallout: asPlanCallout,
    mergeSameDate: mergeSameDate,
  );

  // ───────────────────────────── 委托：库管理 ─────────────────────────────

  String get libraryPath => libraries.libraryPath;
  List<String> get recentLibraries => libraries.recentLibraries;
  String get databaseFilePath => libraries.databaseFilePath;
  String get backupDirectory => libraries.backupDirectory;
  Future<String> backupDatabase() => libraries.backupDatabase();
  Future<String?> autoBackupIfDue() => libraries.autoBackupIfDue();
  List<File> listBackups() => libraries.listBackups();

  /// 备份列表（带时间、大小、篇数、是否「还原前自动备份」）。
  List<BackupInfo> listBackupInfos() => libraries.listBackupInfos();

  /// 用某份备份替换当前库；当前库会先另存为 `mdiary-before-restore-*.sqlite`。
  Future<BackupRestoreResult> restoreBackup(String path) =>
      libraries.restoreBackup(path);
  Future<(int, int)> compactDatabase() => libraries.compactDatabase();
  Future<int> attachmentCacheBytes() => libraries.attachmentCacheBytes();
  Future<int> clearAttachmentCache() => libraries.clearAttachmentCache();
  Future<void> switchLibrary(String dirPath) =>
      libraries.switchLibrary(dirPath);
  Future<String> importDatabaseAsLibrary(
    String sqlitePath, {
    String? folderName,
  }) => libraries.importDatabaseAsLibrary(sqlitePath, folderName: folderName);
  Future<LibraryMergeResult> mergeLibrary(String sqlitePath) =>
      libraries.mergeLibrary(sqlitePath);
  Future<DatabaseImportResult> importDatabase(String sourcePath) =>
      libraries.importDatabase(sourcePath);

  // ───────────────────────────── LibraryHost ─────────────────────────────

  @override
  void cancelEditTimers() {
    _saveDebounce?.cancel();
    _searchDebounce?.cancel();
  }

  @override
  void closeRag() => ragController.invalidate();

  /// 还原/切库后把列表第一篇选中（第一篇是置顶或最新那天）。
  @override
  Future<void> selectLatest() async {
    if (_entries.isEmpty) return;
    await select(_entries.first);
  }

  /// 附件上限配置变更后重建附件库/导入管线/索引引用（立即生效，不用重启）。
  void applyAttachmentLimit() {
    store = AttachmentStore(
      Directory(p.join(dataRootPath, 'attachments')),
      blobs: attachmentRepo,
      maxFileBytes: models.ragSettings.attachmentMaxMb * 1024 * 1024,
    );
    markdownIo = MarkdownIo(
      entries: entryRepo,
      attachments: attachmentRepo,
      store: store,
    );
    ragController.rebind(
      libraryRoot: libraryPath,
      entries: entryRepo,
      attachments: attachmentRepo,
      tags: tagRepo,
      store: store,
      metaRepo: metaRepo,
    );
    notifyListeners();
  }

  /// 换一套连接/仓库/附件库，并把界面状态复位到「刚打开新库」。
  @override
  void rebind(String rootPath, AppDatabase database) {
    db = database;
    entryRepo = EntryRepository(database);
    attachmentRepo = AttachmentRepository(database);
    metaRepo = MetaRepository(database);
    tagRepo = TagRepository(database);
    revisionRepo = RevisionRepository(database);
    store = AttachmentStore(
      Directory(p.join(rootPath, 'attachments')),
      blobs: attachmentRepo,
      maxFileBytes: models.ragSettings.attachmentMaxMb * 1024 * 1024,
    );
    markdownIo = MarkdownIo(
      entries: entryRepo,
      attachments: attachmentRepo,
      store: store,
    );
    dataRootPath = rootPath;
    dataRootNotice = AppPaths.fallbackReason;
    mdLinks = MdLinkStore(database.raw);
    _linkIndexReady = false;
    _ensureLinkSchema();
    ragController.rebind(
      libraryRoot: libraryPath,
      entries: entryRepo,
      attachments: attachmentRepo,
      tags: tagRepo,
      store: store,
      metaRepo: metaRepo,
    );
    _entries.clear();
    _selected = null;
    _pendingId = null;
    _pendingTitle = '';
    _pendingBody = '';
    _status = SaveStatus.idle;
    _lastError = null;
    _trashCount = 0;
    _attachmentCounts = const <String, int>{};
  }

  // ───────────────────────────── 库级 wiki 索引 ─────────────────────────────

  bool _linkIndexReady = false;

  void _ensureLinkSchema() {
    try {
      mdLinks.ensureSchema();
    } on Object catch (error) {
      _lastError = '链接索引初始化失败：$error';
    }
  }

  /// 首次启用（或索引被清空）时全量重建：主笔记正文 + 所有 `.md` 子笔记。
  ///
  /// 失败不影响记日记本身，只在下次 refresh 时重试。
  void rebuildLinkIndex() {
    try {
      final entries = <({String entryId, String body})>[
        for (final entry in entryRepo.query())
          (entryId: entry.id, body: entry.bodyMd),
      ];
      final notes = <({String entryId, String noteRef, String body})>[];
      for (final attachment in attachmentRepo.all()) {
        if (!isNoteAttachment(attachment)) continue;
        final text = attachmentText(attachment);
        if (text == null) continue;
        notes.add((
          entryId: attachment.entryId,
          noteRef: attachment.sha256,
          body: text,
        ));
      }
      mdLinks.reindexAll(entries: entries, notes: notes);
      _linkIndexReady = true;
    } on Object catch (error) {
      _lastError = '链接索引重建失败：$error';
    }
  }

  /// 手动重建全文索引（设置页维护项；索引与正文不一致时的自救入口）。
  void rebuildSearchIndex() {
    try {
      entryRepo.searchIndex.ensureSchema();
      entryRepo.searchIndex.rebuildAll();
      _lastError = null;
    } on Object catch (error) {
      _lastError = '搜索索引重建失败：$error';
    }
    notifyListeners();
  }

  void _reindexEntryLinks(String entryId, String body) {
    if (!_linkIndexReady) return;
    try {
      mdLinks.reindexEntry(entryId: entryId, body: body);
    } on Object catch (_) {
      // 索引坏了不影响正文，下次 rebuildLinkIndex 会自愈。
    }
  }

  void _reindexNoteLinks(String entryId, String noteSha, String body) {
    if (!_linkIndexReady) return;
    try {
      mdLinks.reindexNote(entryId: entryId, noteRef: noteSha, body: body);
    } on Object catch (_) {}
  }

  /// 跨日记 `[[slug]]` 解析：子笔记优先，其次日记标题。
  MdSlugTarget? resolveSlug(String slug) {
    try {
      return mdLinks.resolveSlug(slug);
    } on Object catch (_) {
      return null;
    }
  }

  /// `[[` 补全的候选池：全库日记标题 + 全库 `.md` 子笔记文件名。
  List<String> wikiCandidates() {
    final slugs = <String>{};
    for (final entry in entryRepo.query()) {
      if (entry.title.trim().isEmpty) continue;
      slugs.add(normalizeSlug(entry.title));
    }
    for (final attachment in attachmentRepo.all()) {
      if (!isNoteAttachment(attachment)) continue;
      slugs.add(noteSlugOf(attachment.filename));
    }
    return slugs.toList()..sort();
  }

  /// 谁引用了这篇（主笔记按标题 slug，子笔记按文件名 slug）。
  List<MdBacklinkRow> backlinksOf(String slug, {String? excludeEntryId}) {
    try {
      return mdLinks.backlinksOf(slug, excludeEntryId: excludeEntryId);
    } on Object catch (_) {
      return const <MdBacklinkRow>[];
    }
  }

  /// 断链清单（目标不存在的 `[[ ]]`）。
  List<String> brokenWikiSlugs() {
    try {
      return mdLinks.brokenSlugs();
    } on Object catch (_) {
      return const <String>[];
    }
  }

  /// 指定日记的正文（跨日记嵌入用）。
  String? entryBodyOf(String entryId) => entryRepo.findById(entryId)?.bodyMd;

  /// 读取 md 附件正文。
  String? attachmentText(Attachment attachment) {
    final bytes = attachmentRepo.readBlob(attachment.sha256);
    if (bytes != null) return utf8.decode(bytes, allowMalformed: true);
    // 库里没有 blob（老数据或多库切换后）：回落到磁盘缓存，避免把子笔记当成空的。
    final path = store.pathFor(attachment.sha256, '.md');
    if (path == null) return null;
    final file = File(path);
    if (!file.existsSync()) return null;
    return file.readAsStringSync();
  }

  /// 搜索词命中的当天子笔记。
  ///
  /// 主笔记正文里已包含全部查询词时返回 null（命中就在主笔记里）；
  /// 否则按附件顺序找包含全部查询词的子笔记；主笔记一个字都没命中时，
  /// 退而取第一篇沾到查询词的子笔记。
  Attachment? searchNoteHit(Entry entry, String query) {
    final terms = queryHighlightTerms(query)
        .map((term) => term.toLowerCase())
        .where((term) => term.isNotEmpty)
        .toList(growable: false);
    if (terms.isEmpty) return null;
    bool hitAll(String text) {
      final lower = text.toLowerCase();
      return terms.every(lower.contains);
    }

    bool hitAny(String text) {
      final lower = text.toLowerCase();
      return terms.any(lower.contains);
    }

    if (hitAll(entry.bodyMd)) return null;
    Attachment? partial;
    for (final attachment in attachmentsOf(entry.id)) {
      if (!isNoteAttachment(attachment)) continue;
      final text = attachmentText(attachment);
      if (text == null) continue;
      if (hitAll(text)) return attachment;
      if (partial == null && hitAny(text)) partial = attachment;
    }
    if (partial != null && !hitAny(entry.bodyMd)) return partial;
    return null;
  }

  /// 新建或更新一个「附加 md 笔记」，并同步主文件里的链接。
  Future<Attachment> saveMarkdownNote(
    Entry entry, {
    required String filename,
    required String text,
    Attachment? existing,
  }) async {
    final bytes = Uint8List.fromList(utf8.encode(text));
    final blob = await store.storeBytes(bytes, filename);
    const mime = 'text/x-mdiary-note';
    final current = entryRepo.findById(entry.id) ?? entry;
    Attachment attachment;
    String body;
    if (existing != null) {
      attachmentRepo.updateContent(
        id: existing.id,
        sha256: blob.sha256,
        sizeBytes: blob.sizeBytes,
        mime: mime,
        filename: filename,
      );
      attachment = Attachment(
        id: existing.id,
        entryId: existing.entryId,
        sha256: blob.sha256,
        filename: filename,
        mime: mime,
        sizeBytes: blob.sizeBytes,
        createdAt: existing.createdAt,
      );
      body = current.bodyMd
          .replaceAll('assets/${existing.sha256}', 'assets/${blob.sha256}')
          .replaceAll('[${existing.filename}]', '[$filename]');
    } else {
      attachment = attachmentRepo.insert(
        entryId: entry.id,
        sha256: blob.sha256,
        filename: filename,
        mime: mime,
        sizeBytes: blob.sizeBytes,
      );
      body =
          '${entry.bodyMd.trimRight()}\n- [$filename](assets/${blob.sha256}.md)\n';
    }
    entryRepo.saveContent(entry.id, body: body);
    // 子笔记正文与主笔记（新增/改名后的链接行）都进链接索引。
    _reindexNoteLinks(entry.id, blob.sha256, text);
    _reindexEntryLinks(entry.id, body);
    // 编辑会生成新 blob，旧 blob 不再被引用：顺手清理。
    attachmentRepo.deleteUnreferencedBlobs();
    await refresh();
    ragController.scheduleReindex(entry.id);
    // 主笔记里的链接行可能变了，子笔记正文也刚更新：两边各留一版（有去重）。
    _snapshotEntrySafe(entry.id, reason: 'note', force: false);
    _snapshotNoteSafe(
      entry.id,
      filename: filename,
      text: text,
      reason: 'note',
      force: false,
    );
    return attachment;
  }

  /// 给子笔记改名：只换文件名（blob 字节不动），同步重写引用。
  ///
  /// 改写范围只限当天：主笔记里的链接行 `[旧名](assets/<sha>.md)` 与
  /// 当天主笔记及所有子笔记里的 `[[旧名]]`（代码块内不动）。
  /// 与当天别的子笔记重名时按 [uniqueNoteName] 自动加序号。返回改名后的附件。
  Future<Attachment> renameMarkdownNote(
    Entry entry,
    Attachment note,
    String rawName,
  ) async {
    if (!isNoteAttachment(note)) return note;
    final taken = <String>{
      for (final attachment in attachmentsOf(entry.id))
        if (attachment.id != note.id && isNoteAttachment(attachment))
          attachment.filename.toLowerCase(),
    };
    final filename = uniqueNoteName(rawName, taken);
    if (filename == note.filename) return note;
    final oldSlug = noteSlug(note.filename);
    final newSlug = noteSlug(filename);

    // 1) 当天其它子笔记里的 [[旧名]] 先重接（用旧文件名定位，所以放在改名之前）。
    if (oldSlug != newSlug) {
      for (final other in attachmentsOf(entry.id)) {
        if (other.id == note.id || !isNoteAttachment(other)) continue;
        final text = attachmentText(other);
        if (text == null || !text.contains('[[')) continue;
        final next = rewriteMdSlugRefs(text, oldSlug, newSlug);
        if (next == text) continue;
        await saveMarkdownNote(
          entry,
          filename: other.filename,
          text: next,
          existing: other,
        );
      }
    }

    // 2) 换文件名（字节不动）。
    attachmentRepo.renameFilename(id: note.id, filename: filename);
    final renamed = Attachment(
      id: note.id,
      entryId: note.entryId,
      sha256: note.sha256,
      filename: filename,
      mime: note.mime,
      sizeBytes: note.sizeBytes,
      createdAt: note.createdAt,
    );

    // 3) 主笔记：链接行标签换新名，[[旧名]] 一并重接。
    final current = entryRepo.findById(entry.id) ?? entry;
    var body = current.bodyMd.replaceAll('[${note.filename}]', '[$filename]');
    body = rewriteMdSlugRefs(body, oldSlug, newSlug);
    if (body != current.bodyMd) {
      entryRepo.saveContent(entry.id, body: body);
    } else {
      entryRepo.searchIndex.indexEntry(entry.id);
    }
    _reindexEntryLinks(entry.id, body);
    final renamedText = attachmentText(renamed) ?? '';
    _reindexNoteLinks(entry.id, renamed.sha256, renamedText);
    await refresh();
    ragController.scheduleReindex(entry.id);
    _snapshotEntrySafe(entry.id, reason: 'note', force: false);
    return renamed;
  }

  /// 空子笔记不留痕：切走时若正文是空的，连同主笔记里的链接行一起删掉。
  ///
  /// 约束归子笔记：主笔记允许全空（它是导览），子笔记空着没有意义。
  Future<bool> pruneEmptyNote(Entry entry, Attachment note) async {
    if (!isNoteAttachment(note)) return false;
    final text = attachmentText(note);
    // 读不到内容时按"不空"处理：宁可留一篇空笔记，也不误删用户写过的东西。
    if (text == null || text.trim().isNotEmpty) return false;
    await removeAttachment(entry, note);
    return true;
  }

  /// 显式移除附件：删索引行 + 去掉正文引用 + 清理孤儿字节。
  /// 同 sha 仍被其它条目引用时字节保留（内容寻址去重语义）。
  Future<void> removeAttachment(Entry entry, Attachment attachment) async {
    attachmentRepo.deleteById(attachment.id);
    final fresh = entryRepo.findById(entry.id);
    if (fresh != null) {
      final ref = RegExp(
        '(- )?!?\\[[^\\]\\n]*\\]\\(assets/${attachment.sha256}[^)\\n]*\\)\\n?',
      );
      final body = fresh.bodyMd.replaceAll(ref, '');
      if (body != fresh.bodyMd) {
        entryRepo.saveContent(entry.id, body: body);
        _reindexEntryLinks(entry.id, body);
      } else {
        // 子笔记正文也在全文索引里：附件删了但正文链接行没变，也要重刷这篇索引。
        entryRepo.searchIndex.indexEntry(entry.id);
      }
    }
    try {
      mdLinks.deleteEntry(entry.id);
    } on Object catch (_) {}
    attachmentRepo.deleteUnreferencedBlobs();
    await refresh();
    ragController.scheduleReindex(entry.id);
  }

  // ───────────────────────────── 分词导入落地 ─────────────────────────────

  /// 新建库 → 把切分结果写成日期文件夹 → 导入 → 切换过去。
  Future<ImportResult> importSegmentPlan(
    SegmentPlan plan, {
    required String sourceDirectory,
    required String libraryName,
  }) async {
    if (!agentConfig.allowCreateLibrary) {
      throw const SegmenterException('Agent 权限关闭：新建库');
    }
    if (!agentConfig.allowWriteDiary) {
      throw const SegmenterException('Agent 权限关闭：写入日记');
    }
    final root = AppPaths.isInitialized ? AppPaths.root.path : dataRootPath;
    final parent = p.join(root, 'libraries');
    Directory(parent).createSync(recursive: true);
    final dir = LibraryController.uniqueDirectory(
      parent,
      _safeName(libraryName),
    );
    Directory(dir).createSync(recursive: true);
    await switchLibrary(dir);

    final stagingRoot = Directory(
      p.join(root, 'tmp', 'segment-${DateTime.now().millisecondsSinceEpoch}'),
    )..createSync(recursive: true);
    final staging = Directory(p.join(stagingRoot.path, 'content'))
      ..createSync();
    final notesDir = Directory(p.join(stagingRoot.path, 'notes'))..createSync();
    try {
      final source = Directory(sourceDirectory);
      for (final day in plan.days) {
        final date = day.date;
        final stamp =
            '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
        final folder = Directory(p.join(staging.path, stamp))
          ..createSync(recursive: true);
        final buffer = StringBuffer()
          ..writeln('---')
          ..writeln('title: ${day.title}')
          ..writeln('date: $stamp')
          ..writeln('tags: [${day.tags.join(', ')}]')
          ..writeln('---')
          ..writeln()
          ..writeln(day.body.trim());
        for (final note in day.notes) {
          buffer
            ..writeln()
            ..writeln('- [${note.filename}](notes/${note.filename})');
          File(p.join(notesDir.path, '$stamp-${note.filename}'))
              .writeAsStringSync(note.body, flush: true);
        }
        for (final name in day.attachments) {
          final file = _findFile(source, name);
          if (file == null) continue;
          file.copySync(p.join(folder.path, name));
          buffer
            ..writeln()
            ..writeln('![$name]($name)');
        }
        File(p.join(folder.path, '当期.md'))
            .writeAsStringSync(buffer.toString(), flush: true);
      }
      final result = await markdownIo.importDirectory(
        staging.path,
        deviceId: deviceId,
      );
      // 附加笔记作为附件挂到当天主文件，并把 notes/ 链接改成 assets/<sha>.md。
      for (final day in plan.days) {
        if (day.notes.isEmpty) continue;
        Entry? entry;
        for (final candidate in entryRepo.query()) {
          if (candidate.isDeleted) continue;
          if (candidate.entryDate.year == day.date.year &&
              candidate.entryDate.month == day.date.month &&
              candidate.entryDate.day == day.date.day) {
            entry = candidate;
            break;
          }
        }
        if (entry == null) continue;
        var body = entry.bodyMd;
        for (final note in day.notes) {
          var noteBody = note.body;
          final refs = RegExp(r'!?\[[^\]]*\]\(([^)\s]+)\)')
              .allMatches(note.body)
              .map((match) => match.group(1)!)
              .toSet();
          for (final ref in refs) {
            if (ref.startsWith('http') || ref.startsWith('assets/')) continue;
            final name = p.basename(ref);
            final file = _findFile(source, name);
            if (file == null) continue;
            final fileBlob = await store.storeFile(file.path);
            attachmentRepo.insert(
              entryId: entry.id,
              sha256: fileBlob.sha256,
              filename: name,
              mime: mimeForFilename(name),
              sizeBytes: fileBlob.sizeBytes,
            );
            noteBody = noteBody.replaceAll(
              ref,
              'assets/${fileBlob.sha256}${fileBlob.ext}',
            );
          }
          final blob = await store.storeBytes(
            Uint8List.fromList(utf8.encode(noteBody)),
            note.filename,
          );
          body = body.replaceAll(
            'notes/${note.filename}',
            'assets/${blob.sha256}.md',
          );
        }
        entryRepo.saveContent(entry.id, body: body);
      }
      await refresh();
      return result;
    } finally {
      if (stagingRoot.existsSync()) stagingRoot.deleteSync(recursive: true);
    }
  }

  static String _safeName(String value) {
    final cleaned = value.replaceAll(RegExp(r'[\\/:*?"<>|]'), '-').trim();
    return cleaned.isEmpty ? '导入库' : cleaned;
  }

  static File? _findFile(Directory root, String name) {
    if (!root.existsSync()) return null;
    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      if (entity is File && p.basename(entity.path) == name) return entity;
    }
    return null;
  }

  // ───────────────────────────── 选择 / 目录 ─────────────────────────────

  final SingleFilePicker _filePicker;
  final DirectoryPicker _directoryPicker;
  final ClipboardImageReader _clipboardImageReader;
  final CameraCapture _cameraCapture;
  final BiometricCheck _biometricCheck;
  final BiometricAvailability _biometricAvailable;
  final SafDirectoryExporter _safDirectoryExporter;
  final SafDirectoryImporter _safDirectoryImporter;
  final SystemFileSharer _systemFileSharer;

  /// 数据根目录（设置页展示/打开用）。由 main 注入，UI 不直接依赖全局 AppPaths。
  @override
  String dataRootPath;

  /// 默认数据目录不可写、退回备用目录时的说明；正常启动为 null。
  String? dataRootNotice;

  static Future<PickedFile?> _defaultFilePicker() async {
    final file = await FilePicker.pickFile();
    if (file == null) return null;
    return PickedFile(name: file.name, bytes: await file.readAsBytes());
  }

  static Future<String?> _defaultDirectoryPicker(String title) async {
    final uri = await FilePicker.pickDirectory(dialogTitle: title);
    return uri?.toFilePath();
  }

  static const Duration autosaveDebounce = Duration(milliseconds: 800);

  String deviceId = '';

  final List<Entry> _entries = <Entry>[];
  Entry? _selected;
  SaveStatus _status = SaveStatus.idle;
  String? _lastError;
  String _query = '';
  String? _tagFilter;
  DateTime? _filterFrom;
  DateTime? _filterTo;
  bool _onlyPinned = false;
  bool _onlyWithAttachments = false;
  bool _onlyWithNotes = false;
  int _revisionKeep = RevisionRepository.keepRecent;
  int _revisionDailyDays = RevisionRepository.dailyKeepDays;
  List<String> _recentQueries = const <String>[];
  bool _loading = true;
  int _trashCount = 0;
  Map<String, int> _attachmentCounts = const <String, int>{};
  Map<String, List<String>> _tagsByEntry = const <String, List<String>>{};
  Map<String, String> _emojiCustom = const <String, String>{};

  DateTime _selectedDate = DateTime.now();
  DateTime _calendarMonth = DateTime(DateTime.now().year, DateTime.now().month);
  Set<DateTime> _markedDates = <DateTime>{};

  Timer? _searchDebounce;
  Timer? _saveDebounce;

  String? _pendingId;
  String _pendingTitle = '';
  String _pendingBody = '';
  String? _pendingToast;

  List<Entry> get entries => List<Entry>.unmodifiable(_entries);
  Entry? get selected => _selected;
  SaveStatus get status => _status;
  String? get lastError => _lastError;
  String get query => _query;

  /// 当前按标签筛选（null 表示全部）。
  String? get tagFilter => _tagFilter;

  /// 库里出现过的所有标签名（左栏筛选条用）。
  List<String> get allTags => tagRepo.allNames();

  /// 最近搜索过的关键词（最多 8 个）。
  List<String> get recentQueries => _recentQueries;

  void setTagFilter(String? tag) {
    if (_tagFilter == tag) return;
    _tagFilter = tag;
    notifyListeners();
    refresh();
  }

  /// 日期范围筛选（含首尾两天；null 表示不限）。
  DateTime? get filterFrom => _filterFrom;
  DateTime? get filterTo => _filterTo;
  bool get onlyPinned => _onlyPinned;
  bool get onlyWithAttachments => _onlyWithAttachments;
  bool get onlyWithNotes => _onlyWithNotes;

  /// 是否启用了标签之外的任何筛选（「全部」芯片据此高亮）。
  bool get hasExtraFilter =>
      _filterFrom != null ||
      _filterTo != null ||
      _onlyPinned ||
      _onlyWithAttachments ||
      _onlyWithNotes;

  static bool _sameDay(DateTime? a, DateTime? b) {
    if (a == null || b == null) return a == b;
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  void setDateFilter(DateTime? from, DateTime? to) {
    if (_sameDay(_filterFrom, from) && _sameDay(_filterTo, to)) return;
    _filterFrom = from == null
        ? null
        : DateTime(from.year, from.month, from.day);
    _filterTo = to == null ? null : DateTime(to.year, to.month, to.day);
    notifyListeners();
    refresh();
  }

  void setAttributeFilters({
    bool? pinned,
    bool? withAttachments,
    bool? withNotes,
  }) {
    final nextPinned = pinned ?? _onlyPinned;
    final nextAttachments = withAttachments ?? _onlyWithAttachments;
    final nextNotes = withNotes ?? _onlyWithNotes;
    if (nextPinned == _onlyPinned &&
        nextAttachments == _onlyWithAttachments &&
        nextNotes == _onlyWithNotes) {
      return;
    }
    _onlyPinned = nextPinned;
    _onlyWithAttachments = nextAttachments;
    _onlyWithNotes = nextNotes;
    notifyListeners();
    refresh();
  }

  /// 清空全部筛选（标签 + 日期 + 属性；不动搜索关键词）。
  void clearFilters() {
    if (_tagFilter == null && !hasExtraFilter) return;
    _tagFilter = null;
    _filterFrom = null;
    _filterTo = null;
    _onlyPinned = false;
    _onlyWithAttachments = false;
    _onlyWithNotes = false;
    notifyListeners();
    refresh();
  }

  /// 历史版本保留策略：最近 [revisionKeep] 版必留；更早的每天留一版、留 [revisionDailyDays] 天。
  int get revisionKeep => _revisionKeep;
  int get revisionDailyDays => _revisionDailyDays;

  static const List<int> revisionKeepChoices = <int>[10, 30, 50, 100];
  static const List<int> revisionDailyDaysChoices = <int>[30, 90, 180, 365];

  void setRevisionRetention({int? keep, int? dailyDays}) {
    var changed = false;
    if (keep != null) {
      final next = keep.clamp(3, 500);
      if (next != _revisionKeep) {
        _revisionKeep = next;
        metaRepo.set('revision_keep', '$next');
        changed = true;
      }
    }
    if (dailyDays != null) {
      final next = dailyDays.clamp(1, 3650);
      if (next != _revisionDailyDays) {
        _revisionDailyDays = next;
        metaRepo.set('revision_daily_days', '$next');
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  /// 记一条搜索历史（去重、最多 8 条，存在 app_meta 里）。
  void rememberQuery(String value) {
    final query = value.trim();
    if (query.isEmpty) return;
    final next = <String>[
      query,
      ..._recentQueries.where((item) => item != query),
    ].take(8).toList(growable: false);
    if (_listEquals(next, _recentQueries)) return;
    _recentQueries = next;
    metaRepo.set('recent_queries', jsonEncode(next));
    notifyListeners();
  }

  void clearQueryHistory() {
    _recentQueries = const <String>[];
    metaRepo.set('recent_queries', '[]');
    notifyListeners();
  }

  static bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  List<String> _readRecentQueries() {
    final raw = metaRepo.get('recent_queries');
    if (raw == null || raw.isEmpty) return const <String>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <String>[];
      return decoded.whereType<String>().take(8).toList(growable: false);
    } on Object {
      return const <String>[];
    }
  }

  bool get loading => _loading;
  int get trashCount => _trashCount;
  ThemeMode get themeMode => appearance.themeMode;
  double get editorFontSize => appearance.editorFontSize;

  /// 界面字体（空 = 系统默认回落链）。
  String get uiFont => appearance.uiFont;

  /// 编辑器等宽字体。
  String get editorFont => appearance.editorFont;

  /// 专注模式：只留正文。纯界面状态，不落库，重启回到普通布局。
  bool _editorZen = false;
  bool get editorZen => _editorZen;

  /// 进入专注模式时的日记；切到别的日记就自动退出。
  String? _zenAnchorEntryId;
  String? get zenAnchorEntryId => _zenAnchorEntryId;

  void setEditorZen(bool value) {
    if (_editorZen == value) return;
    _editorZen = value;
    if (value) _zenAnchorEntryId = _selected?.id;
    notifyListeners();
  }

  /// 用户自定义/覆盖的表情短代码。
  Map<String, String> get emojiCustom => _emojiCustom;

  /// 内置 + 自定义（自定义优先）。
  Map<String, String> get emojiMap => <String, String>{
    ...builtinEmoji,
    ..._emojiCustom,
  };

  /// 日历当前选中的那天。
  DateTime get selectedDate => _selectedDate;

  /// 日历当前显示的月份（1 号）。
  DateTime get calendarMonth => _calendarMonth;

  /// 有日记的日期（日历上的小圆点）。
  Set<DateTime> get markedDates => Set<DateTime>.unmodifiable(_markedDates);

  /// 附件根目录（设置页展示/打开用）。
  String get attachmentsPath => store.directory.path;

  /// 全库日记（星图用；不受搜索过滤影响）。
  List<Entry> get allEntries => entryRepo.query();

  /// 全库附件索引关系（星图用）。
  List<Attachment> get allAttachments => attachmentRepo.all();

  /// 某篇日记的标签。
  List<String> tagsOf(String entryId) =>
      _tagsByEntry[entryId] ?? const <String>[];

  /// 全库标签名（设置页/建议用）。
  List<String> get allTagNames => tagRepo.allNames();

  /// 每个标签的使用次数（标签管理）。
  Map<String, int> get tagCounts => tagRepo.counts();

  /// 重命名标签；合并到已有名字时两边条目会合并。
  Future<void> renameTag(String from, String to) async {
    tagRepo.rename(from, to);
    if (_tagFilter == from) _tagFilter = to;
    await refresh();
  }

  /// 删除标签（只解除标记，不删日记）。
  Future<void> removeTag(String name) async {
    tagRepo.remove(name);
    if (_tagFilter == name) _tagFilter = null;
    await refresh();
  }

  Future<void> setTags(Entry entry, List<String> names) async {
    // 先把没落库的正文写掉，再改标签：这样快照里的正文和标签是同一时刻的。
    await flushNow(snapshot: false);
    tagRepo.setTags(entry.id, names);
    await refresh();
    notifyListeners();
    _snapshotEntrySafe(entry.id, reason: 'tags', force: true);
  }

  /// 给用户一条一次性提示（拖拽导入这类没有页面上下文的操作用）。
  void notifyUser(String message) {
    _pendingToast = message;
    notifyListeners();
  }

  /// 取走待显示的提示（取过即清空）。
  String? takeToast() {
    final message = _pendingToast;
    _pendingToast = null;
    return message;
  }

  @override
  Future<void> bootstrap() async {
    deviceId = metaRepo.get('device_id') ?? '';
    if (deviceId.isEmpty) {
      deviceId = newDeviceId();
      metaRepo.set('device_id', deviceId);
    }
    appearance.load(metaRepo);
    _emojiCustom = _readEmojiCustom();
    _recentQueries = _readRecentQueries();
    _revisionKeep =
        (metaRepo.getInt('revision_keep') ?? RevisionRepository.keepRecent)
            .clamp(3, 500);
    _revisionDailyDays =
        (metaRepo.getInt('revision_daily_days') ??
                RevisionRepository.dailyKeepDays)
            .clamp(1, 3650);
    _loading = false;
    // 全文索引自愈：迁移（v4→v5）、导入旧库、还原备份后索引行数会对不上，
    // 这里统一补建，之后写入由仓储逐篇增量维护。
    try {
      entryRepo.searchIndex.ensureFresh();
    } on Object catch (error) {
      _lastError = '搜索索引初始化失败：$error';
    }
    await refresh();
    // 日历默认停在「最新的一天」：今天与最新一篇里更晚的那个。
    _selectedDate = _latestDay();
    _calendarMonth = DateTime(_selectedDate.year, _selectedDate.month);
    notifyListeners();
  }

  @override
  Future<void> refresh() async {
    if (!_linkIndexReady) rebuildLinkIndex();
    _entries
      ..clear()
      ..addAll(
        entryRepo.query(
          keyword: _query,
          tag: _tagFilter,
          dateFrom: _filterFrom,
          dateTo: _filterTo,
          pinnedOnly: _onlyPinned,
          withAttachments: _onlyWithAttachments,
          withNotes: _onlyWithNotes,
        ),
      );
    _trashCount = entryRepo.count(deleted: true);
    _attachmentCounts = attachmentRepo.countsByEntry();
    _tagsByEntry = tagRepo.allTagsByEntry();
    _markedDates = entryRepo.datesWithEntries();
    if (_selected != null) {
      final id = _selected!.id;
      Entry? next;
      for (final entry in _entries) {
        if (entry.id == id) {
          next = entry;
          break;
        }
      }
      next ??= entryRepo.findById(id);
      _selected = (next == null || next.deletedAt != null) ? null : next;
    }
    notifyListeners();
  }

  // ───────────────────────────── 搜索 ─────────────────────────────

  void setQuery(String value) {
    _query = value;
    notifyListeners();
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () => refresh());
  }

  // ───────────────────────────── 选中 ─────────────────────────────

  Future<void> select(Entry? entry) async {
    if (_selected?.id == entry?.id) return;
    final outgoingId = _selected?.id;
    // 不在这里顺带做「自动」快照：切走这一刻要的是强制的一版，
    // 所以先把正文落库，再按 switch 原因补一次（内容没变会去重跳过）。
    await flushNow(snapshot: false);
    if (outgoingId != null) {
      _snapshotEntrySafe(outgoingId, reason: 'switch', force: true);
    }
    _selected = entry;
    _pendingId = null;
    _pendingTitle = entry?.title ?? '';
    _pendingBody = entry?.bodyMd ?? '';
    _status = SaveStatus.idle;
    // 列表里点开某篇时，日历跟着跳到那天，两个入口不会互相打架。
    if (entry != null) {
      _selectedDate = _dayOf(entry.entryDate);
      _calendarMonth = DateTime(_selectedDate.year, _selectedDate.month);
    }
    notifyListeners();
  }

  // ───────────────────────────── 新建 / 编辑 ─────────────────────────────

  Future<Entry> createEntry({DateTime? date}) async {
    await flushNow();
    final entry = entryRepo.create(deviceId: deviceId, date: date);
    _entries.insert(0, entry);
    _selected = entry;
    _pendingId = null;
    _pendingTitle = entry.title;
    _pendingBody = entry.bodyMd;
    _status = SaveStatus.saved;
    notifyListeners();
    return entry;
  }

  /// 每天一个主笔记：当天没有就建一个空的，有就直接选中它。
  ///
  /// 主笔记只做「当天导览」（正文里挂着各子笔记的链接），允许全空；
  /// 内容写在子笔记里，所以这里不再限制"一天多篇主笔记"，也不再因为空而清理。
  Future<Entry> ensureDailyEntry({DateTime? date}) async {
    final day = _dayOf(date ?? DateTime.now());
    final existing = entryRepo.findLatestOn(day);
    if (existing != null && !existing.isDeleted) {
      if (_selected?.id != existing.id) await select(existing);
      _selectedDate = day;
      _calendarMonth = DateTime(day.year, day.month);
      notifyListeners();
      return existing;
    }
    final entry = await createEntry(date: day);
    await refresh();
    _selectedDate = day;
    _calendarMonth = DateTime(day.year, day.month);
    notifyListeners();
    return entry;
  }

  /// 在主笔记下新建一篇子笔记（名字当天内唯一，正文空着让用户接着写）。
  ///
  /// 子笔记才是"要写东西"的地方，所以约束放在这里：文件名必填、同日不重名。
  Future<Attachment> createChildNote(
    Entry entry, {
    String? filename,
    String text = '',
  }) async {
    final taken = <String>{
      for (final attachment in attachmentRepo.listByEntry(entry.id))
        if (isNoteAttachment(attachment)) attachment.filename.toLowerCase(),
    };
    final name = uniqueNoteName(filename ?? '', taken);
    return saveMarkdownNote(entry, filename: name, text: text);
  }

  /// 生成当天不重名的子笔记文件名：空名字用「笔记」，重名自动加 ` 2`、` 3`。
  static String uniqueNoteName(String raw, Set<String> taken) {
    var base = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (base.toLowerCase().endsWith('.md')) {
      base = base.substring(0, base.length - 3).trim();
    }
    if (base.isEmpty) base = '笔记';
    var candidate = '$base.md';
    var index = 2;
    while (taken.contains(candidate.toLowerCase())) {
      candidate = '$base $index.md';
      index++;
    }
    return candidate;
  }

  /// 新建一篇并直接写入标题与正文（RAG「存为日记」用）。
  Future<Entry> createEntryWithContent({
    required String title,
    required String body,
    DateTime? date,
  }) async {
    final entry = await createEntry(date: date);
    draftChanged(title: title, body: body);
    await flushNow();
    return _selected ?? entry;
  }

  String? _pendingInsert;

  /// 把一段文字插到编辑器当前光标处；没有打开的日记就先新建一篇。
  Future<Entry> insertIntoEditor(String text) async {
    if (_selected == null) await createEntry();
    _pendingInsert = text;
    notifyListeners();
    return _selected!;
  }

  /// 编辑器取走待插入文字（取一次就清空，避免重复插入）。
  String? takePendingInsert() {
    final text = _pendingInsert;
    _pendingInsert = null;
    return text;
  }

  // ───────────────────────────── 日历 ─────────────────────────────

  /// 切到某个月（只改显示，不建日记）。
  void showMonth(DateTime month) {
    _calendarMonth = DateTime(month.year, month.month);
    notifyListeners();
  }

  /// 点日历里的某天：那天已有日记就打开最近改过的一篇，没有就新建。
  Future<Entry> selectDay(DateTime day) async {
    final target = _dayOf(day);
    final existing = entryRepo.findLatestOn(target);
    if (existing != null) {
      await select(existing);
      _selectedDate = target;
      _calendarMonth = DateTime(target.year, target.month);
      notifyListeners();
      return existing;
    }
    final entry = await createEntry(date: target);
    // createEntry 把新条目插到列表最前面；按日期重排，历史日期才不会跑到今天上面。
    await refresh();
    _selectedDate = target;
    _calendarMonth = DateTime(target.year, target.month);
    notifyListeners();
    return entry;
  }

  /// 日历初始选中日：今天与最新一篇里更晚的那天（都按 00:00 比较）。
  DateTime _latestDay() {
    final today = _dayOf(DateTime.now());
    DateTime? latest;
    for (final entry in _entries) {
      final day = _dayOf(entry.entryDate);
      if (latest == null || day.isAfter(latest)) latest = day;
    }
    if (latest == null) return today;
    return latest.isAfter(today) ? latest : today;
  }

  static DateTime _dayOf(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  /// 编辑器每次输入调用；800ms 防抖后落库。
  void draftChanged({String? title, String? body, bool immediate = false}) {
    final current = _selected;
    if (current == null) return;
    if (title != null) _pendingTitle = title;
    if (body != null) _pendingBody = body;
    final wasDirty = _status == SaveStatus.dirty && _pendingId == current.id;
    _pendingId = current.id;
    _status = SaveStatus.dirty;
    _lastError = null;
    // 只有「刚变脏」才广播：连续打字时状态没变，不必要地重建整个首页
    // （编辑器自己会重绘），长文下这是白花的布局时间。
    if (!wasDirty) notifyListeners();
    _saveDebounce?.cancel();
    if (immediate) {
      unawaited(flushNow());
    } else {
      _saveDebounce = Timer(autosaveDebounce, () => unawaited(flushNow()));
    }
  }

  @override
  Future<void> flushNow({
    bool forceSnapshot = false,
    bool snapshot = true,
  }) async {
    _saveDebounce?.cancel();
    final id = _pendingId;
    if (id == null) return;
    final title = _pendingTitle;
    final body = _pendingBody;
    _status = SaveStatus.saving;
    notifyListeners();
    try {
      final saved = entryRepo.saveContent(id, title: title, body: body);
      // 链接索引跟着正文走；索引坏了吞掉异常，正文已落库。
      _reindexEntryLinks(saved.id, saved.bodyMd);
      // 只有写成功才清 pending：失败时必须保留，下一次 flush（输入/切走/Ctrl+S/
      // 关窗）会自动重试，否则一次写库失败就等于静默丢稿。
      _pendingId = null;
      final index = _entries.indexWhere((e) => e.id == id);
      if (index >= 0) _entries[index] = saved;
      if (_selected?.id == id) _selected = saved;
      _status = SaveStatus.saved;
      _lastError = null;
      if (snapshot) {
        _snapshotEntrySafe(
          saved.id,
          reason: forceSnapshot ? 'exit' : 'auto',
          force: forceSnapshot,
        );
      }
    } catch (error) {
      _status = SaveStatus.error;
      _lastError = error.toString();
    }
    notifyListeners();
  }

  /// 是否存在尚未成功写库的内容（保存失败时 UI 可据此提示「点此重试」）。
  bool get hasUnsavedChanges => _pendingId != null;

  Future<void> togglePin(Entry entry) async {
    await flushNow(snapshot: false);
    entryRepo.setPinned(entry.id, !entry.pinned);
    await refresh();
    _snapshotEntrySafe(entry.id, reason: 'pin', force: true);
  }

  // ───────────────────────────── 历史版本 ─────────────────────────────

  DateTime _now() => revisionClock?.call() ?? DateTime.now();

  /// 某篇（或它的某条子笔记）的历史，新 → 旧，不带正文。
  List<EntryRevision> revisionsOf(String entryId, {String? noteFilename}) {
    return revisionRepo.list(
      entryId,
      kind: noteFilename == null
          ? EntryRevision.kindEntry
          : EntryRevision.kindNote,
      target: noteFilename ?? '',
    );
  }

  /// 取某一版的正文（列表不带正文，预览时按 id 取）。
  String? revisionBody(String revisionId) => revisionRepo.bodyOf(revisionId);

  /// 当前子笔记的正文；文件名对不上时返回 null。
  String? noteTextOf(String entryId, String filename) {
    for (final attachment in attachmentRepo.listByEntry(entryId)) {
      if (attachment.filename != filename) continue;
      return attachmentText(attachment);
    }
    return null;
  }

  /// 手动存一版（历史面板里的「为当前存一版」）。
  ///
  /// 返回 null 表示没变化（内容和上一版完全一样），调用方不必提示成功。
  Future<EntryRevision?> saveRevisionNow({
    String? noteFilename,
    String? noteTitle,
  }) async {
    final entry = _selected;
    if (entry == null) return null;
    if (noteFilename == null) {
      await flushNow(snapshot: false);
      final fresh = entryRepo.findById(entry.id);
      if (fresh == null) return null;
      final before = revisionRepo.countFor(fresh.id);
      final revision = _writeEntryRevision(
        fresh,
        reason: 'manual',
        force: true,
      );
      if (revision == null) return null;
      // 内容与上一版一样时不会真写库：只有条数变多才算存成功。
      return revisionRepo.countFor(fresh.id) > before ? revision : null;
    }
    final fresh = entryRepo.findById(entry.id) ?? entry;
    final text = noteTextOf(fresh.id, noteFilename);
    if (text == null) return null;
    final before = revisionRepo.countFor(
      fresh.id,
      kind: EntryRevision.kindNote,
      target: noteFilename,
    );
    final revision = _writeNoteRevision(
      fresh.id,
      filename: noteFilename,
      title: noteTitle ?? noteFilename,
      text: text,
      reason: 'manual',
      force: true,
    );
    if (revision == null) return null;
    return revisionRepo.countFor(
              fresh.id,
              kind: EntryRevision.kindNote,
              target: noteFilename,
            ) >
            before
        ? revision
        : null;
  }

  /// 恢复到某一版。
  ///
  /// 恢复前会先把「当前内容」存一版（reason = before-restore），所以恢复本身
  /// 也可以再被恢复回来；恢复后 [contentEpoch] 自增，编辑器据此整体重载。
  Future<void> restoreRevision(EntryRevision revision) async {
    final entry = entryRepo.findById(revision.entryId);
    if (entry == null) {
      throw StateError('这篇日记已经不在了（可能在回收站里被彻底删除）');
    }
    final issue = _contentEpoch;
    final body = revision.body ?? revisionRepo.bodyOf(revision.id) ?? '';

    if (revision.isNote) {
      Attachment? note;
      for (final attachment in attachmentRepo.listByEntry(entry.id)) {
        if (attachment.filename == revision.target) {
          note = attachment;
          break;
        }
      }
      if (note == null) {
        throw StateError('子笔记「${revision.target}」已经被删除了');
      }
      final current = attachmentText(note) ?? '';
      _writeNoteRevision(
        entry.id,
        filename: note.filename,
        title: note.filename,
        text: current,
        reason: 'before-restore',
        force: true,
      );
      await saveMarkdownNote(
        entry,
        filename: note.filename,
        text: body,
        existing: note,
      );
      _contentEpoch = issue + 1;
      notifyListeners();
      return;
    }

    await flushNow(snapshot: false);
    final fresh = entryRepo.findById(entry.id) ?? entry;
    _writeEntryRevision(fresh, reason: 'before-restore', force: true);

    final saved = entryRepo.saveContent(
      entry.id,
      title: revision.title,
      body: body,
    );
    tagRepo.setTags(entry.id, revision.tags);
    entryRepo.setPinned(entry.id, revision.pinned);
    _reindexEntryLinks(saved.id, saved.bodyMd);
    _pendingId = null;
    _pendingTitle = saved.title;
    _pendingBody = saved.bodyMd;
    _status = SaveStatus.saved;
    _lastError = null;
    _contentEpoch = issue + 1;
    await refresh();
    ragController.scheduleReindex(entry.id);
    notifyListeners();
  }

  EntryRevision? _writeEntryRevision(
    Entry entry, {
    required String reason,
    required bool force,
  }) {
    try {
      // 空白草稿不留版本：新建后什么都没写就切走，不该占一条历史。
      if (entry.isBlank) return null;
      final tags = tagRepo.tagsOf(entry.id);
      final latest = revisionRepo.latest(entry.id);
      if (latest != null) {
        final hash = RevisionRepository.hashOf(
          title: entry.title,
          body: entry.bodyMd,
          tags: tags,
          pinned: entry.pinned,
        );
        if (hash == latest.contentHash) return latest;
        if (!force && _now().difference(latest.createdAt) < revisionBucket) {
          return latest;
        }
      }
      final revision = revisionRepo.insert(
        entryId: entry.id,
        kind: EntryRevision.kindEntry,
        title: entry.title,
        body: entry.bodyMd,
        tags: tags,
        pinned: entry.pinned,
        reason: reason,
        at: _now(),
      );
      revisionRepo.prune(
        entry.id,
        now: _now(),
        keep: _revisionKeep,
        dailyDays: _revisionDailyDays,
      );
      return revision;
    } on Object {
      // 快照是附加能力：写历史失败绝不能把正文保存也带崩。
      return null;
    }
  }

  EntryRevision? _writeNoteRevision(
    String entryId, {
    required String filename,
    required String title,
    required String text,
    required String reason,
    required bool force,
  }) {
    try {
      final latest = revisionRepo.latest(
        entryId,
        kind: EntryRevision.kindNote,
        target: filename,
      );
      final hash = RevisionRepository.hashOf(
        title: title,
        body: text,
        tags: const <String>[],
        pinned: false,
      );
      if (latest != null) {
        if (hash == latest.contentHash) return latest;
        if (!force && _now().difference(latest.createdAt) < revisionBucket) {
          return latest;
        }
      }
      final revision = revisionRepo.insert(
        entryId: entryId,
        kind: EntryRevision.kindNote,
        target: filename,
        title: title,
        body: text,
        tags: const <String>[],
        pinned: false,
        reason: reason,
        at: _now(),
      );
      revisionRepo.prune(
        entryId,
        kind: EntryRevision.kindNote,
        target: filename,
        now: _now(),
        keep: _revisionKeep,
        dailyDays: _revisionDailyDays,
      );
      return revision;
    } on Object {
      return null;
    }
  }

  void _snapshotEntrySafe(
    String entryId, {
    required String reason,
    bool force = false,
  }) {
    final entry = entryRepo.findById(entryId);
    if (entry == null) return;
    _writeEntryRevision(entry, reason: reason, force: force);
  }

  void _snapshotNoteSafe(
    String entryId, {
    required String filename,
    required String text,
    required String reason,
    bool force = false,
  }) {
    _writeNoteRevision(
      entryId,
      filename: filename,
      title: filename,
      text: text,
      reason: reason,
      force: force,
    );
  }

  // ───────────────────────────── 删除 / 回收站 ─────────────────────────────

  Future<void> deleteEntry(Entry entry) async {
    await flushNow();
    entryRepo.softDelete(entry.id);
    if (_selected?.id == entry.id) _selected = null;
    await refresh();
  }

  Future<void> restoreEntry(Entry entry) async {
    entryRepo.restore(entry.id);
    await refresh();
  }

  Future<void> purgeEntry(Entry entry) async {
    attachmentRepo.deleteByEntry(entry.id);
    revisionRepo.deleteByEntry(entry.id);
    entryRepo.purge(entry.id);
    try {
      mdLinks.deleteEntry(entry.id);
    } on Object catch (_) {}
    if (_selected?.id == entry.id) _selected = null;
    await collectGarbage();
    await refresh();
  }

  Future<int> collectGarbage() async {
    final referenced = attachmentRepo.referencedHashes();
    return store.collectGarbage(referenced);
  }

  List<Entry> deletedEntries({bool byDeletedAt = true}) =>
      entryRepo.query(deleted: true, byDeletedAt: byDeletedAt);

  int attachmentCountOf(String entryId) => _attachmentCounts[entryId] ?? 0;

  List<Attachment> attachmentsOf(String entryId) =>
      attachmentRepo.listByEntry(entryId);

  String? localPathOf(Attachment attachment) =>
      store.pathFor(attachment.sha256, normalizeExtension(attachment.filename));

  Attachment? attachmentById(String? id) =>
      id == null ? null : attachmentRepo.findById(id);

  // ───────────────────────────── 附件 ─────────────────────────────

  /// 弹出系统文件选择框，把文件存入附件库并写库，返回插入用的 Markdown 链接。
  Future<AttachedFile?> pickAttachment(Entry entry) async {
    final file = await _filePicker();
    if (file == null) return null;
    return attachBytes(entry, file.bytes, file.name);
  }

  /// 调系统相机拍照并入库（§11.4 拍照直入今日）；取消返回 null。
  Future<AttachedFile?> capturePhoto(Entry entry) async {
    final captured = await _cameraCapture();
    if (captured == null) return null;
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final lower = captured.name.toLowerCase();
    final ext = <String>[
      '.jpg',
      '.jpeg',
      '.png',
      '.webp',
      '.heic',
    ].firstWhere(lower.endsWith, orElse: () => '.jpg');
    final filename =
        '照片-${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}$ext';
    return attachBytes(entry, captured.bytes, filename);
  }

  // ───────────────────────────── 分享接收 ─────────────────────────────

  /// 把其他 App 分享进来的文本/文件追加到今天的日记（§11.4 随手收集）。
  ///
  /// 文本按原样追加一段；文件走 [attachPath] 入库并追加 `assets/<sha>.<ext>`
  /// 引用（图片是 Markdown 图片链接）。返回追加的项数（文本算 1 项）。
  Future<int> importSharedContent(SharedContent content) async {
    final text = content.text?.trim();
    final paths = content.paths
        .where((path) => path.isNotEmpty && File(path).existsSync())
        .toList(growable: false);
    if ((text == null || text.isEmpty) && paths.isEmpty) return 0;
    final entry = await ensureDailyEntry();
    var body = _selected?.id == entry.id ? _pendingBody : entry.bodyMd;
    var added = 0;
    if (text != null && text.isNotEmpty) {
      final current = body.trimRight();
      body = current.isEmpty ? text : '$current\n\n$text';
      added++;
    }
    for (final path in paths) {
      try {
        final result = await attachPath(entry, path);
        final current = body.trimRight();
        body = current.isEmpty
            ? result.markdownLink
            : '$current\n\n${result.markdownLink}';
        added++;
      } on Object {
        // 单个文件超限/损坏不影响其余内容
      }
    }
    if (added == 0) return 0;
    draftChanged(body: body, immediate: true);
    await flushNow();
    return added;
  }

  Future<AttachedFile> attachBytes(
    Entry entry,
    Uint8List bytes,
    String filename,
  ) async {
    final blob = await store.storeBytes(bytes, filename);
    return _attachBlob(entry, blob, filename);
  }

  /// 从磁盘路径入库：分块算 sha256，库里已有这份字节时不再读文件内容。
  Future<AttachedFile> attachPath(Entry entry, String path) async {
    final blob = await store.storeFile(path);
    return _attachBlob(entry, blob, p.basename(path));
  }

  Future<AttachedFile> _attachBlob(
    Entry entry,
    StoredBlob blob,
    String filename,
  ) async {
    final attachment = attachmentRepo.insert(
      entryId: entry.id,
      sha256: blob.sha256,
      filename: filename,
      mime: mimeForFilename(filename),
      sizeBytes: blob.sizeBytes,
    );
    _attachmentCounts = attachmentRepo.countsByEntry();
    notifyListeners();
    return AttachedFile(
      attachment: attachment,
      blob: blob,
      isImage: isImageFileName(filename),
    );
  }

  /// 设置附件组（标签）：正文 `[[组:名]]` 按此分组引用。
  void setAttachmentTags(Attachment attachment, List<String> tags) {
    attachmentRepo.setTags(id: attachment.id, tags: tags);
    notifyListeners();
  }

  /// 把剪贴板里的图片（Windows 截图）落成附件；剪贴板没有图片时返回 null。
  Future<AttachedFile?> pasteClipboardImage(Entry entry) async {
    final bytes = await _clipboardImageReader();
    if (bytes == null || bytes.isEmpty) return null;
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final name =
        '截图-${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}.png';
    return attachBytes(entry, bytes, name);
  }

  /// 从资源管理器拖进窗口的文件（Windows）：挂到当前正在写的日记上；
  /// 没有打开的日记就先新建一篇。返回成功添加的个数。
  ///
  /// 与工具栏「插入附件」一致：除了落盘 + 写 attachments 表，还要把
  /// `assets/<sha>.<ext>` 引用插进正文，导出的 .md 才带着附件。
  Future<int> attachDroppedFiles(List<String> paths) async {
    final files = <String>[];
    for (final path in paths) {
      if (File(path).existsSync()) files.add(path);
    }
    if (files.isEmpty) return 0;

    final entry = _selected ?? await createEntry();
    var body = _selected?.id == entry.id ? _pendingBody : entry.bodyMd;
    var attached = 0;
    for (final path in files) {
      try {
        final result = await attachPath(entry, path);
        final current = body.trimRight();
        body = current.isEmpty
            ? result.markdownLink
            : '$current\n\n${result.markdownLink}';
        attached++;
      } on Object {
        // 单个文件失败（超限 / 被占用）不影响其余文件
      }
    }
    if (attached == 0) return 0;
    draftChanged(body: body, immediate: true);
    await flushNow();
    return attached;
  }

  /// 交给系统默认程序打开（附件预览、数据目录、URL）。
  ///
  /// Windows 走 runner 的 ShellExecuteW（不经过 cmd 解析），其它平台用 open/xdg-open。
  Future<void> openInSystem(String path) async {
    await SystemOpen.open(path);
  }

  // ───────────────────────────── 导入 / 导出 ─────────────────────────────

  Future<String?> pickDirectory({String title = '选择目录'}) async {
    return _directoryPicker(title);
  }

  /// 当前数据目录的来源描述（设置页展示用）。
  String get dataRootSourceLabel => switch (AppPaths.resolution?.source) {
    DataRootSource.envOverride => '由环境变量 MDIARY_HOME 指定',
    DataRootSource.userChosen => '自定义目录',
    DataRootSource.portableDefault => '便携模式（mdiary.exe 同目录）',
    DataRootSource.appDataFallback => '系统用户目录（exe 目录不可写）',
    DataRootSource.appSandbox => '应用沙盒目录（Android/iOS）',
    DataRootSource.tempFallback => '系统临时目录（重启后可能被清理）',
    null => '',
  };

  /// 移动端导出暂存目录：写进 app 沙盒下的隐藏目录，交给 SAF/系统分享后再清理。
  /// 不直接用 dataRootPath 根目录，避免暂存文件混进用户数据目录。
  Future<Directory> _createExportStagingDir(String label) =>
      _createStagingDir('.export_staging', label);

  /// 移动端导入暂存目录：原生 SAF 把选中的目录树拷进来，解析入库后清理。
  Future<Directory> _createImportStagingDir(String label) =>
      _createStagingDir('.import_staging', label);

  Future<Directory> _createStagingDir(String bucket, String label) async {
    final base = dataRootPath.trim().isEmpty
        ? Directory.systemTemp.path
        : dataRootPath;
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final dir = Directory(p.join(base, bucket, '${label}_$stamp'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<void> _cleanupStagingDir(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // 暂存清理失败不影响导出结果。
    }
  }

  Entry _requireFreshEntry(Entry entry) {
    final fresh = entryRepo.findById(entry.id);
    if (fresh == null || fresh.isDeleted) {
      throw StateError('这篇日记已被删除，无法导出');
    }
    return fresh;
  }

  /// 移动端：导出单篇（.md + assets/）到用户经 SAF 选中的目录；返回是否完成。
  Future<bool> exportCurrentToSaf(Entry entry) async {
    await flushNow();
    final fresh = _requireFreshEntry(entry);
    final staging = await _createExportStagingDir('entry');
    try {
      await markdownIo.exportEntry(fresh, staging.path);
      return await _safDirectoryExporter(staging.path, title: '选择导出位置');
    } finally {
      await _cleanupStagingDir(staging);
    }
  }

  /// 移动端：把单篇导出成 .md 后调起系统分享面板；返回是否已调起分享。
  Future<bool> shareCurrentEntry(Entry entry) async {
    await flushNow();
    final fresh = _requireFreshEntry(entry);
    final staging = await _createExportStagingDir('share');
    try {
      final mdPath = await markdownIo.exportEntry(fresh, staging.path);
      final subject = fresh.title.trim().isEmpty
          ? 'MDiary 导出'
          : fresh.title.trim();
      return await _systemFileSharer(
        mdPath,
        mimeType: 'text/markdown',
        subject: subject,
      );
    } finally {
      await _cleanupStagingDir(staging);
    }
  }

  /// 移动端：批量导出多篇到同一 SAF 目录；返回成功导出的篇数（取消为 0）。
  Future<int> exportEntriesToSaf(Iterable<Entry> entries) async {
    await flushNow();
    final staging = await _createExportStagingDir('batch');
    try {
      var count = 0;
      for (final entry in entries) {
        final fresh = entryRepo.findById(entry.id);
        if (fresh == null || fresh.isDeleted) continue;
        await markdownIo.exportEntry(fresh, staging.path);
        count++;
      }
      if (count == 0) return 0;
      final ok = await _safDirectoryExporter(staging.path, title: '选择导出位置');
      return ok ? count : 0;
    } finally {
      await _cleanupStagingDir(staging);
    }
  }

  Future<String?> exportCurrent(Entry entry) async {
    final dir = await pickDirectory(title: '选择导出目录');
    if (dir == null) return null;
    await flushNow();
    // 条目可能已被删除（回收站或别处）：不能拿内存里的旧对象导出「幽灵内容」。
    final fresh = _requireFreshEntry(entry);
    return markdownIo.exportEntry(fresh, dir);
  }

  /// 批量导出多篇到同一目录（列表多选导出用）；返回成功导出的篇数。
  Future<int> exportEntriesToDirectory(
    Iterable<Entry> entries,
    String directory,
  ) async {
    await flushNow();
    var count = 0;
    for (final entry in entries) {
      final fresh = entryRepo.findById(entry.id);
      if (fresh == null || fresh.isDeleted) continue;
      await markdownIo.exportEntry(fresh, directory);
      count++;
    }
    return count;
  }

  // ───────────────────────────── 应用锁（门锁） ─────────────────────────────

  static const String _kAppLockEnabled = 'app_lock_enabled';
  static const String _kAppLockSalt = 'app_lock_salt';
  static const String _kAppLockHash = 'app_lock_hash';

  /// 是否启用了应用锁（仅门锁；库文件仍是明文，SQLCipher 留 v1.1）。
  bool get appLockEnabled => metaRepo.getBool(_kAppLockEnabled);

  /// 是否已存过桌面密码（用于设置页文案/校验）。
  bool get appLockPasswordSet => (metaRepo.get(_kAppLockHash) ?? '').isNotEmpty;

  Future<bool> appLockBiometricAvailable() => _biometricAvailable();

  Future<bool> authenticateAppLockBiometric() => _biometricCheck();

  /// 移动端：启用生物识别/设备锁屏凭据门锁（启用前由界面先验证一次）。
  void enableBiometricAppLock() {
    metaRepo.set(_kAppLockEnabled, '1');
    notifyListeners();
  }

  /// 桌面端：设置密码并启用门锁（存加盐哈希，不存明文）。
  void enablePasswordAppLock(String password) {
    final salt = generateLockSalt();
    metaRepo.set(_kAppLockSalt, salt);
    metaRepo.set(_kAppLockHash, hashLockPassword(password, salt));
    metaRepo.set(_kAppLockEnabled, '1');
    notifyListeners();
  }

  bool verifyAppLockPassword(String password) {
    final salt = metaRepo.get(_kAppLockSalt) ?? '';
    final hash = metaRepo.get(_kAppLockHash) ?? '';
    if (salt.isEmpty || hash.isEmpty) return false;
    return verifyLockPassword(password, salt, hash);
  }

  void disableAppLock() {
    metaRepo.set(_kAppLockEnabled, '0');
    metaRepo.set(_kAppLockSalt, '');
    metaRepo.set(_kAppLockHash, '');
    notifyListeners();
  }

  Future<ExportResult?> exportLibrary() async {
    if (isMobilePlatform()) {
      // Android/iOS 的目录选择器返回 content:// 树 URI，file_picker 的 toFilePath
      // 不可用；先在沙盒暂存里生成 zip，再经原生 SAF 拷进用户选的目录。
      await flushNow();
      final staging = await _createExportStagingDir('library');
      try {
        final result = await markdownIo.exportZip(staging.path);
        final ok = await _safDirectoryExporter(staging.path, title: '选择整库导出位置');
        if (!ok) return null;
        return result;
      } finally {
        await _cleanupStagingDir(staging);
      }
    }
    final dir = await pickDirectory(title: '选择导出位置（生成 .zip 压缩包）');
    if (dir == null) return null;
    await flushNow();
    return markdownIo.exportZip(dir);
  }

  Future<ImportResult?> importLibrary() async {
    if (isMobilePlatform()) {
      // Android/iOS 的目录选择器返回 content:// 树 URI，无法直接当本地路径读；
      // 先经原生 SAF 通道把目录树拷进沙盒暂存目录，再走同一套 .md 解析入库。
      final staging = await _createImportStagingDir('library');
      try {
        final ok = await _safDirectoryImporter(
          staging.path,
          title: '选择包含 .md 的目录',
        );
        if (!ok) return null;
        final result = await markdownIo.importDirectory(
          staging.path,
          deviceId: deviceId,
        );
        await refresh();
        return result;
      } finally {
        await _cleanupStagingDir(staging);
      }
    }
    final dir = await pickDirectory(title: '选择包含 .md 的目录');
    if (dir == null) return null;
    final result = await markdownIo.importDirectory(dir, deviceId: deviceId);
    await refresh();
    return result;
  }

  // ───────────────────────────── 回收站 ─────────────────────────────

  /// 恢复回收站里的全部日记；返回恢复的条数。
  Future<int> restoreAllDeleted() async {
    final list = deletedEntries();
    for (final entry in list) {
      entryRepo.restore(entry.id);
    }
    await refresh();
    notifyListeners();
    return list.length;
  }

  /// 清空回收站：逐条彻底删除并回收孤儿附件；返回删除的条数。
  Future<int> purgeAllDeleted() async {
    final list = deletedEntries();
    if (list.isEmpty) return 0;
    for (final entry in list) {
      attachmentRepo.deleteByEntry(entry.id);
      entryRepo.purge(entry.id);
      if (entry.id == _selected?.id) _selected = null;
    }
    await collectGarbage();
    await refresh();
    notifyListeners();
    return list.length;
  }

  // ───────────────────────────── 设置 ─────────────────────────────

  void setThemeMode(ThemeMode mode) {
    appearance.setThemeMode(mode);
    metaRepo.set('theme_mode', switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    });
    notifyListeners();
  }

  Map<String, String> _readEmojiCustom() {
    final raw = metaRepo.get('emoji_custom');
    if (raw == null || raw.trim().isEmpty) return const <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return <String, String>{
          for (final entry in decoded.entries)
            if ('${entry.value}'.trim().isNotEmpty)
              '${entry.key}'.trim(): '${entry.value}'.trim(),
        };
      }
    } on Object {
      // 坏数据当没有
    }
    return const <String, String>{};
  }

  void _saveEmojiCustom() {
    metaRepo.set('emoji_custom', jsonEncode(_emojiCustom));
  }

  /// 新增/覆盖一个表情映射。
  void setEmoji(String code, String value) {
    final key = code.trim().replaceAll(':', '').trim();
    final emoji = value.trim();
    if (key.isEmpty || emoji.isEmpty) return;
    _emojiCustom = <String, String>{..._emojiCustom, key: emoji};
    _saveEmojiCustom();
    notifyListeners();
  }

  /// 删除自定义映射（内置短代码恢复原值）。
  void removeEmoji(String code) {
    final key = code.trim().replaceAll(':', '').trim();
    if (!_emojiCustom.containsKey(key)) return;
    final next = <String, String>{..._emojiCustom}..remove(key);
    _emojiCustom = next;
    _saveEmojiCustom();
    notifyListeners();
  }

  void setUiFont(String font) {
    appearance.setUiFont(font);
    metaRepo.set('ui_font', appearance.uiFont);
    notifyListeners();
  }

  void setEditorFont(String font) {
    appearance.setEditorFont(font);
    metaRepo.set('editor_font', appearance.editorFont);
    notifyListeners();
  }

  void setEditorFontSize(double size) {
    appearance.setEditorFontSize(size);
    metaRepo.set(
      'editor_font_size',
      appearance.editorFontSize.round().toString(),
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _saveDebounce?.cancel();
    ragController.dispose();
    models.dispose();
    libraries.dispose();
    appearance.dispose();
    super.dispose();
  }
}
