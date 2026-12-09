import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../rag/diary_segmenter.dart';
import '../rag/study_planner.dart';
import '../state/app_scope.dart';
import '../state/app_state.dart';
import '../ui/widgets.dart';

/// 分词导入 / 学习计划：文件夹多格式资料 → 模型切分或排期 → 预览（逐条勾选/编辑）→ 导入。
///
/// 日记切分：新建库导入（沿用 v2.7）；学习计划：导入**当前库**的未来日期任务体条目。
class SegmentPage extends StatefulWidget {
  const SegmentPage({super.key});

  @override
  State<SegmentPage> createState() => _SegmentPageState();
}

class _SegmentPageState extends State<SegmentPage> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _days = TextEditingController(text: '7');
  final TextEditingController _hours = TextEditingController(text: '2');
  String? _folder;
  SegmentPlan? _plan;
  bool _busy = false;
  String _status = '';
  String? _error;

  /// 0 = 日记切分（新建库）；1 = 学习计划（当前库）。
  int _mode = 0;
  DateTime _start = DateTime.now();
  final Set<int> _selected = <int>{};
  final Map<int, SegmentDay> _edited = <int, SegmentDay>{};

  @override
  void dispose() {
    _name.dispose();
    _days.dispose();
    _hours.dispose();
    super.dispose();
  }

  Future<void> _pick(AppState state) async {
    final dir = await state.pickDirectory(title: '选择资料文件夹');
    if (dir == null || !mounted) return;
    setState(() {
      _folder = dir;
      _plan = null;
      _error = null;
      _status = '';
      _selected.clear();
      _edited.clear();
      _name.text = p.basename(dir);
    });
  }

  Future<void> _pickStart() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    setState(() => _start = picked);
  }

  Future<void> _analyze(AppState state) async {
    final folder = _folder;
    if (folder == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = _mode == 0 ? '正在读取资料并调用分词模型…' : '正在读取资料并排期…';
    });
    try {
      final plan = _mode == 0
          ? await state.planSegmentation(folder)
          : await state.planStudy(
              folder,
              StudyPlanParams(
                startDate: _start,
                days: int.tryParse(_days.text.trim()) ?? 7,
                hoursPerDay: double.tryParse(_hours.text.trim()) ?? 2,
              ),
            );
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _selected
          ..clear()
          ..addAll(List<int>.generate(plan.days.length, (i) => i));
        _edited.clear();
        _status = _mode == 0
            ? '切分完成：${plan.days.length} 天'
            : '排期完成：${plan.days.length} 天';
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<SegmentDay> _chosenDays() {
    final plan = _plan;
    if (plan == null) return const <SegmentDay>[];
    final indices = _selected.toList()..sort();
    return <SegmentDay>[
      for (final i in indices)
        if (i >= 0 && i < plan.days.length) _edited[i] ?? plan.days[i],
    ];
  }

  Future<void> _editDay(int index) async {
    final plan = _plan;
    if (plan == null) return;
    final day = _edited[index] ?? plan.days[index];
    final dateCtrl = TextEditingController(
      text:
          '${day.date.year}-${day.date.month.toString().padLeft(2, '0')}-'
          '${day.date.day.toString().padLeft(2, '0')}',
    );
    final titleCtrl = TextEditingController(text: day.title);
    final bodyCtrl = TextEditingController(text: day.body);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('编辑这一天'),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: dateCtrl,
                decoration: const InputDecoration(labelText: '日期 YYYY-MM-DD'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: '标题'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: bodyCtrl,
                maxLines: 10,
                decoration: const InputDecoration(labelText: '正文 Markdown'),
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
    if (saved == true && mounted) {
      final match = RegExp(
        r'^(\d{4})-(\d{2})-(\d{2})$',
      ).firstMatch(dateCtrl.text.trim());
      if (match == null) {
        setState(() => _error = '日期格式必须是 YYYY-MM-DD');
      } else {
        setState(() {
          _edited[index] = SegmentDay(
            date: DateTime(
              int.parse(match.group(1)!),
              int.parse(match.group(2)!),
              int.parse(match.group(3)!),
            ),
            title: titleCtrl.text.trim().isEmpty ? day.title : titleCtrl.text.trim(),
            body: bodyCtrl.text,
            tags: day.tags,
            attachments: day.attachments,
            notes: day.notes,
          );
          _error = null;
        });
      }
    }
    dateCtrl.dispose();
    titleCtrl.dispose();
    bodyCtrl.dispose();
  }

  Future<void> _import(AppState state) async {
    final plan = _plan;
    final folder = _folder;
    if (plan == null || folder == null || _busy) return;
    final days = _chosenDays();
    if (days.isEmpty) {
      setState(() => _error = '至少勾选一天');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _status = _mode == 0 ? '正在新建库并导入…' : '正在导入当前库…';
    });
    try {
      if (_mode == 0) {
        final name = _name.text.trim();
        if (name.isEmpty) {
          setState(() {
            _busy = false;
            _error = '新库名称不能为空';
          });
          return;
        }
        final result = await state.importSegmentPlan(
          SegmentPlan(days: days, warnings: plan.warnings),
          sourceDirectory: folder,
          libraryName: name,
        );
        if (!mounted) return;
        await _doneDialog(
          '已新建库「$name」并切换过去。\n导入 ${result.imported} 篇'
          '${result.skipped > 0 ? '，跳过 ${result.skipped} 篇' : ''}。',
        );
      } else {
        final imported = await state.importPlanDays(
          days,
          sourceDirectory: folder,
        );
        if (!mounted) return;
        await state.refresh();
        if (!mounted) return;
        await _doneDialog('已导入当前库 $imported 天学习计划（未来日期条目）。');
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on Object catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _doneDialog(String message) => showDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('导入完成'),
      content: Text(message),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: const Text('好'),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final theme = Theme.of(context);
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(
        title: Text(_mode == 0 ? '分词导入' : '学习计划'),
        centerTitle: false,
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SegmentedButton<int>(
                      segments: const <ButtonSegment<int>>[
                        ButtonSegment<int>(
                          value: 0,
                          label: Text('日记切分'),
                          icon: Icon(Icons.call_split, size: 16),
                        ),
                        ButtonSegment<int>(
                          value: 1,
                          label: Text('学习计划'),
                          icon: Icon(Icons.school_outlined, size: 16),
                        ),
                      ],
                      selected: <int>{_mode},
                      onSelectionChanged: (value) {
                        setState(() {
                          _mode = value.first;
                          _plan = null;
                          _selected.clear();
                          _edited.clear();
                          _error = null;
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            _folder ?? '先选一个资料文件夹（md/txt/pdf/docx/html…）',
                            style: theme.textTheme.bodyMedium,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => _pick(state),
                          icon: const Icon(Icons.folder_open, size: 18),
                          label: const Text('选择文件夹'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (_mode == 1) ...<Widget>[
                      Row(
                        children: <Widget>[
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _pickStart,
                            icon: const Icon(Icons.event, size: 16),
                            label: Text(
                              '起始 ${_start.year}-${_start.month.toString().padLeft(2, '0')}-'
                              '${_start.day.toString().padLeft(2, '0')}',
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 70,
                            child: TextField(
                              controller: _days,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                isDense: true,
                                labelText: '天数',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 90,
                            child: TextField(
                              controller: _hours,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                isDense: true,
                                labelText: '小时/天',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                    ],
                    Row(
                      children: <Widget>[
                        if (_mode == 0) ...<Widget>[
                          SizedBox(
                            width: 96,
                            child: Text('新库名称', style: theme.textTheme.labelMedium),
                          ),
                          Expanded(
                            child: TextField(
                              controller: _name,
                              decoration: const InputDecoration(
                                isDense: true,
                                hintText: '默认用文件夹名',
                                border: OutlineInputBorder(),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                        ] else
                          const Spacer(),
                        FilledButton.icon(
                          onPressed: _folder == null || _busy
                              ? null
                              : () => _analyze(state),
                          icon: const Icon(Icons.auto_fix_high, size: 18),
                          label: Text(_mode == 0 ? '开始分词' : '开始排期'),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonalIcon(
                          onPressed: plan == null || _busy
                              ? null
                              : () => _import(state),
                          icon: const Icon(Icons.library_add_outlined, size: 18),
                          label: Text(_mode == 0 ? '确认导入' : '导入当前库'),
                        ),
                      ],
                    ),
                    if (_status.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        _status,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (_busy) ...<Widget>[
                      const SizedBox(height: 8),
                      const LinearProgressIndicator(minHeight: 3),
                    ],
                    if (_error != null) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: plan == null
                ? EmptyState(
                    icon: _mode == 0 ? Icons.call_split : Icons.school_outlined,
                    title: _mode == 0 ? '还没有分词结果' : '还没有学习计划',
                    description: _mode == 0
                        ? '选文件夹 → 开始分词 → 勾选/编辑 → 确认导入（新建库）'
                        : '选文件夹 → 设起始/天数/投入 → 开始排期 → 勾选/编辑 → 导入当前库',
                  )
                : ListView(
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
                    children: <Widget>[
                      Text(
                        '${plan.days.length} 天 · 已选 ${_selected.length}'
                        ' · ${plan.days.fold<int>(0, (sum, day) => sum + day.chars)} 字'
                        ' · ${plan.attachments} 个附件'
                        '${plan.warnings.isEmpty ? '' : ' · ${plan.warnings.length} 条警告'}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 6),
                      for (final warning in plan.warnings.take(8))
                        Text(
                          '· $warning',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.tertiary,
                          ),
                        ),
                      const Divider(height: 18),
                      for (var i = 0; i < plan.days.length; i++)
                        CheckboxListTile(
                          dense: true,
                          value: _selected.contains(i),
                          onChanged: (value) {
                            setState(() {
                              if (value == true) {
                                _selected.add(i);
                              } else {
                                _selected.remove(i);
                              }
                            });
                          },
                          title: Text(
                            (_edited[i] ?? plan.days[i]).title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${(_edited[i] ?? plan.days[i]).date.month}-'
                            '${(_edited[i] ?? plan.days[i]).date.day}'
                            ' · ${(_edited[i] ?? plan.days[i]).chars} 字'
                            '${(_edited[i] ?? plan.days[i]).tags.isEmpty ? '' : ' · ${(_edited[i] ?? plan.days[i]).tags.join(' / ')}'}'
                            '${_edited.containsKey(i) ? ' · 已编辑' : ''}',
                            style: theme.textTheme.labelSmall,
                          ),
                          secondary: IconButton(
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            tooltip: '编辑这一天',
                            onPressed: () => _editDay(i),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
