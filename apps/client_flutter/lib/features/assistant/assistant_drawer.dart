import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/models.dart';
import '../../rag/agent_loop.dart';
import '../../rag/model_registry.dart';
import '../../state/app_scope.dart';
import '../../state/app_state.dart';
import 'assistant_cards.dart';
import 'assistant_store.dart';

/// Agent 助手：覆盖式右抽屉（rootOverlay），单对话流 + 工具卡片。
class AssistantDrawer {
  AssistantDrawer._();

  static OverlayEntry? _entry;

  static bool get isOpen => _entry != null;

  static void toggle(BuildContext context) {
    if (isOpen) {
      hide();
    } else {
      show(context);
    }
  }

  static void show(BuildContext context) {
    if (isOpen) return;
    final state = AppScope.of(context);
    final overlay = Overlay.of(context, rootOverlay: true);
    _entry = OverlayEntry(
      builder: (_) => _DrawerRoot(state: state, onClose: hide),
    );
    overlay.insert(_entry!);
  }

  static void hide() {
    _entry?.remove();
    _entry = null;
  }
}

class _DrawerRoot extends StatefulWidget {
  const _DrawerRoot({required this.state, required this.onClose});

  final AppState state;
  final VoidCallback onClose;

  @override
  State<_DrawerRoot> createState() => _DrawerRootState();
}

class _DrawerRootState extends State<_DrawerRoot> {
  late final AssistantStore _store = AssistantStore(widget.state.libraryPath);
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _escFocus = FocusNode(debugLabel: 'assistant-esc');
  List<AssistantSession> _sessions = <AssistantSession>[];
  String _sessionId = '';
  List<AssistantMessage> _messages = <AssistantMessage>[];
  bool _busy = false;

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    _store.migrateLegacyChat();
    _sessions = _store.loadSessions();
    if (_sessions.isEmpty) {
      _sessions = <AssistantSession>[_store.createSession(title: '助手')];
    }
    _sessionId = _sessions.first.id;
    _messages = _store.loadMessages(_sessionId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _escFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    _escFocus.dispose();
    super.dispose();
  }

  void _persist() {
    _store.replaceAll(_sessionId, _messages);
    _sessions = _store.loadSessions();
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

  void _switchSession(String id) {
    setState(() {
      _sessionId = id;
      _messages = _store.loadMessages(id);
    });
  }

  void _newSession() {
    final session = _store.createSession();
    setState(() {
      _sessions = _store.loadSessions();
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
    try {
      final answer = await runAgentLoop(
        complete: (prompt) => state.completeForRole(ModelRole.chat, prompt),
        dispatch: (tool, args) async {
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
            default:
              return jsonEncode(<String, Object?>{'error': '未知工具'});
          }
        },
        allowedTools: const <String>{'search_diary', 'get_entry', 'get_soul'},
        question: question,
        maxSteps: state.agentConfig.maxSteps,
      );
      if (!mounted) return;
      _add(
        AssistantMessage(
          role: 'card',
          card: <String, Object?>{
            'type': 'answer',
            'text': answer,
            'sources': sources,
          },
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      _add(AssistantMessage(role: 'assistant', text: '搜问失败：$error'));
    } finally {
      if (mounted) setState(() => _busy = false);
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

  void _onChip(String label) {
    switch (label) {
      case '切分':
        _pickFolderThenCard('segment');
      case '计划':
        _pickFolderThenCard('plan');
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

  void _submit() {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    _input.clear();
    if (text.startsWith('/问 ')) {
      _sendRag(text.substring(4).trim());
    } else if (text.startsWith('/')) {
      _runCommand(text);
    } else {
      _sendPlain(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final width = MediaQuery.of(context).size.width;
    final drawerWidth = width < 500 ? width * 0.92 : 420.0;
    // 监听 AppState：设置卡片/开关等外部变化要驱动卡片重建。
    return ListenableBuilder(
      listenable: state,
      builder: (context, _) => _buildDrawer(context, theme, drawerWidth),
    );
  }

  Widget _buildDrawer(BuildContext context, ThemeData theme, double drawerWidth) {
    return Focus(
      focusNode: _escFocus,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          widget.onClose();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
        children: <Widget>[
          GestureDetector(
            onTap: widget.onClose,
            child: Container(color: Colors.black.withValues(alpha: 0.25)),
          ),
          Positioned(
            top: 0,
            bottom: 0,
            right: 0,
            width: drawerWidth,
            child: Material(
              elevation: 12,
              color: theme.colorScheme.surface,
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 4, 6),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.smart_toy_outlined,
                            size: 18, color: theme.colorScheme.primary),
                        const SizedBox(width: 6),
                        Text('Agent 助手', style: theme.textTheme.titleSmall),
                        const SizedBox(width: 8),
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
                        IconButton(
                          tooltip: '收起（Esc）',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: widget.onClose,
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: _messages.isEmpty
                        ? Center(
                            child: Text(
                              '和助手聊聊，或用下面的快捷操作',
                              style: theme.textTheme.labelSmall,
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
                                  onUpdate: (payload) =>
                                      _updateCard(index, payload),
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
                                  constraints: BoxConstraints(
                                    maxWidth: drawerWidth * 0.85,
                                  ),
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
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: <Widget>[
                        for (final label in <String>['切分', '计划', '蒸馏', '搜问', '设置'])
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
                              hintText: '聊天 / /问 检索问答',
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
