import 'package:flutter/widgets.dart';

/// 可撤销的文本编辑：正文、标题、子笔记共用一套快照栈。
///
/// 为什么不用 Flutter 自带的 `UndoHistory`：它只记录 `EditableText` 内部的输入，
/// 像"勾选任务""命令面板插入""全部替换"这类直接改 `controller.text` 的编辑接不住，
/// 实测 `undo()` 也不回退。整篇快照虽然占内存，但纯文本场景下最可靠。
mixin UndoStack on TextEditingController {
  final List<TextEditingValue> _undoStack = <TextEditingValue>[];
  final List<TextEditingValue> _redoStack = <TextEditingValue>[];

  /// 最多保留多少步。
  static const int undoLimit = 100;

  /// 快照累计字符上限（长文下防止几十份 20 万字快照把内存撑爆）。
  static const int _charBudget = 2000000;

  /// 连续打字合并成一步的时间窗口。
  static const Duration _coalesceWindow = Duration(milliseconds: 700);

  int _undoChars = 0;
  DateTime? _lastEditAt;

  /// 上一次变更是不是"打字"（增删一两个字）。只有连着的打字才合并，
  /// 整段改写 / 等长替换（勾选任务 `[ ]`→`[x]`）各自单独成步。
  bool _lastEditWasTyping = false;

  /// 撤销/重做自身引起的赋值，不要再记进历史。
  bool _applying = false;

  bool get canUndo => _undoStack.isNotEmpty;
  bool get canRedo => _redoStack.isNotEmpty;

  @override
  set value(TextEditingValue newValue) {
    if (!_applying && newValue.text != super.value.text) {
      final old = super.value;
      final delta = (newValue.text.length - old.text.length).abs();
      final typing = delta >= 1 && delta <= 2;
      final now = DateTime.now();
      final last = _lastEditAt;
      final merge =
          typing &&
          _lastEditWasTyping &&
          last != null &&
          now.difference(last) < _coalesceWindow &&
          _undoStack.isNotEmpty;
      if (!merge) _pushUndo(old);
      _lastEditWasTyping = typing;
      _redoStack.clear();
      _lastEditAt = now;
    }
    super.value = newValue;
  }

  void _pushUndo(TextEditingValue snapshot) {
    _undoStack.add(snapshot);
    _undoChars += snapshot.text.length;
    while (_undoStack.length > undoLimit ||
        (_undoChars > _charBudget && _undoStack.length > 1)) {
      _undoChars -= _undoStack.removeAt(0).text.length;
    }
  }

  /// 回退一步；返回是否真的回退了（调用方据此决定要不要落库）。
  bool undo() {
    if (_undoStack.isEmpty) return false;
    final target = _undoStack.removeLast();
    _undoChars -= target.text.length;
    _redoStack.add(super.value);
    _restore(target);
    _lastEditAt = null;
    _lastEditWasTyping = false;
    return true;
  }

  bool redo() {
    if (_redoStack.isEmpty) return false;
    final target = _redoStack.removeLast();
    _pushUndo(super.value);
    _restore(target);
    _lastEditAt = null;
    _lastEditWasTyping = false;
    return true;
  }

  /// 还原文案与光标：光标取快照里记录的位置（选区也一并还原）。
  ///
  /// 快照选区无效（-1）或越界时兜底：能落到正文内的夹到边界，否则放到末尾，
  /// 保证撤销后光标始终可见、不会因为非法选区被输入框丢到别处。
  void _restore(TextEditingValue snapshot) {
    final text = snapshot.text;
    var selection = snapshot.selection;
    if (!selection.isValid ||
        selection.start > text.length ||
        selection.end > text.length) {
      final base = selection.baseOffset;
      final offset = base < 0
          ? text.length
          : (base > text.length ? text.length : base);
      selection = TextSelection.collapsed(offset: offset);
    }
    _applying = true;
    super.value = TextEditingValue(
      text: text,
      selection: selection,
      composing: TextRange.empty,
    );
    _applying = false;
  }

  /// 整篇换成另一份内容（换日记、恢复历史版本）时清空历史，
  /// 否则撤销会把上一篇的内容拉进这一篇。
  void clearHistory() {
    _undoStack.clear();
    _redoStack.clear();
    _undoChars = 0;
    _lastEditAt = null;
    _lastEditWasTyping = false;
  }
}

/// 只带撤销栈的普通文本控制器（标题、单行输入用）。
class UndoTextController extends TextEditingController with UndoStack {
  UndoTextController({super.text});
}
