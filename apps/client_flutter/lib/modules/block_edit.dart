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
  final pattern = RegExp(r'^(\s*[-*+] \[)([ xX])(\])', multiLine: true);
  var i = 0;
  for (final match in pattern.allMatches(body)) {
    if (i++ != index) continue;
    final pos = match.start + match.group(1)!.length;
    return body.replaceRange(pos, pos + 1, checked ? 'x' : ' ');
  }
  return body;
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
