import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:mdiary/ui/md_fix/md_autocomplete.dart';
import 'package:mdiary/ui/md_fix/md_autocomplete_panel.dart';
import 'package:mdiary/ui/md_fix/md_image_size.dart';
import 'package:mdiary/ui/md_fix/md_segments.dart';
import 'package:mdiary/ui/md_fix/md_table_break.dart';
import 'package:mdiary/ui/md_fix/md_view_plus.dart';
import 'package:mdiary/ui/md_fix/md_widgets.dart';

/// 第 4 批对照基线：图片尺寸、单元格内换行、`[[` 补全。
void main() {
  group('图片尺寸解析', () {
    test('像素宽 / 宽x高 / 百分比 / 非尺寸文字', () {
      expect(MdImageSpec.parse('图|320').width, 320);
      expect(MdImageSpec.parse('图|320').text, '图');

      final both = MdImageSpec.parse('图|320x200');
      expect(both.width, 320);
      expect(both.height, 200);

      final percent = MdImageSpec.parse('图|50%');
      expect(percent.widthFactor, 0.5);
      expect(percent.width, isNull);

      final plain = MdImageSpec.parse('图|说明文字');
      expect(plain.hasSize, isFalse);
      expect(plain.text, '图|说明文字');

      expect(MdImageSpec.parse(null).hasSize, isFalse);
    });

    test('非法尺寸不当尺寸处理', () {
      expect(parseMdDimension('0'), isNull);
      expect(parseMdDimension('-5'), isNull);
      expect(parseMdDimension('abc'), isNull);
      expect(parseMdDimension('0%'), isNull);
    });

    test('图片引用判定', () {
      expect(isImageRef('a.png'), isTrue);
      expect(isImageRef('https://a.com/x.jpg'), isTrue);
      expect(isImageRef('某笔记'), isFalse);
    });
  });

  group('单元格内换行', () {
    test('表格行里的 <br> 变占位符，正文与代码块不受影响', () {
      const source = '''
| 列 A | 列 B |
| --- | --- |
| 第一行<br>第二行 | 正常 |
''';
      final next = normalizeTableBreaks(source);
      expect(next.contains(mdCellBreakToken), isTrue);
      expect(next.contains('<br>'), isFalse);

      const prose = '正文里的 <br> 保持原样\n';
      expect(normalizeTableBreaks(prose), prose);

      const fenced = '''
```
| a | b |
| 1<br>2 | 3 |
```
''';
      expect(normalizeTableBreaks(fenced).contains('<br>'), isTrue);
    });

    test('分隔行不算表格行', () {
      expect(isMdTableRow('| --- | :---: |'), isFalse);
      expect(isMdTableRow('| a | b |'), isTrue);
      expect(isMdTableRow('普通一行'), isFalse);
    });

    testWidgets('表格渲染不炸，两段文字都在', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownViewPlus(
                data: '| 列 A | 列 B |\n| --- | --- |\n| 第一行<br>第二行 | 正常 |\n',
                resolveLocalPath: (_) => null,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('第一行', findRichText: true), findsWidgets);
      expect(find.textContaining('第二行', findRichText: true), findsWidgets);
      expect(find.textContaining('<br>', findRichText: true), findsNothing);
    });
  });

  group('图片渲染', () {
    testWidgets('![图|200](远程) 显示尺寸约束与灯箱入口', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownViewPlus(
                data: '![示意|200](https://example.com/a.png)\n',
                resolveLocalPath: (_) => null,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      // alt 里的尺寸不该漏到文件名标签上
      expect(find.textContaining('示意|200', findRichText: true), findsNothing);
      expect(find.textContaining('示意', findRichText: true), findsWidgets);
    });

    testWidgets('![[图.png|200]] 被识别为嵌入而不是「! + 内链」', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownViewPlus(
                data: '前文\n\n![[不存在的图.png|200]]\n',
                resolveLocalPath: (_) => null,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('![[', findRichText: true), findsNothing);
      expect(find.textContaining('不存在的图', findRichText: true), findsWidgets);
      // 尺寸不进文件名标签
      expect(find.textContaining('不存在的图.png|200', findRichText: true), findsNothing);
    });

    testWidgets('![[某笔记]] 走子笔记嵌入卡', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: MarkdownViewPlus(
                data: '![[某笔记]]\n',
                resolveLocalPath: (_) => null,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(EmbedCard), findsOneWidget);
      expect(find.textContaining('某笔记', findRichText: true), findsWidgets);
    });

    test('行内嵌入语法把尺寸写进属性', () {
      final doc = md.Document(
        inlineSyntaxes: <md.InlineSyntax>[MdWikiEmbedSyntax()],
      );
      final nodes = doc.parseLines(<String>['![[图.png|200]]']);
      final paragraph = nodes.first as md.Element;
      final element = paragraph.children!.first as md.Element;
      expect(element.tag, 'wikiembed');
      expect(element.attributes['ref'], '图.png');
      expect(element.attributes['width'], '200');
    });

    test('整行嵌入分段后 slug 与尺寸分开', () {
      final segment = splitMdSegments('![[图.png|320x240]]\n').single;
      expect(segment.kind, MdSegmentKind.embed);
      expect(segment.slug, '图.png');
      expect(segment.embedSize, '320x240');
    });
  });

  group('[[ 补全', () {
    test('光标在 [[ 后能识别关键词', () {
      const text = '见 [[学习笔';
      final trigger = detectWikiTrigger(text, text.length)!;
      expect(trigger.start, 2);
      expect(trigger.query, '学习笔');
    });

    test('已闭合 / 在写别名 / 跨行 都不弹', () {
      expect(detectWikiTrigger('见 [[学习笔记]]', 9), isNull);
      expect(detectWikiTrigger('见 [[学习笔记|别名', 14), isNull);
      expect(detectWikiTrigger('[[a\nb', 5), isNull);
    });

    test('围栏代码块与行内代码里不弹', () {
      const fenced = '```\n[[a\n```\n';
      expect(detectWikiTrigger(fenced, 7), isNull);
      expect(detectWikiTrigger('`[[a', 4), isNull);
    });

    test('候选排序：前缀优先，再按长度', () {
      final items = rankWikiCandidates('笔记', <String>[
        '我的笔记二',
        '笔记规范',
        '笔记',
        '读书笔记',
        '无关项',
      ]);
      expect(items.first.slug, '笔记');
      expect(items[1].slug, '笔记规范');
      expect(items.map((i) => i.slug), isNot(contains('无关项')));
      expect(items.last.slug, isNot(startsWith('无关')));
    });

    test('补全写回文本并定位光标', () {
      const text = '见 [[学习笔';
      final trigger = detectWikiTrigger(text, text.length)!;
      final result = applyWikiCompletion(
        text: text,
        cursor: text.length,
        trigger: trigger,
        slug: '学习笔记',
      );
      expect(result.text, '见 [[学习笔记]]');
      expect(result.cursor, result.text.length);
    });

    test('改已有链接不会出现 [[a]]]]', () {
      const text = '见 [[旧名]]';
      final cursor = '见 [[旧'.length;
      final trigger = detectWikiTrigger(text, cursor)!;
      final result = applyWikiCompletion(
        text: text,
        cursor: cursor,
        trigger: trigger,
        slug: '新名',
      );
      expect(result.text, '见 [[新名]]');
    });

    test('带小节与嵌入写法', () {
      const text = '[[学';
      final trigger = detectWikiTrigger(text, text.length)!;
      final withHeading = applyWikiCompletion(
        text: text,
        cursor: text.length,
        trigger: trigger,
        slug: '学习笔记',
        heading: '九月',
      );
      expect(withHeading.text, '[[学习笔记#九月]]');

      final embed = applyWikiCompletion(
        text: text,
        cursor: text.length,
        trigger: trigger,
        slug: '图.png',
        embed: true,
      );
      expect(embed.text, '![[图.png]]');
    });

    test('工具栏包裹（加粗）保持选区', () {
      const text = '这是重点';
      final result = applyWrap(
        text: text,
        selectionStart: 2,
        selectionEnd: 4,
        prefix: '**',
        suffix: '**',
      );
      expect(result.text, '这是**重点**');
      expect(result.cursor, result.text.length);
    });

    testWidgets('补全面板点选回传候选', (tester) async {
      MdCompletionItem? picked;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MdAutocompletePanel(
              items: const <MdCompletionItem>[
                MdCompletionItem(slug: '学习笔记', label: '学习笔记'),
                MdCompletionItem(slug: '读书笔记', label: '读书笔记'),
              ],
              onPick: (item) => picked = item,
            ),
          ),
        ),
      );
      await tester.tap(find.text('读书笔记'));
      await tester.pump();
      expect(picked?.slug, '读书笔记');
    });
  });
}
