import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/theme.dart';

/// 字体回落链与设置页字体候选（平台中立，Windows 与 Linux 都跑）。
void main() {
  test('界面字体回落链含 macOS/Linux 字体，Windows 字体仍在前', () {
    expect(AppTheme.uiFontFallback.first, 'Microsoft YaHei UI');
    expect(AppTheme.uiFontFallback, contains('PingFang SC'));
    expect(AppTheme.uiFontFallback, contains('Noto Sans CJK SC'));
  });

  test('等宽回落链含 Menlo 与 Noto Sans Mono CJK SC', () {
    expect(AppTheme.monoFontFallback, contains('Menlo'));
    expect(AppTheme.monoFontFallback, contains('Noto Sans Mono CJK SC'));
  });

  test('字体候选按平台区分，Windows 列表保持原样', () {
    final winUi = AppTheme.uiFontOptions();
    expect(winUi.keys.first, '');
    expect(winUi, containsPair('Microsoft YaHei UI', '微软雅黑 UI'));

    final winEditor = AppTheme.editorFontOptions();
    expect(winEditor.keys.first, 'Cascadia Mono');
    expect(winEditor, containsPair('Consolas', 'Consolas'));

    final linuxUi = AppTheme.uiFontOptions(linux: true);
    expect(linuxUi.keys.first, '');
    expect(linuxUi, contains('Noto Sans CJK SC'));
    expect(linuxUi, contains('Noto Serif CJK SC'));
    expect(linuxUi.containsKey('Microsoft YaHei UI'), isFalse);

    final linuxEditor = AppTheme.editorFontOptions(linux: true);
    expect(linuxEditor.keys.first, 'Noto Sans Mono CJK SC');
    expect(linuxEditor.containsKey('Cascadia Mono'), isFalse);

    final macUi = AppTheme.uiFontOptions(macos: true);
    expect(macUi, contains('PingFang SC'));
    expect(AppTheme.editorFontOptions(macos: true).keys.first, 'Menlo');

    expect(AppTheme.defaultEditorFont(), 'Cascadia Mono');
    expect(AppTheme.defaultEditorFont(macos: true), 'Menlo');
    expect(AppTheme.defaultEditorFont(linux: true), 'Noto Sans Mono CJK SC');
    expect(
      AppTheme.editorFontOptions(linux: true).keys.first,
      AppTheme.defaultEditorFont(linux: true),
      reason: '缺省值必须是候选列表第一项，下拉才不会显示成别的字体',
    );
    expect(
      AppTheme.editorFontOptions(macos: true).keys.first,
      AppTheme.defaultEditorFont(macos: true),
    );
    expect(
      AppTheme.editorFontOptions().keys.first,
      AppTheme.defaultEditorFont(),
    );
  });
}