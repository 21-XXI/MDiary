import 'dart:convert';

import 'package:flutter/material.dart';

import 'module_spec.dart';

class TodoItem {
  const TodoItem({
    required this.id,
    required this.text,
    this.done = false,
    this.priority = 2,
    this.minutes = 30,
  });

  final String id;
  final String text;
  final bool done;
  final int priority;
  final int minutes;

  TodoItem copyWith({bool? done, String? text, int? priority, int? minutes}) =>
      TodoItem(
        id: id,
        text: text ?? this.text,
        done: done ?? this.done,
        priority: priority ?? this.priority,
        minutes: minutes ?? this.minutes,
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'text': text,
    'done': done,
    'priority': priority,
    'minutes': minutes,
  };

  static TodoItem fromJson(Map<String, dynamic> json) => TodoItem(
    id: '${json['id'] ?? ''}',
    text: '${json['text'] ?? ''}',
    done: json['done'] == true,
    priority: json['priority'] is int ? json['priority']! as int : 2,
    minutes: json['minutes'] is int ? json['minutes']! as int : 30,
  );
}

/// 今日 Todo：勾选/添加/删除/优先级/预计分钟；状态内嵌 md 代码块。
class TodoModule extends ModuleSpec {
  @override
  String get lang => 'mdiary-todo';

  @override
  String get title => '今日 Todo';

  @override
  Object parse(String json) {
    final decoded = jsonDecode(json);
    if (decoded is! Map || decoded['items'] is! List) {
      throw ModuleParseException('需要 {"items":[...]}');
    }
    return <TodoItem>[
      for (final item in decoded['items']! as List)
        if (item is Map<String, dynamic>) TodoItem.fromJson(item),
    ];
  }

  @override
  String serialize(Object state) => jsonEncode(<String, Object?>{
    'items': <Object?>[for (final item in state as List<TodoItem>) item.toJson()],
  });

  @override
  Widget build(
    BuildContext context,
    Object state,
    void Function(String newJson)? onChanged,
  ) => _TodoWidget(items: state as List<TodoItem>, onChanged: onChanged);
}

class _TodoWidget extends StatelessWidget {
  const _TodoWidget({required this.items, required this.onChanged});

  final List<TodoItem> items;
  final void Function(String newJson)? onChanged;

  bool get editable => onChanged != null;

  void _emit(List<TodoItem> next) => onChanged?.call(
    TodoModule().serialize(next),
  );

  Future<void> _add(BuildContext context) async {
    final text = TextEditingController();
    final minutes = TextEditingController(text: '30');
    var priority = 2;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          title: const Text('添加任务'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: text,
                decoration: const InputDecoration(labelText: '任务'),
              ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      initialValue: priority,
                      decoration: const InputDecoration(labelText: '优先级'),
                      items: const <DropdownMenuItem<int>>[
                        DropdownMenuItem(value: 1, child: Text('P1 高')),
                        DropdownMenuItem(value: 2, child: Text('P2 中')),
                        DropdownMenuItem(value: 3, child: Text('P3 低')),
                      ],
                      onChanged: (v) =>
                          setDialogState(() => priority = v ?? 2),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 90,
                    child: TextField(
                      controller: minutes,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: '分钟'),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    final label = text.text.trim();
    final mins = int.tryParse(minutes.text.trim()) ?? 30;
    if (saved != true || label.isEmpty) return;
    _emit(<TodoItem>[
      ...items,
      TodoItem(
        id: DateTime.now().microsecondsSinceEpoch.toString(),
        text: label,
        priority: priority,
        minutes: mins,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final done = items.where((i) => i.done).length;
    final minutes = items.fold<int>(0, (sum, i) => sum + i.minutes);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.checklist, size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text('Todo $done/${items.length}',
                    style: theme.textTheme.titleSmall),
                const Spacer(),
                Text('$minutes 分钟', style: theme.textTheme.labelSmall),
                if (editable) ...<Widget>[
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: '添加任务',
                    icon: const Icon(Icons.add, size: 18),
                    onPressed: () => _add(context),
                  ),
                ],
              ],
            ),
            for (final item in items)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: item.done,
                onChanged: editable
                    ? (v) => _emit(<TodoItem>[
                          for (final i in items)
                            if (i.id == item.id) i.copyWith(done: v == true) else i,
                        ])
                    : null,
                title: Text(
                  item.text,
                  style: TextStyle(
                    decoration: item.done ? TextDecoration.lineThrough : null,
                  ),
                ),
                subtitle: Text('P${item.priority} · ${item.minutes} 分钟',
                    style: theme.textTheme.labelSmall),
                secondary: editable
                    ? IconButton(
                        tooltip: '删除',
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () => _emit(<TodoItem>[
                          for (final i in items)
                            if (i.id != item.id) i,
                        ]),
                      )
                    : null,
              ),
            if (items.isEmpty)
              Text('还没有任务', style: theme.textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}
