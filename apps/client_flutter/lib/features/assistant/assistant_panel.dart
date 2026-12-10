import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/tool_registry.dart';
import '../../data/models.dart';
import '../../rag/agent_config.dart';
import '../../rag/agent_loop.dart';
import '../../rag/agent_run.dart';
import '../../rag/model_registry.dart';
import '../../rag/web_tools.dart';
import '../../state/app_scope.dart';
import '../../state/app_state.dart';
import 'assistant_cards.dart';
import 'assistant_store.dart';

/// Agent 助手面板：作为**右侧独立一栏**（可折叠），左栏列表与编辑区常驻。
/// 单对话流 + 工具卡片；Esc/收起按钮折叠这一栏。
class AssistantPanel extends StatefulWidget {
  const AssistantPanel({super.key, this.onClose});

  /// 折叠右侧助手栏。
  final VoidCallback? onClose;

  @override
  State<AssistantPanel> createState() => _AssistantPanelState();
}

class _AssistantPanelState extends State<AssistantPanel> {
  AssistantStore? _store;
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _escFocus = FocusNode(debugLabel: 'assistant-esc');
  List<AssistantSession> _sessions = <AssistantSession>[];
  String _sessionId = '';
  List<AssistantMessage> _messages = <AssistantMessage>[];
  bool _busy = false;
  AppState? _state;
  AgentCancelToken? _cancel;

  AppState get state => _state!;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_state != null) return;
    _state = AppScope.of(context);
    _store = AssistantStore(state.libraryPath);
    _store!.migrateLegacyChat();
    _sessions = _store!.loadSessions();
    if (_sessions.isEmpty) {
      _sessions = <AssistantSession>[_store!.createSession(title: '助手')];
    }
    _sessionId = _sessions.first.id;
    _messages = _store!.loadMessages(_sessionId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _escFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    // 关面板就取消工具循环：之前任务会在后台继续跑。
    _cancel?.cancel();
    _input.dispose();
    _scroll.dispose();
    _escFocus.dispose();
    super.dispose();
  }

  void _persist() {
    _store!.replaceAll(_sessionId, _messages);
    _sessions = _store!.loadSessions();
  }

  void _add(AssistantMessage message) {
    setState(() => _messages = <AssistantMessage>[..._messages, message]);
    _persist();
    _jumpToBottom();
  }

  void _updateCard(int index, Map<String, Object?> payload) {
    setState(() {
      _messages[index].card = payload;
    });
    _persist();
  }

  void _jumpToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  /// 卡片里的「下一步」：追加一张新卡片到对话流。
  void _appendCard(Map<String, Object?> card) {
    _add(AssistantMessage(role: 'card', card: card));
  }

  /// `/资料 <主题> [到 <目录>]`：找资料 → 预览 → 确认写入 → 可接着排计划。
  Future<void> _startResearch(String raw) async {
    var topic = raw.trim();
    String? folder;
    final match = RegExp(r'^(.*?)\s*(?:到|→)\s*(.+)$').firstMatch(topic);
    if (match != null) {
      topic = match.group(1)!.trim();
      folder = match.group(2)!.trim().replaceAll('"', '');
    }
    if (topic.isEmpty) {
      _add(
        AssistantMessage(
          role: 'assistant',
          text: '用法：/资料 <主题> [到 <目录>]，例如 /资料 傅里叶变换 到 D:\\学习',
        ),
      );
      return;
    }
    if (folder == null || folder.isEmpty) {
      folder = await state.pickDirectory(title: '资料存到哪个目录');
      if (folder == null || folder.isEmpty || !mounted) return;
    }
    if (!await _ensureExportRoot(folder) || !mounted) return;
    _add(AssistantMessage(role: 'user', text: '/资料 $topic'));
    _appendCard(<String, Object?>{
      'type': 'research',
      'topic': topic,
      'folder': folder,
      'status': 'running',
      'k': 5,
    });
  }

  /// 目录写入授权：已授权过就直接放行，否则问一次并记住。
  Future<bool> _ensureExportRoot(String folder) async {
    final config = state.agentConfig;
    if (config.canExportTo(folder)) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('允许助手写入这个目录？'),
        content: Text('$folder\n\n授权后助手才能把资料写进去；可随时在「设置」里移除。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('允许并记住'),
          ),
        ],
      ),
    );
    if (ok != true) return false;
    state.setAgentConfig(
      state.agentConfig.copyWith(allowFsExport: true).withExportRoot(folder),
    );
    return true;
  }

  void _switchSession(String id) {
    setState(() {
      _sessionId = id;
      _messages = _store!.loadMessages(id);
    });
  }

  void _newSession() {
    final session = _store!.createSession();
    setState(() {
      _sessions = _store!.loadSessions();
      _sessionId = session.id;
      _messages = <AssistantMessage>[];
    });
  }

  /// 普通文本 → 记忆人设流式回答（skill/预设/滚动摘要沿用 state.streamMemory）。
  Future<void> _sendPlain(String text) async {
    _add(AssistantMessage(role: 'user', text: text));
    final reply = AssistantMessage(role: 'assistant');
    _add(reply);
    setState(() => _busy = true);
    try {
      await for (final chunk in state.streamMemory(text)) {
        if (!mounted) return;
        setState(() => reply.text += chunk);
        _persist();
        _jumpToBottom();
      }
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => reply.text = '回答失败：$error');
      _persist();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 搜问：应用内工具循环（与 MCP agent_ask 共用 runAgentLoop）→ answer 卡片。
  Future<void> _sendRag(String question) async {
    _add(AssistantMessage(role: 'user', text: '/问 $question'));
    setState(() => _busy = true);
    final sources = <Map<String, Object?>>[];
    final registry = ToolRegistry.standard();
    final config = state.agentConfig;
    final cancel = AgentCancelToken();
    _cancel = cancel;
    final trace = AgentTrace();
    final budget = AgentBudget(
      maxSteps: config.maxSteps,
      maxTokens: config.maxTokens,
      maxMs: config.maxMs,
    );
    // 工具集与提示词签名都从注册表出：新加工具只改注册表，这里不用再手抄一遍。
    final allowed = registry.allowedFor(config);
    final extraProtocol = registry.protocolHint(allowed);
    try {
      final answer = await runAgentLoop(
        complete: (prompt) => state.completeForRole(ModelRole.chat, prompt),
        dispatch: (tool, args) async {
          if (tool.startsWith('app_')) {
            final result = await state.runAppCommand(tool, args);
            return jsonEncode(result.toJson());
          }
          switch (tool) {
            case 'search_diary':
              final hits = await state.ragSearch(
                '${args['query'] ?? question}',
                k: (args['k'] is num) ? (args['k']! as num).toInt() : 5,
              );
              for (final hit in hits) {
                sources.add(<String, Object?>{
                  'label': hit.label,
                  'entryId': hit.entryId,
                });
              }
              return jsonEncode(<Object?>[
                for (final hit in hits) hit.toJson(),
              ]);
            case 'get_entry':
              final id = args['id'];
              final date = args['date'];
              Entry? entry;
              if (id is String && id.trim().isNotEmpty) {
                entry = state.entryRepo.findById(id.trim());
              } else if (date is String) {
                entry = state.entryRepo.findLatestOn(
                  DateTime.tryParse(date) ?? DateTime.now(),
                );
              }
              if (entry == null || entry.isDeleted) {
                return jsonEncode(<String, Object?>{'error': '条目不存在'});
              }
              return jsonEncode(<String, Object?>{
                'id': entry.id,
                'title': entry.title,
                'date': entry.entryDate.toIso8601String(),
                'body': entry.bodyMd,
              });
            case 'get_soul':
              return state.soulMarkdown() ?? '（soul 未生成）';
            case 'web_search':
              final query = '${args['query'] ?? question}'.trim();
              final hits = await searchWeb(
                query,
                k: (args['k'] is num) ? (args['k']! as num).toInt() : 5,
              );
              return jsonEncode(<String, Object?>{
                'results': <Object?>[for (final hit in hits) hit.toJson()],
              });
            case 'web_fetch':
              final url = '${args['url'] ?? ''}'.trim();
              if (url.isEmpty) {
                return jsonEncode(<String, Object?>{'error': '缺少 url'});
              }
              if (!url.startsWith('http://') && !url.startsWith('https://')) {
                return jsonEncode(<String, Object?>{
                  'error': '只支持 http/https 地址',
                });
              }
              final maxChars = (args['max_chars'] is num)
                  ? (args['max_chars']! as num).toInt().clamp(500, 20000)
                  : 6000;
              try {
                final text = await fetchWebText(url, maxChars: maxChars);
                return jsonEncode(<String, Object?>{
                  'url': url,
                  'chars': text.length,
                  'text': text,
                });
              } on WebUnavailable catch (error) {
                return jsonEncode(<String, Object?>{'error': error.message});
              }
            default:
              return jsonEncode(<String, Object?>{'error': '未知工具'});
          }
        },
        allowedTools: allowed,
        question: question,
        maxSteps: config.maxSteps,
        extraToolsProtocol: extraProtocol,
        validate: registry.validate,
        cancel: cancel,
        budget: budget,
        onStep: trace.add,
      );
      state.appendAgentRun(
        AgentRun(
          kind: 'ask',
          startedAt: trace.startedAt,
          steps: trace.steps.length,
          ok: true,
          message: '回答 ${answer.length} 字',
          traceId: trace.traceId,
          tools: trace.toolsUsed,
          stepsDetail: <Map<String, Object?>>[
            for (final step in trace.steps) step.toJson(),
          ],
        ),
      );
      if (!mounted) return;
      _add(
        AssistantMessage(
          role: 'card',
          card: <String, Object?>{
            'type': 'answer',
            'text': answer,
            'sources': sources,
            if (trace.steps.isNotEmpty) 'trace': trace.summary,
          },
        ),
      );
    } on AgentError catch (error) {
      state.appendAgentRun(
        AgentRun(
          kind: 'ask',
          startedAt: trace.startedAt,
          steps: trace.steps.length,
          ok: false,
          message: error.message,
          traceId: trace.traceId,
          tools: trace.toolsUsed,
          errorCode: error.code,
          stepsDetail: <Map<String, Object?>>[
            for (final step in trace.steps) step.toJson(),
          ],
        ),
      );
      if (!mounted) return;
      _add(AssistantMessage(role: 'assistant', text: '搜问失败：${error.message}'));
    } on Object catch (error) {
      if (!mounted) return;
      _add(AssistantMessage(role: 'assistant', text: '搜问失败：$error'));
    } finally {
      if (identical(_cancel, cancel)) _cancel = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// `/命令 <name> [参数]`：直接跑软件命令（与 CLI / MCP 同源）。
  Future<void> _runAppCommand(String raw) async {
    final parts = raw.trim().split(RegExp(r'\s+'));
    if (parts.isEmpty || parts.first.isEmpty) {
      _add(AssistantMessage(role: 'assistant', text: '用法：/命令 reindex|daily|report|soul|skill|status|search <词>'));
      return;
    }
    var name = parts.first;
    if (!name.startsWith('app_')) name = 'app_$name';
    final args = <String, Object?>{};
    final rest = parts.skip(1).join(' ').trim();
    if (name == 'app_search') {
      if (rest.isEmpty) {
        _add(AssistantMessage(role: 'assistant', text: '用法：/命令 search <关键词>'));
        return;
      }
      args['query'] = rest;
    } else if (name == 'app_report' && rest.isNotEmpty) {
      args['date'] = rest;
    }
    _add(AssistantMessage(role: 'user', text: '/命令 ${parts.join(' ')}'));
    setState(() => _busy = true);
    try {
      final result = await state.runAppCommand(name, args);
      if (!mounted) return;
      final data = result.data;
      final extra = <String>[
        if (data['chunks'] != null) '切片 ${data['chunks']}',
        if (data['embed_model'] != null && '${data['embed_model']}'.isNotEmpty)
          '向量 ${data['embed_model']}',
        if (data['summarized'] != null) '摘要 ${data['summarized']} 篇',
        if (data['failed'] is int && (data['failed']! as int) > 0)
          '失败 ${data['failed']} 篇',
      ];
      _add(
        AssistantMessage(
          role: 'assistant',
          text: '${result.summary}${extra.isEmpty ? '' : '\n${extra.join(' · ')}'}',
        ),
      );
    } on AgentError catch (error) {
      if (!mounted) return;
      _add(AssistantMessage(role: 'assistant', text: '${error.message}（${error.code}）'));
    } on Object catch (error) {
      if (!mounted) return;
      _add(AssistantMessage(role: 'assistant', text: '命令失败：$error'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickFolderThenCard(String mode) async {
    final folder = await state.pickDirectory(title: '选择资料文件夹');
    if (folder == null || !mounted) return;
    var days = 7;
    var hours = 2.0;
    var start = DateTime.now();
    if (mode == 'plan') {
      final params = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (dialogContext) => _PlanParamsDialog(initialStart: start),
      );
      if (params == null || !mounted) return;
      days = (params['days'] is int) ? params['days']! as int : 7;
      hours = (params['hours'] is num)
          ? (params['hours']! as num).toDouble()
          : 2;
      start = (params['start'] is DateTime)
          ? params['start']! as DateTime
          : start;
    }
    _add(
      AssistantMessage(
        role: 'card',
        card: <String, Object?>{
          'type': 'import',
          'mode': mode,
          'folder': folder,
          'days': days,
          'hours': hours,
          'start': start.toIso8601String(),
          'status': 'running',
        },
      ),
    );
  }

  /// 切换对话角色：纯对话 / 模型默认预设 / 最新 skill / 指定 skill。
  Future<void> _pickPersona() async {
    final skills = state.skillNames;
    final current = state.memorySkillSelection;
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(
                '对话角色',
                style: Theme.of(sheetContext).textTheme.titleSmall,
              ),
            ),
            _personaTile(
              sheetContext,
              value: AppState.memoryPlain,
              current: current,
              title: '纯对话',
              subtitle: '不注入 skill，只带滚动摘要与最近对话',
              icon: Icons.chat_bubble_outline,
            ),
            _personaTile(
              sheetContext,
              value: AppState.memoryModelPreset,
              current: current,
              title: '模型默认预设',
              subtitle: '不注入 skill，用模型自己的说话风格',
              icon: Icons.tune,
            ),
            _personaTile(
              sheetContext,
              value: AppState.memoryLatestSkill,
              current: current,
              title: '最新 skill（自动跟随）',
              subtitle: skills.isEmpty ? '还没有 skill，等同默认预设' : skills.first,
              icon: Icons.auto_awesome,
            ),
            if (skills.isNotEmpty) const Divider(height: 12),
            for (final skill in skills)
              _personaTile(
                sheetContext,
                value: skill,
                current: current,
                title: skill,
                subtitle: '用这个 skill 当角色',
                icon: Icons.theater_comedy_outlined,
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted || picked == current) return;
    state.setMemorySkill(picked);
  }

  Widget _personaTile(
    BuildContext sheetContext, {
    required String value,
    required String current,
    required String title,
    required String subtitle,
    required IconData icon,
  }) => ListTile(
    dense: true,
    leading: Icon(icon, size: 18),
    title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
    trailing: value == current
        ? Icon(
            Icons.check,
            size: 18,
            color: Theme.of(sheetContext).colorScheme.primary,
          )
        : null,
    onTap: () => Navigator.of(sheetContext).pop(value),
  );

  Future<void> _pickTopicThenResearch() async {
    final controller = TextEditingController();
    final topic = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('找什么资料？'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: '例如：傅里叶变换 直观理解',
          ),
          onSubmitted: (value) =>
              Navigator.of(dialogContext).pop(value.trim()),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('开始找'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (topic == null || topic.isEmpty || !mounted) return;
    await _startResearch(topic);
  }

  void _onChip(String label) {
    switch (label) {
      case '切分':
        _pickFolderThenCard('segment');
      case '计划':
        _pickFolderThenCard('plan');
      case '资料':
        _pickTopicThenResearch();
      case '蒸馏':
        _add(
          AssistantMessage(
            role: 'card',
            card: <String, Object?>{'type': 'distill', 'status': 'idle'},
          ),
        );
      case '设置':
        _add(
          AssistantMessage(
            role: 'card',
            card: <String, Object?>{'type': 'settings'},
          ),
        );
      case '搜问':
        final question = _input.text.trim();
        if (question.isEmpty) return;
        _input.clear();
        _sendRag(question);
      default:
        break;
    }
  }

  /// slash 命令：/切分 [dir]、/计划 [dir] [N天] [H小时]、/蒸馏、/设置。
  void _runCommand(String text) {
    if (text == '/蒸馏') {
      _onChip('蒸馏');
      return;
    }
    if (text == '/设置') {
      _onChip('设置');
      return;
    }
    if (text.startsWith('/资料')) {
      _startResearch(text.substring(3).trim());
      return;
    }
    if (text.startsWith('/切分') || text.startsWith('/计划')) {
      final mode = text.startsWith('/切分') ? 'segment' : 'plan';
      final rest = text.substring(3).trim();
      final dirMatch = RegExp(r'^"([^"]+)"|^(\S+)').firstMatch(rest);
      final dir = dirMatch?.group(1) ?? dirMatch?.group(2);
      if (dir != null && Directory(dir).existsSync()) {
        var days = 7;
        var hours = 2.0;
        final daysMatch = RegExp(r'(\d+)\s*天').firstMatch(rest);
        final hoursMatch = RegExp(r'(\d+(?:\.\d+)?)\s*小时').firstMatch(rest);
        if (daysMatch != null) days = int.tryParse(daysMatch.group(1)!) ?? 7;
        if (hoursMatch != null) {
          hours = double.tryParse(hoursMatch.group(1)!) ?? 2;
        }
        _add(
          AssistantMessage(
            role: 'card',
            card: <String, Object?>{
              'type': 'import',
              'mode': mode,
              'folder': dir,
              'days': days,
              'hours': hours,
              'start': DateTime.now().toIso8601String(),
              'status': 'running',
            },
          ),
        );
      } else {
        _pickFolderThenCard(mode);
      }
      return;
    }
    _sendPlain(text);
  }

  void _submit() {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    if (text.startsWith('/问 ')) {
      _sendRag(text.substring(4).trim());
    } else if (text.startsWith('/命令')) {
      _runAppCommand(text.length > 4 ? text.substring(4) : '');
    } else if (text.startsWith('/')) {
      _runCommand(text);
    } else {
      _sendPlain(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 监听 AppState：设置卡片/开关等外部变化要驱动卡片重建。
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => _buildPanel(context, theme),
    );
  }

  Widget _buildPanel(BuildContext context, ThemeData theme) {
    return Focus(
      focusNode: _escFocus,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          widget.onClose?.call();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.smart_toy_outlined,
                  size: 18,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: DropdownButton<String>(
                    isDense: true,
                    isExpanded: true,
                    value: _sessionId,
                    items: <DropdownMenuItem<String>>[
                      for (final session in _sessions)
                        DropdownMenuItem<String>(
                          value: session.id,
                          child: Text(
                            session.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall,
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      if (v != null) _switchSession(v);
                    },
                  ),
                ),
                IconButton(
                  tooltip: '新会话',
                  icon: const Icon(Icons.add_comment_outlined, size: 18),
                  onPressed: _newSession,
                ),
                if (widget.onClose != null)
                  IconButton(
                    tooltip: '收起助手栏（Esc）',
                    icon: const Icon(Icons.keyboard_double_arrow_right, size: 18),
                    onPressed: widget.onClose,
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _messages.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        '和助手聊聊，或用下面的快捷操作',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(10),
                    itemCount: _messages.length,
                    itemBuilder: (context, index) {
                      final message = _messages[index];
                      if (message.role == 'card') {
                        return AssistantCard(
                          state: state,
                          message: message,
                          onUpdate: (payload) => _updateCard(index, payload),
                          onAppendCard: _appendCard,
                        );
                      }
                      final isUser = message.role == 'user';
                      return Align(
                        alignment: isUser
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Container(
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: isUser
                                ? theme.colorScheme.primaryContainer
                                : theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: SelectableText(
                            message.text.isEmpty ? '…' : message.text,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: _busy ? null : _pickPersona,
                icon: Icon(
                  state.memoryUsesSkill
                      ? Icons.theater_comedy_outlined
                      : Icons.chat_bubble_outline,
                  size: 14,
                ),
                label: Text(
                  '角色：${state.memorySkillName ?? '默认'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall,
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final label in <String>[
                  '切分',
                  '资料',
                  '计划',
                  '蒸馏',
                  '搜问',
                  '设置',
                ])
                  ActionChip(
                    label: Text(label),
                    onPressed: _busy ? null : () => _onChip(label),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _input,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '聊天 / /问 检索问答 / /资料 找资料',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _submit(),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton.filled(
                  onPressed: _busy ? null : _submit,
                  icon: const Icon(Icons.send, size: 18),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanParamsDialog extends StatefulWidget {
  const _PlanParamsDialog({required this.initialStart});

  final DateTime initialStart;

  @override
  State<_PlanParamsDialog> createState() => _PlanParamsDialogState();
}

class _PlanParamsDialogState extends State<_PlanParamsDialog> {
  late DateTime _start = widget.initialStart;
  final TextEditingController _days = TextEditingController(text: '7');
  final TextEditingController _hours = TextEditingController(text: '2');

  @override
  void dispose() {
    _days.dispose();
    _hours.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('学习计划参数'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          OutlinedButton.icon(
            onPressed: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: _start,
                firstDate: DateTime(2000),
                lastDate: DateTime(2100),
              );
              if (picked != null) setState(() => _start = picked);
            },
            icon: const Icon(Icons.event, size: 16),
            label: Text(
              '起始 ${_start.year}-${_start.month.toString().padLeft(2, '0')}-'
              '${_start.day.toString().padLeft(2, '0')}',
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _days,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '天数（1–60）'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _hours,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: '小时/天（0.5–8）'),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(<String, Object?>{
            'start': _start,
            'days': int.tryParse(_days.text.trim()) ?? 7,
            'hours': double.tryParse(_hours.text.trim()) ?? 2,
          }),
          child: const Text('开始排期'),
        ),
      ],
    );
  }
}
