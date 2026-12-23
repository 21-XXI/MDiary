import 'package:flutter/material.dart';

import '../core/bigram.dart';
import '../core/formatters.dart';
import '../data/models.dart';
import '../state/app_state.dart';

/// 左侧列表项：日期 + 标题 + 摘要 + 附件数/置顶标记。
class EntryListTile extends StatelessWidget {
  const EntryListTile({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    this.attachmentCount = 0,
    this.tags = const <String>[],
    this.onMenu,
    this.onLongPress,
    this.selecting = false,
    this.checked = false,
    this.query = '',
    this.previewNoteName,
    this.previewNoteText,
  });

  final Entry entry;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// 移动端多选模式：显示勾选框、点击切换勾选。
  final bool selecting;
  final bool checked;
  final int attachmentCount;

  /// 日记标签（只展示前两个，避免把列表项撑高）。
  final List<String> tags;

  /// 右键/长按菜单（置顶、删除等由列表页提供）。
  final void Function(Offset globalPosition)? onMenu;

  /// 当前搜索词：命中的部分在标题/摘要里高亮。
  final String query;

  /// 搜索命中来自子笔记时：那篇子笔记的文件名（显示「子笔记：名字」标签）。
  final String? previewNoteName;

  /// 搜索命中来自子笔记时：那篇子笔记的正文，摘要从它里面截。
  final String? previewNoteText;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final title = entry.title.trim().isEmpty
        ? deriveTitleFromBody(entry.bodyMd)
        : entry.title.trim();
    final preview = _previewOf(previewNoteText ?? entry.bodyMd, query: query);
    return Material(
      color: (selected || checked)
          ? scheme.primaryContainer.withValues(alpha: 0.55)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  if (selecting)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: Checkbox(
                          key: ValueKey<String>('entry-check-${entry.id}'),
                          value: checked,
                          onChanged: (_) => onTap(),
                          materialTapTargetSize:
                              MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ),
                  if (entry.pinned)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        Icons.push_pin,
                        size: 13,
                        color: scheme.primary,
                      ),
                    ),
                  Expanded(
                    child: _highlighted(
                      context,
                      title,
                      maxLines: 1,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: selected
                            ? FontWeight.w700
                            : FontWeight.w600,
                      ),
                    ),
                  ),
                  if (attachmentCount > 0)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.attach_file,
                            size: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          Text(
                            '$attachmentCount',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (onMenu != null)
                    GestureDetector(
                      onSecondaryTapDown: (details) =>
                          onMenu!(details.globalPosition),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 4),
                        child: Icon(Icons.more_horiz, size: 16),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 3),
              if (previewNoteName != null && previewNoteName!.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.description_outlined,
                        size: 11,
                        color: scheme.tertiary,
                      ),
                      const SizedBox(width: 3),
                      Expanded(
                        child: Text(
                          '子笔记：${previewNoteName!.trim()}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.tertiary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              _highlighted(
                context,
                preview.isEmpty ? '（空白）' : preview,
                maxLines: 2,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
              if (tags.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  children: <Widget>[
                    for (final tag in tags.take(2))
                      Text(
                        '#$tag',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.tertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    if (tags.length > 2)
                      Text(
                        '+${tags.length - 2}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 4),
              Row(
                children: <Widget>[
                  Text(
                    formatRelative(entry.updatedAt),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    formatDate(entry.entryDate),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 把命中的关键词高亮出来；没有搜索词时就是普通 Text。
  Widget _highlighted(
    BuildContext context,
    String text, {
    required int maxLines,
    TextStyle? style,
  }) {
    final needle = query.trim();
    if (needle.isEmpty) {
      return Text(
        text,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final scheme = Theme.of(context).colorScheme;
    final highlight = TextStyle(
      backgroundColor: scheme.tertiaryContainer,
      color: scheme.onTertiaryContainer,
      fontWeight: FontWeight.w700,
    );
    // 多关键词：每个词都高亮（"杭州 下雨" 两处都亮），重叠区间合并。
    final lower = text.toLowerCase();
    final ranges = <(int, int)>[];
    for (final term in queryHighlightTerms(query)) {
      final target = term.toLowerCase();
      if (target.isEmpty) continue;
      var from = 0;
      while (true) {
        final index = lower.indexOf(target, from);
        if (index < 0) break;
        ranges.add((index, index + target.length));
        from = index + target.length;
      }
    }
    if (ranges.isEmpty) {
      return Text(
        text,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    ranges.sort((a, b) => a.$1.compareTo(b.$1));
    final merged = <(int, int)>[];
    for (final range in ranges) {
      if (merged.isNotEmpty && range.$1 <= merged.last.$2) {
        final last = merged.removeLast();
        merged.add((last.$1, range.$2 > last.$2 ? range.$2 : last.$2));
      } else {
        merged.add(range);
      }
    }
    final spans = <InlineSpan>[];
    var start = 0;
    for (final range in merged) {
      if (range.$1 > start) {
        spans.add(
          TextSpan(text: text.substring(start, range.$1), style: style),
        );
      }
      spans.add(
        TextSpan(
          text: text.substring(range.$1, range.$2),
          style: (style ?? const TextStyle()).merge(highlight),
        ),
      );
      start = range.$2;
    }
    if (start < text.length) {
      spans.add(TextSpan(text: text.substring(start), style: style));
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// 列表摘要：搜索时以第一个命中词为中心截一段上下文，而不是永远展示开头。
  static String _previewOf(String body, {String query = ''}) {
    final flat = body
        .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '[图片]')
        .replaceAll(RegExp(r'\[([^\]]*)\]\([^)]*\)'), r'$1')
        .replaceAll(RegExp(r'[#>*_`~]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (query.trim().isEmpty || flat.isEmpty) return flat;
    final lower = flat.toLowerCase();
    var hit = -1;
    for (final term in queryHighlightTerms(query)) {
      final index = lower.indexOf(term.toLowerCase());
      if (index >= 0 && (hit < 0 || index < hit)) hit = index;
    }
    if (hit < 0) return flat;
    const before = 20;
    const window = 100;
    final start = hit - before < 0 ? 0 : hit - before;
    final end = start + window > flat.length ? flat.length : start + window;
    final head = start > 0 ? '…' : '';
    final tail = end < flat.length ? '…' : '';
    return '$head${flat.substring(start, end)}$tail';
  }
}

/// 保存状态指示（右上角）。保存失败时可点击重试（pending 内容仍在内存里）。
class SaveIndicator extends StatelessWidget {
  const SaveIndicator({
    super.key,
    required this.status,
    this.error,
    this.onRetry,
  });

  final SaveStatus status;
  final String? error;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (IconData icon, String label, Color color) = switch (status) {
      SaveStatus.idle => (
        Icons.circle_outlined,
        '就绪',
        theme.colorScheme.onSurfaceVariant,
      ),
      SaveStatus.dirty => (
        Icons.edit_outlined,
        '编辑中…',
        theme.colorScheme.onSurfaceVariant,
      ),
      SaveStatus.saving => (
        Icons.cloud_upload_outlined,
        '保存中…',
        theme.colorScheme.onSurfaceVariant,
      ),
      SaveStatus.saved => (
        Icons.check_circle_outline,
        '已保存',
        Colors.green.shade600,
      ),
      SaveStatus.error => (
        Icons.error_outline,
        '保存失败',
        theme.colorScheme.error,
      ),
    };
    final canRetry = status == SaveStatus.error && onRetry != null;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Text(
          canRetry ? '$label · 点此重试' : label,
          style: theme.textTheme.labelSmall?.copyWith(color: color),
        ),
      ],
    );
    return Tooltip(
      message: status == SaveStatus.error ? (error ?? '保存失败；点击重试') : label,
      child: canRetry
          ? InkWell(
              onTap: onRetry,
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: content,
              ),
            )
          : content,
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.description,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? description;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 左栏加了日历后，小窗口里留给空状态的高度可能不够；可滚动就不会溢出。
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              icon,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            const SizedBox(height: 12),
            Text(title, style: theme.textTheme.titleMedium),
            if (description != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                description!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (action != null) ...<Widget>[
              const SizedBox(height: 16),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
      child: Text(
        text.toUpperCase(),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
          letterSpacing: 0.8,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
