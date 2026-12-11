import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/ui/md_fix/md_code.dart';
import 'package:mdiary/ui/md_fix/md_outline.dart';
import 'package:mdiary/ui/md_fix/md_segments.dart';
import 'package:mdiary/ui/md_fix/md_view_plus.dart';

/// 第 2 批对照基线：代码着色、标题 slug、预览锚点跳转、大纲面板。
void main() {
  group('代码块分段', () {
    test('围栏带语言 → code 段，保留原文', () {
      const source = '''
```python
def fib(n: int) -> int:
    return n
```
''';
      final segment = splitMdSegments(source).single;
      expect(segment.kind, MdSegmentKind.code);
      expect(segment.codeLang, 'python');
      expect(segment.source, contains('def fib'));
    });

    test('无语言标记时语言为空串', () {
      const source = '''
```
plain text
```
''';
      final segment = splitMdSegments(source).single;
      expect(segment.kind, MdSegmentKind.code);
      expect(segment.codeLang, '');
    });

    test('~~~ 围栏同样识别', () {
      const source = '''
~~~js
const a = 1;
~~~
''';
      final segment = splitMdSegments(source).single;
      expect(segment.kind, MdSegmentKind.code);
      expect(segment.codeLang, 'js');
    });
  });

  group('标题与 slug', () {
    test('ATX 标题成段并生成 slug', () {
      const source = '## 9. 数学公式\n正文\n### 2.1 扩展样式\n';
      final segments = splitMdSegments(source);
      final headings = segments
          .where((s) => s.kind == MdSegmentKind.heading)
          .toList();
      expect(headings.length, 2);
      expect(headings[0].headingLevel, 2);
      expect(headings[0].headingSlug, '9-数学公式');
      expect(headings[1].headingSlug, '21-扩展样式');
    });

    test('同名标题自动加序号后缀', () {
      final headings = mdHeadings('## 小节\n## 小节\n');
      expect(headings.map((h) => h.slug).toList(), <String>['小节', '小节-1']);
    });

    test('引用块里的 # 不算标题', () {
      const source = '> # 不是标题\n';
      final segments = splitMdSegments(source);
      expect(segments.where((s) => s.kind == MdSegmentKind.heading), isEmpty);
    });

    test('代码块里的 # 不算标题', () {
      const source = '''
```bash
# 注释
echo hi
```
''';
      final segments = splitMdSegments(source);
      expect(segments.where((s) => s.kind == MdSegmentKind.heading), isEmpty);
    });
  });

  group('代码着色', () {
    test('注释、字符串、关键字分别成 token', () {
      const code = '// 说明\nconst name = "hi";\n';
      final tokens = tokenizeMdCode(code, MdCodeLanguage.of('dart'));
      final kinds = tokens.map((t) => t.kind).toSet();
      expect(kinds.contains(MdTokenKind.comment), isTrue);
      expect(kinds.contains(MdTokenKind.keyword), isTrue);
      expect(kinds.contains(MdTokenKind.string), isTrue);
      final joined = tokens.map((t) => t.text).join();
      expect(joined, code, reason: '分词不能丢字或改字');
    });

    test('python 的 # 注释与三引号字符串不吞全文', () {
      const code = '# 注释\ndef f():\n    return "x"\n';
      final tokens = tokenizeMdCode(code, MdCodeLanguage.of('python'));
      expect(tokens.map((t) => t.text).join(), code);
      expect(
        tokens.where((t) => t.kind == MdTokenKind.keyword).map((t) => t.text),
        containsAll(<String>['def', 'return']),
      );
    });

    test('未闭合字符串不跨行吃掉后面的代码', () {
      const code = "x = '未闭合\ny = 1\n";
      final tokens = tokenizeMdCode(code, MdCodeLanguage.of('python'));
      expect(tokens.map((t) => t.text).join(), code);
    });

    test('未知语言退化为字符串/数字着色，不崩', () {
      const code = 'abc "str" 42\n';
      final tokens = tokenizeMdCode(code, MdCodeLanguage.of('made-up-lang'));
      expect(tokens.map((t) => t.text).join(), code);
      expect(tokens.where((t) => t.kind == MdTokenKind.number), isNotEmpty);
    });
  });

  group('预览锚点与大纲', () {
    Widget host(String data, MdPreviewController controller) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MarkdownViewPlus(
            data: data,
            resolveLocalPath: (_) => null,
            controller: controller,
          ),
        ),
      ),
    );

    testWidgets('大纲拿到全部标题', (tester) async {
      final controller = MdPreviewController();
      await tester.pumpWidget(
        host('# 一级\n\n## 9. 数学公式\n\n正文\n\n```dart\nvoid main() {}\n```\n', controller),
      );
      await tester.pump();
      expect(controller.headings.map((h) => h.slug).toList(),
          <String>['一级', '9-数学公式']);
    });

    testWidgets('jumpToSlug 命中返回 true', (tester) async {
      final controller = MdPreviewController();
      await tester.pumpWidget(host('## 9. 数学公式\n\n正文\n', controller));
      await tester.pump();
      expect(controller.jumpToSlug('#9-数学公式'), isTrue);
      expect(controller.jumpToSlug('不存在的标题'), isFalse);
    });

    testWidgets('代码块渲染语言角标，不再是灰底纯文本', (tester) async {
      await tester.pumpWidget(
        host('```python\ndef f():\n    return 1\n```\n', MdPreviewController()),
      );
      await tester.pump();
      expect(find.text('python'), findsOneWidget);
      expect(find.byType(CodeBlockView), findsOneWidget);
    });

    testWidgets('页内锚点链接不会当成外链抛给 onOpenLink', (tester) async {
      final opened = <String>[];
      final controller = MdPreviewController();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownViewPlus(
                data: '[跳到第 9 节](#9-数学公式)\n\n## 9. 数学公式\n\n正文\n',
                resolveLocalPath: (_) => null,
                controller: controller,
                onOpenLink: opened.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.text('跳到第 9 节'));
      await tester.pump();
      expect(opened, isEmpty);
    });

    testWidgets('演示文件：标题全部成段，代码块全部着色', (tester) async {
      final file = File('test/fixtures/md_render_demo.md');
      final data = file.readAsStringSync();
      final controller = MdPreviewController();
      await tester.pumpWidget(host(data, controller));
      await tester.pump();
      expect(controller.headings.length, greaterThan(10));
      expect(
        controller.headings.map((h) => h.slug),
        contains('9-数学公式'),
      );
      expect(find.byType(CodeBlockView), findsWidgets);
    });

    testWidgets('预览不显示 frontmatter 键值', (tester) async {
      final file = File('test/fixtures/md_render_demo.md');
      final data = file.readAsStringSync();
      await tester.pumpWidget(host(data, MdPreviewController()));
      await tester.pump();
      expect(find.textContaining('aliases', findRichText: true), findsNothing);
      expect(find.textContaining('created: 2026-12-10', findRichText: true),
          findsNothing);
    });

    testWidgets('标题里的行内格式不露原文', (tester) async {
      await tester.pumpWidget(
        host('## **加粗**标题与 ==高亮==\n\n正文\n', MdPreviewController()),
      );
      await tester.pump();
      expect(find.textContaining('**加粗**', findRichText: true), findsNothing);
      expect(find.textContaining('==高亮==', findRichText: true), findsNothing);
    });
  });
}
