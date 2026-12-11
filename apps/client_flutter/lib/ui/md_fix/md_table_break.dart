import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

/// 表格单元格内换行：`<br>` → 视觉换行。
///
/// 为什么不能直接让 markdown 解析器吃 `<br>`：GFM 表格是**按行切分**的，
/// 一行就是一行，单元格里塞不进真实换行；而 `<br>` 在不带 html 扩展时
/// 只会被当普通文本原样显示（你在 demo 里看到的就是这个）。
///
/// 做法分两步：
/// 1. [normalizeTableBreaks] 在解析前，把**表格行**里的 `<br>` 换成私有区字符 [mdCellBreakToken]；
/// 2. [MdCellBreakSyntax] 把这个字符变成一个零高、占满整行的占位块，
///    迫使后面的文字换到下一行（单元格内容在 flutter_markdown 里是 `Wrap`）。
///
/// 好处：源文件里仍然是 Obsidian/VSCode 都认的 `<br>`，只在渲染这一侧改写。
const String mdCellBreakToken = '\uE000';

const List<String> _breakAliases = <String>[
  '<br>',
  '<br/>',
  '<br />',
  '<BR>',
  '<BR/>',
  '<BR />',
];

final RegExp _delimiterRow = RegExp(r'^\s*\|?[\s:|-]+\|[\s:|-]*$');

/// 这一行看起来像表格行（≥2 个 `|`，且不是分隔行）。
bool isMdTableRow(String line) {
  final trimmed = line.trim();
  if (trimmed.isEmpty) return false;
  if (_delimiterRow.hasMatch(trimmed)) return false;
  return '|'.allMatches(trimmed).length >= 2;
}

/// 把表格行里的 `<br>` 换成 [mdCellBreakToken]；围栏代码块内一律不动。
String normalizeTableBreaks(String body) {
  if (!body.contains('<br') && !body.contains('<BR')) return body;
  final lines = body.split('\n');
  final out = <String>[];
  String? fenceMarker;
  for (final line in lines) {
    final trimmed = line.trimLeft();
    if (fenceMarker != null) {
      if (trimmed.startsWith(fenceMarker)) fenceMarker = null;
      out.add(line);
      continue;
    }
    if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
      fenceMarker = trimmed.substring(0, 3);
      out.add(line);
      continue;
    }
    if (!line.contains('<br') && !line.contains('<BR')) {
      out.add(line);
      continue;
    }
    if (!isMdTableRow(line)) {
      out.add(line);
      continue;
    }
    var next = line;
    for (final alias in _breakAliases) {
      next = next.replaceAll(alias, mdCellBreakToken);
    }
    out.add(next);
  }
  return out.join('\n');
}

/// 匹配换行占位字符。
class MdCellBreakSyntax extends md.InlineSyntax {
  MdCellBreakSyntax() : super(mdCellBreakToken, startCharacter: 0xE000);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('mdcbr', ''));
    return true;
  }
}

/// 单元格换行：零高、占满一行 → 后续内容自动落到下一行。
class MdCellBreakBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    return const SizedBox(width: double.infinity, height: 0);
  }
}
