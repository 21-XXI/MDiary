import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import 'md_links.dart';
import 'md_widgets.dart';

/// 行内语法集合（与 Obsidian 对齐的一批小修）。
///
/// 1. `MdEscapedDollarSyntax`：`\$` 输出字面 `$`；
/// 2. [MdMathInlineSyntax]：`$…$` 加上「前后不留空白、后面不接数字」的约束，
///    修掉 `价格 $5 到 $10` 被当公式的老问题；
/// 3. [MdHighlightSyntax]：`==高亮==`；
/// 4. [MdWikiSyntax]：`[[slug]]` / `[[slug|别名]]` / `[[slug#小节]]` / `[[#小节]]`。
///
/// 所有 onMatch 都必须返回 true（消费整段），否则 `markdown` 的行内解析会原地死循环——
/// 判定不通过时把原文作为 Text 节点写回去。

class MdEscapedDollarSyntax extends md.InlineSyntax {
  MdEscapedDollarSyntax() : super(r'\\(\$)', startCharacter: 0x5C);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Text(r'$'));
    return true;
  }
}

class MdMathInlineSyntax extends md.InlineSyntax {
  MdMathInlineSyntax() : super(r'\$([^\n$]+?)\$', startCharacter: 0x24);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = match[1] ?? '';
    if (raw.isEmpty || raw.trim() != raw || _followedByDigit(parser, match)) {
      parser.addNode(md.Text(match[0]!));
      return true;
    }
    parser.addNode(md.Element.text('mathinline', raw));
    return true;
  }

  bool _followedByDigit(md.InlineParser parser, Match match) {
    final next = match.end;
    if (next >= parser.source.length) return false;
    return RegExp(r'[0-9]').hasMatch(parser.source[next]);
  }
}

class MdHighlightSyntax extends md.InlineSyntax {
  MdHighlightSyntax() : super(r'==([^=\n]+?)==', startCharacter: 0x3D);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final raw = (match[1] ?? '');
    if (raw.trim().isEmpty) {
      parser.addNode(md.Text(match[0]!));
      return true;
    }
    parser.addNode(md.Element.text('mdh', raw));
    return true;
  }
}

class MdWikiSyntax extends md.InlineSyntax {
  MdWikiSyntax() : super(r'\[\[([^\[\]\n]+)\]\]', startCharacter: 0x5B);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final full = (match[1] ?? '').trim();
    if (full.isEmpty) {
      parser.addNode(md.Text(match[0]!));
      return true;
    }
    var target = full;
    String? alias;
    final pipe = full.indexOf('|');
    if (pipe >= 0) {
      target = full.substring(0, pipe).trim();
      final shown = full.substring(pipe + 1).trim();
      if (shown.isNotEmpty) alias = shown;
    }
    var slug = target;
    String? heading;
    final hash = target.indexOf('#');
    if (hash >= 0) {
      slug = target.substring(0, hash).trim();
      final h = target.substring(hash + 1).trim();
      if (h.isNotEmpty) heading = h;
    }
    final display = alias ?? (heading == null ? slug : '$slug#$heading');
    final element = md.Element.text('wiki', display)
      ..attributes['slug'] = slug
      ..attributes['display'] = display;
    if (heading != null) element.attributes['heading'] = heading;
    if (alias != null) element.attributes['alias'] = alias;
    parser.addNode(element);
    return true;
  }
}

/// 行内公式渲染。
class MdMathInlineBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final tex = element.textContent.trim();
    if (tex.isEmpty) return null;
    return Math.tex(
      tex,
      mathStyle: MathStyle.text,
      textStyle: parentStyle ?? preferredStyle ?? const TextStyle(),
      onErrorFallback: (error) =>
          MathErrorChip(tex: tex, message: error.message),
    );
  }
}

/// `==高亮==`：底色取自主题 tertiaryContainer，深色模式下也看得清。
class MdHighlightBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final base = (preferredStyle ?? parentStyle ?? const TextStyle());
    return Text(
      element.textContent,
      style: base.copyWith(
        backgroundColor: scheme.tertiaryContainer.withValues(alpha: 0.75),
        color: scheme.onTertiaryContainer,
      ),
    );
  }
}

/// wiki 内链：显示别名（若有），下划线主色；点击回传 slug（标题锚点单独存）。
class MdWikiLinkBuilder extends MarkdownElementBuilder {
  MdWikiLinkBuilder({required this.onTap});

  final void Function(String slug, String? heading) onTap;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final slug = element.attributes['slug'] ?? element.textContent;
    final heading = element.attributes['heading'];
    final display = element.attributes['display'] ?? element.textContent;
    final scheme = Theme.of(context).colorScheme;
    final base = (preferredStyle ?? parentStyle ?? const TextStyle());
    // 附件组引用：文件夹样式的组卡片，点击弹列表选文件打开。
    if (slug.startsWith(attachmentGroupPrefix)) {
      final group = slug.substring(attachmentGroupPrefix.length);
      return GestureDetector(
        onTap: slug.isEmpty ? null : () => onTap(slug, heading),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.folder_outlined,
                size: 14,
                color: scheme.onSecondaryContainer,
              ),
              const SizedBox(width: 4),
              Text(
                group.isEmpty ? '附件组' : group,
                style: base.copyWith(
                  color: scheme.onSecondaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return GestureDetector(
      onTap: slug.isEmpty ? null : () => onTap(slug, heading),
      child: Text(
        display,
        style: base.copyWith(
          color: scheme.primary,
          decoration: TextDecoration.underline,
          decorationColor: scheme.primary,
        ),
      ),
    );
  }
}
