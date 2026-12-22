import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 静态守卫：macOS 主菜单 `macos/Runner/Base.lproj/MainMenu.xib` 只保留 Flutter 能响应的菜单项。
///
/// 无 Mac 也能跑（直接读仓库文件，平台中立）。防止以后重新 `flutter create --platforms=macos`
/// 时把模板里点不动的 Undo/Redo、Find、Spelling、Speech 等菜单项又带回来。
/// 对应说明见 docs/development.md 的 macOS 小节与 docs/reviews/2026-12-22-macos-mainmenu.md。
void main() {
  final xib = File('macos/Runner/Base.lproj/MainMenu.xib').readAsStringSync();

  test('xib 存在且结构完整（主菜单、AppDelegate 两个 outlet、主窗口类名）', () {
    expect(xib, contains('systemMenu="main" id="AYu-sK-qS6"'));
    expect(
      xib,
      contains('<outlet property="applicationMenu" destination="uQy-DD-JDr"'),
    );
    expect(
      xib,
      contains('<outlet property="mainFlutterWindow" destination="QvC-M9-y7g"'),
    );
    expect(xib, contains('customClass="MainFlutterWindow"'));
    // 标签配平粗检：非自闭合的 <menuItem> 开标签数应等于 </menuItem> 数
    final opens = RegExp(r'<menuItem\b[^>]*>')
        .allMatches(xib)
        .map((m) => m.group(0)!)
        .where((tag) => !tag.endsWith('/>'))
        .length;
    final closes = RegExp(r'</menuItem>').allMatches(xib).length;
    expect(opens, closes, reason: 'menuItem 开闭标签数量不一致');
  });

  test('模板遗留的无效选择器已移除（Flutter 不实现 AppKit 的 undo:/redo:/Find/Spelling 等）', () {
    for (final selector in <String>[
      'undo:',
      'redo:',
      'performFindPanelAction:',
      'centerSelectionInVisibleArea:',
      'pasteAsPlainText:',
      'delete:',
      'showGuessPanel:',
      'checkSpelling:',
      'toggleContinuousSpellChecking:',
      'toggleGrammarChecking:',
      'toggleAutomaticSpellingCorrection:',
      'orderFrontSubstitutionsPanel:',
      'toggleSmartInsertDelete:',
      'toggleAutomaticQuoteSubstitution:',
      'toggleAutomaticDashSubstitution:',
      'uppercaseWord:',
      'lowercaseWord:',
      'capitalizeWord:',
      'startSpeaking:',
      'stopSpeaking:',
    ]) {
      expect(xib, isNot(contains('selector="$selector"')), reason: selector);
    }
    for (final title in <String>[
      'title="Preferences…"',
      'title="Paste and Match Style"',
      'title="Find"',
      'title="Spelling and Grammar"',
      'title="Substitutions"',
      'title="Transformations"',
      'title="Speech"',
    ]) {
      expect(xib, isNot(contains(title)), reason: title);
    }
  });

  test('保留系统菜单与标准文本编辑四项', () {
    for (final selector in <String>[
      'orderFrontStandardAboutPanel:',
      'hide:',
      'hideOtherApplications:',
      'unhideAllApplications:',
      'terminate:',
      'cut:',
      'copy:',
      'paste:',
      'selectAll:',
      'toggleFullScreen:',
      'performMiniaturize:',
      'performZoom:',
      'arrangeInFront:',
    ]) {
      expect(xib, contains('selector="$selector"'), reason: selector);
    }
    for (final title in <String>[
      'title="APP_NAME"',
      'title="About APP_NAME"',
      'title="Services"',
      'title="Hide APP_NAME"',
      'title="Quit APP_NAME"',
      'title="Edit"',
      'title="Cut"',
      'title="Copy"',
      'title="Paste"',
      'title="Select All"',
      'title="View"',
      'title="Enter Full Screen"',
      'title="Window"',
      'title="Minimize"',
      'title="Zoom"',
      'title="Bring All to Front"',
      'title="Help"',
    ]) {
      expect(xib, contains(title), reason: title);
    }
  });
}