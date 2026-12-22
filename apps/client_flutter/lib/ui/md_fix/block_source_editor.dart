import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/platform_keys.dart';

/// 渲染层里可插入的块模板：只写 Markdown，不引入额外格式。
class BlockToken {
  const BlockToken(this.label, this.source);

  final String label;
  final String source;
}

const List<BlockToken> blockTokens = <BlockToken>[
  BlockToken('H1', '# '),
  BlockToken('H2', '## '),
  BlockToken('列表', '- '),
  BlockToken('任务', '- [ ] '),
  BlockToken('引用', '> '),
  BlockToken('计划', '> [!plan] 标题\n> - [ ] '),
  BlockToken('AI 计划', '> [!ai-plan] 标题\n> - [ ] '),
  BlockToken('AI 复盘', '> [!ai-review] 标题\n> '),
  BlockToken('代码', '```\n\n```'),
  BlockToken('公式', '\$\$\n\n\$\$'),
  BlockToken('表格', '| 列1 | 列2 |\n| --- | --- |\n|  |  |'),
  BlockToken('分隔线', '---'),
];

/// 点一下就把相邻块切成源码输入框的透明外壳。
class EditableBlockTap extends StatelessWidget {
  const EditableBlockTap({
    super.key,
    required this.child,
    required this.onTap,
  });

  final Widget child;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: MouseRegion(cursor: SystemMouseCursors.text, child: child),
    );
  }
}

class EmptyBlockHint extends StatelessWidget {
  const EmptyBlockHint({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.25,
            ),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.add,
                size: 16,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Text(
                '点这里开始写，或点右下角 + 选符号',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 就地源码编辑：没有提交按钮，输入即草稿，停顿自动写回。
class BlockSourceEditor extends StatefulWidget {
  const BlockSourceEditor({
    super.key,
    required this.raw,
    required this.label,
    required this.onChanged,
    required this.onDone,
  });

  final String raw;
  final String label;
  final ValueChanged<String> onChanged;
  final VoidCallback onDone;

  @override
  State<BlockSourceEditor> createState() => _BlockSourceEditorState();
}

class _BlockSourceEditorState extends State<BlockSourceEditor> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.raw,
  );
  final FocusNode _focus = FocusNode();
  var _done = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus && !_done) _finish();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _finish() {
    if (_done) return;
    _done = true;
    widget.onDone();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _finish();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter &&
        isPrimaryModifierPressed(HardwareKeyboard.instance)) {
      _finish();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _insert(BlockToken token) {
    final text = _controller.text;
    final selection = _controller.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : start;
    var insert = token.source;
    if (insert.isNotEmpty &&
        !insert.startsWith('\n') &&
        start > 0 &&
        !text.substring(0, start).endsWith('\n')) {
      insert = '\n$insert';
    }
    final next = text.replaceRange(start, end, insert);
    final caret = start + insert.length;
    _controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: caret),
    );
    widget.onChanged(next);
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: scheme.primary.withValues(alpha: 0.35),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.code, size: 14, color: scheme.primary),
              const SizedBox(width: 5),
              Text(
                '源码 · ${widget.label}',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '自动保存 · Esc 退出',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Focus(
            onKeyEvent: _onKey,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: TextField(
                controller: _controller,
                focusNode: _focus,
                autofocus: true,
                maxLines: null,
                minLines: 3,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 14.5,
                  height: 1.7,
                ),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  hintText: '直接写 Markdown，例如 # 标题、- [ ] 任务、> [!plan] 计划',
                  hintStyle: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                  ),
                ),
                onChanged: widget.onChanged,
              ),
            ),
          ),
          const SizedBox(height: 2),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: <Widget>[
                for (final token in blockTokens)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _TokenChip(
                      label: token.label,
                      onTap: () => _insert(token),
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

class _TokenChip extends StatelessWidget {
  const _TokenChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: scheme.surface.withValues(alpha: 0.8),
            borderRadius: BorderRadius.circular(4),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// 文末插入面板：选中一个模板后直接进入源码编辑。
class BlockInserterSheet extends StatelessWidget {
  const BlockInserterSheet({super.key, required this.onPick});

  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('插入块', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(
              '选一个符号模板，直接在文末进入源码编辑。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final token in blockTokens)
                  ActionChip(
                    label: Text(token.label),
                    onPressed: () => onPick(token.source),
                  ),
                ActionChip(
                  label: const Text('正文'),
                  onPressed: () => onPick(''),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
