import 'dart:convert';

import 'package:flutter/material.dart';

import 'module_spec.dart';

class ReadingItem {
  const ReadingItem({
    required this.id,
    required this.book,
    this.pageFrom = 0,
    this.pageTo = 0,
    this.pageCurrent = 0,
    this.excerpt = '',
  });

  final String id;
  final String book;
  final int pageFrom;
  final int pageTo;
  final int pageCurrent;
  final String excerpt;

  double get progress {
    if (pageTo <= pageFrom) return 0;
    final value = (pageCurrent - pageFrom) / (pageTo - pageFrom);
    return value.clamp(0, 1).toDouble();
  }

  ReadingItem copyWith({int? pageCurrent, String? excerpt}) => ReadingItem(
    id: id,
    book: book,
    pageFrom: pageFrom,
    pageTo: pageTo,
    pageCurrent: pageCurrent ?? this.pageCurrent,
    excerpt: excerpt ?? this.excerpt,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'book': book,
    'pageFrom': pageFrom,
    'pageTo': pageTo,
    'pageCurrent': pageCurrent,
    'excerpt': excerpt,
  };

  static ReadingItem fromJson(Map<String, dynamic> json) => ReadingItem(
    id: '${json['id'] ?? ''}',
    book: '${json['book'] ?? ''}',
    pageFrom: json['pageFrom'] is int ? json['pageFrom']! as int : 0,
    pageTo: json['pageTo'] is int ? json['pageTo']! as int : 0,
    pageCurrent: json['pageCurrent'] is int ? json['pageCurrent']! as int : 0,
    excerpt: '${json['excerpt'] ?? ''}',
  );
}

/// 每日阅读：进度条/摘录/添加/编辑；状态内嵌 md 代码块。
class ReadingModule extends ModuleSpec {
  @override
  String get lang => 'mdiary-reading';

  @override
  String get title => '每日阅读';

  @override
  Object parse(String json) {
    final decoded = jsonDecode(json);
    if (decoded is! Map || decoded['items'] is! List) {
      throw ModuleParseException('需要 {"items":[...]}');
    }
    return <ReadingItem>[
      for (final item in decoded['items']! as List)
        if (item is Map<String, dynamic>) ReadingItem.fromJson(item),
    ];
  }

  @override
  String serialize(Object state) => jsonEncode(<String, Object?>{
    'items': <Object?>[
      for (final item in state as List<ReadingItem>) item.toJson(),
    ],
  });

  @override
  Widget build(
    BuildContext context,
    Object state,
    void Function(String newJson)? onChanged,
  ) => _ReadingWidget(items: state as List<ReadingItem>, onChanged: onChanged);
}

class _ReadingWidget extends StatelessWidget {
  const _ReadingWidget({required this.items, required this.onChanged});

  final List<ReadingItem> items;
  final void Function(String newJson)? onChanged;

  bool get editable => onChanged != null;

  void _emit(List<ReadingItem> next) =>
      onChanged?.call(ReadingModule().serialize(next));

  Future<void> _edit(BuildContext context, {ReadingItem? existing}) async {
    final book = TextEditingController(text: existing?.book ?? '');
    final from = TextEditingController(text: '${existing?.pageFrom ?? 0}');
    final to = TextEditingController(text: '${existing?.pageTo ?? 0}');
    final current = TextEditingController(text: '${existing?.pageCurrent ?? 0}');
    final excerpt = TextEditingController(text: existing?.excerpt ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(existing == null ? '添加阅读' : '编辑阅读'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: book,
              decoration: const InputDecoration(labelText: '书名'),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: from,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '起页'),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: to,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '止页'),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: TextField(
                    controller: current,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '读到'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: excerpt,
              maxLines: 3,
              decoration: const InputDecoration(labelText: '摘录'),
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
            child: const Text('保存'),
          ),
        ],
      ),
    );
    final label = book.text.trim();
    final f = int.tryParse(from.text.trim()) ?? 0;
    final t = int.tryParse(to.text.trim()) ?? 0;
    final c = int.tryParse(current.text.trim()) ?? 0;
    final ex = excerpt.text.trim();
    if (saved != true || label.isEmpty) return;
    final item = ReadingItem(
      id: existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
      book: label,
      pageFrom: f,
      pageTo: t,
      pageCurrent: c,
      excerpt: ex,
    );
    _emit(<ReadingItem>[
      for (final i in items)
        if (i.id == item.id) item else i,
      if (existing == null) item,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.menu_book_outlined,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text('每日阅读', style: theme.textTheme.titleSmall),
                const Spacer(),
                if (editable)
                  IconButton(
                    tooltip: '添加阅读',
                    icon: const Icon(Icons.add, size: 18),
                    onPressed: () => _edit(context),
                  ),
              ],
            ),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(item.book,
                              style: theme.textTheme.bodyMedium),
                        ),
                        Text(
                          '${item.pageCurrent}/${item.pageTo} 页',
                          style: theme.textTheme.labelSmall,
                        ),
                        if (editable) ...<Widget>[
                          IconButton(
                            tooltip: '编辑',
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            onPressed: () => _edit(context, existing: item),
                          ),
                          IconButton(
                            tooltip: '删除',
                            icon: const Icon(Icons.delete_outline, size: 16),
                            onPressed: () => _emit(<ReadingItem>[
                              for (final i in items)
                                if (i.id != item.id) i,
                            ]),
                          ),
                        ],
                      ],
                    ),
                    LinearProgressIndicator(value: item.progress, minHeight: 4),
                    if (editable)
                      Slider(
                        value: item.pageCurrent
                            .clamp(item.pageFrom, item.pageTo)
                            .toDouble(),
                        min: item.pageFrom.toDouble(),
                        max: item.pageTo.toDouble(),
                        divisions: item.pageTo > item.pageFrom
                            ? item.pageTo - item.pageFrom
                            : 1,
                        onChanged: (v) => _emit(<ReadingItem>[
                          for (final i in items)
                            if (i.id == item.id)
                              i.copyWith(pageCurrent: v.round())
                            else
                              i,
                        ]),
                      ),
                    if (item.excerpt.isNotEmpty)
                      Text(
                        '「${item.excerpt}」',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            if (items.isEmpty)
              Text('今天还没有阅读', style: theme.textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}
