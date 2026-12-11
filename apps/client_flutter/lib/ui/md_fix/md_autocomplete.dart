import 'dart:math' as math;

/// 编辑器侧 `[[` 补全：纯逻辑，不依赖任何编辑器控件。
///
/// 宿主只需要三件事：
/// 1. 监听 `TextField` 的 `onChanged` + `selection`，调 [detectWikiTrigger]；
/// 2. 有触发就调 [rankWikiCandidates]，把结果丢给 [MdAutocompleteList]（或你自己的弹窗）；
/// 3. 用户选中后调 [applyWikiCompletion]，把返回的整串文本塞回 controller。
class MdWikiTrigger {
  const MdWikiTrigger({required this.start, required this.query});

  /// `[[` 的第一个 `[` 在文本里的下标。
  final int start;

  /// `[[` 之后到光标之间的内容。
  final String query;

  /// 触发片段的结束位置（不含），即光标位置。
  int get end => start + 2 + query.length;
}

/// 光标是否处在围栏代码块里（代码块里不该弹补全）。
bool mdCursorInFence(String text, int cursor) {
  final limit = cursor.clamp(0, text.length);
  final head = text.substring(0, limit);
  final lines = head.split('\n');
  // 最后一行是光标所在行，尚未闭合
  String? fenceMarker;
  for (var i = 0; i < lines.length - 1; i++) {
    final trimmed = lines[i].trimLeft();
    if (fenceMarker == null) {
      if (trimmed.startsWith('```') || trimmed.startsWith('~~~')) {
        fenceMarker = trimmed.substring(0, 3);
      }
    } else if (trimmed.startsWith(fenceMarker)) {
      fenceMarker = null;
    }
  }
  return fenceMarker != null;
}

/// 光标前是否有未闭合的 `[[`，返回触发位置与已输入的关键词。
///
/// 以下情况一律不弹：不在同一行、已出现 `]]`、关键词里有 `|` 或 `#`（在写别名/小节）、
/// 处于围栏代码块、处于行内代码。
MdWikiTrigger? detectWikiTrigger(String text, int cursor) {
  if (text.isEmpty) return null;
  final limit = cursor.clamp(0, text.length);
  final head = text.substring(0, limit);
  final open = head.lastIndexOf('[[');
  if (open < 0) return null;
  final query = head.substring(open + 2);
  if (query.contains(']]') ||
      query.contains(']') ||
      query.contains('[') ||
      query.contains('|') ||
      query.contains('#') ||
      query.contains('\n')) {
    return null;
  }
  // 行内代码里不弹
  final lineStart = head.lastIndexOf('\n') + 1;
  final lineHead = head.substring(lineStart);
  if ('`'.allMatches(lineHead).length.isOdd) return null;
  if (mdCursorInFence(text, limit)) return null;
  return MdWikiTrigger(start: open, query: query);
}

/// 候选排序：前缀命中 > 包含命中 > 其它（保持原顺序），并给每条一个高亮区间。
List<MdCompletionItem> rankWikiCandidates(
  String query,
  Iterable<String> slugs, {
  int limit = 8,
}) {
  final normalizedQuery = query.trim().toLowerCase();
  final scored = <({MdCompletionItem item, int rank, int order})>[];
  var order = 0;
  for (final slug in slugs) {
    if (slug.trim().isEmpty) continue;
    final lower = slug.toLowerCase();
    int rank;
    if (normalizedQuery.isEmpty) {
      rank = 0;
    } else if (lower.startsWith(normalizedQuery)) {
      rank = 0;
    } else if (lower.contains(normalizedQuery)) {
      rank = 1;
    } else {
      order++;
      continue;
    }
    scored.add((
      item: MdCompletionItem(
        slug: slug,
        label: slug,
        matchStart: normalizedQuery.isEmpty
            ? 0
            : math.max(0, lower.indexOf(normalizedQuery)),
        matchLength: normalizedQuery.length,
      ),
      rank: rank,
      order: order++,
    ));
  }
  scored.sort((a, b) {
    final byRank = a.rank.compareTo(b.rank);
    if (byRank != 0) return byRank;
    final byLength = a.item.slug.length.compareTo(b.item.slug.length);
    if (byLength != 0) return byLength;
    return a.order.compareTo(b.order);
  });
  return <MdCompletionItem>[
    for (final entry in scored.take(math.max(0, limit))) entry.item,
  ];
}

/// 一条补全候选。
class MdCompletionItem {
  const MdCompletionItem({
    required this.slug,
    required this.label,
    this.matchStart = 0,
    this.matchLength = 0,
    this.hint,
  });

  final String slug;
  final String label;

  /// 用于把命中的几个字加粗高亮。
  final int matchStart;
  final int matchLength;
  final String? hint;
}

/// 补全结果：替换后的完整文本 + 新光标位置。
class MdInsertion {
  const MdInsertion({required this.text, required this.cursor});
  final String text;
  final int cursor;
}

/// 把 `[[已输入` 替换成 `[[slug]]`（或 `[[slug#小节]]` / `![[slug]]`），光标落在 `]]` 之后。
///
/// [cursor] 传当前真实光标；若触发位置之后还有 `]]`（用户是在改已有链接），
/// 会一并吞掉旧的闭合符，不会出现 `[[a]]]]`。
MdInsertion applyWikiCompletion({
  required String text,
  required int cursor,
  required MdWikiTrigger trigger,
  required String slug,
  String? heading,
  bool embed = false,
}) {
  final limit = cursor.clamp(0, text.length);
  var end = limit;
  if (text.startsWith(']]', end)) {
    end += 2;
  } else {
    // 光标停在已有链接中间：把这一行后面最近的 `]]` 一起换掉，避免 `[[新名]]名]]`
    final lineEnd = text.indexOf('\n', end);
    final close = text.indexOf(']]', end);
    if (close >= 0 && (lineEnd < 0 || close < lineEnd)) {
      end = close + 2;
    }
  }
  final target = StringBuffer()..write(embed ? '![[' : '[[');
  target.write(slug);
  if (heading != null && heading.trim().isNotEmpty) {
    target.write('#');
    target.write(heading.trim());
  }
  target.write(']]');
  final insertion = target.toString();
  final next = text.replaceRange(trigger.start, end, insertion);
  return MdInsertion(text: next, cursor: trigger.start + insertion.length);
}

/// 纯文本插入（不涉及 `[[`），例如工具栏点「加粗」。
MdInsertion applyWrap({
  required String text,
  required int selectionStart,
  required int selectionEnd,
  required String prefix,
  required String suffix,
}) {
  final start = math.min(selectionStart, selectionEnd).clamp(0, text.length);
  final stop = math.max(selectionStart, selectionEnd).clamp(0, text.length);
  final selected = text.substring(start, stop);
  final next = text.replaceRange(start, stop, '$prefix$selected$suffix');
  return MdInsertion(
    text: next,
    cursor: selected.isEmpty
        ? start + prefix.length
        : start + prefix.length + selected.length + suffix.length,
  );
}
