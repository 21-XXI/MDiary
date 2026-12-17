import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../agent/app_commands.dart';
import '../../rag/agent_config.dart';
import '../../rag/agent_run.dart';
import '../../rag/memory_chat.dart';
import '../../rag/model_registry.dart';
import '../../skills/skill_manifest.dart';
import '../../skills/skill_run.dart';
import '../../state/app_scope.dart';
import '../../state/app_state.dart';
import '../../ui/chat_markdown.dart';
import 'assistant_cards.dart';
import 'assistant_store.dart';
import 'command_catalog.dart';
import 'skill_dialogs.dart';

/// Agent 助手面板：作为**右侧独立一栏**（可折叠），左栏导航与编辑区常驻。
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
  StreamSubscription<String>? _plainSub;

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
      'k': 3,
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

  Future<void> _renameSession() async {
    final controller = TextEditingController(
      text: _sessions
          .firstWhere(
            (session) => session.id == _sessionId,
            orElse: () => AssistantSession(
              id: _sessionId,
              title: '会话',
              updatedAt: DateTime.now(),
            ),
          )
          .title,
    );
    final title = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名会话'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '会话名称'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value.trim()),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(controller.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (title == null || title.isEmpty || !mounted) return;
    _store!.rename(_sessionId, title);
    setState(() => _sessions = _store!.loadSessions());
  }

  Future<void> _deleteSession() async {
    if (_sessions.length <= 1) {
      _add(AssistantMessage(role: 'assistant', text: '至少保留一个会话。'));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这个会话？'),
        content: const Text('会话消息与归档会一起删除，不能恢复。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    _store!.deleteSession(_sessionId);
    final remaining = _store!.loadSessions();
    setState(() {
      _sessions = remaining;
      _sessionId = remaining.first.id;
      _messages = _store!.loadMessages(_sessionId);
    });
  }

  /// 停止当前任务：普通聊天断流，工具循环走取消令牌。
  void _stop() {
    _cancel?.cancel();
    _plainSub?.cancel();
    _plainSub = null;
    if (mounted) setState(() => _busy = false);
  }

  /// 「技能」目录：内置命令 + 本地技能，点一张卡就填好或进入询问单。
  Future<void> _openSkills() async {
    final picked = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _SkillSheet(
        state: state,
        onPick: (value) => Navigator.of(sheetContext).pop(value),
      ),
    );
    if (picked == null || !mounted) return;
    if (picked is AssistantCommand) {
      _applyCommand(picked);
    } else if (picked is SkillManifest) {
      await _runExternalSkill(picked);
    }
  }

  /// 外部技能：启用检查 → 询问单 → 执行确认 → 结果卡片。
  Future<void> _runExternalSkill(SkillManifest skill) async {
    final registry = state.skillRegistry;
    if (!registry.isEnabled(skill)) {
      final enable = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('启用「${skill.name}」？'),
          content: Text(
            skill.isScript
                ? '这是脚本技能，会以当前用户权限运行；每次执行仍会单独确认。'
                : '启用后会出现在技能目录里，可随时关闭。',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('启用'),
            ),
          ],
        ),
      );
      if (enable != true || !mounted) return;
      if (skill.isScript) registry.trust(skill.id);
      registry.setEnabled(skill, true);
      state.refreshSkills(createDirs: false);
    }
    final params = await showModalBottomSheet<Map<String, Object?>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SkillParamsSheet(
        skill: skill,
        initial: registry.lastParams(skill.id),
        pickDirectory: (title) => state.pickDirectory(title: title),
      ),
    );
    if (params == null || !mounted) return;
    _add(
      AssistantMessage(
        role: 'card',
        card: <String, Object?>{
          'type': 'skill',
          'skillId': skill.id,
          'name': skill.name,
          'status': 'running',
          'message': '执行中…',
          'params': params,
        },
      ),
    );
    final index = _messages.length - 1;
    void patch(Map<String, Object?> value) {
      if (!mounted || index >= _messages.length) return;
      _updateCard(index, <String, Object?>{
        ...?_messages[index].card,
        ...value,
      });
    }

    try {
      final result = await state.runSkill(
        skill,
        params,
        confirm: (request) => showSkillConfirm(context, request),
      );
      patch(<String, Object?>{
        'status': result.ok ? 'done' : 'error',
        'message': result.message,
        'output': result.output,
        'duration': result.durationMs,
        'drafts': <Object?>[for (final draft in result.drafts) draft.toJson()],
      });
      state.refreshSkills(createDirs: false);
    } on SkillException catch (error) {
      patch(<String, Object?>{
        'status': error.message == '已取消' ? 'cancelled' : 'error',
        'message': error.message,
      });
    } on Object catch (error) {
      patch(<String, Object?>{'status': 'error', 'message': '$error'});
    }
  }

  void _applyCommand(AssistantCommand skill) {
    if (skill.usage.isEmpty) {
      _runCommand(skill.command);
      return;
    }
    _input.text = '${skill.command} ';
    _input.selection = TextSelection.collapsed(offset: _input.text.length);
  }

  /// 普通文本 → 记忆人设流式回答；历史只取当前会话，避免多会话串上下文。
  Future<void> _sendPlain(String text) async {
    final cloudChat = state.profileFor(ModelRole.chat)?.isCloud ?? false;
    if (state.agentConfig.toolChatEnabled(cloudChat: cloudChat)) {
      return _sendTool(text);
    }
    _maybeAutoTitle(text);
    final history = _historyForModel();
    _add(AssistantMessage(role: 'user', text: text));
    final reply = AssistantMessage(role: 'assistant');
    _add(reply);
    setState(() => _busy = true);
    final done = Completer<void>();
    try {
      _plainSub = state
          .streamMemory(text, history: history)
          .listen(
            (chunk) {
              if (!mounted) return;
              setState(() => reply.text += chunk);
              _persist();
              _jumpToBottom();
            },
            onError: (Object error) {
              if (mounted) {
                setState(() => reply.text = _aiErrorText(error));
                _persist();
              }
              if (!done.isCompleted) done.complete();
            },
            onDone: () {
              if (!done.isCompleted) done.complete();
            },
            cancelOnError: true,
          );
      await done.future;
    } finally {
      _plainSub = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 工具模式：模型按 JSON 协议检索/跑命令/跑技能，过程写在同一条回答里。
  Future<void> _sendTool(String text) async {
    _maybeAutoTitle(text);
    _add(AssistantMessage(role: 'user', text: text));
    final reply = AssistantMessage(role: 'assistant', text: '正在规划…\n');
    _add(reply);
    setState(() => _busy = true);
    final cancel = AgentCancelToken();
    _cancel = cancel;
    final trace = StringBuffer();
    final config = state.agentConfig;
    final tools = <String>{
      'search_diary',
      'get_entry',
      'get_soul',
      if (config.allowReadSkill) 'run_skill',
      if (config.allowAppCommands) ...AppCommands.names,
    };
    try {
      final answer = await state.runToolTurn(
        question: text,
        cancel: cancel,
        allowedTools: tools,
        dispatch: _dispatchTool,
        onStep: (step) {
          if (!mounted) return;
          trace.writeln(
            '${step.step}. ${step.tool} ${step.ok ? '✓' : '✗'} ${step.ms}ms',
          );
          setState(() => reply.text = trace.toString());
          _persist();
          _jumpToBottom();
        },
      );
      if (!mounted) return;
      final body = trace.isEmpty ? answer : '$trace\n$answer';
      setState(() => reply.text = body);
      _persist();
    } on AgentError catch (error) {
      if (!mounted) return;
      final partial = error.partial;
      final suffix = (partial == null || partial.trim().isEmpty)
          ? ''
          : '\n\n已完成的部分：\n$partial';
      setState(() {
        reply.text = error.code == AgentError.cancelled
            ? '已停止。${trace.isEmpty ? '' : '\n$trace'}$suffix'
            : '${_aiErrorText(error)}$suffix';
      });
      _persist();
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => reply.text = _aiErrorText(error));
      _persist();
    } finally {
      _cancel = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 工具分派：读工具直接跑；写命令与技能先让用户确认一次。
  Future<String> _dispatchTool(String tool, Map<String, Object?> args) async {
    switch (tool) {
      case 'search_diary':
      case 'app_search':
        final query = '${args['query'] ?? ''}'.trim();
        if (query.isEmpty) {
          throw const AgentError('E_BAD_ARGS', '检索需要 query');
        }
        final k = args['k'] is num ? (args['k']! as num).toInt() : 8;
        final hits = await state.ragSearch(query, k: k.clamp(1, 20));
        return jsonEncode(<String, Object?>{
          'hits': <Object?>[
            for (final hit in hits)
              <String, Object?>{
                'date': hit.date.toIso8601String().substring(0, 10),
                'label': hit.label,
                'entry_id': hit.entryId,
                'snippet': hit.snippet,
              },
          ],
        });
      case 'get_entry':
        final id = '${args['id'] ?? ''}'.trim();
        final date = DateTime.tryParse('${args['date'] ?? ''}');
        final entry = id.isNotEmpty
            ? state.entryById(id)
            : (date == null ? null : state.entryByDate(date));
        if (entry == null) throw const AgentError('E_NOT_FOUND', '没有找到这篇日记');
        return '${entry.entryDate.toIso8601String().substring(0, 10)} ${entry.title}\n${entry.bodyMd}';
      case 'get_soul':
        final soul = state.soulMarkdown();
        return soul == null || soul.trim().isEmpty ? '（还没有灵魂档案）' : soul;
      case 'run_skill':
        return _runSkillTool(args);
    }
    if (tool.startsWith('app_')) {
      final name = tool.substring(4);
      if (!const <String>{'search', 'status'}.contains(name) &&
          !await _confirmTool(
            '模型想执行软件命令',
            '$tool\n${jsonEncode(args)}\n\n会改动索引或档案，确认本次执行？',
          )) {
        throw const AgentError('E_TOOL_DENIED', '用户取消了这次命令');
      }
      final result = await state.runAppCommand(tool, args);
      return jsonEncode(result.toJson());
    }
    throw AgentError('E_TOOL_DENIED', '这个工具不在应用内可用：$tool');
  }

  Future<String> _runSkillTool(Map<String, Object?> args) async {
    final id = '${args['id'] ?? ''}'.trim();
    final skill = state.skillRegistry.byId(id);
    if (skill == null) throw AgentError('E_TOOL_DENIED', '没有这个技能：$id');
    if (!state.skillRegistry.isEnabled(skill)) {
      throw AgentError('E_TOOL_DENIED', '技能未启用：$id');
    }
    final fromModel = args['params'] is Map
        ? Map<String, Object?>.from(args['params']! as Map)
        : <String, Object?>{};
    final initial = <String, Object?>{
      ...state.skillRegistry.lastParams(skill.id),
      ...fromModel,
    };
    final params = await showModalBottomSheet<Map<String, Object?>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SkillParamsSheet(
        skill: skill,
        initial: initial,
        pickDirectory: (title) => state.pickDirectory(title: title),
      ),
    );
    if (params == null) throw const AgentError('E_TOOL_DENIED', '用户取消了技能执行');
    if (skill.isScript &&
        !await _confirmTool(
          '模型想执行脚本技能',
          '${skill.name}\n${skill.command.join(' ')}\n\n确认本次执行？',
        )) {
      throw const AgentError('E_TOOL_DENIED', '用户取消了脚本执行');
    }
    final result = await state.runSkill(
      skill,
      params,
      confirm: (request) => showSkillConfirm(context, request),
    );
    if (!result.ok) throw AgentError('E_COMMAND', result.message);
    return result.output.isEmpty ? result.message : result.output;
  }

  Future<bool> _confirmTool(String title, String body) async {
    if (!mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SelectableText(body),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('允许一次'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// 当前会话内最近 20 条纯文本，作为模型上下文。
  List<MemoryMessage> _historyForModel() {
    final out = <MemoryMessage>[];
    for (final message in _messages) {
      if (message.role != 'user' && message.role != 'assistant') continue;
      final text = message.text.trim();
      if (text.isEmpty) continue;
      out.add(
        MemoryMessage(
          fromUser: message.role == 'user',
          text: text,
          createdAt: message.at,
        ),
      );
    }
    return out.length <= 20 ? out : out.sublist(out.length - 20);
  }

  /// 第一条消息给会话命名，避免下拉里一堆「新会话」。
  void _maybeAutoTitle(String text) {
    AssistantSession? current;
    for (final session in _sessions) {
      if (session.id == _sessionId) current = session;
    }
    if (current == null) return;
    if (current.title != '新会话' && current.title != '助手') return;
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (flat.isEmpty) return;
    final title = flat.length <= 14 ? flat : '${flat.substring(0, 14)}…';
    _store!.rename(_sessionId, title);
    setState(() => _sessions = _store!.loadSessions());
  }

  /// 把常见异常翻成「发生了什么 + 下一步」，不直接甩堆栈。
  String _aiErrorText(Object error) {
    final text = '$error';
    if (text.contains('读取 skill')) {
      return '回答失败：当前角色需要「读取 skill」权限。到「设置 → 助手」打开，或把角色切成纯对话。';
    }
    if (text.contains('连不上内置引擎') ||
        text.contains('内置引擎') ||
        text.contains('Connection refused')) {
      return '回答失败：内置引擎不可用。到「设置 → 模型」点「测试」查看原因；缺模型会在首次使用时自动下载。';
    }
    if (text.contains('空正文') || text.contains('空内容')) {
      return '回答失败：模型返回空内容，常见于思考型模型吃光预算。到设置里换非思考模型或调大输出上限。';
    }
    if (text.contains('没有可用的 API Key')) {
      return '回答失败：云端配置缺 API Key。到「设置 → 模型」补齐，或改用本地模型。';
    }
    return '回答失败：$text';
  }

  /// 搜问：只做快速定位——当前库检索，列命中日记，不调用模型写长答案。
  Future<void> _sendRag(String question) async {
    _add(AssistantMessage(role: 'user', text: '/问 $question'));
    setState(() => _busy = true);
    final started = DateTime.now();
    try {
      final hits = await state.ragSearch(question, k: 8);
      final diaries = <Map<String, Object?>>[
        for (final hit in hits)
          if ((hit.entryId ?? '').isNotEmpty)
            <String, Object?>{
              'label': '${_shortDate(hit.date)} ${hit.label}',
              'entryId': hit.entryId,
              'snippet': hit.snippet,
            },
      ];
      final suggestions = _suggestKeywords(question);
      if (diaries.isEmpty) {
        _add(
          AssistantMessage(
            role: 'card',
            card: <String, Object?>{
              'type': 'answer',
              'text':
                  '日记里没有找到与「$question」相关的记录。\n'
                  '换个更短的关键词再试，或者去 RAG 问答做完整检索。',
              'suggestions': suggestions,
            },
          ),
        );
      } else {
        final lines = <String>[
          '找到 ${diaries.length} 篇相关日记：',
          for (final item in diaries.take(6))
            '· ${item['label']}\n  ${_clip('${item['snippet'] ?? ''}', 80)}',
        ];
        _add(
          AssistantMessage(
            role: 'card',
            card: <String, Object?>{
              'type': 'answer',
              'text': lines.join('\n'),
              'sources': diaries
                  .map(
                    (item) => <String, dynamic>{
                      'label': item['label'],
                      'entryId': item['entryId'],
                    },
                  )
                  .toList(),
            },
          ),
        );
      }
      state.appendAgentRun(
        AgentRun(
          kind: 'ask',
          startedAt: started,
          steps: 1,
          ok: true,
          message: '快速定位 ${diaries.length} 篇',
        ),
      );
    } on Object catch (error) {
      _add(
        AssistantMessage(
          role: 'card',
          card: <String, Object?>{
            'type': 'answer',
            'text': '检索失败：${_aiErrorText(error)}',
          },
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _shortDate(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  static String _clip(String text, int max) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= max ? flat : '${flat.substring(0, max)}…';
  }

  /// 从问题里剥掉常见虚词，留 2–3 个可点的短关键词。
  static List<String> _suggestKeywords(String question) {
    final stripped = question.replaceAll(
      RegExp(
        r'(上个月|上月|这个月|本周|上周|去年|今年|今天|昨天|'
        r'我|的|了|是|在|有|什么|哪些|哪个|怎么|为什么|吗|呢|啊|和|与|找|查)',
      ),
      ' ',
    );
    final words = stripped
        .split(RegExp(r'[^\u4e00-\u9fa5A-Za-z0-9]+'))
        .where((word) => word.trim().length >= 2)
        .map((word) => word.trim())
        .take(3)
        .toList();
    return words.isEmpty ? <String>['日记'] : words;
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
          decoration: const InputDecoration(hintText: '例如：傅里叶变换 直观理解'),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value.trim()),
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
    if (text == '/帮助' || text == '/技能') {
      _openSkills();
      return;
    }
    if (text == '/蒸馏') {
      _onChip('蒸馏');
      return;
    }
    if (text == '/设置' || text == '/命令' || text == '/新会话') {
      _add(
        AssistantMessage(
          role: 'assistant',
          text:
              '这个入口已下线。新会话用右上角「新对话」；'
              '设置请打开完整设置页；软件命令由模型在需要时发起并确认。',
        ),
      );
      return;
    }
    if (text.startsWith('/资料')) {
      _startResearch(text.substring(3).trim());
      return;
    }
    if (text == '/问') {
      _add(
        AssistantMessage(
          role: 'assistant',
          text:
              '用法：/问 <关键词>。只做快速定位，列出命中的日记；'
              '需要带引用的完整回答，请到 RAG 问答页。',
        ),
      );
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
    } else if (text.startsWith('/')) {
      final skill = commandForInput(text);
      if (skill == null) {
        _input.text = text;
        _add(
          AssistantMessage(
            role: 'assistant',
            text: '没有这个命令。点「命令/技能」看看能做什么，或直接说需求。',
          ),
        );
        _openSkills();
        return;
      }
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
                  tooltip: '助手设置',
                  icon: const Icon(Icons.tune, size: 18),
                  onPressed: () => _onChip('设置'),
                ),
                IconButton(
                  tooltip: '新会话',
                  icon: const Icon(Icons.add_comment_outlined, size: 18),
                  onPressed: _newSession,
                ),
                PopupMenuButton<String>(
                  tooltip: '会话管理',
                  icon: const Icon(Icons.more_horiz, size: 18),
                  onSelected: (value) {
                    if (value == 'rename') _renameSession();
                    if (value == 'delete') _deleteSession();
                  },
                  itemBuilder: (menuContext) => const <PopupMenuEntry<String>>[
                    PopupMenuItem<String>(
                      value: 'rename',
                      child: Text('重命名会话'),
                    ),
                    PopupMenuItem<String>(value: 'delete', child: Text('删除会话')),
                  ],
                ),
                if (widget.onClose != null)
                  IconButton(
                    tooltip: '收起助手栏（Esc）',
                    icon: const Icon(
                      Icons.keyboard_double_arrow_right,
                      size: 18,
                    ),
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
                        '这里是 Agent 助手：能查日记、找资料、排计划、跑命令。\n带引用溯源的日记问答在 RAG 问答页，两边历史互不相通。',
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
                          onAsk: (command) {
                            _input.text = command;
                            _submit();
                          },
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
                          child: isUser
                              ? SelectableText(
                                  message.text.isEmpty ? '…' : message.text,
                                  style: theme.textTheme.bodySmall,
                                )
                              // AI 回复本身就是 md：按 md 渲染，别把 ## 和 ** 露出来
                              : ChatMarkdown(
                                  message.text,
                                  baseStyle: theme.textTheme.bodySmall,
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
            padding: const EdgeInsets.fromLTRB(8, 2, 8, 2),
            child: Row(
              children: <Widget>[
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact,
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: _busy ? null : _openSkills,
                  icon: const Icon(Icons.auto_awesome_motion, size: 14),
                  label: Text('命令/技能', style: theme.textTheme.labelSmall),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '查日记 / 找资料 / 排计划 / 跑命令',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (_busy)
                  TextButton.icon(
                    onPressed: _stop,
                    icon: const Icon(Icons.stop_circle_outlined, size: 16),
                    label: const Text('停止'),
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
                      hintText: '说需求，或输入 / 打开技能目录',
                      border: OutlineInputBorder(),
                    ),
                    onSubmitted: (_) => _submit(),
                    onChanged: (value) {
                      if (value == '/' && !_busy) {
                        _input.clear();
                        _openSkills();
                      }
                    },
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

/// 「技能」目录弹层：内置命令 + 本地技能，搜索、导入、打开目录都在这里。
class _SkillSheet extends StatefulWidget {
  const _SkillSheet({required this.state, required this.onPick});

  final AppState state;
  final void Function(Object value) onPick;

  @override
  State<_SkillSheet> createState() => _SkillSheetState();
}

class _SkillSheetState extends State<_SkillSheet> {
  String _query = '';

  bool _match(String text) {
    final q = _query.trim().toLowerCase();
    return q.isEmpty || text.toLowerCase().contains(q);
  }

  IconData _kindIcon(SkillKind kind) => switch (kind) {
    SkillKind.prompt => Icons.auto_awesome,
    SkillKind.script => Icons.terminal,
    SkillKind.cli => Icons.settings_suggest_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final registry = widget.state.skillRegistry;
    final builtins = <AssistantCommand>[
      for (final skill in assistantCommands)
        if (_match('${skill.title} ${skill.command} ${skill.description}'))
          skill,
    ];
    final externals = <SkillManifest>[
      for (final skill in registry.skills)
        if (_match('${skill.name} ${skill.id} ${skill.description}')) skill,
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.78,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: TextField(
                onChanged: (value) => setState(() => _query = value),
                decoration: const InputDecoration(
                  isDense: true,
                  prefixIcon: Icon(Icons.search, size: 18),
                  hintText: '搜索命令/技能：查日记 / 资料 / 计划 / 周复盘…',
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                children: <Widget>[
                  _section(theme, '命令'),
                  for (final skill in builtins)
                    Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 3,
                      ),
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          skill.icon,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        title: Text(skill.title),
                        subtitle: Text(
                          '${skill.description}\n${skill.invocation}',
                          style: theme.textTheme.labelSmall,
                        ),
                        isThreeLine: true,
                        onTap: () => widget.onPick(skill),
                      ),
                    ),
                  _section(theme, '技能'),
                  if (externals.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                      child: Text(
                        '还没有技能。把带 SKILL.md 的文件夹放进技能目录，再点「重新扫描」。',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  for (final skill in externals)
                    Card(
                      margin: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 3,
                      ),
                      child: ListTile(
                        dense: true,
                        leading: Icon(
                          _kindIcon(skill.kind),
                          size: 18,
                          color: registry.isEnabled(skill)
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outline,
                        ),
                        title: Row(
                          children: <Widget>[
                            Expanded(child: Text(skill.name)),
                            Text(
                              skill.kind.label,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        subtitle: Text(
                          [
                            if (skill.description.isNotEmpty) skill.description,
                            '${skill.source.label} · ${skill.id}'
                                '${registry.isEnabled(skill) ? '' : ' · 未启用'}',
                          ].join('\n'),
                          style: theme.textTheme.labelSmall,
                        ),
                        isThreeLine: true,
                        onTap: () => widget.onPick(skill),
                        trailing: IconButton(
                          tooltip: '技能详情',
                          icon: const Icon(Icons.info_outline, size: 18),
                          onPressed: () => showDialog<void>(
                            context: context,
                            builder: (_) => _SkillDetailDialog(
                              state: widget.state,
                              skill: skill,
                              onRun: () {
                                Navigator.of(context).pop();
                                widget.onPick(skill);
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (registry.errors.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                      child: Text(
                        '有 ${registry.errors.length} 个技能未加载：'
                        '${registry.errors.first.error ?? ''}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                children: <Widget>[
                  TextButton.icon(
                    onPressed: () =>
                        widget.state.openInSystem(registry.globalSkillsDir),
                    icon: const Icon(Icons.folder_open, size: 16),
                    label: const Text('打开目录'),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      widget.state.refreshSkills();
                      setState(() {});
                    },
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('重新扫描'),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        final id = await widget.state.importSkillFromPicker();
                        widget.state.refreshSkills();
                        if (context.mounted) {
                          ScaffoldMessenger.of(context)
                              .showSnackBar(SnackBar(content: Text('已导入 $id')));
                          setState(() {});
                        }
                      } on Object catch (error) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('导入失败：$error')),
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('导入'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(ThemeData theme, String title) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 2),
    child: Text(
      title,
      style: theme.textTheme.labelSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
        letterSpacing: 1,
      ),
    ),
  );
}

class _SkillDetailDialog extends StatefulWidget {
  const _SkillDetailDialog({
    required this.state,
    required this.skill,
    required this.onRun,
  });

  final AppState state;
  final SkillManifest skill;
  final VoidCallback onRun;

  @override
  State<_SkillDetailDialog> createState() => _SkillDetailDialogState();
}

class _SkillDetailDialogState extends State<_SkillDetailDialog> {
  late bool _enabled = widget.state.skillRegistry.isEnabled(widget.skill);

  SkillManifest get _skill => widget.skill;

  void _toggle(bool value) {
    final registry = widget.state.skillRegistry;
    if (value && _skill.isScript) registry.trust(_skill.id);
    registry.setEnabled(_skill, value);
    setState(() => _enabled = value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final registry = widget.state.skillRegistry;
    final lastRun = registry.lastRun(_skill.id);
    return AlertDialog(
      title: Row(
        children: <Widget>[
          Expanded(child: Text(_skill.name)),
          Text(
            _skill.kind.label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (_skill.description.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _skill.description,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              _row('ID', _skill.id),
              _row('来源', '${_skill.source.label} · ${_skill.dirPath}'),
              if (_skill.params.isNotEmpty)
                _row(
                  '参数',
                  _skill.params
                      .map(
                        (param) =>
                            '${param.label}（${param.type}'
                            '${param.required ? '，必填' : ''}）',
                      )
                      .join('、'),
                ),
              if (_skill.data.isNotEmpty) _row('读取数据', _skill.data.join('、')),
              _row('输出', _skill.output == 'draft' ? '草稿（确认后入库）' : '卡片'),
              if (_skill.command.isNotEmpty)
                _row('命令', _skill.command.join(' ')),
              if (_skill.cwd != '.') _row('工作目录', _skill.cwd),
              if (_skill.isScript)
                _row(
                  '系统权限',
                  '以当前用户身份运行，可读写你有权限的文件'
                      '${_skill.network ? '；声明联网' : ''}',
                ),
              if (lastRun != null)
                _row(
                  '上次运行',
                  '${lastRun.year}-${lastRun.month.toString().padLeft(2, '0')}-'
                      '${lastRun.day.toString().padLeft(2, '0')} '
                      '${lastRun.hour.toString().padLeft(2, '0')}:'
                      '${lastRun.minute.toString().padLeft(2, '0')}',
                ),
              if (_skill.isScript && !registry.isTrusted(_skill.id))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '脚本首次启用需要你确认信任；之后每次执行仍会弹确认单。',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 4),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('启用这个技能'),
                subtitle: Text(
                  _enabled ? '会出现在技能目录与助手工具里' : '停用后助手不会调用它',
                  style: theme.textTheme.labelSmall,
                ),
                value: _enabled,
                onChanged: _toggle,
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () async {
            try {
              final path = await widget.state.exportSkillToPicker(_skill);
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text('已导出到 $path')));
            } on Object catch (error) {
              if (!context.mounted) return;
              ScaffoldMessenger.of(context)
                  .showSnackBar(SnackBar(content: Text('导出失败：$error')));
            }
          },
          child: const Text('导出'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _enabled ? widget.onRun : null,
          child: const Text('执行'),
        ),
      ],
    );
  }

  Widget _row(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    ),
  );
}

class _PlanParamsDialog extends StatefulWidget {
  const _PlanParamsDialog({required this.initialStart});

  final DateTime initialStart;

  @override
  State<_PlanParamsDialog> createState() => _PlanParamsDialogState();
}

class _PlanParamsDialogState extends State<_PlanParamsDialog> {
  late DateTime _start = widget.initialStart;
  final TextEditingController _days = TextEditingController(text: '0');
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
            decoration: const InputDecoration(labelText: '天数（0=按资料量自动）'),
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
            'days': int.tryParse(_days.text.trim()) ?? 0,
            'hours': double.tryParse(_hours.text.trim()) ?? 2,
          }),
          child: const Text('开始排期'),
        ),
      ],
    );
  }
}
