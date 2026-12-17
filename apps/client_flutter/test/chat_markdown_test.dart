import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/ui/chat_markdown.dart';

void main() {
  testWidgets('AI 回复按 md 渲染：标题/加粗/列表都不露原文符号', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 420,
            child: ChatMarkdown('## 今日小结\n\n**重点**：写了三条\n\n- 一\n- 二'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('今日小结'), findsOneWidget);
    expect(find.text('## 今日小结'), findsNothing);
    // 加粗段落在同一段里合成 RichText，按整段文字找。
    expect(find.textContaining('重点：写了三条'), findsOneWidget);
    expect(find.textContaining('**重点**'), findsNothing);
    expect(find.text('一'), findsOneWidget);
  });

  testWidgets('行内高亮与公式交给 md 语法，代码块保留等宽', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 420,
            child: ChatMarkdown('这行 ==很重要==，行内 `code`。\n\n```dart\nfinal x = 1;\n```'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('很重要'), findsOneWidget);
    expect(find.textContaining('==很重要=='), findsNothing);
    expect(find.textContaining('final x = 1;'), findsOneWidget);
  });

  testWidgets('空内容显示占位符，不抛异常', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: ChatMarkdown('   '))),
    );
    await tester.pumpAndSettle();
    expect(find.text('…'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}