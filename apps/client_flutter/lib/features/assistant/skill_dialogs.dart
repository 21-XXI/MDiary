import 'package:flutter/material.dart';

import '../../skills/skill_manifest.dart';
import '../../skills/skill_run.dart';

/// 参数询问单：每次执行都弹，按上次的值预填。
class SkillParamsSheet extends StatefulWidget {
  const SkillParamsSheet({
    super.key,
    required this.skill,
    required this.initial,
    required this.pickDirectory,
  });

  final SkillManifest skill;
  final Map<String, Object?> initial;
  final Future<String?> Function(String title) pickDirectory;

  @override
  State<SkillParamsSheet> createState() => _SkillParamsSheetState();
}

class _SkillParamsSheetState extends State<SkillParamsSheet> {
  final Map<String, Object?> _values = <String, Object?>{};
  final Map<String, TextEditingController> _controllers =
      <String, TextEditingController>{};
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final param in widget.skill.params) {
      final value = widget.initial[param.key] ?? param.defaultValue;
      if (param.type == 'bool') {
        _values[param.key] = value == true;
      } else if (param.type == 'date') {
        _values[param.key] = value == null ? null : DateTime.tryParse('$value');
      } else if (param.type == 'select') {
        _values[param.key] = value != null && param.options.contains('$value')
            ? '$value'
            : (param.options.isNotEmpty ? param.options.first : '');
      } else if (param.type == 'multi') {
        _values[param.key] = <String>[
          if (value is List)
            for (final item in value)
              if (param.options.contains('$item')) '$item',
        ];
      } else {
        final text = value == null ? '' : '$value';
        _values[param.key] = text;
        _controllers[param.key] = TextEditingController(text: text);
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String _dateText(DateTime? date) => date == null
      ? '选择日期'
      : '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  void _submit() {
    final result = <String, Object?>{};
    for (final param in widget.skill.params) {
      var value = _values[param.key];
      if (param.type == 'text' || param.type == 'folder') {
        value = _controllers[param.key]?.text.trim() ?? '';
      } else if (param.type == 'number') {
        final raw = _controllers[param.key]?.text.trim() ?? '';
        value = num.tryParse(raw) ?? raw;
      } else if (param.type == 'date') {
        final date = value is DateTime ? value : null;
        value = date == null
            ? ''
            : '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
      }
      final empty =
          value == null ||
          (value is String && value.trim().isEmpty) ||
          (value is List && value.isEmpty);
      if (param.required && empty) {
        setState(() => _error = '请填写「${param.label}」');
        return;
      }
      result[param.key] = value;
    }
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.75,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      widget.skill.name,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  Chip(
                    label: Text(widget.skill.kind.label),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ),
            if (widget.skill.description.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  widget.skill.description,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                children: <Widget>[
                  for (final param in widget.skill.params)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _buildField(param),
                    ),
                  if (widget.skill.params.isEmpty)
                    Text('这个技能不需要参数。', style: theme.textTheme.labelSmall),
                ],
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: Text(
                  _error!,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      widget.skill.params.isEmpty
                          ? '将直接进入执行确认'
                          : '共 ${widget.skill.params.length} 项，带 * 为必填',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('取消'),
                  ),
                  const SizedBox(width: 6),
                  FilledButton(onPressed: _submit, child: const Text('下一步')),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildField(SkillParam param) {
    final label = param.required ? '${param.label} *' : param.label;
    switch (param.type) {
      case 'bool':
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(label),
          subtitle: param.help.isEmpty ? null : Text(param.help),
          value: _values[param.key] == true,
          onChanged: (value) => setState(() => _values[param.key] = value),
        );
      case 'select':
        return DropdownButtonFormField<String>(
          initialValue: '${_values[param.key] ?? ''}',
          decoration: InputDecoration(
            labelText: label,
            helperText: param.help.isEmpty ? null : param.help,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          items: <DropdownMenuItem<String>>[
            for (final option in param.options)
              DropdownMenuItem<String>(value: option, child: Text(option)),
          ],
          onChanged: (value) => setState(() => _values[param.key] = value),
        );
      case 'multi':
        final selected = (_values[param.key] is List)
            ? (_values[param.key]! as List).map((item) => '$item').toSet()
            : <String>{};
        return InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            helperText: param.help.isEmpty ? null : param.help,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
          child: Wrap(
            spacing: 6,
            runSpacing: 2,
            children: <Widget>[
              for (final option in param.options)
                FilterChip(
                  label: Text(option),
                  visualDensity: VisualDensity.compact,
                  selected: selected.contains(option),
                  onSelected: (on) {
                    final next = <String>{...selected};
                    if (on) {
                      next.add(option);
                    } else {
                      next.remove(option);
                    }
                    setState(() => _values[param.key] = next.toList());
                  },
                ),
            ],
          ),
        );
      case 'date':
        final date = _values[param.key] is DateTime
            ? _values[param.key]! as DateTime
            : null;
        return Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () async {
              final picked = await showDatePicker(
                context: context,
                initialDate: date ?? DateTime.now(),
                firstDate: DateTime(1990),
                lastDate: DateTime(2100),
              );
              if (picked != null) {
                setState(() => _values[param.key] = picked);
              }
            },
            icon: const Icon(Icons.event, size: 16),
            label: Text('$label：${_dateText(date)}'),
          ),
        );
      case 'folder':
        return Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _controllers[param.key],
                decoration: InputDecoration(
                  labelText: label,
                  helperText: param.help.isEmpty ? null : param.help,
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ),
            IconButton(
              tooltip: '选择目录',
              icon: const Icon(Icons.folder_open, size: 18),
              onPressed: () async {
                final picked = await widget.pickDirectory('选择目录');
                if (picked != null) {
                  _controllers[param.key]?.text = picked;
                }
              },
            ),
          ],
        );
      case 'number':
        return TextField(
          controller: _controllers[param.key],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: label,
            helperText: param.help.isEmpty ? null : param.help,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        );
      default:
        return TextField(
          controller: _controllers[param.key],
          decoration: InputDecoration(
            labelText: label,
            helperText: param.help.isEmpty ? null : param.help,
            border: const OutlineInputBorder(),
            isDense: true,
          ),
        );
    }
  }
}

/// 执行确认：命令、目录、数据、写入、联网，一次看全。
/// 脚本技能可勾「允许并记住」：内容不变时后续免确认（内容哈希失效后重新弹）。
Future<SkillConfirmReply> showSkillConfirm(
  BuildContext context,
  SkillConfirmRequest request,
) async {
  final theme = Theme.of(context);
  var remember = false;
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        title: Text('执行「${request.skill.name}」？'),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (request.argv.isNotEmpty) ...<Widget>[
                  const Text('将执行'),
                  SelectableText(
                    request.commandLine,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '工作目录：${request.cwd}',
                    style: theme.textTheme.labelSmall,
                  ),
                ],
                if (request.modelLabel.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '本次使用：${request.modelLabel}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: request.modelLabel.startsWith('云端')
                            ? theme.colorScheme.error
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (request.dataLabels.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      '会读取：${request.dataLabels.join('、')}',
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    request.writesDraft ? '会写入：草稿（确认后才入库）' : '会写入：无',
                    style: theme.textTheme.labelSmall,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    request.network ? '会联网：是' : '会联网：否',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: request.network
                          ? theme.colorScheme.error
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                if (request.skill.isScript)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(
                      '脚本以当前用户权限运行，确认前请核对命令与目录。',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                if (request.skill.isScript)
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: remember,
                    onChanged: (v) =>
                        setDialogState(() => remember = v ?? false),
                    title: const Text('允许并记住这个技能'),
                    subtitle: const Text(
                      '技能内容不变时后续免确认；改动后需重新确认',
                      style: TextStyle(fontSize: 11),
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
            child: Text(request.skill.isScript ? '确认执行' : '运行'),
          ),
        ],
      ),
    ),
  );
  return SkillConfirmReply(approved: result == true, remember: remember);
}
