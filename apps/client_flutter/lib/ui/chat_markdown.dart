import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import 'md_fix/md_inline.dart';
import 'md_fix/md_table_break.dart';

/// 聊天里的 Markdown 渲染：AI 回复本来就是 md，这里按 md 显示而不是原文。
///
/// 与正文预览（`mdFixStyleSheet`）用同一套行内语法（==高亮==、行内公式 `$...$`、
/// 表格里的 `\n` 换行），但字号/行高按气泡收紧，标题也不该抢正文的版面。
/// 自带选中复制（`selectable: true`），气泡里不需要再套一层 `SelectableText`。
class ChatMarkdown extends StatelessWidget {
  const ChatMarkdown(
    this.data, {
    super.key,
    this.baseStyle,
    this.compact = true,
    this.citeLabels,
    this.onCiteTap,
  });

  final String data;

  /// 气泡里想让正文跟主题 bodySmall 对齐时传进来。
  final TextStyle? baseStyle;

  /// 紧凑模式：标题最多到 h4 大小，段落间距更小（窄侧栏里用）。
  final bool compact;

  /// 可以点开的引用标签（RAG 的 `[日期-标题]`）。
  ///
  /// 只处理这里列出的标签：`[随便一段字]` 仍然按普通方括号显示，
  /// 不会被误认成引用；命中后转成 md 链接 `[标签](cite:标签)`，
  /// 由 [onCiteTap] 接住点击。
  final Set<String>? citeLabels;
  final void Function(String label)? onCiteTap;

  static final RegExp _bracket = RegExp(r'\[([^\]\n]{2,80})\]');

  /// 把可点引用换成 md 链接，其余原样保留。
  String _withCiteLinks(String source) {
    final labels = citeLabels;
    final tap = onCiteTap;
    if (labels == null || labels.isEmpty || tap == null) return source;
    return source.replaceAllMapped(_bracket, (match) {
      final label = match.group(1)!;
      if (!labels.contains(label)) return match.group(0)!;
      return '[$label](cite:${Uri.encodeComponent(label)})';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final base = baseStyle ?? theme.textTheme.bodySmall;
    final text = data.trim().isEmpty ? '…' : data;
    return MarkdownBody(
      data: normalizeTableBreaks(_withCiteLinks(text)),
      selectable: true,
      fitContent: false,
      onTapLink: (label, href, title) {
        if (href == null || !href.startsWith('cite:')) return;
        onCiteTap?.call(Uri.decodeComponent(href.substring(5)));
      },
      styleSheet: _styleSheet(context, base),
      inlineSyntaxes: <md.InlineSyntax>[
        MdEscapedDollarSyntax(),
        MdHighlightSyntax(),
        MdMathInlineSyntax(),
        MdCellBreakSyntax(),
      ],
      builders: <String, MarkdownElementBuilder>{
        'mathinline': MdMathInlineBuilder(),
        'mdh': MdHighlightBuilder(),
        'mdcbr': MdCellBreakBuilder(),
      },
      imageBuilder: (uri, title, alt) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text(
          alt == null || alt.isEmpty ? '［图片］' : '［图片：$alt］',
          style: (base ?? theme.textTheme.bodySmall)?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  MarkdownStyleSheet _styleSheet(BuildContext context, TextStyle? base) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final body = (base ?? theme.textTheme.bodySmall ?? const TextStyle())
        .copyWith(height: 1.6);
    final scale = compact ? 0.92 : 1.0;
    TextStyle? heading(double factor) => body.copyWith(
      fontSize: (body.fontSize ?? 13) * factor * scale,
      fontWeight: FontWeight.w700,
      height: 1.4,
    );
    return MarkdownStyleSheet.fromTheme(theme).copyWith(
      p: body,
      a: body.copyWith(
        color: scheme.tertiary,
        decoration: TextDecoration.underline,
        decorationColor: scheme.tertiary,
      ),
      h1: heading(1.35),
      h2: heading(1.22),
      h3: heading(1.12),
      h4: heading(1.04),
      h5: heading(1.0),
      h6: heading(1.0),
      em: body.copyWith(fontStyle: FontStyle.italic),
      strong: body.copyWith(fontWeight: FontWeight.w700),
      del: body.copyWith(decoration: TextDecoration.lineThrough),
      blockquote: body.copyWith(color: scheme.onSurfaceVariant),
      blockquoteDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
        border: Border(left: BorderSide(color: scheme.primary, width: 2.5)),
      ),
      blockquotePadding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
      code: TextStyle(
        fontFamily: 'Cascadia Mono',
        fontFamilyFallback: const <String>['Consolas', 'Microsoft YaHei'],
        fontSize: (body.fontSize ?? 13) * 0.94,
        backgroundColor: scheme.surfaceContainerHighest,
        color: scheme.onSurface,
      ),
      codeblockDecoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(6),
      ),
      codeblockPadding: const EdgeInsets.all(8),
      listBullet: body,
      listIndent: 16,
      blockSpacing: compact ? 6 : 10,
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      tableBorder: TableBorder.all(color: scheme.outlineVariant, width: 0.8),
      tableCellsPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      tableHead: body.copyWith(fontWeight: FontWeight.w700),
      tableBody: body,
    );
  }
}
