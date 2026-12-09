import 'dart:convert';

import 'package:flutter/material.dart';

import 'module_spec.dart';

class LedgerRow {
  const LedgerRow({
    required this.id,
    required this.amount,
    required this.category,
    this.note = '',
  });

  final String id;
  final double amount;
  final String category;
  final String note;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'amount': amount,
    'category': category,
    'note': note,
  };

  static LedgerRow fromJson(Map<String, dynamic> json) => LedgerRow(
    id: '${json['id'] ?? ''}',
    amount: (json['amount'] is num) ? (json['amount']! as num).toDouble() : 0,
    category: '${json['category'] ?? '其它'}',
    note: '${json['note'] ?? ''}',
  );
}

/// 记账：行编辑/删除、日合计、分类小计；状态内嵌 md 代码块。
class LedgerModule extends ModuleSpec {
  @override
  String get lang => 'mdiary-ledger';

  @override
  String get title => '记账';

  @override
  Object parse(String json) {
    final decoded = jsonDecode(json);
    if (decoded is! Map || decoded['rows'] is! List) {
      throw ModuleParseException('需要 {"rows":[...]}');
    }
    return <LedgerRow>[
      for (final row in decoded['rows']! as List)
        if (row is Map<String, dynamic>) LedgerRow.fromJson(row),
    ];
  }

  @override
  String serialize(Object state) => jsonEncode(<String, Object?>{
    'rows': <Object?>[for (final row in state as List<LedgerRow>) row.toJson()],
  });

  @override
  Widget build(
    BuildContext context,
    Object state,
    void Function(String newJson)? onChanged,
  ) => _LedgerWidget(rows: state as List<LedgerRow>, onChanged: onChanged);
}

class _LedgerWidget extends StatelessWidget {
  const _LedgerWidget({required this.rows, required this.onChanged});

  final List<LedgerRow> rows;
  final void Function(String newJson)? onChanged;

  bool get editable => onChanged != null;

  void _emit(List<LedgerRow> next) =>
      onChanged?.call(LedgerModule().serialize(next));

  Future<void> _edit(BuildContext context, {LedgerRow? existing}) async {
    final amount = TextEditingController(
      text: existing == null ? '' : '${existing.amount}',
    );
    final category = TextEditingController(
      text: existing?.category ?? '餐饮',
    );
    final note = TextEditingController(text: existing?.note ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(existing == null ? '记一笔' : '编辑账目'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TextField(
              controller: amount,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: '金额（元）'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: category,
              decoration: const InputDecoration(labelText: '分类'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: note,
              decoration: const InputDecoration(labelText: '备注'),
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
    final value = double.tryParse(amount.text.trim());
    final cat = category.text.trim();
    final memo = note.text.trim();
    if (saved != true || value == null || cat.isEmpty) return;
    final row = LedgerRow(
      id: existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
      amount: value,
      category: cat,
      note: memo,
    );
    _emit(<LedgerRow>[
      for (final r in rows)
        if (r.id == row.id) row else r,
      if (existing == null) row,
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = rows.fold<double>(0, (sum, r) => sum + r.amount);
    final byCategory = <String, double>{};
    for (final row in rows) {
      byCategory[row.category] = (byCategory[row.category] ?? 0) + row.amount;
    }
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.account_balance_wallet_outlined,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 6),
                Text('记账 · 合计 ${total.toStringAsFixed(2)} 元',
                    style: theme.textTheme.titleSmall),
                const Spacer(),
                if (editable)
                  IconButton(
                    tooltip: '记一笔',
                    icon: const Icon(Icons.add, size: 18),
                    onPressed: () => _edit(context),
                  ),
              ],
            ),
            if (byCategory.isNotEmpty)
              Wrap(
                spacing: 6,
                children: <Widget>[
                  for (final entry in byCategory.entries)
                    Chip(
                      label: Text(
                        '${entry.key} ${entry.value.toStringAsFixed(2)}',
                        style: theme.textTheme.labelSmall,
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            for (final row in rows)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('${row.category} · ${row.amount.toStringAsFixed(2)} 元'),
                subtitle: row.note.isEmpty ? null : Text(row.note),
                trailing: editable
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconButton(
                            tooltip: '编辑',
                            icon: const Icon(Icons.edit_outlined, size: 16),
                            onPressed: () => _edit(context, existing: row),
                          ),
                          IconButton(
                            tooltip: '删除',
                            icon: const Icon(Icons.delete_outline, size: 16),
                            onPressed: () => _emit(<LedgerRow>[
                              for (final r in rows)
                                if (r.id != row.id) r,
                            ]),
                          ),
                        ],
                      )
                    : null,
              ),
            if (rows.isEmpty) Text('今天还没有账目', style: theme.textTheme.labelSmall),
          ],
        ),
      ),
    );
  }
}
