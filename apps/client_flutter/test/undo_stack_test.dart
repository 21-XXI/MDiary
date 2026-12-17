import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/ui/undo_stack.dart';

/// 快照栈本身：撤销/重做还原文本的同时，光标取快照里记录的位置。
void main() {
  test('撤销/重做后光标回到快照选区（含选中的区间）', () {
    final controller = UndoTextController(text: '第一段第二段');
    controller.selection = const TextSelection.collapsed(offset: 3);
    // 在中间插入一个字：快照里光标在 3。
    controller.value = const TextEditingValue(
      text: '第一段X第二段',
      selection: TextSelection.collapsed(offset: 4),
    );
    expect(controller.undo(), isTrue);
    expect(controller.text, '第一段第二段');
    expect(controller.selection, const TextSelection.collapsed(offset: 3));
    expect(controller.redo(), isTrue);
    expect(controller.text, '第一段X第二段');
    expect(controller.selection, const TextSelection.collapsed(offset: 4));
  });

  test('撤销恢复快照里的范围选区，而不是硬塞到末尾', () {
    final controller = UndoTextController(text: 'abcdef');
    controller.selection = const TextSelection(baseOffset: 1, extentOffset: 4);
    controller.value = const TextEditingValue(
      text: 'abcdefg',
      selection: TextSelection.collapsed(offset: 7),
    );
    expect(controller.undo(), isTrue);
    expect(controller.text, 'abcdef');
    expect(
      controller.selection,
      const TextSelection(baseOffset: 1, extentOffset: 4),
    );
  });

  test('快照选区无效（-1）时兜底：光标放到正文末尾', () {
    final controller = UndoTextController();
    controller.value = const TextEditingValue(
      text: '新内容',
      selection: TextSelection.collapsed(offset: 3),
    );
    expect(controller.undo(), isTrue);
    expect(controller.text, '');
    expect(controller.selection, const TextSelection.collapsed(offset: 0));

    final c2 = UndoTextController(text: '原文');
    // 把选区置为无效（-1），再正常改一次：撤销回到「原文」时选区仍兜底有效。
    c2.selection = const TextSelection.collapsed(offset: -1);
    c2.value = const TextEditingValue(
      text: '原文补',
      selection: TextSelection.collapsed(offset: 3),
    );
    expect(c2.undo(), isTrue);
    expect(c2.text, '原文');
    expect(c2.selection.isValid, isTrue);
    expect(c2.selection.baseOffset, 2, reason: '无效选区兜底到正文末尾');
  });

  test('整篇换内容 clearHistory 后撤销栈清空', () {
    final controller = UndoTextController(text: '甲');
    controller.value = const TextEditingValue(
      text: '甲乙',
      selection: TextSelection.collapsed(offset: 2),
    );
    expect(controller.canUndo, isTrue);
    controller.clearHistory();
    expect(controller.canUndo, isFalse);
    expect(controller.undo(), isFalse);
  });
}