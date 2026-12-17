import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../agent/app_commands.dart';
import '../agent/tool_registry.dart';
import '../data/attachment_repository.dart';
import '../data/attachment_store.dart';
import '../data/entry_repository.dart';
import '../data/meta_repository.dart';
import '../data/tag_repository.dart';
import '../rag/agent_config.dart';
import '../rag/agent_loop.dart';
import '../rag/agent_run.dart';
import '../rag/answer.dart';
import '../rag/chat.dart';
import '../rag/daily_job.dart';
import '../rag/diary_segmenter.dart';
import '../rag/embedder.dart';
import '../rag/llama_client.dart';
import '../rag/memory_chat.dart';
import '../rag/model_registry.dart';
import '../rag/rag_chat_store.dart';
import '../rag/rag_service.dart';
import '../rag/report_job.dart';
import '../rag/semantic_indexer.dart';
import '../rag/skill_job.dart';
import '../rag/soul_job.dart';
import '../rag/study_planner.dart';
import 'model_settings.dart';

/// RAG / agent / 记忆 / 蒸馏：独立 ChangeNotifier（AppState 委托 + 转发 notify）。
///
/// 持有按库重绑的仓储引用与懒打开的索引服务；切换库时宿主调 [rebind]
/// （关旧索引、换仓储），模型设置来自全局的 [ModelSettingsController]。
class RagController extends ChangeNotifier implements AppCommandHost {
  RagController({
    required this.models,
    required this._libraryRoot,
    required this._entries,
    required this._attachments,
    required this._tags,
    required this._store,
    required this._metaRepo,
    this.ragEmbedder,
    this.skillDistillerOverride,
    this.memoryCompleterOverride,
    this.segmentCompleterOverride,
    this.planCompleterOverride,
    AgentConfigStore? agentConfigStore,
  }) : _agentConfigStore = agentConfigStore ?? AgentConfigStore() {
    _agentConfig = _agentConfigStore.load();
  }

  final ModelSettingsController models;

  /// 测试可注入的依赖（默认走内置引擎 / 云端）。
  final Embedder? ragEmbedder;
  final SkillDistiller? skillDistillerOverride;
  final Future<String> Function(String prompt)? memoryCompleterOverride;
  final Future<String> Function(String prompt)? segmentCompleterOverride;
  final Future<String> Function(String prompt)? planCompleterOverride;

  String _libraryRoot;
  EntryRepository _entries;
  AttachmentRepository _attachments;
  TagRepository _tags;
  AttachmentStore _store;
  MetaRepository _metaRepo;

  final AgentConfigStore _agentConfigStore;
  AgentConfig _agentConfig = const AgentConfig();

  /// 换库：关旧索引连接、换仓储引用；rag 下次访问按新库懒重建。
  void rebind({
    required String libraryRoot,
    required EntryRepository entries,
    required AttachmentRepository attachments,
    required TagRepository tags,
    required AttachmentStore store,
    required MetaRepository metaRepo,
  }) {
    invalidate();
    _libraryRoot = libraryRoot;
    _entries = entries;
    _attachments = attachments;
    _tags = tags;
    _store = store;
    _metaRepo = metaRepo;
  }

  RagService? _rag;
  Timer? _ragReindexTimer;

  /// 关闭索引连接并取消防抖（模型变化 / 切换库 / dispose 用）。
  void invalidate() {
    _ragReindexTimer?.cancel();
    _rag?.close();
    _rag = null;
  }

  /// 本地 RAG：索引 / 检索 / 日报 / 灵魂档案共用（首次访问时打开）。
  /// 向量角色（`ModelRole.embed`）配置了内置 profile 时优先用它，否则用默认向量模型。
  RagService get rag => _rag ??= RagService.open(
    libraryRoot: _libraryRoot,
    entries: _entries,
    attachments: _attachments,
    tags: _tags,
    store: _store,
    embedder:
        ragEmbedder ?? models.roleEmbedder ?? LlamaEmbedder(model: 'bge-m3'),
  );

  /// 保存子笔记后防抖重索引**该条目及其附件**，避免连续编辑反复整库扫描。
  void scheduleReindex(String entryId) {
    _ragReindexTimer?.cancel();
    _ragReindexTimer = Timer(const Duration(seconds: 5), () async {
      try {
        await rag.reindexEntry(entryId);
      } on Object {
        // 模型不可用或索引库未就绪：下次每日任务会补
      }
    });
  }

  // ───────────────────────────── agent 权限与日志 ─────────────────────────────

  AgentConfig get agentConfig => _agentConfig;

  String get agentRunsPath => AgentRunLog.pathFor(_libraryRoot);

  List<AgentRun> loadAgentRuns() => AgentRunLog(agentRunsPath).load();

  void setAgentConfig(AgentConfig next) {
    _agentConfig = next;
    _agentConfigStore.save(next);
    notifyListeners();
  }

  void clearAgentRuns() {
    AgentRunLog(agentRunsPath).clear();
    notifyListeners();
  }

  void _logAgent(
    String kind,
    int steps,
    bool ok,
    String message, {
    String traceId = '',
    String tools = '',
    String errorCode = '',
    String model = '',
    List<Map<String, Object?>> stepsDetail = const <Map<String, Object?>>[],
  }) {
    if (!_agentConfig.logEnabled) return;
    AgentRunLog(agentRunsPath).append(
      AgentRun(
        kind: kind,
        startedAt: DateTime.now(),
        steps: steps,
        ok: ok,
        message: message,
        traceId: traceId,
        tools: tools,
        errorCode: errorCode,
        model: model,
        stepsDetail: stepsDetail,
      ),
    );
  }

  /// 追加一条 agent 运行记录（面板的工具循环用）。
  void appendAgentRun(AgentRun run) {
    if (!_agentConfig.logEnabled) return;
    AgentRunLog(agentRunsPath).append(run);
  }

  // ───────────────────────────── 记忆对话 ─────────────────────────────

  String get memoryChatPath => MemoryChatStore.pathFor(_libraryRoot);

  List<MemoryMessage> loadMemoryChat() =>
      MemoryChatStore(memoryChatPath).load();

  /// 更早对话的滚动摘要（20 条窗口外的部分压缩成要点）。
  ///
  /// 按角色分文件：skill 角色与纯对话各存一份，否则切角色后旧摘要会把
  /// 上一套人设的口吻带进新对话（2.10.3）。
  String get memorySummaryPath => p.join(
    _libraryRoot,
    'agent',
    memoryUsesSkill ? 'chat_summary.md' : 'chat_summary-plain.md',
  );

  String _loadMemorySummary() {
    final file = File(memorySummaryPath);
    return file.existsSync() ? file.readAsStringSync() : '';
  }

  /// 每满 10 条把窗口外的旧对话压缩一次；失败静默（不影响主对话）。
  Future<void> _refreshMemorySummary() async {
    try {
      final messages = loadMemoryChat();
      if (messages.length <= 20) return;
      final older = messages.take(messages.length - 20).toList();
      final transcript = older
          .map((m) => '${m.fromUser ? '用户' : '助手'}：${m.text}')
          .join('\n');
      final summary = await models.completeForRole(
        ModelRole.generate,
        '把下面的对话压缩成不超过 300 字的要点（保留事实与偏好，不要编造）：\n$transcript',
      );
      final file = File(memorySummaryPath);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(summary.trim(), flush: true);
    } on Object {
      // 摘要失败不挡对话
    }
  }

  // ───────────────────────────── RAG 问答持久化 ─────────────────────────────

  String get ragChatPath => RagChatStore.pathFor(_libraryRoot);

  List<RagChatTurn> loadRagChat() => RagChatStore(ragChatPath).load();

  void appendRagChat(RagChatTurn turn) =>
      RagChatStore(ragChatPath).append(turn);

  void clearRagChat() => RagChatStore(ragChatPath).clear();

  static const String memoryModelPreset = '__model__';
  static const String memoryLatestSkill = '__latest__';

  /// 纯对话：不注入任何 skill，只带滚动摘要与最近对话。
  static const String memoryPlain = '__plain__';

  /// 记忆对话当前选择的 skill：`__plain__` / `__model__` / `__latest__` / skill 目录名。
  String get memorySkillSelection =>
      _metaRepo.get('memory_skill') ?? memoryLatestSkill;

  void setMemorySkill(String value) {
    _metaRepo.set('memory_skill', value);
    notifyListeners();
  }

  /// 当前是否走 skill 角色；`__plain__` / `__model__` 都算纯对话。
  bool get memoryUsesSkill {
    final selection = memorySkillSelection;
    return selection != memoryPlain && selection != memoryModelPreset;
  }

  String? get memorySkillName {
    final selection = memorySkillSelection;
    final skills = listSkills();
    if (selection == memoryPlain) return '纯对话（不用 skill）';
    if (selection == memoryModelPreset) return '模型默认预设';
    if (selection == memoryLatestSkill) {
      return skills.isEmpty ? '模型默认预设' : skills.first.name;
    }
    for (final skill in skills) {
      if (skill.name == selection) return skill.name;
    }
    return '未找到，已回退模型默认预设';
  }

  String _memorySkillMarkdown() {
    final selection = memorySkillSelection;
    final skills = listSkills();
    if (selection == memoryModelPreset || skills.isEmpty) return '';
    if (selection == memoryLatestSkill) return skills.first.markdown;
    for (final skill in skills) {
      if (skill.name == selection) return skill.markdown;
    }
    return '';
  }

  /// 只用蒸馏 skill 的记忆对话（不检索日记）；按库持久化。
  Future<MemoryMessage> askMemory(String question) async {
    await streamMemory(question).drain<void>();
    return MemoryChatStore(memoryChatPath).load().last;
  }

  /// 流式记忆对话：逐 chunk yield，结束后整条落库；失败不落半条回答。
  ///
  /// 纯对话（`__plain__`）不需要读 skill，所以不受「读取 skill」权限限制。
  Stream<String> streamMemory(
    String question, {
    List<MemoryMessage>? history,
  }) async* {
    final usesSkill = memoryUsesSkill;
    if (usesSkill && !_agentConfig.allowReadSkill) {
      throw StateError('Agent 权限关闭：读取 skill');
    }
    final skillMarkdown = usesSkill ? _memorySkillMarkdown() : '';
    // 面板传入当前会话历史时，不再读全库 chat.jsonl，避免多会话串上下文。
    final sessionHistory = history ?? loadMemoryChat();
    final prompt = buildMemoryPrompt(
      skill: skillMarkdown,
      history: sessionHistory,
      question: question,
      summary: history == null ? _loadMemorySummary() : '',
      plain: !usesSkill,
    );
    final store = MemoryChatStore(memoryChatPath);
    if (history == null) {
      store.append(
        MemoryMessage(
          fromUser: true,
          text: question,
          createdAt: DateTime.now(),
        ),
      );
    }
    final buffer = StringBuffer();
    final stream = memoryCompleterOverride != null
        ? Stream<String>.value(await memoryCompleterOverride!(prompt))
        : models.streamForRole(ModelRole.memory, prompt);
    await for (final chunk in stream) {
      buffer.write(chunk);
      yield chunk;
    }
    if (history == null) {
      store.append(
        MemoryMessage(
          fromUser: false,
          text: buffer.toString().trim(),
          createdAt: DateTime.now(),
        ),
      );
    }
    _logAgent(
      'memory',
      1,
      true,
      !usesSkill
          ? '纯对话（不用 skill）'
          : (skillMarkdown.isEmpty ? '普通对话（模型默认预设）' : question),
    );
    if (history == null && loadMemoryChat().length % 10 == 0) {
      unawaited(_refreshMemorySummary());
    }
    notifyListeners();
  }

  void clearMemoryChat() {
    MemoryChatStore(memoryChatPath).clear();
    notifyListeners();
  }

  /// 普通对话的工具循环：模型按 JSON 协议选工具，执行结果回灌，最后给回答。
  ///
  /// 与 `/问` 的区别：这里保留当前角色 skill，且可以调用软件命令与外部技能；
  /// 有副作用的工具由调用方（面板）弹确认，未确认就抛 E_TOOL_DENIED。
  Future<String> runToolTurn({
    required String question,
    required Future<String> Function(String tool, Map<String, Object?> args)
    dispatch,
    Set<String>? allowedTools,
    AgentCancelToken? cancel,
    void Function(TraceStep step)? onStep,
  }) async {
    final usesSkill = memoryUsesSkill;
    if (usesSkill && !_agentConfig.allowReadSkill) {
      throw StateError('Agent 权限关闭：读取 skill');
    }
    final skill = usesSkill ? _memorySkillMarkdown().trim() : '';
    final registry = ToolRegistry.standard();
    final tools = allowedTools ?? registry.allowedFor(_agentConfig);
    final watch = Stopwatch()..start();
    try {
      final answer = await runAgentLoop(
        complete: (prompt) => models.completeForRole(
          ModelRole.memory,
          skill.isEmpty ? prompt : '$skill\n\n$prompt',
          maxTokens: 4096,
        ),
        dispatch: dispatch,
        allowedTools: tools,
        question: question,
        maxSteps: _agentConfig.maxSteps,
        extraToolsProtocol: registry.protocolHint(tools),
        validate: registry.validate,
        cancel: cancel,
        budget: AgentBudget(
          maxSteps: _agentConfig.maxSteps,
          maxTokens: _agentConfig.maxTokens,
          maxMs: _agentConfig.maxMs,
        ),
        onStep: onStep,
      );
      _logAgent('memory-tools', 1, true, '工具对话 ${watch.elapsedMilliseconds}ms');
      notifyListeners();
      return answer;
    } on Object catch (error) {
      _logAgent('memory-tools', 1, false, '$error');
      rethrow;
    }
  }

  // ───────────────────────────── 学习计划 ─────────────────────────────

  /// 学习资料 → 按日期的学习计划（plan 角色模型）。
  Future<SegmentPlan> planStudy(
    String directory,
    StudyPlanParams params,
  ) async {
    final planner = StudyPlanner(
      complete:
          planCompleterOverride ??
          ((prompt) =>
              models.completeForRole(ModelRole.plan, prompt, maxTokens: 16000)),
    );
    try {
      final plan = await planner.plan(directory: directory, params: params);
      _logAgent('plan', 1, true, '排期 ${plan.days.length} 天');
      return plan;
    } on Object catch (error) {
      // 之前这里失败是静默的：卡片一句「云端返回了空内容」，日志里查不到原因。
      _logAgent('plan', 1, false, '$error');
      rethrow;
    }
  }

  /// 把未完成任务顺延到目标日期：优先并入那天的 `[!ai-plan]` 便签，
  /// 没有计划便签就新建一条；原条目的勾选由编辑器侧负责标记。
  Future<DateTime> rolloverPlanTasks({
    required List<String> tasks,
    required DateTime fromDate,
    DateTime? targetDate,
  }) async {
    final clean = <String>[
      for (final task in tasks)
        if (task.trim().isNotEmpty) task.trim(),
    ];
    if (clean.isEmpty) throw const SegmenterException('没有未完成任务');
    final target = targetDate ?? fromDate.add(const Duration(days: 1));
    final day = DateTime(target.year, target.month, target.day);
    final label = _mdDay(fromDate);
    final lines = <String>[
      '> [!ai-plan] 顺延 · 来自 $label',
      for (final task in clean) '> - [ ] $task',
    ];
    final existing = _entries.findLatestOn(day);
    if (existing == null) {
      _entries.create(
        deviceId: 'plan',
        date: day,
        title: '顺延计划 · ${_mdDay(day)}',
        body: lines.join('\n'),
      );
    } else {
      final bodyLines = existing.bodyMd.split('\n');
      var insertAt = -1;
      for (var i = bodyLines.length - 1; i >= 0; i--) {
        if (bodyLines[i].trimLeft().startsWith('> [!ai-plan]')) {
          var end = i + 1;
          while (end < bodyLines.length &&
              bodyLines[end].trimLeft().startsWith('>')) {
            end++;
          }
          insertAt = end;
          break;
        }
      }
      if (insertAt >= 0) {
        bodyLines.insertAll(insertAt, lines);
      } else {
        bodyLines
          ..add('')
          ..addAll(lines);
      }
      _entries.saveContent(existing.id, body: bodyLines.join('\n'));
    }
    notifyListeners();
    return day;
  }

  static String _mdDay(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  /// 把（勾选/编辑后的）计划天导入**当前库**：条目+标签+附件+notes。
  Future<int> importPlanDays(
    List<SegmentDay> days, {
    required String sourceDirectory,
    bool asPlanCallout = true,
    bool mergeSameDate = true,
  }) async {
    var imported = 0;
    for (final day in days) {
      final callout = asPlanCallout ? _planCallout(day) : day.body.trim();
      final existing = mergeSameDate ? _entries.findLatestOn(day.date) : null;
      final entry =
          existing ??
          _entries.create(
            deviceId: 'plan',
            date: day.date,
            title: day.title,
            body: callout,
          );
      if (existing != null) {
        _entries.saveContent(
          existing.id,
          body: '${existing.bodyMd.trimRight()}\n\n$callout',
        );
        _tags.addTags(existing.id, day.tags);
      } else {
        _tags.setTags(entry.id, day.tags);
      }
      var body = existing == null
          ? callout
          : '${existing.bodyMd.trimRight()}\n\n$callout';
      for (final name in day.attachments) {
        final source = _findInFolder(sourceDirectory, name);
        if (source == null) continue;
        final blob = await _store.storeFile(source.path);
        _attachments.insert(
          entryId: entry.id,
          sha256: blob.sha256,
          filename: name,
          mime: mimeForFilename(name),
          sizeBytes: blob.sizeBytes,
        );
        // 图片才嵌入；PDF/文档等用链接，避免渲染端按图片解码失败误报缺失。
        final ref = 'assets/${blob.sha256}${blob.ext}';
        body = isImageFileName(name)
            ? '${body.trimRight()}\n\n![$name]($ref)'
            : '${body.trimRight()}\n\n[$name]($ref)';
      }
      for (final note in day.notes) {
        final blob = await _store.storeBytes(
          Uint8List.fromList(utf8.encode(note.body)),
          note.filename,
        );
        _attachments.insert(
          entryId: entry.id,
          sha256: blob.sha256,
          filename: note.filename,
          mime: 'text/x-mdiary-note',
          sizeBytes: blob.sizeBytes,
        );
        body =
            '${body.trimRight()}\n- [${note.filename}](assets/${blob.sha256}.md)';
      }
      final base = existing == null ? callout : existing.bodyMd.trimRight();
      if (body != base) _entries.saveContent(entry.id, body: body);
      imported++;
    }
    notifyListeners();
    return imported;
  }

  /// 计划正文统一包成 AI 便签：同一天的笔记和计划一眼能分开。
  static String _planCallout(SegmentDay day) {
    final quoted = day.body
        .trim()
        .split('\n')
        .map((line) => line.trim().isEmpty ? '>' : '> $line')
        .join('\n');
    return '> [!ai-plan] ${day.title}\n$quoted';
  }

  static File? _findInFolder(String folder, String name) {
    final root = Directory(folder);
    if (!root.existsSync()) return null;
    for (final entity in root.listSync(recursive: true, followLinks: false)) {
      if (entity is File && p.basename(entity.path) == name) return entity;
    }
    return null;
  }

  // ───────────────────────────── 分词计划 ─────────────────────────────

  /// 读取文件夹并让分词模型给出切分计划（不落库）；解析失败会重试，最多 maxSteps 次。
  Future<SegmentPlan> planSegmentation(String directory) async {
    if (!_agentConfig.allowReadFolder) {
      throw const SegmenterException('Agent 权限关闭：读取文件夹');
    }
    final segmenter = DiarySegmenter(
      complete:
          segmentCompleterOverride ??
          ((prompt) => models.completeForRole(
            ModelRole.segment,
            prompt,
            maxTokens: 8000,
          )),
    );
    Object? lastError;
    for (var step = 1; step <= _agentConfig.maxSteps; step++) {
      try {
        final plan = await segmenter.planDirectory(directory);
        _logAgent('segment', step, true, '切出 ${plan.days.length} 天');
        return plan;
      } on Object catch (error) {
        lastError = error;
      }
    }
    _logAgent('segment', _agentConfig.maxSteps, false, '$lastError');
    throw SegmenterException('$lastError');
  }

  // ───────────────────────────── 蒸馏 skill ─────────────────────────────

  bool get skillEnabled => models.ragSettings.skillEnabled;

  /// 能否蒸馏：云端、或显式允许本地模型、或测试里注入了 distiller。
  bool get canDistill =>
      models.cloudConfig != null ||
      models.ragSettings.skillLocalEnabled ||
      skillDistillerOverride != null;

  void setSkillEnabled(bool enabled) {
    models.updateRagSettings(
      models.ragSettings.copyWith(skillEnabled: enabled),
    );
  }

  bool get skillLocalEnabled => models.ragSettings.skillLocalEnabled;

  void setSkillLocalEnabled(bool enabled) {
    models.updateRagSettings(
      models.ragSettings.copyWith(skillLocalEnabled: enabled),
    );
  }

  /// 生成一份新的 skill；旧目录不会覆盖。
  Future<DistilledSkill> distillSkill() async {
    if (!skillEnabled) {
      throw SkillUnavailable('先在「蒸馏」页打开开关');
    }
    final distiller = skillDistillerOverride ?? _requireDistiller();
    var soul = soulJob.read();
    if (soul == null || soul.trim().isEmpty) {
      await soulJob.generate(force: true);
      soul = soulJob.read();
    }
    return SkillJob(
      rag: rag.database,
      entries: _entries,
      tags: _tags,
      distiller: distiller,
    ).run(soulMarkdown: soul);
  }

  /// 生成预览，不落盘。
  Future<String> previewSkill() async {
    if (!skillEnabled) {
      throw SkillUnavailable('先在「蒸馏」页打开开关');
    }
    final distiller = skillDistillerOverride ?? _requireDistiller();
    var soul = soulJob.read();
    if (soul == null || soul.trim().isEmpty) {
      await soulJob.generate(force: true);
      soul = soulJob.read();
    }
    return SkillJob(
      rag: rag.database,
      entries: _entries,
      tags: _tags,
      distiller: distiller,
    ).preview(soulMarkdown: soul);
  }

  /// 预览确认后保存为新 skill。
  Future<DistilledSkill> saveSkill(String markdown) async {
    final distiller = skillDistillerOverride ?? _requireDistiller();
    return SkillJob(
      rag: rag.database,
      entries: _entries,
      tags: _tags,
      distiller: distiller,
    ).save(markdown);
  }

  SkillDistiller _requireDistiller() {
    final config = models.cloudConfig;
    if (config != null) return CloudSkillDistiller(config);
    if (models.ragSettings.skillLocalEnabled) {
      final profile = models.profileFor(ModelRole.generate);
      final local = (profile != null && !profile.isCloud) ? profile : null;
      final model = local?.model ?? 'qwen3-8b';
      return LocalSkillDistiller(
        modelId: 'llama:$model',
        complete: (prompt) => LlamaAnswerer(model: model).complete(prompt),
      );
    }
    throw SkillUnavailable('蒸馏默认用云端大模型：开启云端并填 API Key，或打开「允许本地模型蒸馏」');
  }

  List<SkillEntry> listSkills() =>
      SkillJob.listIn(SkillJob.directoryFor(rag.database));

  // ───────────────────────────── 问答 / 索引 / 日报 / 档案 ─────────────────────────────

  /// 对话模式：模型先改写检索词 → 混合检索 → 带引用回答。
  Future<ChatReply> chatAsk(
    String question, {
    List<AnswerTurn> history = const <AnswerTurn>[],
  }) => RagChat(
    search: (query, k) => ragSearch(query, k: k),
    answerer: models.ragAnswerer,
  ).ask(question: question, history: history);

  /// 用当前命中的来源生成回答（流式，可带最近的对话上下文）。
  Stream<String> streamAnswer(
    String question,
    List<RagHit> hits, {
    List<AnswerTurn> history = const <AnswerTurn>[],
  }) {
    final sources = <AnswerSource>[
      for (final hit in hits)
        AnswerSource(
          label: hit.label,
          date: hit.date,
          text: hit.text,
          kind: hit.kind,
        ),
    ];
    return models.ragAnswerer.streamAnswer(
      question: question,
      sources: sources,
      history: history,
    );
  }

  DailyReportJob get reportJob => DailyReportJob(
    rag: rag.database,
    entries: _entries,
    attachments: _attachments,
    summarizer: models.ragSummarizer,
  );

  SoulJob get soulJob => SoulJob(
    rag: rag.database,
    entries: _entries,
    tags: _tags,
    attachments: _attachments,
    summarizer: models.ragSummarizer,
  );

  Future<List<RagHit>> ragSearch(String query, {int k = 8}) =>
      rag.search(query, k: k);

  Future<IndexReport> reindexRag({
    bool force = false,
    void Function(IndexProgress progress)? onProgress,
  }) => rag.reindex(force: force, onProgress: onProgress);

  RagStats get ragStats => rag.stats();

  List<DateTime> ragReportDates() => reportJob.reportDates();

  String? ragReportMarkdown(DateTime date) => reportJob.markdownOf(date);

  Future<DailyReportRun> backfillReports({
    bool force = false,
    void Function(int done, int total, DateTime day)? onProgress,
    bool Function()? shouldCancel,
  }) => reportJob.backfill(
    force: force,
    onProgress: onProgress,
    shouldCancel: shouldCancel,
  );

  Future<DailyReportResult> generateReport(
    DateTime date, {
    bool force = false,
  }) => reportJob.generate(date, force: force);

  String? soulMarkdown() => soulJob.read();

  Future<SoulReport> regenerateSoul({bool force = true}) =>
      soulJob.generate(force: force);

  /// 跑一次每日语义整理（摘要 + 标签建议）。agent / headless 共用。
  Future<DailyRunReport> runDaily({bool force = false}) {
    final job = DailySemanticJob(
      rag: rag.database,
      entries: _entries,
      tags: _tags,
      summarizer: models.ragSummarizer,
    );
    return job.runIfDue(force: force);
  }

  // ───────────────── AppCommandHost：软件命令（CLI / MCP / 应用内同源） ─────────────────

  @override
  Future<List<Map<String, Object?>>> commandSearch(
    String query, {
    int k = 8,
  }) async {
    final hits = await ragSearch(query, k: k);
    return <Map<String, Object?>>[for (final hit in hits) hit.toJson()];
  }

  @override
  Future<Map<String, Object?>> commandReindex({bool force = false}) async {
    final started = DateTime.now();
    try {
      final report = await reindexRag(force: force);
      final elapsed = DateTime.now().difference(started).inMilliseconds;
      _logAgent('reindex', 1, true, '$report');
      return <String, Object?>{
        'ok': true,
        'summary': '$report',
        'elapsed_ms': elapsed,
      };
    } on Object catch (error) {
      _logAgent('reindex', 1, false, '$error', errorCode: 'E_COMMAND');
      rethrow;
    }
  }

  @override
  Future<Map<String, Object?>> commandDaily({bool force = false}) async {
    final report = await runDaily(force: force);
    _logAgent('daily', 1, true, '$report');
    return <String, Object?>{
      'ok': true,
      'summary': '$report',
      'summarized': report.summarized,
      'skipped': report.skipped,
      'failed': report.failed,
    };
  }

  @override
  Future<Map<String, Object?>> commandReport({
    DateTime? date,
    bool force = false,
  }) async {
    final target = date ?? DateTime.now().subtract(const Duration(days: 1));
    final result = await generateReport(target, force: force);
    final day =
        '${target.year}-${target.month.toString().padLeft(2, '0')}-'
        '${target.day.toString().padLeft(2, '0')}';
    final summary = result.skipped ? '$day 日报已存在' : '$day 日报已生成';
    _logAgent('report', 1, result.error == null, summary);
    return <String, Object?>{
      'ok': result.error == null,
      'summary': summary,
      'date': day,
      'model': result.model,
      if (result.error != null) 'error': result.error,
    };
  }

  @override
  Future<Map<String, Object?>> commandSoul({bool force = false}) async {
    final report = await regenerateSoul(force: force);
    final summary = report.generated
        ? 'soul.md 已更新（${report.bytes} 字节）'
        : '这次没有更新：${report.skippedReason ?? '条件不满足'}';
    _logAgent('soul', 1, report.generated, summary);
    return <String, Object?>{
      'ok': report.generated,
      'summary': summary,
      'path': report.path,
      'bytes': report.bytes,
    };
  }

  @override
  Future<Map<String, Object?>> commandSkillPreview() async {
    final markdown = await previewSkill();
    return <String, Object?>{
      'ok': true,
      'summary': '蒸馏预览 ${markdown.length} 字（未落盘）',
      'preview': markdown,
    };
  }

  @override
  Future<Map<String, Object?>> commandStatus() async {
    final stats = ragStats;
    final health = models.modelHealth();
    final runs = loadAgentRuns();
    final recent = runs.length > 5 ? runs.sublist(runs.length - 5) : runs;
    return <String, Object?>{
      'ok': true,
      'summary':
          '库 ${p.basename(_libraryRoot)}｜切片 ${stats.chunks}｜'
          '向量 ${stats.model.isEmpty ? '未建' : stats.model}｜'
          '角色健康 ${health.length} 条',
      'library': _libraryRoot,
      'chunks': stats.chunks,
      'entries': stats.entries,
      'attachments': stats.attachments,
      'embed_model': stats.model,
      'embed_dim': stats.dimension,
      'health': <Map<String, Object?>>[
        for (final item in health)
          <String, Object?>{
            'role': item.role,
            'profile': item.profile,
            'label': item.label,
          },
      ],
      'runs': <Map<String, Object?>>[for (final run in recent) run.toJson()],
    };
  }

  @override
  void dispose() {
    invalidate();
    super.dispose();
  }
}
