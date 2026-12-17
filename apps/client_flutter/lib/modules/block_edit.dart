import 'module_spec.dart';

/// 正文里一个 fenced 块（含模块块与普通代码块）。
class FencedBlock {
  const FencedBlock({
    required this.lang,
    required this.content,
    required this.start,
    required this.end,
    required this.moduleIndex,
  });

  final String lang;
  final String content;

  /// 块在正文中的字符区间（含围栏行）。
  final int start;
  final int end;

  /// 在**已注册模块块**中的序号（-1 表示普通代码块）。
  final int moduleIndex;
}

/// 扫描正文所有 fenced 块（``` 开闭配对，忽略未闭合尾块）。
List<FencedBlock> findBlocks(String body) {
  final lines = body.split('\n');
  final blocks = <FencedBlock>[];
  var offset = 0;
  var moduleIndex = 0;
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('```')) {
      final lang = trimmed.substring(3).trim();
      final start = offset;
      final content = StringBuffer();
      var j = i + 1;
      var closed = false;
      while (j < lines.length) {
        if (lines[j].trimLeft().startsWith('```')) {
          closed = true;
          break;
        }
        content.writeln(lines[j]);
        j++;
      }
      if (closed) {
        var end = start;
        for (var k = i; k <= j; k++) {
          end += lines[k].length + 1;
        }
        final isModule = ModuleRegistry.isModuleLang(lang);
        blocks.add(
          FencedBlock(
            lang: lang,
            content: content.toString(),
            start: start,
            end: end > body.length ? body.length : end,
            moduleIndex: isModule ? moduleIndex++ : -1,
          ),
        );
        offset = end;
        i = j + 1;
        continue;
      }
    }
    offset += line.length + 1;
    i++;
  }
  return blocks;
}

/// 翻转正文第 [index] 个任务 checkbox（`- [ ]` ↔ `- [x]`），返回新正文。
String flipTask(String body, int index, bool checked) {
  // 允许 callout 引用行：`> - [ ]`、`>   - [x]`。
  final pattern = RegExp(
    r'^((?:\s*>\s*)*\s*[-*+]\s+\[)([ xX])(\])',
    multiLine: true,
  );
  var i = 0;
  for (final match in pattern.allMatches(body)) {
    if (i++ != index) continue;
    final pos = match.start + match.group(1)!.length;
    return body.replaceRange(pos, pos + 1, checked ? 'x' : ' ');
  }
  return body;
}

/// 把已顺延的任务勾上并追加「已顺延 月-日」；原任务保留可查。
String markRolledOverTasks(String body, List<String> tasks, String label) {
  var result = body;
  for (final task in tasks) {
    final text = task.trim();
    if (text.isEmpty) continue;
    final pattern = RegExp(
      r'^((?:\s*>\s*)*\s*[-*+]\s+\[)([ ])(\]\s*)'
      '${RegExp.escape(text)}'
      r'\s*$',
      multiLine: true,
    );
    result = result.replaceFirstMapped(pattern, (match) {
      return '${match.group(1)}x${match.group(3)}$text（已顺延 $label）';
    });
  }
  return result;
}

/// 在正文任意位置插入一块后的结果：新正文 + 这一块自己的字符区间。
class BlockInsertion {
  const BlockInsertion({
    required this.text,
    required this.start,
    required this.end,
  });

  final String text;

  /// 插入的块在新正文里的起点（不含自动补的分隔空行）。
  final int start;

  /// 插入的块在新正文里的终点（含块自身末尾的换行）。
  final int end;
}

/// 在 [offset] 处插入一块源码（块的上面、下面都走这里）。
///
/// 前后自动补空行把块和相邻段落隔开；插入点落在文首/文末时不补多余空行。
/// 返回值里的区间就是这一块本身，渲染层可以拿它立刻换成源码输入框。
BlockInsertion planBlockInsertion(String body, int offset, String token) {
  final at = offset.clamp(0, body.length);
  final before = body.substring(0, at);
  final after = body.substring(at);

  var prefix = '';
  if (before.isNotEmpty) {
    if (before.endsWith('\n\n')) {
      prefix = '';
    } else if (before.endsWith('\n')) {
      prefix = '\n';
    } else {
      prefix = '\n\n';
    }
  }

  final block = token.endsWith('\n') ? token : '$token\n';

  var suffix = '';
  if (after.isNotEmpty && !after.startsWith('\n')) suffix = '\n';

  final start = at + prefix.length;
  return BlockInsertion(
    text: body.replaceRange(at, at, '$prefix$block$suffix'),
    start: start,
    end: start + block.length,
  );
}

/// 替换第 [moduleIndex] 个模块块的内容（保留围栏语言），返回新正文。
String replaceBlock(String body, int moduleIndex, String newContent) {
  final blocks = findBlocks(body);
  for (final block in blocks) {
    if (block.moduleIndex != moduleIndex) continue;
    final fence = '```${block.lang}';
    final replacement = '$fence\n$newContent\n```';
    return body.replaceRange(block.start, block.end, replacement);
  }
  return body;
}
