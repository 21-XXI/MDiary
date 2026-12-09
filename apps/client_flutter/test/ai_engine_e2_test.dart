import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/modules/block_edit.dart';
import 'package:mdiary/modules/builtin.dart';
import 'package:mdiary/modules/ledger_module.dart';
import 'package:mdiary/modules/module_spec.dart';
import 'package:mdiary/modules/reading_module.dart';
import 'package:mdiary/modules/todo_module.dart';
import 'package:mdiary/ui/markdown_view.dart';

/// E2：三模块往返/交互回写 + 普通任务 checkbox 预览勾选。
void main() {
  setUpAll(registerBuiltinModules);

  test('三模块 parse/serialize 往返稳定', () {
    final todo = TodoModule();
    final todoState = todo.parse('{"items":[{"id":"1","text":"读","done":true,'
        '"priority":1,"minutes":40}]}');
    expect(todo.serialize(todoState), contains('"done":true'));
    expect(todo.parse(todo.serialize(todoState)), isA<List<TodoItem>>());

    final ledger = LedgerModule();
    final ledgerState = ledger.parse(
      '{"rows":[{"id":"1","amount":12.5,"category":"餐饮","note":"午饭"}]}',
    );
    expect((ledgerState as List<LedgerRow>).single.amount, 12.5);
    expect(ledger.parse(ledger.serialize(ledgerState)), isA<List<LedgerRow>>());

    final reading = ReadingModule();
    final readingState = reading.parse(
      '{"items":[{"id":"1","book":"Dart","pageFrom":0,"pageTo":100,'
      '"pageCurrent":50,"excerpt":"x"}]}',
    );
    expect((readingState as List<ReadingItem>).single.progress, 0.5);
    expect(reading.parse(reading.serialize(readingState)),
        isA<List<ReadingItem>>());

    expect(() => todo.parse('{}'), throwsA(isA<ModuleParseException>()));
  });

  testWidgets('todo 预览勾选回写 JSON', (tester) async {
    String? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 500,
          child: MarkdownView(
            data: '```mdiary-todo\n{"items":[{"id":"1","text":"读","done":false,'
                '"priority":2,"minutes":30}]}\n```\n',
            resolveLocalPath: (_) => null,
            onModuleChanged: (lang, index, json) => changed = json,
          ),
        ),
      ),
    );
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(changed, isNotNull);
    expect(jsonDecode(changed!)['items'][0]['done'], true);
  });

  testWidgets('ledger 合计显示与加行回写', (tester) async {
    String? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 500,
          child: MarkdownView(
            data: '```mdiary-ledger\n{"rows":[{"id":"1","amount":12.5,'
                '"category":"餐饮","note":""}]}\n```\n',
            resolveLocalPath: (_) => null,
            onModuleChanged: (lang, index, json) => changed = json,
          ),
        ),
      ),
    );
    expect(find.textContaining('12.50'), findsWidgets);
    await tester.tap(find.byTooltip('记一笔'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), '8');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(changed, isNotNull);
    expect((jsonDecode(changed!)['rows'] as List).length, 2);
  });

  testWidgets('reading 进度滑块回写', (tester) async {
    String? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 500,
          child: MarkdownView(
            data: '```mdiary-reading\n{"items":[{"id":"1","book":"Dart",'
                '"pageFrom":0,"pageTo":100,"pageCurrent":50,"excerpt":""}]}\n```\n',
            resolveLocalPath: (_) => null,
            onModuleChanged: (lang, index, json) => changed = json,
          ),
        ),
      ),
    );
    expect(find.text('50/100 页'), findsOneWidget);
    await tester.drag(find.byType(Slider), const Offset(80, 0));
    await tester.pump();
    expect(changed, isNotNull);
    expect(
      (jsonDecode(changed!)['items'][0]['pageCurrent'] as int) > 50,
      isTrue,
    );
  });

  test('flipTask：按全局序号翻转 checkbox', () {
    const body = '- [ ] 一\n- [x] 二\n  - [ ] 三\n';
    expect(flipTask(body, 0, true), startsWith('- [x] 一'));
    expect(flipTask(body, 1, false), contains('- [ ] 二'));
    expect(flipTask(body, 2, true), contains('  - [x] 三'));
    expect(flipTask(body, 9, true), body);
  });

  testWidgets('普通任务预览勾选回调全局序号', (tester) async {
    int? index;
    bool? checked;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          height: 400,
          child: MarkdownView(
            data: '- [ ] 一\n- [ ] 二\n',
            resolveLocalPath: (_) => null,
            onTaskToggle: (i, c) {
              index = i;
              checked = c;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.check_box_outline_blank).at(1));
    expect(index, 1);
    expect(checked, true);
  });
}
