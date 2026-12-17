import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../data/models.dart';
import '../data/note_links.dart';
import '../state/app_state.dart';

/// 左栏主体的三级导航：主笔记 → 子笔记 → 附件，竖向逐级排列。
///
/// 只负责「看和选」：新增/插入入口留在编辑区工具栏，避免两套入口各写一遍。
/// 选中子笔记后由编辑区就地显示（不新开窗口/路由），[onSelect] 传 null 表示回到主笔记。
class LevelTree extends StatelessWidget {
  const LevelTree({
    super.key,
    required this.state,
    required this.activeChildId,
    required this.onSelect,
  });

  final AppState state;

  /// 当前在编辑区里显示的子笔记 id；null = 主笔记。
  final String? activeChildId;

  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entry = state.selected;
    final scheme = theme.colorScheme;
    final attachments = entry == null
        ? const <Attachment>[]
        : state.attachmentsOf(entry.id);
    final notes = <Attachment>[
      for (final a in attachments)
        if (isNoteAttachment(a)) a,
    ];
    final files = <Attachment>[
      for (final a in attachments)
        if (!isNoteAttachment(a)) a,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 2, 0),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.account_tree_outlined,
                size: 15,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Text('三级导航', style: theme.textTheme.labelMedium),
              const Spacer(),
            ],
          ),
        ),
        Expanded(
          child: entry == null
              ? Center(
                  child: Text(
                    '选中一篇日记后这里显示\n主笔记 / 子笔记 / 附件',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelSmall,
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.only(bottom: 8),
                  children: <Widget>[
                    _levelRow(
                      context,
                      level: '1',
                      icon: Icons.description_outlined,
                      label: entry.title.trim().isEmpty ? '无标题' : entry.title,
                      selected: activeChildId == null,
                      onTap: () => onSelect(null),
                    ),
                    _sectionHeader(
                      context,
                      level: '2',
                      title: '子笔记',
                      count: notes.length,
                    ),
                    if (notes.isEmpty)
                      _emptyHint(context, '还没有子笔记')
                    else
                      for (final note in notes)
                        _item(
                          context,
                          icon: Icons.article_outlined,
                          label: _stripMd(note.filename),
                          subtitle: note.tags.isEmpty
                              ? null
                              : note.tags.join(' · '),
                          selected: note.id == activeChildId,
                          onTap: () => onSelect(note.id),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              _tagsButton(context, note),
                              _removeButton(context, note),
                            ],
                          ),
                        ),
                    _sectionHeader(
                      context,
                      level: '3',
                      title: '附件',
                      count: files.length,
                    ),
                    if (files.isEmpty)
                      _emptyHint(context, '还没有参考附件')
                    else
                      for (final file in files)
                        _item(
                          context,
                          icon: Icons.insert_drive_file_outlined,
                          label: file.filename,
                          subtitle: <String>[
                            '${(file.sizeBytes / 1024).toStringAsFixed(0)} KB',
                            if (file.tags.isNotEmpty) file.tags.join(' · '),
                          ].join(' · '),
                          selected: false,
                          onTap: () => _openFile(file),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              _tagsButton(context, file),
                              _removeButton(context, file),
                            ],
                          ),
                        ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _tagsButton(BuildContext context, Attachment attachment) {
    return IconButton(
      tooltip: '设置附件组（正文用 [[组:名]] 引用）',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
      icon: Icon(
        Icons.label_outline,
        size: 14,
        color: attachment.tags.isEmpty
            ? Theme.of(context).colorScheme.outline
            : Theme.of(context).colorScheme.tertiary,
      ),
      onPressed: () => _editAttachmentTags(context, attachment),
    );
  }

  /// 附件组编辑：逗号/顿号/空格分隔；组就是附件标签，正文 `[[组:名]]` 引用。
  Future<void> _editAttachmentTags(
    BuildContext context,
    Attachment attachment,
  ) async {
    final controller = TextEditingController(text: attachment.tags.join('，'));
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('附件组 · ${attachment.filename}'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '组名（可多个）',
            helperText: '逗号分隔；正文里写 [[组:名]] 引用，点击选文件打开',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (_) => Navigator.of(dialogContext).pop(true),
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
    final text = controller.text;
    controller.dispose();
    if (saved != true) return;
    final tags = text
        .split(RegExp(r'[，,、\s]+'))
        .where((t) => t.trim().isNotEmpty)
        .toList();
    state.setAttachmentTags(attachment, tags);
  }

  Widget _removeButton(BuildContext context, Attachment attachment) {
    return IconButton(
      tooltip: '移除',
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
      icon: Icon(
        Icons.close,
        size: 14,
        color: Theme.of(context).colorScheme.outline,
      ),
      onPressed: () => _remove(context, attachment),
    );
  }

  /// 附件（非 md 笔记）交给系统默认程序打开；缓存缺失时按 sha 重建路径。
  void _openFile(Attachment file) {
    final path = state.store.pathFor(file.sha256, p.extension(file.filename));
    if (path == null) return;
    state.openInSystem(path);
  }

  /// 移除附件/子笔记：索引行、正文引用、孤儿字节一起清，先确认一次。
  Future<void> _remove(BuildContext context, Attachment attachment) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除'),
        content: Text(
          '移除「${attachment.filename}」？会同时删除正文里的引用；'
          '库内字节在没有其它日记引用时一并清理，不可恢复。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    final entry = state.selected;
    if (ok != true || entry == null) return;
    await state.flushNow();
    await state.removeAttachment(entry, attachment);
    if (attachment.id == activeChildId) onSelect(null);
  }

  static String _stripMd(String filename) =>
      filename.toLowerCase().endsWith('.md')
      ? filename.substring(0, filename.length - 3)
      : filename;

  Widget _levelRow(
    BuildContext context, {
    required String level,
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.45)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
          child: Row(
            children: <Widget>[
              _LevelBadge(level: level, active: selected),
              const SizedBox(width: 8),
              Icon(icon, size: 16, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
              Text('主笔记', style: theme.textTheme.labelSmall),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionHeader(
    BuildContext context, {
    required String level,
    required String title,
    required int count,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
      child: Row(
        children: <Widget>[
          _LevelBadge(level: level, active: false),
          const SizedBox(width: 8),
          Text('$title $count', style: theme.textTheme.labelMedium),
          const SizedBox(width: 6),
          Expanded(
            child: Divider(color: theme.colorScheme.outlineVariant, height: 1),
          ),
        ],
      ),
    );
  }

  Widget _item(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    String? subtitle,
    Widget? trailing,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 5, 10, 5),
          child: Row(
            children: <Widget>[
              Icon(icon, size: 15, color: scheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    if (subtitle != null)
                      Text(subtitle, style: theme.textTheme.labelSmall),
                  ],
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }

  Widget _emptyHint(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 4, 10, 6),
    child: Text(text, style: Theme.of(context).textTheme.labelSmall),
  );
}

/// 层级徽标：1 / 2 / 3，让「三级架构」在视觉上可数。
class _LevelBadge extends StatelessWidget {
  const _LevelBadge({required this.level, required this.active});

  final String level;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 16,
      height: 16,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active ? scheme.primary : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        level,
        style: TextStyle(
          fontSize: 10,
          height: 1.1,
          fontWeight: FontWeight.w700,
          color: active ? scheme.onPrimary : scheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
