import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/ui/markdown_editor.dart';

/// v2.8：Markdown 编辑辅助（高亮/配对/续行/查找/大纲）。
void main() {
  test('标题行整行高亮加粗', () {
    final spans = highlightMarkdownLine(
      '## 今天',
      base: const TextStyle(),
      heading: const Color(0xFF0000FF),
      code: const Color(0xFF00AA00),
      mathColor: const Color(0xFFAA00AA),
      link: const Color(0xFF0000AA),
    );
    expect(spans.single.style?.fontWeight, FontWeight.w700);
    expect(spans.single.style?.color, const Color(0xFF0000FF));
  });

  test('行内代码与公式有独立样式', () {
    final spans = highlightMarkdownLine(
      '前 `code` 和 \$x^2\$',
      base: const TextStyle(),
      heading: const Color(0xFF0000FF),
      code: const Color(0xFF00AA00),
      mathColor: const Color(0xFFAA00AA),
      link: const Color(0xFF0000AA),
    );
    expect(spans.any((s) => s.style?.color == const Color(0xFF00AA00)), isTrue);
    expect(spans.any((s) => s.style?.color == const Color(0xFFAA00AA)), isTrue);
  });

  test('自动配对括号并选中中间', () {
    final formatter = AutoPairFormatter();
    final value = formatter.formatEditUpdate(
      const TextEditingValue(text: ''),
      const TextEditingValue(
        text: '(',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    expect(value.text, '()');
    expect(value.selection.baseOffset, 1);
  });

  test('回车续列表，空项取消', () {
    const value = TextEditingValue(
      text: '- 第一项',
      selection: TextSelection.collapsed(offset: 5),
    );
    final next = continueListOnEnter(value);
    expect(next?.text, '- 第一项\n- ');

    const empty = TextEditingValue(
      text: '- ',
      selection: TextSelection.collapsed(offset: 2),
    );
    expect(continueListOnEnter(empty)?.text, '');
  });

  test('有序列表编号递增', () {
    const value = TextEditingValue(
      text: '1. a',
      selection: TextSelection.collapsed(offset: 4),
    );
    expect(continueListOnEnter(value)?.text, '1. a\n2. ');
  });

  test('查找替换：全部替换与大小写', () {
    final controller = TextEditingController(text: 'Cat cat CAT');
    final find = FindReplaceController(controller)
      ..query = 'cat'
      ..replacement = 'dog';
    expect(find.replaceAll(), 3);
    expect(controller.text, 'dog dog dog');

    controller.text = 'Cat cat';
    final sensitive = FindReplaceController(controller)
      ..query = 'cat'
      ..replacement = 'dog'
      ..caseSensitive = true;
    expect(sensitive.replaceAll(), 1);
    expect(controller.text, 'Cat dog');
  });

  test('斜体与删除线有独立样式', () {
    final spans = highlightMarkdownLine(
      '前 *斜* 和 _斜2_ 与 ~~删~~',
      base: const TextStyle(),
      heading: const Color(0xFF0000FF),
      code: const Color(0xFF00AA00),
      mathColor: const Color(0xFFAA00AA),
      link: const Color(0xFF0000AA),
    );
    expect(
      spans.where((s) => s.style?.fontStyle == FontStyle.italic).length,
      2,
    );
    expect(
      spans.any((s) => s.style?.decoration == TextDecoration.lineThrough),
      isTrue,
    );
  });

  test('围栏内整行等宽代码色，围栏行本身着色', () {
    const base = TextStyle();
    final fence = editorLineSpans(
      '```dart',
      base: base,
      heading: const Color(0xFF0000FF),
      code: const Color(0xFF00AA00),
      mathColor: const Color(0xFFAA00AA),
      link: const Color(0xFF0000AA),
      inFence: false,
    );
    expect(fence.single.style?.color, const Color(0xFF00AA00));
    final inside = editorLineSpans(
      'var x = 1;',
      base: base,
      heading: const Color(0xFF0000FF),
      code: const Color(0xFF00AA00),
      mathColor: const Color(0xFFAA00AA),
      link: const Color(0xFF0000AA),
      inFence: true,
    );
    expect(inside.single.style?.color, const Color(0xFF00AA00));
    expect(inside.single.style?.fontFamily, 'Cascadia Mono');
  });

  testWidgets('行号沟与控制器 span 完全一致（粗体标题/围栏/软换行度量同源）', (tester) async {
    const text =
        '# 一个很长很长很长很长很长很长很长很长很长很长很长很长的标题\n'
        '普通 *斜体* 与 ~~删除线~~ 和 `code`\n'
        '```dart\n'
        'var x = 1;\n'
        '```\n'
        '结尾';
    final controller = MarkdownEditingController(text: text);
    bool? parity;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            const style = TextStyle(fontSize: 16, height: 1.6);
            final scheme = Theme.of(context).colorScheme;
            final rendered = controller.buildTextSpan(
              context: context,
              style: style,
              withComposing: false,
            );
            final gutter = <TextSpan>[];
            var inFence = false;
            for (final line in text.split('\n')) {
              gutter.addAll(
                editorLineSpans(
                  line,
                  base: style,
                  heading: scheme.primary,
                  code: scheme.tertiary,
                  mathColor: scheme.secondary,
                  link: scheme.tertiary,
                  inFence: inFence,
                ),
              );
              if (line.trimLeft().startsWith('```')) inFence = !inFence;
            }
            String sig(TextSpan s) =>
                '${s.style?.color}|${s.style?.fontWeight}'
                '|${s.style?.fontStyle}|${s.style?.fontFamily}'
                '|${s.style?.decoration}';
            // 控制器会把相邻同样式行合并成一段，行号沟是按行建的：
            // 逐字比样式，保证两边每一字的观感完全一致。
            List<String> perChar(Iterable<TextSpan> spans) {
              final out = <String>[];
              for (final span in spans) {
                final body = span.text ?? '';
                for (var i = 0; i < body.length; i++) {
                  // 换行本身没有观感，行号沟那边不建换行 span，这里一并跳过。
                  if (body[i] == '\n') continue;
                  out.add(sig(span));
                }
              }
              return out;
            }

            final flat = perChar(
              rendered.children!.whereType<TextSpan>().where(
                (s) => s.text != '\n',
              ),
            );
            final gutterStyles = perChar(gutter);
            parity =
                flat.length == gutterStyles.length &&
                List.generate(
                  flat.length,
                  (i) => flat[i] == gutterStyles[i],
                ).every((ok) => ok);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(parity, isTrue);
  });

  test('大纲收集标题层级与偏移', () {
    final headings = collectHeadings('# 一\n\n## 二\n正文\n### 三');
    expect(headings.map((h) => h.title), <String>['一', '二', '三']);
    expect(headings.map((h) => h.level), <int>[1, 2, 3]);
  });
}
