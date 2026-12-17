import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/modules/block_edit.dart';
import 'package:mdiary/ui/md_fix/md_segments.dart';
import 'package:mdiary/ui/md_fix/md_view_plus.dart';

void main() {
  testWidgets('点块就地编辑：没有提交按钮，停顿后自动写回', (tester) async {
    final commits = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: MarkdownViewPlus(
              data: '第一段正文\n\n第二段正文',
              resolveLocalPath: (_) => null,
              editable: true,
              onSegmentCommit: (start, end, replacement) {
                commits.add(replacement);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('完成'), findsNothing);
    await tester.tap(find.text('第一段正文'));
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);

    await tester.enterText(find.byType(TextField), '第一段改过了');
    await tester.pump(const Duration(milliseconds: 700));
    expect(commits.last, contains('第一段改过了'));
  });

  testWidgets('文末 + 插入符号后直接进入编辑', (tester) async {
    final key = GlobalKey<_HarnessState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: _Harness(key: key),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('H1'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), '# 新标题');
    await tester.pump(const Duration(milliseconds: 700));
    expect(key.currentState!.data, contains('# 新标题'));
  });

  test('planBlockInsertion：块前块后都补空行，文首文末不多补', () {
    // 块中间插入：前后至少隔一个空行，块的区间不含补的空行。
    final middle = planBlockInsertion('AAA\n\nBBB', 3, '```js\nx\n```');
    expect(middle.text, 'AAA\n\n```js\nx\n```\n\n\nBBB');
    expect(
      middle.text.substring(middle.start, middle.end),
      '```js\nx\n```\n',
    );

    // 文首插入：不补前缀。
    final head = planBlockInsertion('BBB', 0, '# T');
    expect(head.text, '# T\n\nBBB');

    // 文末插入：不补后缀。
    final tail = planBlockInsertion('AAA', 3, '# T');
    expect(tail.text, 'AAA\n\n# T\n');
    expect(tail.start, 5);
  });

  test('段落级分段：相邻段落拆开、松散列表/跨段引用不拆、空标题单独成块', () {
    const source =
        '第一段\n\n第二段\n\n- 项一\n- 项二\n\n- 项三\n\n> 引用一\n\n> 引用二\n\n## \n尾段';
    final segments = splitMdSegments(source);
    expect(
      segments.map((s) => s.kind).toList(),
      <MdSegmentKind>[
        MdSegmentKind.text,
        MdSegmentKind.text,
        MdSegmentKind.text,
        MdSegmentKind.text,
        MdSegmentKind.heading,
        MdSegmentKind.text,
      ],
    );
    expect(segments[0].text!.trim(), '第一段');
    expect(segments[1].text!.trim(), '第二段');
    expect(
      source.substring(segments[0].sourceStart, segments[0].sourceEnd),
      '第一段\n',
      reason: '段落块的区间只覆盖自己，不含后面的空行',
    );
    expect(segments[2].text, contains('- 项一'));
    expect(segments[2].text, contains('- 项三'), reason: '松散列表不拆');
    expect(segments[3].text, contains('> 引用一'));
    expect(segments[3].text, contains('> 引用二'), reason: '跨段引用不拆');
    expect(segments[4].headingLevel, 2);
    expect(segments[4].headingText, '', reason: '空标题 `## ` 独立成块');
    expect(segments[5].text!.trim(), '尾段');
  });

  testWidgets('相邻段落各自成块：可在两段之间悬停插入', (tester) async {
    final key = GlobalKey<_HarnessState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: _Harness(key: key, initial: '第一段正文\n\n第二段正文'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    // 悬停第二段：它的上方插入点就在两段之间（以前两段同块，只能插在整块上面）。
    await gesture.moveTo(tester.getCenter(find.text('第二段正文')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('在这块上方插入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('H1'));
    await tester.pumpAndSettle();

    final data = key.currentState!.data;
    final first = data.indexOf('第一段正文');
    final block = data.indexOf('# ');
    final second = data.indexOf('第二段正文');
    expect(first, greaterThanOrEqualTo(0));
    expect(block, greaterThan(first), reason: '新块落在第一段之后');
    expect(second, greaterThan(block), reason: '新块落在第二段之前');
  });

  testWidgets('悬停块可以用"上方/下方插入"在任意位置加块', (tester) async {
    final key = GlobalKey<_HarnessState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 600,
            child: _Harness(key: key, initial: '# 标题\n\n第一段正文'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 没悬停时不该露出插入按钮。
    expect(find.byTooltip('在这块上方插入'), findsNothing);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('第一段正文')));
    await tester.pumpAndSettle();
    expect(find.byTooltip('在这块上方插入'), findsOneWidget);

    await tester.tap(find.byTooltip('在这块上方插入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('H1'));
    await tester.pumpAndSettle();

    // 新块落在标题和正文之间（上方插入 = 落在这一块的起点之前）。
    final data = key.currentState!.data;
    final inserted = data.indexOf('# 标题') + '# 标题'.length;
    expect(data.substring(inserted), startsWith('\n\n# '));
    expect(data.indexOf('第一段正文'), greaterThan(inserted + 3));
  });

  testWidgets('窄窗便签标题栏不溢出，操作收进更多菜单', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            height: 600,
            child: MarkdownViewPlus(
              data: '> [!ai-plan] 今天的学习计划\n> - [ ] 数学\n> - [ ] 英语',
              resolveLocalPath: (_) => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('更多'), findsOneWidget);
  });
}

class _Harness extends StatefulWidget {
  const _Harness({super.key, this.initial = ''});

  final String initial;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late var data = widget.initial;

  @override
  Widget build(BuildContext context) {
    return MarkdownViewPlus(
      data: data,
      resolveLocalPath: (_) => null,
      editable: true,
      onSegmentCommit: (start, end, replacement) {
        setState(() {
          data = data.replaceRange(start, end, replacement);
        });
      },
    );
  }
}
