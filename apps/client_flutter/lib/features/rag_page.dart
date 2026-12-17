import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../rag/answer.dart';
import '../rag/rag_chat_store.dart';
import '../rag/rag_service.dart';
import '../state/app_scope.dart';
import '../state/app_state.dart';
import '../ui/chat_markdown.dart';
import '../ui/md_fix/md_view_plus.dart';
import '../ui/widgets.dart';

/// RAG 独立界面（2.0.7）：问答 / 日报 / 档案。
///
/// 问答目前只做检索（向量 + 关键词）并展示命中片段，点日记命中会返回主界面打开它；
/// 生成式回答在 2.0.2 接入。
class RagPage extends StatefulWidget {
  const RagPage({super.key});

  @override
  State<RagPage> createState() => _RagPageState();
}

class _RagPageState extends State<RagPage> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final TextEditingController _query = TextEditingController();
  final FocusNode _inputFocus = FocusNode();

  List<_ChatMessage> _messages = <_ChatMessage>[];
  List<AnswerTurn> _turns = const <AnswerTurn>[];
  bool _chatBusy = false;

  /// 「继续追问」沿用的上一轮来源：非空时下一次提问不再重新检索。
  List<RagHit> _pinnedSources = const <RagHit>[];
  StreamSubscription<String>? _answerSubscription;

  int _chunkCount = 0;
  String _indexedAt = '';
  int? _indexDone;
  int? _indexTotal;
  bool _reindexing = false;

  List<DateTime> _reportDates = const <DateTime>[];
  DateTime? _selectedReport;
  String? _reportMarkdown;
  bool _reportsLoading = true;
  bool _reportBusy = false;
  String _reportQuery = '';
  int? _reportYear;
  int? _reportMonth;
  int _backfillDone = 0;
  int _backfillTotal = 0;
  bool _backfillCancel = false;

  List<DateTime> get _visibleReports {
    final query = _reportQuery.trim();
    return <DateTime>[
      for (final date in _reportDates)
        if ((_reportYear == null || date.year == _reportYear) &&
            (_reportMonth == null || date.month == _reportMonth) &&
            (query.isEmpty || _date(date).contains(query)))
          date,
    ];
  }

  List<int> get _reportYears {
    final years = <int>{for (final date in _reportDates) date.year}.toList()
      ..sort((a, b) => b.compareTo(a));
    return years;
  }

  String? _soul;
  bool _soulBusy = false;

  @override
  void initState() {
    super.initState();
    // AppScope 要等第一帧之后才能安全读取。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _loadChat();
      _loadReports();
      _loadSoul();
      _loadStats();
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('RAG 问答'),
        centerTitle: false,
        actions: <Widget>[
          PopupMenuButton<String>(
            tooltip: '更多',
            onSelected: (value) {
              if (value == 'reindex') _reindex(state);
              if (value == 'folder') state.openInSystem(state.libraryPath);
            },
            itemBuilder: (context) => const <PopupMenuEntry<String>>[
              PopupMenuItem<String>(value: 'reindex', child: Text('重建索引')),
              PopupMenuItem<String>(value: 'folder', child: Text('打开库目录')),
            ],
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: const <Widget>[
            Tab(text: '问答'),
            Tab(text: '日报'),
            Tab(text: '档案'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabs,
        children: <Widget>[
          _buildAskTab(context, state),
          _buildReportsTab(context, state),
          _buildSoulTab(context, state),
        ],
      ),
    );
  }

  // ───────────────────────────── 问答 ─────────────────────────────

  /// 顶栏显示**实际回答模型**（统一运行时选出的 answerer），不再读旧云端设置。
  String _answererLabel(AppState state) {
    final id = state.ragAnswerer.modelId;
    if (id.startsWith('cloud:')) return '云端 ${id.substring(6)}';
    if (id.startsWith('llama:')) return '内置 ${id.substring(6)}';
    return id;
  }

  Widget _buildAskTab(BuildContext context, AppState state) {
    final theme = Theme.of(context);
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  _chunkCount == 0
                      ? '还没有索引：点右上角「重建索引」，或等后台每日整理'
                      : '索引：$_chunkCount 个切片 · 向量 ${state.ragStats.model.isEmpty ? '未知' : state.ragStats.model}'
                            '${_indexedAt.isEmpty ? '' : ' · 更新于 ${_indexedAt.replaceFirst('T', ' ').split('.').first}'}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              Text(
                _answererLabel(state),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
              if (_messages.isNotEmpty)
                TextButton(onPressed: _newChat, child: const Text('新对话')),
              if (_chatBusy)
                TextButton(onPressed: _stopAnswering, child: const Text('停止')),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 2),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              '带引用的日记问答；Agent 助手负责执行任务，两边历史互不相通。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        if (_indexTotal != null && _reindexing)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: LinearProgressIndicator(
              value: _indexTotal == 0 ? null : _indexDone! / _indexTotal!,
              minHeight: 3,
            ),
          ),
        Expanded(
          child: _messages.isEmpty
              ? const EmptyState(
                  icon: Icons.auto_awesome_outlined,
                  title: '和日记对话',
                  description: '直接提问：系统会先检索日记与附件，再让模型带 [日期-标题] 引用回答；可以继续追问。',
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  itemCount: _messages.length,
                  itemBuilder: (context, index) =>
                      _bubble(context, state, _messages[index]),
                ),
        ),
        if (_pinnedSources.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 0),
            child: Row(
              children: <Widget>[
                const Icon(Icons.push_pin_outlined, size: 14),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '继续追问会沿用上一轮的 ${_pinnedSources.length} 条来源，不再重新检索',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      setState(() => _pinnedSources = const <RagHit>[]),
                  child: const Text('取消'),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: TextField(
                  key: const Key('rag-chat-input'),
                  controller: _query,
                  focusNode: _inputFocus,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(state),
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '问点什么，比如「去年在杭州吃了什么」',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                key: const Key('rag-send'),
                onPressed: _chatBusy ? null : () => _send(state),
                icon: const Icon(Icons.send, size: 18),
                label: const Text('发送'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 找到某条回答对应的提问，用作「存为日记」的默认标题。
  String _questionBefore(_ChatMessage message) {
    final index = _messages.indexOf(message);
    for (var i = index - 1; i >= 0; i--) {
      if (_messages[i].isUser) return _messages[i].text;
    }
    return '问答笔记';
  }

  Widget _bubble(BuildContext context, AppState state, _ChatMessage message) {
    final theme = Theme.of(context);
    final isUser = message.isUser;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 720),
        margin: EdgeInsets.fromLTRB(isUser ? 80 : 4, 6, isUser ? 4 : 80, 6),
        padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
        decoration: BoxDecoration(
          color: isUser
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (!isUser) ...<Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    Icons.auto_awesome,
                    size: 14,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 5),
                  Text('回答', style: theme.textTheme.labelSmall),
                  if (message.queries.length > 1) ...<Widget>[
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '检索词：${message.queries.join(' / ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
            ],
            _answerText(context, state, message),
            if (!message.streaming) _citationNote(context, message),
            if (message.stopped)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '已停止生成',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (message.sources.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: <Widget>[
                  for (final hit in message.sources.take(6))
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        hit.isAttachment
                            ? Icons.attach_file
                            : Icons.menu_book_outlined,
                        size: 14,
                      ),
                      label: Text(
                        '${_date(hit.date)} ${hit.label}',
                        style: theme.textTheme.labelSmall,
                      ),
                      onPressed: () => _openHit(state, hit),
                    ),
                ],
              ),
            ],
            if (!isUser &&
                !message.streaming &&
                !message.failed &&
                message.text.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Wrap(
                spacing: 4,
                children: <Widget>[
                  TextButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: message.text),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(
                          context,
                        ).showSnackBar(const SnackBar(content: Text('已复制回答')));
                      }
                    },
                    icon: const Icon(Icons.copy, size: 15),
                    label: const Text('复制'),
                  ),
                  if (message.sources.isNotEmpty)
                    TextButton.icon(
                      onPressed: () => _pinFollowUp(message),
                      icon: const Icon(Icons.forum_outlined, size: 15),
                      label: const Text('继续追问'),
                    ),
                  TextButton.icon(
                    onPressed: () => _insertToEditor(state, message),
                    icon: const Icon(Icons.edit_note, size: 15),
                    label: const Text('引用到编辑器'),
                  ),
                  TextButton.icon(
                    onPressed: () =>
                        _saveAsEntry(state, message, _questionBefore(message)),
                    icon: const Icon(Icons.bookmark_add_outlined, size: 15),
                    label: const Text('存为日记'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 引用校验：回答里的 `[...]` 能否对上本轮来源；对不上就提醒，不静默。
  Widget _citationNote(BuildContext context, _ChatMessage message) {
    if (message.sources.isEmpty || message.text.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    var known = 0;
    var unknown = 0;
    for (final match in RegExp(
      r'\[([^\]\n]{2,80})\]',
    ).allMatches(message.text)) {
      final raw = match.group(1)!;
      if (_hitForCitation(message.sources, raw) != null) {
        known++;
        continue;
      }
      if (RegExp(r'\d{4}[-/.年]\d{1,2}').hasMatch(raw)) unknown++;
    }
    if (known > 0 && unknown == 0) return const SizedBox.shrink();
    final text = known == 0
        ? '这条回答没有标注可核对的来源，建议点开下方来源或重新生成。'
        : '有 $unknown 处引用没对上本轮来源，可能被模型改写；可点下方来源核对。';
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.info_outline, size: 14, color: theme.colorScheme.tertiary),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.tertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _answerText(
    BuildContext context,
    AppState state,
    _ChatMessage message,
  ) {
    final theme = Theme.of(context);
    final fallback = message.text.isEmpty
        ? (message.failed ? '处理失败' : '正在检索…')
        : message.text;
    // AI 回答本身就是 md：标题、列表、代码块都按 md 渲染。
    // 溯源标签 `[日期-标题]` 先登记成可点链接，点它仍然打开命中片段。
    final labels = <String>{
      for (final hit in message.sources) ...<String>[
        hit.label,
        '${_date(hit.date)}-${hit.label}',
      ],
    };
    return ChatMarkdown(
      fallback,
      baseStyle: theme.textTheme.bodyMedium?.copyWith(
        color: message.failed ? theme.colorScheme.error : null,
      ),
      citeLabels: labels,
      onCiteTap: (label) {
        final hit = _hitForCitation(message.sources, label);
        if (hit != null) _openHit(state, hit);
      },
    );
  }

  /// 引用解析容错：`[2026-1-5-标题]`、`[2026/01/05 标题]`、只写标题都能命中。
  RagHit? _hitForCitation(List<RagHit> sources, String raw) {
    final text = raw.trim();
    for (final hit in sources) {
      if (text == '${_date(hit.date)}-${hit.label}' || text == hit.label) {
        return hit;
      }
    }
    final match = RegExp(
      r'^(\d{4})\s*[-/.年]\s*(\d{1,2})\s*[-/.月]\s*(\d{1,2})\s*日?\s*[-—:：]?\s*(.*)$',
    ).firstMatch(text);
    if (match != null) {
      final year = int.tryParse(match.group(1)!);
      final month = int.tryParse(match.group(2)!);
      final day = int.tryParse(match.group(3)!);
      final label = match.group(4)!.trim();
      for (final hit in sources) {
        if (hit.date.year != year ||
            hit.date.month != month ||
            hit.date.day != day) {
          continue;
        }
        if (label.isEmpty ||
            hit.label.contains(label) ||
            label.contains(hit.label)) {
          return hit;
        }
      }
    }
    for (final hit in sources) {
      if (text.contains(hit.label) || hit.label.contains(text)) return hit;
    }
    return null;
  }

  RagHit _hitFromSnapshot(RagSourceSnapshot snapshot, int index) => RagHit(
    chunkId: 'saved-$index-${snapshot.label}',
    kind: snapshot.kind,
    label: snapshot.label,
    text: snapshot.text,
    snippet: snapshot.snippet,
    date: snapshot.date,
    score: 0,
    entryId: snapshot.entryId,
    attachmentId: snapshot.attachmentId,
  );

  /// 重开页面恢复问答上下文；来源用快照恢复，chip 与引用仍可点。
  void _loadChat() {
    final stored = AppScope.of(context).loadRagChat();
    if (stored.isEmpty) return;
    setState(() {
      _turns = stored
          .map((t) => AnswerTurn(question: t.question, answer: t.answer))
          .toList();
      for (final turn in stored) {
        _messages.add(_ChatMessage.user(turn.question));
        final message = _ChatMessage.assistant();
        message
          ..text = turn.answer
          ..streaming = false
          ..sources = <RagHit>[
            for (var i = 0; i < turn.sourceItems.length; i++)
              _hitFromSnapshot(turn.sourceItems[i], i),
          ];
        _messages.add(message);
      }
    });
  }

  void _pinFollowUp(_ChatMessage message) {
    if (message.sources.isEmpty) return;
    setState(() => _pinnedSources = message.sources);
    _inputFocus.requestFocus();
  }

  Future<void> _insertToEditor(AppState state, _ChatMessage message) async {
    final entry = await state.insertIntoEditor('${message.text}\n');
    if (!mounted) return;
    Navigator.of(context).pop(entry);
  }

  Future<void> _saveAsEntry(
    AppState state,
    _ChatMessage message,
    String question,
  ) async {
    final title = TextEditingController(
      text: question.length > 18
          ? '问：${question.substring(0, 18)}…'
          : '问：$question',
    );
    var date = DateTime.now();
    final picked = await showDialog<({String title, DateTime date})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('存为日记'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                TextField(
                  controller: title,
                  decoration: const InputDecoration(
                    labelText: '标题',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final value = await showDatePicker(
                        context: dialogContext,
                        initialDate: date,
                        firstDate: DateTime(1990),
                        lastDate: DateTime(2100),
                      );
                      if (value != null) setDialogState(() => date = value);
                    },
                    icon: const Icon(Icons.event, size: 16),
                    label: Text(
                      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
                      '${date.day.toString().padLeft(2, '0')}',
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '正文会带上这次回答的来源列表。',
                    style: Theme.of(dialogContext).textTheme.labelSmall,
                  ),
                ),
              ],
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext)
                      .pop((title: title.text.trim(), date: date)),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    title.dispose();
    if (picked == null || picked.title.isEmpty || !mounted) return;
    final sources = message.sources.isEmpty
        ? ''
        : '\n> 来源：${message.sources.map((hit) => hit.label).join('；')}';
    final quoted = message.text
        .trim()
        .split('\n')
        .map((line) => line.trim().isEmpty ? '>' : '> $line')
        .join('\n');
    final entry = await state.createEntryWithContent(
      title: picked.title,
      body: '> [!ai-summary] ${picked.title}\n$quoted$sources\n',
      date: picked.date,
    );
    if (!mounted) return;
    Navigator.of(context).pop(entry);
  }

  @override
  void dispose() {
    _answerSubscription?.cancel();
    _query.dispose();
    _inputFocus.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _send(AppState state) async {
    final question = _query.text.trim();
    if (question.isEmpty || _chatBusy) return;
    _query.clear();
    final pinned = _pinnedSources;
    final history = _turns.length <= 6
        ? _turns
        : _turns.sublist(_turns.length - 6);
    setState(() {
      _chatBusy = true;
      _pinnedSources = const <RagHit>[];
      _messages.add(_ChatMessage.user(question));
      _messages.add(_ChatMessage.assistant());
    });
    if (pinned.isNotEmpty) {
      setState(() => _messages.last.sources = pinned);
      _listenAnswer(
        state,
        question: question,
        answer: state.streamAnswer(question, pinned, history: history),
      );
      return;
    }
    try {
      final reply = await state.chatAsk(question, history: history);
      if (!mounted) return;
      setState(() {
        final last = _messages.last;
        last.sources = reply.sources;
        last.queries = reply.queries;
      });
      _listenAnswer(state, question: question, answer: reply.answer);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        final last = _messages.last;
        last
          ..failed = true
          ..streaming = false
          ..text = '没答出来：$error';
        _chatBusy = false;
      });
    }
  }

  void _listenAnswer(
    AppState state, {
    required String question,
    required Stream<String> answer,
  }) {
    _answerSubscription = answer.listen(
      (chunk) {
        if (!mounted) return;
        setState(() => _messages.last.text += chunk);
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          final last = _messages.last;
          last
            ..failed = true
            ..streaming = false
            ..text = '没答出来：$error';
          _chatBusy = false;
        });
      },
      onDone: () {
        if (!mounted) return;
        setState(() {
          final last = _messages.last;
          last.streaming = false;
          _chatBusy = false;
          if (!last.failed && !last.stopped && last.text.trim().isNotEmpty) {
            _turns = <AnswerTurn>[
              ..._turns,
              AnswerTurn(question: question, answer: last.text),
            ];
            state.appendRagChat(
              RagChatTurn(
                question: question,
                answer: last.text,
                at: DateTime.now(),
                sources: last.sources.map((h) => h.label).toList(),
                sourceItems: <RagSourceSnapshot>[
                  for (final hit in last.sources)
                    RagSourceSnapshot(
                      label: hit.label,
                      date: hit.date,
                      entryId: hit.entryId,
                      attachmentId: hit.attachmentId,
                      kind: hit.kind,
                      text: hit.text,
                      snippet: hit.snippet,
                    ),
                ],
                queries: last.queries,
              ),
            );
          }
        });
      },
      cancelOnError: true,
    );
  }

  void _stopAnswering() {
    _answerSubscription?.cancel();
    _answerSubscription = null;
    if (!mounted) return;
    setState(() {
      if (_messages.isNotEmpty) {
        final last = _messages.last;
        last
          ..streaming = false
          ..stopped = true;
        if (last.text.trim().isEmpty) last.text = '（已停止）';
      }
      _chatBusy = false;
    });
  }

  Future<void> _newChat() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('开始新对话？'),
        content: const Text('当前问答会从本地历史里清掉，不能恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('清空并新建'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _answerSubscription?.cancel();
    _answerSubscription = null;
    AppScope.of(context).clearRagChat();
    setState(() {
      _messages = <_ChatMessage>[];
      _turns = const <AnswerTurn>[];
      _chatBusy = false;
    });
  }

  Future<void> _loadStats() async {
    try {
      final stats = AppScope.of(context).ragStats;
      if (!mounted) return;
      setState(() {
        _chunkCount = stats.chunks;
        _indexedAt = stats.indexedAt;
      });
    } on Object {
      // 索引库还没建好：忽略
    }
  }

  /// 点来源先看命中的原文片段，再决定打开日记/附件。
  Future<void> _openHit(AppState state, RagHit hit) async {
    final snippet = (hit.text.isNotEmpty ? hit.text : hit.snippet).trim();
    final open = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(hit.label, style: theme.textTheme.labelLarge),
                    ),
                    Text(
                      _date(hit.date),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      snippet.isEmpty ? '（这条没有正文）' : snippet,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: <Widget>[
                    TextButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: snippet));
                      },
                      icon: const Icon(Icons.copy, size: 16),
                      label: const Text('复制片段'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () => Navigator.of(sheetContext).pop(true),
                      child: Text(hit.isAttachment ? '打开附件' : '打开原文'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
    if (open == true) await _openEntry(state, hit);
  }

  Future<void> _openEntry(AppState state, RagHit hit) async {
    if (hit.isAttachment) {
      final attachment = state.attachmentById(hit.attachmentId);
      final path = attachment == null ? null : state.localPathOf(attachment);
      if (path != null) {
        await state.openInSystem(path);
        return;
      }
    }
    final entryId = hit.entryId;
    if (entryId == null) return;
    final entry = state.entryRepo.findById(entryId);
    if (entry == null || !mounted) return;
    Navigator.of(context).pop(entry);
  }

  // ───────────────────────────── 日报 ─────────────────────────────

  Widget _buildReportsTab(BuildContext context, AppState state) {
    final theme = Theme.of(context);
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  _reportsLoading
                      ? '正在读取日报…'
                      : '共 ${_reportDates.length} 篇日报 · 当前显示 ${_visibleReports.length} 篇'
                            '（没有记录的日期也会有一篇）',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _reportBusy ? null : () => _backfill(state),
                icon: const Icon(Icons.playlist_add_check, size: 18),
                label: const Text('补全缺失'),
              ),
              TextButton.icon(
                onPressed: _reportBusy ? null : () => _generateToday(state),
                icon: const Icon(Icons.today, size: 18),
                label: const Text('重新生成今天'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 180,
                height: 34,
                child: TextField(
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 16),
                    hintText: '搜日期，如 2026-12',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) => setState(() => _reportQuery = value),
                ),
              ),
              const SizedBox(width: 8),
              DropdownButton<int?>(
                value: _reportYear,
                hint: const Text('全部年份'),
                items: <DropdownMenuItem<int?>>[
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('全部年份'),
                  ),
                  for (final year in _reportYears)
                    DropdownMenuItem<int?>(value: year, child: Text('$year 年')),
                ],
                onChanged: (value) => setState(() => _reportYear = value),
              ),
              const SizedBox(width: 8),
              DropdownButton<int?>(
                value: _reportMonth,
                hint: const Text('全部月份'),
                items: <DropdownMenuItem<int?>>[
                  const DropdownMenuItem<int?>(
                    value: null,
                    child: Text('全部月份'),
                  ),
                  for (var month = 1; month <= 12; month++)
                    DropdownMenuItem<int?>(
                      value: month,
                      child: Text('$month 月'),
                    ),
                ],
                onChanged: (value) => setState(() => _reportMonth = value),
              ),
            ],
          ),
        ),
        if (_reportBusy && _backfillTotal > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: LinearProgressIndicator(
                    value: _backfillTotal == 0
                        ? null
                        : _backfillDone / _backfillTotal,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$_backfillDone/$_backfillTotal',
                  style: theme.textTheme.labelSmall,
                ),
                TextButton(
                  onPressed: () => setState(() => _backfillCancel = true),
                  child: const Text('取消'),
                ),
              ],
            ),
          ),
        const Divider(height: 1),
        Expanded(
          child: _visibleReports.isEmpty
              ? EmptyState(
                  icon: Icons.event_note_outlined,
                  title: _reportsLoading
                      ? '读取中…'
                      : (_reportDates.isEmpty ? '还没有日报' : '当前筛选没有日报'),
                  description: _reportDates.isEmpty
                      ? '点「补全缺失」按日记生成到昨天；今天可以单独生成'
                      : '换个月份，或清空搜索词',
                )
              : Row(
                  children: <Widget>[
                    SizedBox(
                      width: 220,
                      child: ListView.builder(
                        itemCount: _visibleReports.length,
                        itemBuilder: (context, index) {
                          final date = _visibleReports[index];
                          final selected =
                              _selectedReport != null &&
                              _sameDay(_selectedReport!, date);
                          return ListTile(
                            dense: true,
                            selected: selected,
                            title: Text(_date(date)),
                            trailing: date == _today()
                                ? const Icon(Icons.edit_note, size: 16)
                                : null,
                            onTap: () => _selectReport(state, date),
                          );
                        },
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: _reportMarkdown == null
                          ? const EmptyState(
                              icon: Icons.description_outlined,
                              title: '选一篇日报',
                              description: '左边选日期，右边看内容',
                            )
                          : MarkdownViewPlus(
                              data: _reportMarkdown!,
                              resolveLocalPath: (_) => null,
                              padding: const EdgeInsets.fromLTRB(
                                24,
                                16,
                                24,
                                48,
                              ),
                            ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Future<void> _loadReports() async {
    final state = AppScope.of(context);
    setState(() => _reportsLoading = true);
    try {
      final dates = state.ragReportDates();
      if (!mounted) return;
      setState(() {
        _reportDates = dates;
        _reportsLoading = false;
        if (dates.isNotEmpty) {
          final latest = dates.first;
          if (_reportYear == null || !_reportYears.contains(_reportYear)) {
            _reportYear = latest.year;
            _reportMonth = latest.month;
          } else if (_reportMonth != null &&
              !dates.any(
                (date) =>
                    date.year == _reportYear && date.month == _reportMonth,
              )) {
            _reportMonth = latest.month;
          }
        }
      });
      if (dates.isNotEmpty) {
        final visible = _visibleReports;
        await _selectReport(
          state,
          visible.isEmpty ? dates.first : visible.first,
        );
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _reportsLoading = false);
      _snack(context, '读取日报失败：$error');
    }
  }

  Future<void> _selectReport(AppState state, DateTime date) async {
    final markdown = state.ragReportMarkdown(date);
    if (!mounted) return;
    setState(() {
      _selectedReport = date;
      _reportMarkdown = markdown;
    });
  }

  Future<void> _backfill(AppState state) async {
    setState(() {
      _reportBusy = true;
      _backfillDone = 0;
      _backfillTotal = 0;
      _backfillCancel = false;
    });
    try {
      final run = await state.backfillReports(
        onProgress: (done, total, day) {
          if (!mounted) return;
          setState(() {
            _backfillDone = done;
            _backfillTotal = total;
          });
        },
        shouldCancel: () => _backfillCancel,
      );
      if (!mounted) return;
      _snack(context, run.toString());
      await _loadReports();
    } on Object catch (error) {
      if (mounted) _snack(context, '补全失败：$error');
    } finally {
      if (mounted) setState(() => _reportBusy = false);
    }
  }

  Future<void> _generateToday(AppState state) async {
    setState(() => _reportBusy = true);
    try {
      final today = DateTime.now();
      final result = await state.generateReport(today, force: true);
      if (!mounted) return;
      _snack(context, result.skipped ? '今天已经有日报了' : '已生成 ${_date(today)} 的日报');
      await _loadReports();
      await _selectReport(state, today);
    } on Object catch (error) {
      if (mounted) _snack(context, '生成失败：$error');
    } finally {
      if (mounted) setState(() => _reportBusy = false);
    }
  }

  // ───────────────────────────── 档案 ─────────────────────────────

  Widget _buildSoulTab(BuildContext context, AppState state) {
    final theme = Theme.of(context);
    if (_soul == null) {
      return EmptyState(
        icon: Icons.psychology_outlined,
        title: '还没有灵魂档案',
        description: '点「重新生成」让模型把整个库概括成一份 ≤ 8 KB 的档案',
        action: FilledButton.icon(
          onPressed: _soulBusy ? null : () => _regenerateSoul(state),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('重新生成'),
        ),
      );
    }
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  'rag/soul.md · ${_soul!.length} 字符 · 可以贴给任何大模型当上下文',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _soulBusy ? null : () => _regenerateSoul(state),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('重新生成'),
              ),
              TextButton.icon(
                onPressed: () => _copySoul(),
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('复制全文'),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: MarkdownViewPlus(
            data: _soul!,
            resolveLocalPath: (_) => null,
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 48),
          ),
        ),
      ],
    );
  }

  Future<void> _loadSoul() async {
    final soul = AppScope.of(context).soulMarkdown();
    if (!mounted) return;
    setState(() => _soul = soul);
  }

  Future<void> _regenerateSoul(AppState state) async {
    setState(() => _soulBusy = true);
    try {
      final report = await state.regenerateSoul();
      if (!mounted) return;
      _snack(context, report.toString());
      await _loadSoul();
    } on Object catch (error) {
      if (mounted) _snack(context, '生成档案失败：$error');
    } finally {
      if (mounted) setState(() => _soulBusy = false);
    }
  }

  Future<void> _copySoul() async {
    final text = _soul;
    if (text == null) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) _snack(context, '已复制 soul.md');
  }

  // ───────────────────────────── 工具 ─────────────────────────────

  Future<void> _reindex(AppState state) async {
    if (_reindexing) return;
    setState(() {
      _reindexing = true;
      _indexDone = 0;
      _indexTotal = null;
    });
    try {
      final report = await state.reindexRag(
        onProgress: (progress) {
          if (!mounted) return;
          setState(() {
            _indexDone = progress.done;
            _indexTotal = progress.total;
          });
        },
      );
      if (!mounted) return;
      _snack(context, report.toString());
      await _loadStats();
    } on Object catch (error) {
      if (mounted) _snack(context, '重建索引失败：$error');
    } finally {
      if (mounted) {
        setState(() {
          _reindexing = false;
          _indexDone = null;
          _indexTotal = null;
        });
      }
    }
  }

  void _snack(BuildContext context, String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
      );
  }

  static String _date(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static DateTime _today() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }
}

/// 一条对话消息（用户 / 助手）。
class _ChatMessage {
  _ChatMessage.user(this.text)
    : isUser = true,
      sources = const <RagHit>[],
      queries = const <String>[],
      streaming = false,
      failed = false,
      stopped = false;

  _ChatMessage.assistant()
    : isUser = false,
      text = '',
      sources = const <RagHit>[],
      queries = const <String>[],
      streaming = true,
      failed = false,
      stopped = false;

  final bool isUser;
  String text;
  List<RagHit> sources;
  List<String> queries;
  bool streaming;
  bool failed;
  bool stopped;
}
