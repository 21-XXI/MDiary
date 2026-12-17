import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/formatters.dart';
import '../data/models.dart';
import '../state/app_state.dart';

/// 打开某篇日记（或它当前打开的子笔记）的历史版本面板。
Future<void> showEntryHistory(
  BuildContext context, {
  required AppState state,
  required Entry entry,
  String? noteFilename,
  String? noteTitle,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogContext) => EntryHistoryDialog(
      state: state,
      entry: entry,
      noteFilename: noteFilename,
      noteTitle: noteTitle,
    ),
  );
}

/// 历史版本：左边时间线，右边只读预览，底部「恢复此版本」。
class EntryHistoryDialog extends StatefulWidget {
  const EntryHistoryDialog({
    super.key,
    required this.state,
    required this.entry,
    this.noteFilename,
    this.noteTitle,
  });

  final AppState state;
  final Entry entry;

  /// 非空表示看的是这条子笔记的历史（主笔记为 null）。
  final String? noteFilename;
  final String? noteTitle;

  @override
  State<EntryHistoryDialog> createState() => _EntryHistoryDialogState();
}

class _EntryHistoryDialogState extends State<EntryHistoryDialog> {
  List<EntryRevision> _revisions = const <EntryRevision>[];
  EntryRevision? _selected;

  /// 当前内容的字数（用来算「较当前 ±N 字」）。
  int _currentChars = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  bool get _isNote => widget.noteFilename != null;

  void _load() {
    _revisions = widget.state.revisionsOf(
      widget.entry.id,
      noteFilename: widget.noteFilename,
    );
    _currentChars = countCharacters(
      _isNote
          ? (widget.state.noteTextOf(widget.entry.id, widget.noteFilename!) ??
                '')
          : widget.state.entryBodyOf(widget.entry.id) ??
                widget.entry.bodyMd,
    );
    if (_revisions.isEmpty) {
      _selected = null;
      return;
    }
    if (_selected == null ||
        !_revisions.any((revision) => revision.id == _selected!.id)) {
      _selected = _revisions.first;
    }
    final current = _selected;
    if (current != null && current.body == null) {
      _selected = current.withBody(
        widget.state.revisionBody(current.id) ?? '',
      );
    }
  }

  /// 选中一版并补读正文（列表查询不带正文）。
  void _select(EntryRevision revision) {
    _selected = revision.body != null
        ? revision
        : revision.withBody(widget.state.revisionBody(revision.id) ?? '');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final width = math.min(900.0, math.max(420.0, screen.width - 48));
    final height = math.min(580.0, math.max(360.0, screen.height - 80));
    final listWidth = width < 720 ? 240.0 : 300.0;
    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
              child: Row(
                children: <Widget>[
                  Icon(Icons.history, size: 20, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          _isNote ? '子笔记历史' : '历史版本',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          _isNote
                              ? (widget.noteTitle ?? widget.noteFilename ?? '')
                              : (widget.entry.title.isEmpty
                                    ? '无标题'
                                    : widget.entry.title),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (width >= 720)
                    TextButton.icon(
                      onPressed: _saveNow,
                      icon: const Icon(Icons.bookmark_add_outlined, size: 18),
                      label: const Text('为当前存一版'),
                    )
                  else
                    IconButton(
                      tooltip: '为当前存一版',
                      onPressed: _saveNow,
                      icon: const Icon(Icons.bookmark_add_outlined),
                    ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: () => setState(_load),
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: _revisions.isEmpty
                  ? _buildEmpty(theme, scheme)
                  : Row(
                      children: <Widget>[
                        SizedBox(
                          width: listWidth,
                          child: _buildList(theme, scheme),
                        ),
                        const VerticalDivider(width: 1),
                        Expanded(child: _buildPreview(theme, scheme)),
                      ],
                    ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '自动保存时按 10 分钟一版留底，切换日记和关窗前会补一版；'
                      '每篇保留最近 30 版，更早的每天留一版（90 天）。',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _selected == null ? null : _restore,
                    icon: const Icon(Icons.restore, size: 18),
                    label: const Text('恢复此版本'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty(ThemeData theme, ColorScheme scheme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.history_toggle_off, size: 44, color: scheme.outline),
            const SizedBox(height: 12),
            Text('还没有历史版本', style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            Text(
              '停止输入约 10 分钟后自动留一版；也可以点上面的「为当前存一版」。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(ThemeData theme, ColorScheme scheme) {
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: _revisions.length,
      itemBuilder: (context, index) {
        final revision = _revisions[index];
        final selected = revision.id == _selected?.id;
        final delta = revision.chars - _currentChars;
        return InkWell(
          onTap: () => setState(() => _select(revision)),
          child: Container(
            color: selected
                ? scheme.primaryContainer.withValues(alpha: 0.55)
                : null,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: <Widget>[
                Icon(
                  revision.isNote
                      ? Icons.description_outlined
                      : Icons.article_outlined,
                  size: 16,
                  color: selected ? scheme.primary : scheme.outline,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _timeLabel(revision.createdAt),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${reasonLabel(revision.reason)} · ${revision.chars} 字'
                        '${delta == 0 ? '' : '（较当前 ${delta > 0 ? '+' : ''}$delta）'}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (index == 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '最新',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildPreview(ThemeData theme, ColorScheme scheme) {
    final revision = _selected;
    if (revision == null) {
      return const Center(child: Text('选一版查看内容'));
    }
    final body = revision.body ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  _pill(
                    theme,
                    scheme,
                    '${reasonLabel(revision.reason)} · ${formatDateTime(revision.createdAt)}',
                  ),
                  if (revision.pinned) _pill(theme, scheme, '置顶'),
                  for (final tag in revision.tags.take(6))
                    _pill(theme, scheme, '#$tag'),
                ],
              ),
              if (!revision.isNote && revision.title.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  revision.title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: SelectableText(
              body.isEmpty ? '（这一版正文为空）' : body,
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.6,
                fontFamily: 'Consolas',
                fontFamilyFallback: const <String>['Microsoft YaHei', 'monospace'],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _pill(ThemeData theme, ColorScheme scheme, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
  }

  static String _timeLabel(DateTime at) {
    final now = DateTime.now();
    final sameDay = at.year == now.year && at.month == now.month && at.day == now.day;
    final hm =
        '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    if (sameDay) return '今天 $hm';
    final yesterday = now.subtract(const Duration(days: 1));
    if (at.year == yesterday.year &&
        at.month == yesterday.month &&
        at.day == yesterday.day) {
      return '昨天 $hm';
    }
    return '${at.month}月${at.day}日 $hm';
  }

  Future<void> _saveNow() async {
    final messenger = ScaffoldMessenger.of(context);
    final revision = await widget.state.saveRevisionNow(
      noteFilename: widget.noteFilename,
      noteTitle: widget.noteTitle,
    );
    if (!mounted) return;
    if (revision == null) {
      messenger.showSnackBar(
        const SnackBar(content: Text('内容没有变化，不需要再存一版')),
      );
      return;
    }
    setState(_load);
    messenger.showSnackBar(const SnackBar(content: Text('已存一版')));
  }

  Future<void> _restore() async {
    final revision = _selected;
    if (revision == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('恢复到这个版本？'),
        content: Text(
          '当前的${_isNote ? '子笔记' : '正文、标题、标签和置顶状态'}会先另存一版，'
          '再被 ${formatDateTime(revision.createdAt)} 的这一版覆盖。恢复后还能再撤回。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      await widget.state.restoreRevision(revision);
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '已恢复到 ${formatDateTime(revision.createdAt)} 的版本，恢复前的内容也存了一版',
          ),
        ),
      );
    } on Object catch (error) {
      messenger.showSnackBar(SnackBar(content: Text('恢复失败：$error')));
    }
  }
}

/// 快照原因的界面文案。
String reasonLabel(String reason) {
  switch (reason) {
    case 'auto':
      return '自动保存';
    case 'switch':
      return '切换日记';
    case 'exit':
      return '关闭前';
    case 'tags':
      return '标签变更';
    case 'pin':
      return '置顶变更';
    case 'note':
      return '子笔记保存';
    case 'before-restore':
      return '恢复前';
    case 'manual':
      return '手动';
    default:
      return reason;
  }
}