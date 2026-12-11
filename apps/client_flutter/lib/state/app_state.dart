import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_paths.dart';
import '../core/clipboard_image.dart';
import '../core/ids.dart';
import '../core/system_open.dart';
import '../core/emoji.dart';
import '../agent/app_commands.dart';
import '../rag/answer.dart';
import '../rag/agent_config.dart';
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
import '../data/attachment_repository.dart';
import '../data/attachment_store.dart';
import '../data/database.dart';
import '../data/entry_repository.dart';
import '../data/markdown_io.dart';
import '../data/meta_repository.dart';
import '../data/models.dart';
import '../data/note_links.dart';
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
    ClipboardImageReader? clipboardImageReader,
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
  EntryRepository entryRepo;
  @override
  AttachmentRepository attachmentRepo;
  MetaRepository metaRepo;
  TagRepository tagRepo;
  @override
  AttachmentStore store;
  MarkdownIo markdownIo;

  /// 库级 wiki 链接索引（`note_link` 表），反链/断链/跨日记 `[[ ]]` 都走它。
  late MdLinkStore mdLinks;

  /// 外观独立 notifier：MaterialApp 只监听它，高频 notify 不重建整树。
  late final AppearanceSettings appearance;

  /// 模型 / RAG 设置 / 云端 / 生成器。
  late final ModelSettingsController models;

  /// 索引 / 问答 / 日报 / 档案 / 蒸馏 / 记忆 / agent。
  late final RagController ragController;

  /// 库切换 / 导入 / 合并 / 备份 / 压缩 / 缓存。
  late final LibraryController libraries;

  /// 测试可注入的 RAG 依赖（默认走本地 Ollama）。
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
  Future<String> completeForRole(ModelRole role, String prompt) =>
      models.completeForRole(role, prompt);
  void updateRagSettings(RagSettings next) => models.updateRagSettings(next);
  ModelProfile? get cloudProfile => models.cloudProfile;
  CloudConfig? get cloudConfig => models.cloudConfig;
  bool get cloudEnabled => models.cloudEnabled;
  void setCloudApiKey(String plain) => models.setCloudApiKey(plain);
  Future<String?> testCloud() => models.testCloud();
  Future<List<String>> installedModels() => models.installedModels();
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
  List<String> get skillNames =>
      <String>[for (final skill in ragController.listSkills()) skill.name];
  Future<MemoryMessage> askMemory(String question) =>
      ragController.askMemory(question);
  Stream<String> streamMemory(String question) =>
      ragController.streamMemory(question);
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
  Future<DailyReportRun> backfillReports({bool force = false}) =>
      ragController.backfillReports(force: force);
  Future<DailyReportResult> generateReport(DateTime date, {bool force = false}) =>
      ragController.generateReport(date, force: force);
  String? soulMarkdown() => ragController.soulMarkdown();
  Future<SoulReport> regenerateSoul({bool force = true}) =>
      ragController.regenerateSoul(force: force);
  Future<SegmentPlan> planSegmentation(String directory) =>
      ragController.planSegmentation(directory);
  Future<SegmentPlan> planStudy(String directory, StudyPlanParams params) =>
      ragController.planStudy(directory, params);
  Future<int> importPlanDays(
    List<SegmentDay> days, {
    required String sourceDirectory,
  }) => ragController.importPlanDays(days, sourceDirectory: sourceDirectory);

  // ───────────────────────────── 委托：库管理 ─────────────────────────────

  String get libraryPath => libraries.libraryPath;
  List<String> get recentLibraries => libraries.recentLibraries;
  String get databaseFilePath => libraries.databaseFilePath;
  String get backupDirectory => libraries.backupDirectory;
  Future<String> backupDatabase() => libraries.backupDatabase();
  Future<String?> autoBackupIfDue() => libraries.autoBackupIfDue();
  List<File> listBackups() => libraries.listBackups();
  Future<(int, int)> compactDatabase() => libraries.compactDatabase();
  Future<int> attachmentCacheBytes() => libraries.attachmentCacheBytes();
  Future<int> clearAttachmentCache() => libraries.clearAttachmentCache();
  Future<void> switchLibrary(String dirPath) => libraries.switchLibrary(dirPath);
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
    _dirtyDraft = false;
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
      mdLinks.reindexNote(
        entryId: entryId,
        noteRef: noteSha,
        body: body,
      );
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
    if (bytes == null) return null;
    return utf8.decode(bytes, allowMalformed: true);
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
      body = '${entry.bodyMd.trimRight()}\n- [$filename](assets/${blob.sha256}.md)\n';
    }
    entryRepo.saveContent(entry.id, body: body);
    // 子笔记正文与主笔记（新增/改名后的链接行）都进链接索引。
    _reindexNoteLinks(entry.id, blob.sha256, text);
    _reindexEntryLinks(entry.id, body);
    // 编辑会生成新 blob，旧 blob 不再被引用：顺手清理。
    attachmentRepo.deleteUnreferencedBlobs();
    await refresh();
    ragController.scheduleReindex(entry.id);
    return attachment;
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

    final stagingRoot = Directory(p.join(root, 'tmp', 'segment-${DateTime.now().millisecondsSinceEpoch}'))
      ..createSync(recursive: true);
    final staging = Directory(p.join(stagingRoot.path, 'content'))..createSync();
    final notesDir = Directory(p.join(stagingRoot.path, 'notes'))..createSync();
    try {
      final source = Directory(sourceDirectory);
      for (final day in plan.days) {
        final date = day.date;
        final stamp =
            '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
        final folder = Directory(p.join(staging.path, stamp))..createSync(recursive: true);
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
          File(p.join(notesDir.path, '$stamp-${note.filename}')).writeAsStringSync(
            note.body,
            flush: true,
          );
        }
        for (final name in day.attachments) {
          final file = _findFile(source, name);
          if (file == null) continue;
          file.copySync(p.join(folder.path, name));
          buffer
            ..writeln()
            ..writeln('![$name]($name)');
        }
        File(p.join(folder.path, '当期.md')).writeAsStringSync(
          buffer.toString(),
          flush: true,
        );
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

  static Future<String?> _defaultDirectoryPicker(String title) =>
      FilePicker.getDirectoryPath();

  static const Duration autosaveDebounce = Duration(milliseconds: 800);

  String deviceId = '';

  final List<Entry> _entries = <Entry>[];
  Entry? _selected;
  SaveStatus _status = SaveStatus.idle;
  String? _lastError;
  String _query = '';
  String? _tagFilter;
  List<String> _recentQueries = const <String>[];
  bool _loading = true;
  bool _dirtyDraft = false;
  int _trashCount = 0;
  Map<String, int> _attachmentCounts = const <String, int>{};
  Map<String, List<String>> _tagsByEntry = const <String, List<String>>{};
  Map<String, String> _emojiCustom = const <String, String>{};

  DateTime _selectedDate = DateTime.now();
  DateTime _calendarMonth = DateTime(
    DateTime.now().year,
    DateTime.now().month,
  );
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
    tagRepo.setTags(entry.id, names);
    await refresh();
    notifyListeners();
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
    _loading = false;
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
      ..addAll(entryRepo.query(keyword: _query, tag: _tagFilter));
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
    await flushNow();
    _cleanupBlankDraft();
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

  void _cleanupBlankDraft() {
    if (!_dirtyDraft) return;
    final current = _selected;
    _dirtyDraft = false;
    if (current == null) return;
    final fresh = entryRepo.findById(current.id);
    if (fresh != null && fresh.isBlank) {
      entryRepo.purge(fresh.id);
      _entries.removeWhere((e) => e.id == fresh.id);
    }
  }

  // ───────────────────────────── 新建 / 编辑 ─────────────────────────────

  Future<Entry> createEntry({DateTime? date}) async {
    await flushNow();
    _cleanupBlankDraft();
    final entry = entryRepo.create(deviceId: deviceId, date: date);
    _entries.insert(0, entry);
    _selected = entry;
    _pendingId = null;
    _pendingTitle = entry.title;
    _pendingBody = entry.bodyMd;
    _dirtyDraft = true;
    _status = SaveStatus.saved;
    notifyListeners();
    return entry;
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
    _pendingId = current.id;
    _status = SaveStatus.dirty;
    _lastError = null;
    notifyListeners();
    _saveDebounce?.cancel();
    if (immediate) {
      unawaited(flushNow());
    } else {
      _saveDebounce = Timer(autosaveDebounce, () => unawaited(flushNow()));
    }
  }

  @override
  Future<void> flushNow() async {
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
    } catch (error) {
      _status = SaveStatus.error;
      _lastError = error.toString();
    }
    notifyListeners();
  }

  /// 是否存在尚未成功写库的内容（保存失败时 UI 可据此提示「点此重试」）。
  bool get hasUnsavedChanges => _pendingId != null;

  Future<void> togglePin(Entry entry) async {
    await flushNow();
    entryRepo.setPinned(entry.id, !entry.pinned);
    await refresh();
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
    DataRootSource.tempFallback => '系统临时目录（重启后可能被清理）',
    null => '',
  };

  Future<String?> exportCurrent(Entry entry) async {
    final dir = await pickDirectory(title: '选择导出目录');
    if (dir == null) return null;
    await flushNow();
    // 条目可能已被删除（回收站或别处）：不能拿内存里的旧对象导出「幽灵内容」。
    final fresh = entryRepo.findById(entry.id);
    if (fresh == null || fresh.isDeleted) {
      throw StateError('这篇日记已被删除，无法导出');
    }
    return markdownIo.exportEntry(fresh, dir);
  }

  Future<ExportResult?> exportLibrary() async {
    final dir = await pickDirectory(title: '选择整库导出目录');
    if (dir == null) return null;
    await flushNow();
    return markdownIo.exportAll(dir);
  }

  Future<ImportResult?> importLibrary() async {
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
    metaRepo.set('editor_font_size', appearance.editorFontSize.round().toString());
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
