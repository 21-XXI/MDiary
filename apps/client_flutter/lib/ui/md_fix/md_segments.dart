/// MD 引擎·分段器（纯 Dart，不依赖 Flutter，便于单测）。
///
/// 与旧实现 `lib/ui/markdown_extras.dart::splitMarkdownSegments` 的差别：
/// 1. **跟踪代码围栏状态**：``` 与 ~~~ 里的 `$$`、`![[x]]`、` ```mermaid ` 一律当普通文本；
/// 2. 新增 **Callout 片段**（`> [!type]`，支持 `-` 折叠）；
/// 3. 新增 **`%%注释%%` 剥离**（行内与跨行，围栏内保留）；
/// 4. 单行 `$$…$$` 只在「行内代码以外」才切段（按反引号奇偶判断）；
/// 5. 第 2 批：普通围栏独立成 [MdSegmentKind.code]（带语言，供预览着色）；
///    ATX 标题独立成 [MdSegmentKind.heading]（带 slug，供 TOC / 锚点跳转）。
library;

enum MdSegmentKind { text, math, mermaid, module, embed, callout, code, heading }

/// 一段渲染单元。字段按 [kind] 取用，未使用的为 null / -1。
class MdSegment {
  const MdSegment({
    required this.kind,
    this.text,
    this.tex,
    this.source,
    this.slug,
    this.moduleLang,
    this.moduleContent,
    this.moduleIndex = -1,
    this.calloutType,
    this.calloutTitle,
    this.calloutBody,
    this.calloutFolded = false,
    this.codeLang,
    this.headingLevel = 0,
    this.headingText,
    this.headingSlug,
    this.embedSize,
  });

  MdSegment.text(String value) : this(kind: MdSegmentKind.text, text: value);
  MdSegment.math(String tex) : this(kind: MdSegmentKind.math, tex: tex);
  MdSegment.mermaid(String source) : this(kind: MdSegmentKind.mermaid, source: source);
  MdSegment.embed(String slug, {String? size})
    : this(kind: MdSegmentKind.embed, slug: slug, embedSize: size);
  MdSegment.module(String lang, String content, int index)
    : this(
        kind: MdSegmentKind.module,
        moduleLang: lang,
        moduleContent: content,
        moduleIndex: index,
      );
  MdSegment.callout({
    required String type,
    required String body,
    String title = '',
    bool folded = false,
  }) : this(
         kind: MdSegmentKind.callout,
         calloutType: type,
         calloutTitle: title,
         calloutBody: body,
         calloutFolded: folded,
       );
  MdSegment.code(String lang, String source)
    : this(kind: MdSegmentKind.code, codeLang: lang, source: source);
  MdSegment.heading(int level, String text, String slug)
    : this(
        kind: MdSegmentKind.heading,
        headingLevel: level,
        headingText: text,
        headingSlug: slug,
      );

  final MdSegmentKind kind;
  final String? text;
  final String? tex;
  final String? source;
  final String? slug;
  final String? moduleLang;
  final String? moduleContent;
  final int moduleIndex;
  final String? calloutType;
  final String? calloutTitle;
  final String? calloutBody;
  final bool calloutFolded;

  /// 代码块语言（无标记时为空串）。
  final String? codeLang;

  /// 标题层级 1–6。
  final int headingLevel;
  final String? headingText;
  final String? headingSlug;

  /// 整行嵌入 `![[图|320]]` 后半段的尺寸原文（`320` / `320x200` / `50%`），无则 null。
  /// 解析交给 `md_image_size.dart` 的 `parseMdDimension`，分段器不关心单位。
  final String? embedSize;
}

/// 围栏信息：标记字符（` 或 ~）、长度、信息串。
class FenceInfo {
  const FenceInfo(this.marker, this.length, this.info);
  final String marker;
  final int length;
  final String info;
}

/// 该行是否是围栏起始（缩进不超过 3 空格）。不是则返回 null。
FenceInfo? fenceOpenOf(String line) {
  final trimmedLeft = line.trimLeft();
  if (line.length - trimmedLeft.length > 3) return null;
  final match = RegExp(r'^([`~]{3,})(.*)$').firstMatch(trimmedLeft);
  if (match == null) return null;
  final run = match.group(1)!;
  // ``` 之后的信息串里不能再出现反引号（CommonMark 规则）
  if (run.startsWith('`') && match.group(2)!.contains('`')) return null;
  return FenceInfo(run[0], run.length, match.group(2)!.trim());
}

/// 该行是否是 [open] 的结束围栏。
bool fenceCloseOf(String line, FenceInfo open) {
  final trimmedLeft = line.trimLeft();
  if (line.length - trimmedLeft.length > 3) return false;
  if (!trimmedLeft.startsWith(open.marker)) return false;
  var run = 0;
  while (run < trimmedLeft.length && trimmedLeft[run] == open.marker) {
    run++;
  }
  if (run < open.length) return false;
  return trimmedLeft.substring(run).trim().isEmpty;
}

final RegExp _calloutHead = RegExp(r'^>\s*\[!([A-Za-z][A-Za-z0-9_-]*)\]([+-]?)\s*(.*)$');
final RegExp _atxHeading = RegExp(r'^ {0,3}(#{1,6})\s+(.*?)\s*#*\s*$');

/// ATX 标题 → slug（GitHub / Obsidian 常见口径）：
/// 小写、去掉标点只留文字数字与中日韩字符、空白折成单个 `-`。
String mdSlugify(String text) {
  final lower = text.toLowerCase().trim();
  final cleaned = lower
      .replaceAll(RegExp(r'[^\p{L}\p{N}\s_-]', unicode: true), '')
      .trim();
  final slug = cleaned.replaceAll(RegExp(r'\s+'), '-');
  return slug.isEmpty ? 'section' : slug;
}

/// 把正文切成渲染片段。
///
/// [isModuleLang] 用于识别 ` ```mdiary-todo ` 这类交互模块围栏；不传则一律当代码。
List<MdSegment> splitMdSegments(
  String data, {
  bool Function(String lang)? isModuleLang,
  bool stripComments = true,
}) {
  final lines = data.split('\n');
  final segments = <MdSegment>[];
  final buffer = StringBuffer();
  var moduleIndex = 0;

  void flushText() {
    var text = buffer.toString();
    if (stripComments) text = stripMdComments(text);
    if (text.trim().isNotEmpty) segments.add(MdSegment.text(text));
    buffer.clear();
  }

  /// 从 [i] 之后收集围栏内容直到闭合，返回内容行与新的下标。
  (List<String>, int) collectFence(List<String> src, int i, FenceInfo open) {
    final body = <String>[];
    var cursor = i + 1;
    while (cursor < src.length) {
      if (fenceCloseOf(src[cursor], open)) {
        cursor++;
        break;
      }
      body.add(src[cursor]);
      cursor++;
    }
    return (body, cursor);
  }

  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trim();

    // 1) 围栏：mermaid / 模块 / 普通代码块（普通块独立成段，供预览着色）
    final fence = fenceOpenOf(line);
    if (fence != null) {
      final (body, next) = collectFence(lines, i, fence);
      flushText();
      final code = body.join('\n');
      if (fence.info == 'mermaid') {
        segments.add(MdSegment.mermaid(code));
      } else if (isModuleLang?.call(fence.info) ?? false) {
        segments.add(MdSegment.module(fence.info, code, moduleIndex++));
      } else {
        segments.add(MdSegment.code(fence.info, code));
      }
      i = next;
      continue;
    }

    // 2) Callout：`> [!type] 标题` + 后续引用行
    final callout = _calloutHead.firstMatch(trimmed);
    if (callout != null) {
      final type = callout.group(1)!.toLowerCase();
      final folded = callout.group(2) == '-';
      final title = callout.group(3)!.trim();
      final body = <String>[];
      i++;
      while (i < lines.length && lines[i].trim().startsWith('>')) {
        var rest = lines[i].trimLeft().substring(1);
        if (rest.startsWith(' ')) rest = rest.substring(1);
        body.add(rest);
        i++;
      }
      flushText();
      segments.add(
        MdSegment.callout(
          type: type,
          title: title,
          body: body.join('\n'),
          folded: folded,
        ),
      );
      continue;
    }

    // 3) ATX 标题：独立成段，带 slug（TOC / 锚点用）
    final heading = _atxHeading.firstMatch(line);
    if (heading != null && !line.trimLeft().startsWith('>')) {
      final text = heading.group(2)!.trim();
      if (text.isNotEmpty) {
        flushText();
        segments.add(
          MdSegment.heading(heading.group(1)!.length, text, mdSlugify(text)),
        );
        i++;
        continue;
      }
    }

    // 4) 整行嵌入 `![[slug]]` / `![[图.png|320]]`
    if (trimmed.startsWith('![[') && trimmed.endsWith(']]')) {
      flushText();
      final inner = trimmed.substring(3, trimmed.length - 2).trim();
      var slug = inner;
      String? size;
      final pipe = inner.indexOf('|');
      if (pipe >= 0) {
        slug = inner.substring(0, pipe).trim();
        final rawSize = inner.substring(pipe + 1).trim();
        if (rawSize.isNotEmpty) size = rawSize;
      }
      segments.add(MdSegment.embed(slug, size: size));
      i++;
      continue;
    }

    // 5) 块级公式 `$$` 单行围栏
    if (trimmed == r'$$') {
      final tex = <String>[];
      i++;
      while (i < lines.length && lines[i].trim() != r'$$') {
        tex.add(lines[i]);
        i++;
      }
      if (i < lines.length) i++; // 跳过结束的 $$
      flushText();
      segments.add(MdSegment.math(tex.join('\n')));
      continue;
    }

    // 6) 行内出现的 `$$…$$`：行内代码里的不算
    final single = RegExp(r'\$\$([^\n]+?)\$\$').firstMatch(line);
    if (single != null && !_insideInlineCode(line, single.start)) {
      final before = line.substring(0, single.start);
      final after = line.substring(single.end);
      if (before.trim().isNotEmpty) buffer.writeln(before);
      flushText();
      segments.add(MdSegment.math(single.group(1)!));
      if (after.trim().isNotEmpty) buffer.writeln(after);
      i++;
      continue;
    }

    buffer.writeln(line);
    i++;
  }
  flushText();
  return segments;
}

bool _insideInlineCode(String line, int pos) {
  var ticks = 0;
  for (var i = 0; i < pos; i++) {
    if (line[i] == '`') ticks++;
  }
  return ticks.isOdd;
}

/// 隐藏 `%%…%%`：行内与跨行的都去掉，代码围栏与行内代码内保留。
String stripMdComments(String text) {
  final lines = text.split('\n');
  final out = <String>[];
  final fence = <FenceInfo>[]; // 允许嵌套不同标记，按栈处理
  var inComment = false;
  final buffer = StringBuffer();
  var inInlineCode = false;

  for (final line in lines) {
    inInlineCode = false; // 行内代码不跨行
    final current = fence.isEmpty ? null : fence.last;
    if (!inComment) {
      final open = fenceOpenOf(line);
      if (current != null) {
        if (fenceCloseOf(line, current)) fence.removeLast();
        out.add(line);
        continue;
      }
      if (open != null) {
        fence.add(open);
        out.add(line);
        continue;
      }
    }

    // 围栏内（含未闭合的围栏）原样保留
    if (current != null) {
      out.add(line);
      continue;
    }

    buffer.clear();
    var i = 0;
    while (i < line.length) {
      if (line[i] == '`') inInlineCode = !inInlineCode;
      if (!inComment &&
          !inInlineCode &&
          i + 1 < line.length &&
          line[i] == '%' &&
          line[i + 1] == '%') {
        inComment = true;
        i += 2;
        continue;
      }
      if (inComment) {
        if (i + 1 < line.length && line[i] == '%' && line[i + 1] == '%') {
          inComment = false;
          i += 2;
          continue;
        }
        i++;
        continue;
      }
      buffer.write(line[i]);
      i++;
    }
    out.add(buffer.toString());
  }
  // 全文只有一行时 split 也返回一行，这里保持行数一致（注释整行删掉会留下空行，可接受）
  return out.join('\n');
}
