import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../agent/research.dart';
import '../../rag/agent_config.dart';
import '../../rag/diary_segmenter.dart';
import '../../rag/model_registry.dart';
import '../../rag/study_planner.dart';
import '../../skills/skill_run.dart';
import '../../state/app_state.dart';
import '../../ui/chat_markdown.dart';
import '../settings_page.dart';
import 'assistant_store.dart';

typedef CardUpdate = void Function(Map<String, Object?> payload);
typedef CardAppend = void Function(Map<String, Object?> card);

/// 卡片状态中文化；未知值原样返回，避免吞掉新状态。
String cardStatusText(String status) => switch (status) {
  'running' => '进行中',
  'preview' => '待确认',
  'done' => '已完成',
  'error' => '失败',
  'writing' => '写入中',
  'written' => '已写入',
  'cancelled' => '已取消',
  'stopped' => '已停止',
  '' => '',
  _ => status,
};

/// 工具卡片分发：import / research / distill / settings / answer。
class AssistantCard extends StatelessWidget {
  const AssistantCard({
    super.key,
    required this.state,
    required this.message,
    required this.onUpdate,
    this.onAppendCard,
    this.onAsk,
  });

  final AppState state;
  final AssistantMessage message;
  final CardUpdate onUpdate;

  /// 卡片里「下一步」用：往对话流追加一张新卡片（如资料写完 → 排期）。
  final CardAppend? onAppendCard;

  /// 建议关键词点一下重查。
  final void Function(String command)? onAsk;

  @override
  Widget build(BuildContext context) {
    final card = message.card ?? const <String, Object?>{};
    switch (card['type']) {
      case 'import':
        return ImportCard(state: state, payload: card, onUpdate: onUpdate);
      case 'research':
        return ResearchCard(
          state: state,
          payload: card,
          onUpdate: onUpdate,
          onAppendCard: onAppendCard,
        );
      case 'distill':
        return DistillCard(state: state, payload: card, onUpdate: onUpdate);
      case 'settings':
        return SettingsCard(state: state);
      case 'answer':
        return AnswerCard(state: state, payload: card, onAsk: onAsk);
      case 'progress':
        return ProgressCard(payload: card);
      case 'skill':
        return SkillCard(state: state, payload: card);
      default:
        return Text('未知卡片：${card['type']}');
    }
  }
}

Map<String, Object?> _dayJson(SegmentDay day) => <String, Object?>{
  'date': day.date.toIso8601String(),
  'title': day.title,
  'body': day.body,
  'tags': day.tags,
  'attachments': day.attachments,
  'notes': <Object?>[
    for (final note in day.notes)
      <String, Object?>{'filename': note.filename, 'body': note.body},
  ],
};

SegmentDay _dayFromJson(Map<String, dynamic> json) => SegmentDay(
  date: DateTime.tryParse('${json['date']}') ?? DateTime.now(),
  title: '${json['title'] ?? ''}',
  body: '${json['body'] ?? ''}',
  tags: (json['tags'] is List)
      ? (json['tags']! as List).whereType<String>().toList()
      : const <String>[],
  attachments: (json['attachments'] is List)
      ? (json['attachments']! as List).whereType<String>().toList()
      : const <String>[],
  notes: (json['notes'] is List)
      ? <SegmentNote>[
          for (final note in json['notes']! as List)
            if (note is Map<String, dynamic>)
              SegmentNote(
                filename: '${note['filename'] ?? ''}',
                body: '${note['body'] ?? ''}',
              ),
        ]
      : const <SegmentNote>[],
);

/// 分词/计划导入卡片：running → preview（勾选/编辑）→ done。
class ImportCard extends StatefulWidget {
  const ImportCard({
    super.key,
    required this.state,
    required this.payload,
    required this.onUpdate,
  });

  final AppState state;
  final Map<String, Object?> payload;
  final CardUpdate onUpdate;

  @override
  State<ImportCard> createState() => _ImportCardState();
}

class _ImportCardState extends State<ImportCard> {
  bool _started = false;

  @override
  void initState() {
    super.initState();
    if (widget.payload['status'] == 'running') _run();
  }

  Future<void> _run() async {
    if (_started) return;
    _started = true;
    final folder = '${widget.payload['folder'] ?? ''}';
    final mode = '${widget.payload['mode'] ?? 'plan'}';
    try {
      final plan = mode == 'segment'
          ? await widget.state.planSegmentation(folder)
          : await widget.state.planStudy(
              folder,
              StudyPlanParams(
                startDate:
                    DateTime.tryParse('${widget.payload['start']}') ??
                    DateTime.now(),
                days: (widget.payload['days'] is num)
                    ? (widget.payload['days']! as num).toInt()
                    : 0,
                hoursPerDay: (widget.payload['hours'] is num)
                    ? (widget.payload['hours']! as num).toDouble()
                    : 2,
              ),
            );
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'preview',
        'plan': <Object?>[for (final day in plan.days) _dayJson(day)],
        'selected': <int>[for (var i = 0; i < plan.days.length; i++) i],
        'warnings': plan.warnings,
      });
    } on Object catch (error) {
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'error',
        'error': '$error',
      });
    }
  }

  /// 失败后原地重跑（模型/材料改好后不必重新选文件夹）。
  Future<void> _retry() async {
    _started = false;
    widget.onUpdate(<String, Object?>{
      ...widget.payload,
      'status': 'running',
      'error': null,
    });
    await _run();
  }

  List<SegmentDay> _days() {
    final raw = widget.payload['plan'];
    if (raw is! List) return const <SegmentDay>[];
    final edited = widget.payload['edited'];
    return <SegmentDay>[
      for (var i = 0; i < raw.length; i++)
        if (raw[i] is Map<String, dynamic>)
          _dayFromJson(
            (edited is Map && edited['$i'] is Map<String, dynamic>)
                ? edited['$i']! as Map<String, dynamic>
                : raw[i]! as Map<String, dynamic>,
          ),
    ];
  }

  Future<void> _edit(int index) async {
    final days = _days();
    if (index >= days.length) return;
    final day = days[index];
    final title = TextEditingController(text: day.title);
    final body = TextEditingController(text: day.body);
    final tags = TextEditingController(text: day.tags.join('，'));
    final attachments = TextEditingController(text: day.attachments.join('，'));
    var pickedDate = day.date;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: Text(
            day.date.year == 1970
                ? '编辑「${day.title}」（日期待定）'
                : '编辑 ${day.date.month}-${day.date.day}',
          ),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: dialogContext,
                          initialDate: pickedDate,
                          firstDate: DateTime(1990),
                          lastDate: DateTime(2100),
                        );
                        if (picked != null) {
                          setDialogState(() => pickedDate = picked);
                        }
                      },
                      icon: const Icon(Icons.event, size: 16),
                      label: Text(
                        '日期 ${pickedDate.year}-${pickedDate.month.toString().padLeft(2, '0')}-'
                        '${pickedDate.day.toString().padLeft(2, '0')}',
                      ),
                    ),
                  ),
                  TextField(
                    controller: title,
                    decoration: const InputDecoration(labelText: '标题'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: body,
                    maxLines: 8,
                    decoration: const InputDecoration(labelText: '正文'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: tags,
                    decoration: const InputDecoration(
                      labelText: '标签（逗号分隔）',
                      hintText: '旅行，朋友',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: attachments,
                    decoration: const InputDecoration(
                      labelText: '附件文件名（逗号分隔）',
                      hintText: '西湖.png',
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;
    final edited = <String, Object?>{
      if (widget.payload['edited'] is Map)
        ...(widget.payload['edited']! as Map).cast<String, Object?>(),
    };
    edited['$index'] = _dayJson(
      SegmentDay(
        date: DateTime(pickedDate.year, pickedDate.month, pickedDate.day),
        title: title.text.trim().isEmpty ? day.title : title.text.trim(),
        body: body.text,
        tags: _splitList(tags.text),
        attachments: _splitList(attachments.text),
        notes: day.notes,
      ),
    );
    widget.onUpdate(<String, Object?>{...widget.payload, 'edited': edited});
  }

  static List<String> _splitList(String raw) => <String>[
    for (final item in raw.split(RegExp(r'[,，、;；\n]')))
      if (item.trim().isNotEmpty) item.trim(),
  ];

  Future<void> _confirm() async {
    final days = _days();
    final selected = (widget.payload['selected'] is List)
        ? (widget.payload['selected']! as List).whereType<int>().toList()
        : <int>[];
    final chosen = <SegmentDay>[
      for (final i in selected)
        if (i >= 0 && i < days.length) days[i],
    ];
    if (chosen.isEmpty) return;
    final undatedCount = chosen.where((day) => day.date.year == 1970).length;
    if (undatedCount > 0) {
      for (var i = 0; i < chosen.length; i++) {
        final old = chosen[i];
        if (old.date.year != 1970) continue;
        final picked = await showDatePicker(
          context: context,
          initialDate: DateTime.now(),
          firstDate: DateTime(1990),
          lastDate: DateTime(2100),
          helpText: '给「${old.title}」指定日期',
        );
        if (picked == null || !mounted) return;
        chosen[i] = SegmentDay(
          date: DateTime(picked.year, picked.month, picked.day),
          title: old.title,
          body: old.body,
          tags: old.tags,
          attachments: old.attachments,
          notes: old.notes,
        );
      }
    }
    final folder = '${widget.payload['folder'] ?? ''}';
    final mode = '${widget.payload['mode']}';
    final target = mode == 'segment'
        ? '将新建库「${p.basename(folder)}」并切换过去，原库保留。'
        : '将写入当前库，可在日记列表里看到。';
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('确认导入？'),
        content: Text('$target\n\n共 ${chosen.length} 天。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('导入'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      if (mode == 'segment') {
        await widget.state.importSegmentPlan(
          SegmentPlan(days: chosen, warnings: const <String>[]),
          sourceDirectory: folder,
          libraryName: p.basename(folder),
        );
      } else {
        await widget.state.importPlanDays(chosen, sourceDirectory: folder);
      }
      await widget.state.refresh();
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'done',
        'imported': chosen.length,
      });
    } on Object catch (error) {
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'error',
        'error': '$error',
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = '${widget.payload['status']}';
    final mode = '${widget.payload['mode'] ?? 'plan'}';
    final folder = '${widget.payload['folder'] ?? ''}';
    final days = _days();
    final selected = (widget.payload['selected'] is List)
        ? (widget.payload['selected']! as List).whereType<int>().toSet()
        : <int>{};
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  mode == 'segment' ? Icons.call_split : Icons.school_outlined,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    mode == 'segment' ? '分词导入' : '学习计划',
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                Text(cardStatusText(status), style: theme.textTheme.labelSmall),
              ],
            ),
            Text(
              folder,
              style: theme.textTheme.labelSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              mode == 'segment'
                  ? '目标：新建库「${p.basename(folder)}」并切换过去'
                  : '目标：写入当前库',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (status == 'running')
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: LinearProgressIndicator(minHeight: 3),
              ),
            if (status == 'error')
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '${widget.payload['error']}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                  TextButton(onPressed: _retry, child: const Text('重试')),
                ],
              ),
            if (status == 'preview') ...<Widget>[
              if (widget.payload['warnings'] is List &&
                  (widget.payload['warnings']! as List).isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '提示：${(widget.payload['warnings']! as List).join('；')}',
                    style: theme.textTheme.labelSmall,
                  ),
                ),
              for (var i = 0; i < days.length; i++)
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: selected.contains(i),
                  onChanged: (v) {
                    final next = <int>{...selected};
                    if (v == true) {
                      next.add(i);
                    } else {
                      next.remove(i);
                    }
                    widget.onUpdate(<String, Object?>{
                      ...widget.payload,
                      'selected': next.toList()..sort(),
                    });
                  },
                  title: Text(
                    days[i].title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                  subtitle: Text(
                    '${days[i].date.year == 1970 ? '日期待定' : '${days[i].date.month}-${days[i].date.day}'}'
                    ' · ${days[i].chars} 字',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: days[i].date.year == 1970
                          ? theme.colorScheme.error
                          : null,
                    ),
                  ),
                  secondary: IconButton(
                    icon: const Icon(Icons.edit_outlined, size: 16),
                    onPressed: () => _edit(i),
                  ),
                ),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  onPressed: _confirm,
                  child: Text('确认导入 ${selected.length} 天'),
                ),
              ),
            ],
            if (status == 'done')
              Text(
                '已导入 ${widget.payload['imported']} 天',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 蒸馏卡片：开关 → 生成预览 → 确认保存。
class DistillCard extends StatelessWidget {
  const DistillCard({
    super.key,
    required this.state,
    required this.payload,
    required this.onUpdate,
  });

  final AppState state;
  final Map<String, Object?> payload;
  final CardUpdate onUpdate;

  Future<void> _preview() async {
    onUpdate(<String, Object?>{...payload, 'status': 'running'});
    try {
      final markdown = await state.previewSkill();
      onUpdate(<String, Object?>{
        ...payload,
        'status': 'preview',
        'markdown': markdown,
      });
    } on Object catch (error) {
      onUpdate(<String, Object?>{
        ...payload,
        'status': 'error',
        'error': '$error',
      });
    }
  }

  Future<void> _save() async {
    try {
      final saved = await state.saveSkill('${payload['markdown'] ?? ''}');
      final name = p.basename(saved.directory);
      state.setMemorySkill(name);
      onUpdate(<String, Object?>{
        ...payload,
        'status': 'done',
        'savedName': name,
      });
    } on Object catch (error) {
      onUpdate(<String, Object?>{
        ...payload,
        'status': 'error',
        'error': '$error',
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = '${payload['status'] ?? 'idle'}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.auto_fix_high,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Text('蒸馏 skill', style: theme.textTheme.titleSmall),
                const Spacer(),
                Text(cardStatusText(status), style: theme.textTheme.labelSmall),
              ],
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: state.skillEnabled,
              onChanged: state.setSkillEnabled,
              title: const Text('启用蒸馏'),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: state.skillLocalEnabled,
              onChanged: state.setSkillLocalEnabled,
              title: const Text('允许本地模型蒸馏'),
            ),
            if (status == 'running')
              const LinearProgressIndicator(minHeight: 3),
            if (status == 'error')
              Text(
                '${payload['error']}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            if (status == 'preview') ...<Widget>[
              Container(
                constraints: const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  child: ChatMarkdown(
                    '${payload['markdown'] ?? ''}',
                    baseStyle: theme.textTheme.bodySmall,
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  onPressed: _save,
                  child: const Text('确认保存'),
                ),
              ),
            ],
            if (status == 'done')
              Text(
                '已保存并切换为当前角色：${payload['savedName'] ?? ''}',
                style: theme.textTheme.labelMedium,
              ),
            if (status == 'idle' || status == 'error')
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  onPressed: state.skillEnabled ? _preview : null,
                  child: const Text('生成预览'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 设置卡片：角色→模型、权限/联网/步数，写 state 立即生效。
class SettingsCard extends StatelessWidget {
  const SettingsCard({super.key, required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final registry = state.modelRegistry;
    final config = state.agentConfig;
    final skills = state.skillNames;
    final selection = state.memorySkillSelection;
    final personaValue =
        selection == AppState.memoryPlain ||
            selection == AppState.memoryModelPreset ||
            selection == AppState.memoryLatestSkill ||
            skills.contains(selection)
        ? selection
        : AppState.memoryLatestSkill;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('助手设置', style: theme.textTheme.titleSmall),
            const SizedBox(height: 4),
            Row(
              children: <Widget>[
                SizedBox(
                  width: 80,
                  child: Text('对话角色', style: theme.textTheme.labelSmall),
                ),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    isDense: true,
                    initialValue: personaValue,
                    decoration: const InputDecoration(
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: <DropdownMenuItem<String>>[
                      const DropdownMenuItem<String>(
                        value: AppState.memoryPlain,
                        child: Text('纯对话'),
                      ),
                      const DropdownMenuItem<String>(
                        value: AppState.memoryModelPreset,
                        child: Text('模型默认预设'),
                      ),
                      const DropdownMenuItem<String>(
                        value: AppState.memoryLatestSkill,
                        child: Text('最新蒸馏的人设'),
                      ),
                      for (final name in skills)
                        DropdownMenuItem<String>(
                          value: name,
                          child: Text(name),
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) state.setMemorySkill(value);
                    },
                  ),
                ),
              ],
            ),
            Text(
              '蒸馏出的人设都在这里，可切换任意角色；纯对话不注入人设。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            for (final role in <ModelRole>[
              ModelRole.chat,
              ModelRole.generate,
              ModelRole.segment,
              ModelRole.memory,
              ModelRole.plan,
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  children: <Widget>[
                    SizedBox(
                      width: 80,
                      child: Text(
                        role.label,
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        isDense: true,
                        initialValue: registry.roleProfiles[role] ?? '__none__',
                        decoration: const InputDecoration(
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        items: <DropdownMenuItem<String>>[
                          const DropdownMenuItem<String>(
                            value: '__none__',
                            child: Text('未设置'),
                          ),
                          for (final profile in registry.profiles)
                            DropdownMenuItem<String>(
                              value: profile.id,
                              child: Text(profile.name),
                            ),
                        ],
                        onChanged: (value) => state.setRoleProfile(
                          role,
                          value == null || value == '__none__' ? null : value,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Text(
              '权限档位：一键批量设下面的域开关；预算、授权目录与硬规则不受影响。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 4),
            SegmentedButton<AgentPreset>(
              segments: const <ButtonSegment<AgentPreset>>[
                ButtonSegment<AgentPreset>(
                  value: AgentPreset.readOnly,
                  label: Text('只读陪聊'),
                ),
                ButtonSegment<AgentPreset>(
                  value: AgentPreset.standard,
                  label: Text('标准助手'),
                ),
                ButtonSegment<AgentPreset>(
                  value: AgentPreset.full,
                  label: Text('完全体'),
                ),
              ],
              selected: <AgentPreset>{
                if (agentPresetOf(config) != AgentPreset.custom)
                  agentPresetOf(config),
              },
              onSelectionChanged: (selection) => state.setAgentConfig(
                applyAgentPreset(config, selection.first),
              ),
            ),
            if (agentPresetOf(config) == AgentPreset.custom)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '当前：自定义（手动改过开关）',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            const SizedBox(height: 6),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowReadSkill,
              onChanged: (v) =>
                  state.setAgentConfig(config.copyWith(allowReadSkill: v)),
              title: const Text('读取人设（蒸馏 skill）'),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowWebSearch,
              onChanged: (v) =>
                  state.setAgentConfig(config.copyWith(allowWebSearch: v)),
              title: const Text('联网搜索'),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.logEnabled,
              onChanged: (v) =>
                  state.setAgentConfig(config.copyWith(logEnabled: v)),
              title: const Text('运行日志'),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowAppCommands,
              onChanged: (v) =>
                  state.setAgentConfig(config.copyWith(allowAppCommands: v)),
              title: const Text('软件命令（检索/日报/灵魂/状态）'),
              subtitle: const Text(
                '与 CLI、MCP 同一套命令：app_search / app_reindex / app_daily / '
                'app_report / app_soul / app_skill / app_status',
                style: TextStyle(fontSize: 11),
              ),
            ),
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: const Text('普通对话直接调用工具'),
              subtitle: const Text(
                '自动：问答角色是云端模型时开、内置引擎时关（小模型 JSON 协议不稳）；'
                '开启后每次工具调用仍会确认',
                style: TextStyle(fontSize: 11),
              ),
            ),
            SegmentedButton<String>(
              segments: const <ButtonSegment<String>>[
                ButtonSegment<String>(value: 'auto', label: Text('自动')),
                ButtonSegment<String>(value: 'on', label: Text('强制开')),
                ButtonSegment<String>(value: 'off', label: Text('强制关')),
              ],
              selected: <String>{config.toolChatMode},
              onSelectionChanged: (selection) => state.setAgentConfig(
                config.copyWith(toolChatMode: selection.first),
              ),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowRunSkillScripts,
              onChanged: (v) => state.setAgentConfig(
                config.copyWith(allowRunSkillScripts: v),
              ),
              title: const Text('允许执行技能脚本'),
              subtitle: const Text(
                '外部技能里的 .ps1/.py；执行前显示命令并确认，'
                '可勾选「允许并记住」（技能内容变更后需重新确认）',
                style: TextStyle(fontSize: 11),
              ),
            ),
            if (state.skillRegistry.grantCount > 0)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    state.skillRegistry.clearGrants();
                    state.refreshSkills(createDirs: false);
                  },
                  icon: const Icon(Icons.lock_reset, size: 16),
                  label: Text('清除已记住的技能授权（${state.skillRegistry.grantCount}）'),
                ),
              ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowSkillNetwork,
              onChanged: (v) =>
                  state.setAgentConfig(config.copyWith(allowSkillNetwork: v)),
              title: const Text('允许技能联网'),
              subtitle: const Text(
                '仅对 manifest 里 network: true 的技能生效，执行前会提示',
                style: TextStyle(fontSize: 11),
              ),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowSkillDraftWrite,
              onChanged: (v) => state.setAgentConfig(
                config.copyWith(allowSkillDraftWrite: v),
              ),
              title: const Text('允许技能草稿写入日记'),
              subtitle: const Text(
                '脚本和提示词只产出草稿，逐条预览确认后才入库',
                style: TextStyle(fontSize: 11),
              ),
            ),
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowFsExport,
              onChanged: (v) =>
                  state.setAgentConfig(config.copyWith(allowFsExport: v)),
              title: const Text('允许导出到磁盘'),
              subtitle: const Text(
                '只在下面列出的目录里写文件',
                style: TextStyle(fontSize: 11),
              ),
            ),
            if (config.allowFsExport) ...<Widget>[
              for (final root in config.exportRoots)
                Row(
                  children: <Widget>[
                    const Icon(Icons.folder_outlined, size: 16),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        root,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    IconButton(
                      tooltip: '移除',
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () =>
                          state.setAgentConfig(config.withoutExportRoot(root)),
                    ),
                  ],
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () async {
                    final picked = await state.pickDirectory(title: '选择导出目录');
                    if (picked == null || picked.trim().isEmpty) return;
                    state.setAgentConfig(config.withExportRoot(picked.trim()));
                  },
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('添加导出目录'),
                ),
              ),
            ],
            Row(
              children: <Widget>[
                Text('步数上限', style: theme.textTheme.labelSmall),
                Expanded(
                  child: Slider(
                    value: config.maxSteps.toDouble(),
                    min: 1,
                    max: 12,
                    divisions: 11,
                    label: '${config.maxSteps}',
                    onChanged: (v) => state.setAgentConfig(
                      config.copyWith(maxSteps: v.round()),
                    ),
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
                ),
                icon: const Icon(Icons.tune, size: 16),
                label: const Text('完整设置页'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 外部技能的结果卡片：输出、耗时、草稿与入库。
class SkillCard extends StatelessWidget {
  const SkillCard({super.key, required this.state, required this.payload});

  final AppState state;
  final Map<String, Object?> payload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = '${payload['status'] ?? ''}';
    final output = '${payload['output'] ?? ''}';
    final drafts = payload['drafts'] is List
        ? (payload['drafts']! as List).whereType<Map>().toList()
        : const <Map>[];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.auto_awesome,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${payload['name'] ?? '技能'}',
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                Text(
                  cardStatusText(status),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: status == 'error'
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if ('${payload['message'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${payload['message']}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: status == 'error'
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (output.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: SingleChildScrollView(
                  child: ChatMarkdown(
                    output,
                    baseStyle: theme.textTheme.bodySmall,
                  ),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: output)),
                  icon: const Icon(Icons.copy, size: 14),
                  label: const Text('复制'),
                ),
              ),
            ],
            for (final draft in drafts)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '${draft['title'] ?? '草稿'}',
                      style: theme.textTheme.labelLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${draft['body'] ?? ''}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: DateTime.now(),
                            firstDate: DateTime(1990),
                            lastDate: DateTime(2100),
                          );
                          if (picked == null) return;
                          try {
                            final count = await state.importSkillDraft(
                              SkillDraft(
                                title: '${draft['title'] ?? '技能草稿'}',
                                body: '${draft['body'] ?? ''}',
                              ),
                              date: picked,
                            );
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('已写入 $count 篇日记')),
                              );
                            }
                          } on Object catch (error) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('写入失败：$error')),
                              );
                            }
                          }
                        },
                        child: const Text('存入日记'),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 工具循环的实时进度：第几步、调了什么、是否成功；结束保留为执行记录。
class ProgressCard extends StatelessWidget {
  const ProgressCard({super.key, required this.payload});

  final Map<String, Object?> payload;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = '${payload['status'] ?? ''}';
    final steps = payload['steps'] is List
        ? (payload['steps']! as List).whereType<Map>().toList()
        : const <Map>[];
    final running = status == 'running';
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                if (running)
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    status == 'error'
                        ? Icons.error_outline
                        : (status == 'stopped'
                              ? Icons.stop_circle_outlined
                              : Icons.check_circle_outline),
                    size: 16,
                    color: status == 'error'
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                  ),
                const SizedBox(width: 6),
                Text(
                  running ? '执行中' : '执行记录',
                  style: theme.textTheme.labelLarge,
                ),
                const Spacer(),
                Text(
                  cardStatusText(status),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: status == 'error'
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if ('${payload['text'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${payload['text']}',
                  style: theme.textTheme.labelSmall,
                ),
              ),
            for (final step in steps.take(8))
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  '第 ${step['step']} 步 · ${step['tool']} · '
                  '${step['ok'] == true ? '成功' : '失败'} · ${step['ms']}ms',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 工具循环/检索回答卡片：正文 + 来源 chips（点击跳日记）。
class AnswerCard extends StatelessWidget {
  const AnswerCard({
    super.key,
    required this.state,
    required this.payload,
    this.onAsk,
  });

  final AppState state;
  final Map<String, Object?> payload;
  final void Function(String command)? onAsk;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sources = (payload['sources'] is List)
        ? (payload['sources']! as List).whereType<Map<String, dynamic>>()
        : const <Map<String, dynamic>>[];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: ChatMarkdown(
                    '${payload['text'] ?? ''}',
                    baseStyle: theme.textTheme.bodySmall,
                  ),
                ),
                IconButton(
                  tooltip: '复制回答',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.copy, size: 14),
                  onPressed: () async {
                    await Clipboard.setData(
                      ClipboardData(text: '${payload['text'] ?? ''}'),
                    );
                  },
                ),
              ],
            ),
            if ('${payload['trace'] ?? ''}'.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${payload['trace']}',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (sources.isNotEmpty)
              Wrap(
                spacing: 6,
                children: <Widget>[
                  for (final source in sources)
                    ActionChip(
                      label: Text('${source['label'] ?? ''}'),
                      onPressed: () {
                        final entry = state.entryRepo.findById(
                          '${source['entryId'] ?? ''}',
                        );
                        if (entry != null) state.select(entry);
                      },
                    ),
                ],
              ),
            if (payload['suggestions'] is List &&
                (payload['suggestions']! as List).isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    '试试：',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  for (final word in payload['suggestions']! as List)
                    ActionChip(
                      visualDensity: VisualDensity.compact,
                      label: Text('$word'),
                      onPressed: onAsk == null
                          ? null
                          : () => onAsk!('/问 $word'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 「找资料」卡片：搜索/抓正文（running）→ 预览（先看后写）→ 写入 → 可接着排期。
///
/// 目录授权在面板里就做掉；这里再校验一次，越权直接拒绝，绝不落盘。
class ResearchCard extends StatefulWidget {
  const ResearchCard({
    super.key,
    required this.state,
    required this.payload,
    required this.onUpdate,
    this.onAppendCard,
  });

  final AppState state;
  final Map<String, Object?> payload;
  final CardUpdate onUpdate;
  final CardAppend? onAppendCard;

  @override
  State<ResearchCard> createState() => _ResearchCardState();
}

class _ResearchCardState extends State<ResearchCard> {
  bool _started = false;
  final ResearchService _service = ResearchService();

  String get _folder => '${widget.payload['folder'] ?? ''}';

  List<MaterialDraft> _drafts() {
    final raw = widget.payload['drafts'];
    if (raw is! List) return const <MaterialDraft>[];
    return <MaterialDraft>[
      for (final item in raw)
        if (item is Map)
          MaterialDraft.fromJson(Map<String, Object?>.from(item)),
    ];
  }

  @override
  void initState() {
    super.initState();
    if (widget.payload['status'] == 'running') _collect();
  }

  Future<void> _collect() async {
    if (_started) return;
    _started = true;
    final topic = '${widget.payload['topic'] ?? ''}'.trim();
    try {
      final drafts = await _service.collect(
        topic,
        k: widget.payload['k'] is num
            ? (widget.payload['k']! as num).toInt()
            : 3,
        perDocChars: 1000,
      );
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'preview',
        'drafts': <Object?>[for (final draft in drafts) draft.toJson()],
      });
    } on Object catch (error) {
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'error',
        'error': '$error',
      });
    }
  }

  Future<void> _write() async {
    final drafts = _drafts();
    if (drafts.isEmpty) return;
    if (!widget.state.agentConfig.canExportTo(_folder)) {
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'error',
        'error': '目录未授权：$_folder（到「设置」里添加导出目录后再试）',
      });
      return;
    }
    widget.onUpdate(<String, Object?>{...widget.payload, 'status': 'writing'});
    try {
      final files = await _service.write(drafts, _folder);
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'written',
        'files': files,
      });
      if (!mounted) return;
      final plan = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('资料已写入'),
          content: Text('共 ${files.length} 篇，存在：\n$_folder\n\n要现在排成学习计划吗？'),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('排计划'),
            ),
          ],
        ),
      );
      if (plan == true && mounted) _plan();
    } on Object catch (error) {
      widget.onUpdate(<String, Object?>{
        ...widget.payload,
        'status': 'error',
        'error': '写入失败：$error',
      });
    }
  }

  void _cancel() {
    widget.onUpdate(<String, Object?>{
      ...widget.payload,
      'status': 'cancelled',
      'files': const <String>[],
    });
  }

  void _plan() {
    widget.onAppendCard?.call(<String, Object?>{
      'type': 'import',
      'mode': 'plan',
      'folder': _folder,
      'days': 0,
      'hours': 2,
      'start': DateTime.now().toIso8601String(),
      'status': 'running',
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = '${widget.payload['status'] ?? ''}';
    final drafts = _drafts();
    final files = widget.payload['files'] is List
        ? (widget.payload['files']! as List).whereType<String>().toList()
        : const <String>[];
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.travel_explore,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '找资料 · ${widget.payload['topic'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                Text(cardStatusText(status), style: theme.textTheme.labelSmall),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              _folder,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall,
            ),
            if (status == 'running' || status == 'writing') ...<Widget>[
              const SizedBox(height: 6),
              const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 4),
              Text(
                status == 'running' ? '正在搜索并抓正文……' : '正在写入……',
                style: theme.textTheme.labelSmall,
              ),
            ],
            if (status == 'preview') ...<Widget>[
              const SizedBox(height: 6),
              for (final draft in drafts)
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '${draft.fileName} · ${draft.chars} 字',
                        style: theme.textTheme.labelMedium,
                      ),
                      if (draft.note.isNotEmpty)
                        Text(
                          draft.note,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.error,
                          ),
                        ),
                    ],
                  ),
                ),
              const SizedBox(height: 2),
              Text(
                '确认前不会写盘；共 ${drafts.length} 篇',
                style: theme.textTheme.labelSmall,
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(onPressed: _cancel, child: const Text('取消')),
                  const SizedBox(width: 4),
                  FilledButton(
                    onPressed: _write,
                    child: Text('写入 ${drafts.length} 篇'),
                  ),
                ],
              ),
            ],
            if (status == 'written') ...<Widget>[
              const SizedBox(height: 4),
              for (final file in files.take(8))
                Row(
                  children: <Widget>[
                    const Icon(Icons.check_circle_outline, size: 14),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        p.basename(file),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall,
                      ),
                    ),
                  ],
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(onPressed: _plan, child: const Text('接着排 7 天计划')),
                ],
              ),
            ],
            if (status == 'error') ...<Widget>[
              const SizedBox(height: 4),
              Text(
                '${widget.payload['error']}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    _started = false;
                    widget.onUpdate(<String, Object?>{
                      ...widget.payload,
                      'status': 'running',
                      'error': null,
                    });
                    _collect();
                  },
                  child: const Text('重试'),
                ),
              ),
            ],
            if (status == 'cancelled')
              Text('已取消（没有写盘）', style: theme.textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}
