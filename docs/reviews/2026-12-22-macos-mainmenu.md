# 2026-12-22 macOS 站第三步：精简主菜单 MainMenu.xib（§11 多端移植）

## 范围

- `macos/Runner/Base.lproj/MainMenu.xib`（343 行 → 156 行，XML 仍合法）：
  - App 菜单：删掉模板里的 `Preferences…`（`⌘,`，无 action，`BOF-NM-1cW`）及其前的分隔符，加注释说明设置入口在
    应用内；保留 About / Services / Hide / Hide Others / Show All / Quit。
  - Edit 菜单：删掉 Undo（`⌘Z`，`undo:`）、Redo（`⇧⌘Z`，`redo:`）、Paste and Match Style（`pasteAsPlainText:`）、
    Delete（`delete:`），以及 Find（6 项 `performFindPanelAction:` / `centerSelectionInVisibleArea:`）、
    Spelling and Grammar（`showGuessPanel:` / `checkSpelling:` / `toggleContinuousSpellChecking:` /
    `toggleGrammarChecking:` / `toggleAutomaticSpellingCorrection:`）、Substitutions（`orderFrontSubstitutionsPanel:` /
    `toggleSmartInsertDelete:` / `toggleAutomatic*:`）、Transformations（`uppercaseWord:` / `lowercaseWord:` /
    `capitalizeWord:`）、Speech（`startSpeaking:` / `stopSpeaking:`）整块；只保留 Cut / Copy / Paste / Select All
    四项标准文本编辑动作，并在 `<items>` 顶部加注释说明原因。
  - View / Window / Help 保持模板原样（Enter Full Screen、Minimize、Zoom、Bring All to Front、Help 空菜单）。
- 新增 `apps/client_flutter/test/macos_menu_xib_test.dart`（平台中立 3 测，Arch/Windows 都能跑）：
  1. 结构完整：主菜单 `AYu-sK-qS6`、AppDelegate 的 `applicationMenu` / `mainFlutterWindow` 两个 outlet、
     `MainFlutterWindow` 类名；非自闭合 `<menuItem>` 开标签数等于 `</menuItem>` 数；
  2. 已删项不再出现：20 个 AppKit 选择器（`undo:` … `stopSpeaking:` 等）与 7 个菜单标题
     （`Preferences…`、`Paste and Match Style`、`Find`、`Spelling and Grammar`、`Substitutions`、
     `Transformations`、`Speech`）；
  3. 保留项仍在：13 个选择器（About/Hide/Quit/Cut/Copy/Paste/Select All/Full Screen/Minimize/Zoom/Bring All
     to Front）与 17 个菜单标题。
- 文档：`docs/development.md` macOS 小节补「主菜单精简」条目；`docs/project.md` §12.3 记第三步。
- 版本号 `1.0.0+14 → 1.0.0+15`（显示 1.0.0.15）。

## 原因

模板带来的 Undo/Redo、Find、Spelling、Substitutions、Transformations、Speech、Paste and Match Style、Delete
走的是 AppKit 的 `undo:` / `redo:` / `performFindPanelAction:` 等选择器；Flutter macOS embedder 的
`FlutterTextInputPlugin` 只把按键转给 `NSTextInputContext`，Dart 侧 `EditableText` 的 `performSelector`
也只映射 `insertTab:` / `deleteBackward:` / `cancelOperation:` 等少数 selector，不处理这些动作。
菜单项留着只会是点下去没反应的灰色项，且 `⌘F`、`⇧⌘Z` 等快捷键在 Flutter 未接管焦点时可能误落到这些菜单。
撤销/重做/查找替换/专注模式已由 Flutter 侧 `lib/core/platform_keys.dart` + 编辑器按钮/「更多」菜单完整接管。
`Preferences…` 本身在模板里就没有 action，设置入口在左栏/设置按钮。

## 风险

- 无 Mac 真机，XIB 只在 Windows 做了 XML 合法性校验（`[xml]` 解析通过）与静态断言，**未经过 `ibtool` / Xcode
  编译**：XML 语法合法不代表 Interface Builder 编译器完全接受（如孤立的注释、删除对象后残留 id 引用）。
  已检查：删除的 menuItem/action id 均只被自身引用，没有其它对象通过 destination/outlet 引用它们；
  AppDelegate 的 `applicationMenu` 仍指向 `uQy-DD-JDr`，`mainFlutterWindow` 仍指向 `QvC-M9-y7g`。
  首次在 Mac 上构建时若 `ibtool` 报错，直接用 `git show a40838e:apps/client_flutter/macos/Runner/Base.lproj/MainMenu.xib`
  对照或还原。
- 删掉 Edit 菜单的 Undo/Redo 后，菜单栏不再提供鼠标点选的撤销/重做，只能走 ⌘Z / ⌘⇧Z 与编辑器按钮（与 Windows/Linux
  一致）；若 Mac 实机发现 Flutter 未接管文本框外的撤销，可比对真机行为再决定是否用自定义 action 接回。
- 保留的 Cut/Copy/Paste/Select All 走 AppKit 选择器，实际由 Flutter 自绘文本输入响应，真机行为待验收。
- 静态守卫测试锁定的是「当前决定保留/删除的清单」，以后若有意加回某项需同步改测试。

## 截图 / 数据

- 精简后剩余带标题菜单项：APP_NAME、About APP_NAME、Services、Hide APP_NAME、Hide Others、Show All、
  Quit APP_NAME、Edit、Cut、Copy、Paste、Select All、View、Enter Full Screen、Window、Minimize、Zoom、
  Bring All to Front、Help（共 19 个，含 5 个顶层菜单）。
- 剩余 action selector（13）：arrangeInFront:、copy:、cut:、hide:、hideOtherApplications:、
  orderFrontStandardAboutPanel:、paste:、performMiniaturize:、performZoom:、selectAll:、terminate:、
  toggleFullScreen:、unhideAllApplications:。
- `flutter test test/macos_menu_xib_test.dart`：3 通过。

## 验证数据（2026-12-22，Windows 本地）

- `pwsh -NoProfile -File scripts/verify.ps1 -Local`（bump 后）：analyze 0 issue，**673 测试全过**（基线 670 + 3 新增），`pubspec.lock` 无改动。
- Arch 同步后：见同步记录（平台中立测试含 `macos_menu_xib_test` 3 测）。

## 回滚

还原本提交的 `MainMenu.xib`、`docs/development.md`、`docs/project.md`，删除 `test/macos_menu_xib_test.dart`
与本文档，版本号回退到 `1.0.0+14`；无数据库/数据格式变更。