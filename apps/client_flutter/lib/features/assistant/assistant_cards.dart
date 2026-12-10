import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../agent/research.dart';
import '../../rag/diary_segmenter.dart';
import '../../rag/model_registry.dart';
import '../../rag/study_planner.dart';
import '../../state/app_state.dart';
import 'assistant_store.dart';

typedef CardUpdate = void Function(Map<String, Object?> payload);
typedef CardAppend = void Function(Map<String, Object?> card);

/// 工具卡片分发：import / research / distill / settings / answer。
class AssistantCard extends StatelessWidget {
  const AssistantCard({
    super.key,
    required this.state,
    required this.message,
    required this.onUpdate,
    this.onAppendCard,
  });

  final AppState state;
  final AssistantMessage message;
  final CardUpdate onUpdate;

  /// 卡片里「下一步」用：往对话流追加一张新卡片（如资料写完 → 排期）。
  final CardAppend? onAppendCard;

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
        return AnswerCard(state: state, payload: card);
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
                    : 7,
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
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('编辑 ${day.date.month}-${day.date.day}'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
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
            ],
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
    );
    if (saved != true || !mounted) return;
    final edited = <String, Object?>{
      if (widget.payload['edited'] is Map)
        ...(widget.payload['edited']! as Map).cast<String, Object?>(),
    };
    edited['$index'] = _dayJson(
      SegmentDay(
        date: day.date,
        title: title.text.trim().isEmpty ? day.title : title.text.trim(),
        body: body.text,
        tags: day.tags,
        attachments: day.attachments,
        notes: day.notes,
      ),
    );
    widget.onUpdate(<String, Object?>{...widget.payload, 'edited': edited});
  }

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
    final folder = '${widget.payload['folder'] ?? ''}';
    try {
      if ('${widget.payload['mode']}' == 'segment') {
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
                Text(status, style: theme.textTheme.labelSmall),
              ],
            ),
            Text(
              '${widget.payload['folder'] ?? ''}',
              style: theme.textTheme.labelSmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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
                  TextButton(
                    onPressed: _retry,
                    child: const Text('重试'),
                  ),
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
                    '${days[i].date.month}-${days[i].date.day} · ${days[i].chars} 字',
                    style: theme.textTheme.labelSmall,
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
      await state.saveSkill('${payload['markdown'] ?? ''}');
      onUpdate(<String, Object?>{...payload, 'status': 'done'});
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
                Icon(Icons.auto_fix_high, size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text('蒸馏 skill', style: theme.textTheme.titleSmall),
                const Spacer(),
                Text(status, style: theme.textTheme.labelSmall),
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
                  child: SelectableText(
                    '${payload['markdown'] ?? ''}',
                    style: theme.textTheme.bodySmall,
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
              Text('已保存新 skill', style: theme.textTheme.labelMedium),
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
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('助手设置', style: theme.textTheme.titleSmall),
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
                      child: Text(role.label, style: theme.textTheme.labelSmall),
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
            SwitchListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: config.allowReadSkill,
              onChanged: (v) =>
                  state.setAgentConfig(config.copyWith(allowReadSkill: v)),
              title: const Text('读取 skill（记忆人设）'),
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
                      onPressed: () => state.setAgentConfig(
                        config.withoutExportRoot(root),
                      ),
                    ),
                  ],
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () async {
                    final picked = await FilePicker.getDirectoryPath();
                    if (picked == null || picked.trim().isEmpty) return;
                    state.setAgentConfig(
                      config.withExportRoot(picked.trim()),
                    );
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
          ],
        ),
      ),
    );
  }
}

/// 工具循环/检索回答卡片：正文 + 来源 chips（点击跳日记）。
class AnswerCard extends StatelessWidget {
  const AnswerCard({super.key, required this.state, required this.payload});

  final AppState state;
  final Map<String, Object?> payload;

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
            SelectableText(
              '${payload['text'] ?? ''}',
              style: theme.textTheme.bodySmall,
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
            : 5,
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
      'days': 7,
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
                Icon(Icons.travel_explore, size: 16, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '找资料 · ${widget.payload['topic'] ?? ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                Text(status, style: theme.textTheme.labelSmall),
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