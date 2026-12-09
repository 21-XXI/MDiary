import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/modules/block_edit.dart';
import 'package:mdiary/modules/module_spec.dart';
import 'package:mdiary/ui/markdown_extras.dart';
import 'package:mdiary/ui/markdown_view.dart';

/// E1b：模块框架 / 块定位改写 / 坏 JSON 卡片 / 懒渲染。
class _TestSpec extends ModuleSpec {
  @override
  String get lang => 'mdiary-test';

  @override
  String get title => '测试模块';

  @override
  Object parse(String json) {
    final decoded = jsonDecode(json);
    if (decoded is! Map || decoded['v'] is! int) {
      throw ModuleParseException('需要 {"v": int}');
    }
    return decoded['v']! as int;
  }

  @override
  String serialize(Object state) => jsonEncode(<String, Object?>{'v': state});

  @override
  Widget build(
    BuildContext context,
    Object state,
    void Function(String newJson)? onChanged,
  ) {
    final v = state as int;
    return TextButton(
      onPressed: onChanged == null ? null : () => onChanged(serialize(v + 1)),
      child: Text('v=$v'),
    );
  }
}

void main() {
  setUpAll(() {
    ModuleRegistry.register(_TestSpec());
  });

  test('findBlocks/replaceBlock：模块序号稳定、普通代码块不计入', () {
    const body = '# 导览\n'
        '```mdiary-test\n{"v":1}\n```\n'
        '中段\n'
        '```dart\nvar x = 1;\n```\n'
        '```mdiary-test\n{"v":2}\n```\n';
    final blocks = findBlocks(body);
    expect(blocks.length, 3);
    expect(blocks[0].moduleIndex, 0);
    expect(blocks[1].moduleIndex, -1);
    expect(blocks[2].moduleIndex, 1);

    final updated = replaceBlock(body, 1, '{"v":9}');
    expect(updated, contains('{"v":9}'));
    expect(updated, contains('{"v":1}'));
    expect(updated, contains('var x = 1;'));
    expect(findBlocks(updated)[2].content.trim(), '{"v":9}');
  });

  test('splitMarkdownSegments：模块块分发与序号', () {
    const body = '前文\n```mdiary-test\n{"v":1}\n```\n后文\n';
    final segments = splitMarkdownSegments(body);
    expect(segments.length, 3);
    expect(segments[1].moduleLang, 'mdiary-test');
    expect(segments[1].moduleIndex, 0);
    expect(segments[1].moduleContent, '{"v":1}');
  });

  testWidgets('坏 JSON 出错误卡片保留原文；好 JSON 交互回写', (tester) async {
    String? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 400,
          child: MarkdownView(
            data: '```mdiary-test\nnot json\n```\n',
            resolveLocalPath: (_) => null,
            onModuleChanged: (lang, index, json) => changed = json,
          ),
        ),
      ),
    );
    expect(find.textContaining('数据损坏'), findsOneWidget);
    expect(find.textContaining('not json'), findsWidgets);

    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 400,
          child: MarkdownView(
            data: '```mdiary-test\n{"v":1}\n```\n',
            resolveLocalPath: (_) => null,
            onModuleChanged: (lang, index, json) => changed = json,
          ),
        ),
      ),
    );
    await tester.tap(find.text('v=1'));
    expect(changed, '{"v":2}');
  });

  testWidgets('长文懒渲染：只构建可见片段', (tester) async {
    final buffer = StringBuffer();
    for (var i = 0; i < 200; i++) {
      buffer.writeln('## 标题 $i\n\n段落 $i 的内容。\n');
    }
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 400,
          child: MarkdownView(
            data: buffer.toString(),
            resolveLocalPath: (_) => null,
          ),
        ),
      ),
    );
    final built = tester.widgetList(find.byType(MarkdownBody)).length;
    expect(built, lessThan(20));
  });
}
