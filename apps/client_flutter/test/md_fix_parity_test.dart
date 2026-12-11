import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:mdiary/ui/md_fix/md_frontmatter.dart';
import 'package:mdiary/ui/md_fix/md_inline.dart';
import 'package:mdiary/ui/md_fix/md_segments.dart';
import 'package:mdiary/ui/md_fix/md_view_plus.dart';
import 'package:mdiary/ui/md_fix/md_widgets.dart';

/// 对照基线：`test/fixtures/md_render_demo.md`（就是用户的《Markdown 渲染特性演示》）。
/// 每修一项就把对应断言从「旧行为」翻到「新行为」，差值即收敛表。
void main() {
  group('分段器 · 围栏安全', () {
    test('代码块里的公式与嵌入标记不被切段', () {
      const source = '''
前面一段

```bash
echo \$\$
\$\$
![[子笔记]]
```

后面一段
''';
      final segments = splitMdSegments(source);
      final code = segments.where((s) => s.kind == MdSegmentKind.code).toList();
      expect(code.length, 1, reason: '整段围栏应成为唯一代码段');
      expect(code.single.codeLang, 'bash');
      expect(code.single.source, contains('echo \$\$'));
      expect(code.single.source, contains('![[子笔记]]'));
      expect(
        segments.where((s) => s.kind == MdSegmentKind.math),
        isEmpty,
        reason: '围栏内的 \$\$ 不是公式',
      );
      expect(
        segments.where((s) => s.kind == MdSegmentKind.embed),
        isEmpty,
        reason: '围栏内的 ![[ ]] 不是嵌入',
      );
    });

    test('普通围栏里的 mermaid 标记不被当成图', () {
      const source = '''
```text
```mermaid
A --> B
```
```
''';
      final segments = splitMdSegments(source);
      expect(
        segments.where((s) => s.kind == MdSegmentKind.mermaid),
        isEmpty,
      );
    });

    test('真正的 mermaid 围栏仍然成段', () {
      const source = '''
```mermaid
flowchart LR
    A --> B
```
''';
      final segments = splitMdSegments(source);
      expect(segments.single.kind, MdSegmentKind.mermaid);
      expect(segments.single.source, contains('flowchart'));
    });

    test('块级公式成段', () {
      const source = '''
\$\$
\\frac{a}{b}
\$\$
''';
      final segments = splitMdSegments(source);
      expect(segments.single.kind, MdSegmentKind.math);
      expect(segments.single.tex, contains(r'\frac{a}{b}'));
    });
  });

  group('分段器 · Callout', () {
    test('识别类型、标题与正文', () {
      const source = '''
> [!tip] 技巧标题
> 正文一行
> - 列表项
''';
      final segments = splitMdSegments(source);
      final callout = segments.single;
      expect(callout.kind, MdSegmentKind.callout);
      expect(callout.calloutType, 'tip');
      expect(callout.calloutTitle, '技巧标题');
      expect(callout.calloutBody, '正文一行\n- 列表项');
      expect(callout.calloutFolded, isFalse);
    });

    test('`-` 标记为默认折叠', () {
      const source = '''
> [!abstract]- 点击展开
> 收起的正文
''';
      final segments = splitMdSegments(source);
      expect(segments.single.calloutFolded, isTrue);
      expect(segments.single.calloutType, 'abstract');
    });

    test('普通引用不误判成 Callout', () {
      const source = '''
> 普通引用
> 第二行
''';
      final segments = splitMdSegments(source);
      expect(segments.single.kind, MdSegmentKind.text);
      expect(segments.single.text, contains('> 普通引用'));
    });
  });

  group('注释剥离', () {
    test('行内与跨行都隐藏', () {
      const source = '可见 %%行内隐藏%% 也可\n%%跨行\n隐藏%%结束';
      final stripped = stripMdComments(source);
      expect(stripped.contains('行内隐藏'), isFalse);
      expect(stripped.contains('跨行'), isFalse);
      expect(stripped.contains('可见'), isTrue);
      expect(stripped.trimRight().endsWith('结束'), isTrue);
    });

    test('围栏里的 %% 保留', () {
      const source = '''
```bash
echo %%keep%%
%%also_keep%%
```
''';
      expect(stripMdComments(source).contains('%%keep%%'), isTrue);
    });
  });

  group('行内语法', () {
    List<md.Node> nodesOf(String source) {
      final document = md.Document(
        extensionSet: md.ExtensionSet.gitHubFlavored,
        inlineSyntaxes: <md.InlineSyntax>[
          MdEscapedDollarSyntax(),
          MdHighlightSyntax(),
          MdMathInlineSyntax(),
          MdWikiSyntax(),
        ],
      );
      return document.parseLines(source.split('\n'));
    }

    List<md.Element> elementsOf(List<md.Node> nodes) {
      final out = <md.Element>[];
      void walk(md.Node node) {
        if (node is md.Element) {
          out.add(node);
          for (final child in node.children ?? const <md.Node>[]) {
            walk(child);
          }
        }
      }

      for (final node in nodes) {
        walk(node);
      }
      return out;
    }

    String textOf(List<md.Node> nodes) {
      final buffer = StringBuffer();
      void walk(md.Node node) {
        if (node is md.Text) {
          buffer.write(node.text);
        } else if (node is md.Element) {
          for (final child in node.children ?? const <md.Node>[]) {
            walk(child);
          }
        }
      }

      for (final node in nodes) {
        walk(node);
      }
      return buffer.toString();
    }

    test('货币不再被当成公式', () {
      final elements = elementsOf(nodesOf(r'这支笔价格 $5 到 $10。'));
      expect(elements.where((e) => e.tag == 'mathinline'), isEmpty);
    });

    test('正常行内公式仍然渲染', () {
      final elements = elementsOf(nodesOf(r'当 $a \ne 0$ 时成立。'));
      final math = elements.where((e) => e.tag == 'mathinline').toList();
      expect(math.length, 1);
      expect(math.single.textContent, contains(r'\ne'));
    });

    test(r'\$ 转义为字面美元符', () {
      final nodes = nodesOf(r'花了 \$99 买书。');
      expect(elementsOf(nodes).where((e) => e.tag == 'mathinline'), isEmpty);
      expect(textOf(nodes), contains(r'$99'));
    });

    test('==高亮== 产出 mdh 元素', () {
      final elements = elementsOf(nodesOf('==重点内容=='));
      final mark = elements.where((e) => e.tag == 'mdh').toList();
      expect(mark.length, 1);
      expect(mark.single.textContent, '重点内容');
    });

    test('wiki 别名/标题被拆成属性', () {
      final elements = elementsOf(
        nodesOf('[[笔记甲|点这里]]、[[笔记甲#小节]]、[[#1. 标题层级]]'),
      );
      final wiki = elements.where((e) => e.tag == 'wiki').toList();
      expect(wiki.length, 3);
      expect(wiki[0].attributes['slug'], '笔记甲');
      expect(wiki[0].attributes['display'], '点这里');
      expect(wiki[1].attributes['slug'], '笔记甲');
      expect(wiki[1].attributes['heading'], '小节');
      expect(wiki[2].attributes['heading'], '1. 标题层级');
    });
  });

  group('Frontmatter 往返', () {
    const source = '''
---
title: 旧标题
aliases:
  - MD 渲染测试
  - Obsidian vs VSCode
tags:
  - markdown
created: 2026-12-10
status: 草稿
---

正文第一段。
''';

    test('未知键被保留，受管键被覆盖', () {
      final parsed = parseMdFrontmatter(source);
      expect(parsed.title, '旧标题');
      expect(parsed.body.trim(), '正文第一段。');
      final rebuilt = buildMdFrontmatter(
        rawBlock: parsed.rawBlock,
        overrides: <String, String>{
          'title': '新标题',
          'date': '2026-12-11',
          'tags': '[markdown, obsidian]',
        },
        body: parsed.body,
      );
      expect(rebuilt.contains('title: 新标题'), isTrue);
      expect(rebuilt.contains('title: 旧标题'), isFalse);
      expect(rebuilt.contains('aliases:'), isTrue);
      expect(rebuilt.contains('  - Obsidian vs VSCode'), isTrue);
      expect(rebuilt.contains('created: 2026-12-10'), isTrue);
      expect(rebuilt.contains('status: 草稿'), isTrue);
      expect(rebuilt.contains('tags: [markdown, obsidian]'), isTrue);
      expect(rebuilt.contains('  - markdown\n'), isFalse, reason: '旧的列表续行应被覆盖掉');
      expect(rebuilt.contains('正文第一段。'), isTrue);
    });

    test('没有 frontmatter 时按需生成', () {
      final rebuilt = buildMdFrontmatter(
        rawBlock: null,
        overrides: <String, String>{'title': '无标题', 'date': '2026-12-10'},
        body: '正文',
      );
      expect(rebuilt.startsWith('---\n'), isTrue);
      expect(rebuilt.contains('title: 无标题'), isTrue);
      expect(rebuilt.contains('date: 2026-12-10'), isTrue);
    });
  });

  group('图片分支', () {
    test('远程引用走联网分支', () {
      expect(isRemoteRef('https://example.com/a.png'), isTrue);
      expect(isRemoteRef('assets/abc.png'), isFalse);
    });
  });

  group('预览组件', () {
    // 用无界高度包一层：走 Column 全量渲染路径，测试里才能断到靠后的片段
    Widget host(String data) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: MarkdownViewPlus(
            data: data,
            resolveLocalPath: (_) => null,
            resolveNote: (_) => null,
          ),
        ),
      ),
    );

    testWidgets('Callout 渲染成卡片，不再出现 [!note] 原文', (tester) async {
      await tester.pumpWidget(
        host('''
> [!note] 普通提示
> 这是一条 note 类型的提示框。

> [!abstract]- 点击展开（折叠状态）
> 这条默认收起。
'''),
      );
      await tester.pump();
      expect(find.text('普通提示'), findsOneWidget);
      expect(find.textContaining('[!note]'), findsNothing);
      expect(find.textContaining('[!abstract]'), findsNothing);
      // 折叠的正文不展开
      expect(find.textContaining('这条默认收起'), findsNothing);
    });

    testWidgets('==高亮== 去掉等号并加底色', (tester) async {
      await tester.pumpWidget(host('==这是一段高亮文字=='));
      await tester.pump();
      expect(find.text('这是一段高亮文字'), findsOneWidget);
      expect(find.textContaining('=='), findsNothing);
    });

    testWidgets('%%注释%% 不显示', (tester) async {
      await tester.pumpWidget(host('可见内容 %%看不见的内容%% 结束'));
      await tester.pump();
      expect(find.textContaining('看不见的内容'), findsNothing);
      expect(find.textContaining('可见内容'), findsOneWidget);
    });

    testWidgets('脚注仍然渲染编号', (tester) async {
      await tester.pumpWidget(host('正文[^1]\n\n[^1]: 脚注正文'));
      await tester.pump();
      expect(find.textContaining('脚注正文', findRichText: true), findsOneWidget);
    });

    testWidgets('Mermaid 仍是源码卡片', (tester) async {
      await tester.pumpWidget(
        host('''
```mermaid
flowchart LR
    A --> B
```
'''),
      );
      await tester.pump();
      expect(find.text('Mermaid 图'), findsOneWidget);
    });

    testWidgets('演示文件整篇渲染不抛异常', (tester) async {
      final file = File('test/fixtures/md_render_demo.md');
      expect(file.existsSync(), isTrue, reason: '缺少测试基线文件');
      final data = file.readAsStringSync();
      await tester.pumpWidget(host(data));
      await tester.pump();
      expect(
        find.textContaining('Markdown 渲染特性演示', findRichText: true),
        findsWidgets,
      );
      expect(find.byType(Math), findsWidgets);
      expect(find.textContaining('普通提示', findRichText: true), findsOneWidget);
    });
  });
}
