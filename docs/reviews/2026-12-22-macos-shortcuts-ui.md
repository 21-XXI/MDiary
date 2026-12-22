# 2026-12-22 macOS 站第二步：快捷键可测化 + 界面 ⌘ 文案 + 设置页引擎说明（§11 多端移植）

## 范围

- `lib/core/platform_keys.dart`：
  - `isPrimaryModifierPressed(HardwareKeyboard, {TargetPlatform? platform})`：平台判断从 `Platform.isMacOS`
    改为 `platform ?? defaultTargetPlatform`（生产环境等价；测试可用 `debugDefaultTargetPlatformOverride`
    把整套界面切成 macOS 来跑 ⌘ 快捷键用例）。
  - 新增 `primaryModifierLabel()`（macOS `⌘`，其余 `Ctrl`）与 `primaryShortcutLabel(keys)`：
    Windows/Linux `Ctrl+Shift+Z`，macOS `⌘⇧Z`（`Shift+`→`⇧`、`Alt+`→`⌥`；`⌘Enter` 等）。
- 界面快捷键文案按平台生成（Windows/Linux 文案不变）：
  - `entry_editor_page.dart`：更多菜单「撤销 / 重做 / 查找替换 / 命令面板」与 tooltip「粘贴截图 / 专注模式」；
  - `home_page.dart`：搜索框提示 `搜索标题、正文或标签（Ctrl+F / ⌘F）`、空库/空筛选提示 `按 Ctrl+N / 按 ⌘N 开始写第一篇`；
  - `settings_page.dart`：快捷键列表 `Ctrl + N / S / F` → `⌘ + N / S / F`（macOS）。
- `lib/rag/llama_engine.dart` + `settings_page.dart`：新增 `llamaBackendChainLabel(platformKey)`
  （windows `CUDA → Vulkan → CPU`、macos `Metal → CPU`、其余 `Vulkan → CPU`）与
  `llamaBackendPlatformNote(platformKey)`（macOS 不再错误显示「Linux 版…随 AppImage 分发」，
  改为「macOS（Apple Silicon）版的推理引擎走 Metal，Metal 起不来自动用 CPU」）；设置页内置引擎说明改调这两个函数。
- 测试：
  - `test/platform_keys_test.dart`（改写，5 测）：无修饰键、Ctrl 全平台、Meta 仅 macOS、
    默认跟随 `defaultTargetPlatform`（覆盖为 macOS）、文案（`Ctrl+Z` / `⌘⇧Z` / `⌘Enter`）。
  - `test/macos_shortcuts_test.dart`（新增，平台中立 5 测，Arch 也会跑）：`BlockSourceEditor` 在 macOS
    下 ⌘+Enter 提交、Ctrl+Enter 兼容提交、单独 Enter 不提交；Windows 下 Ctrl+Enter 提交、⌘+Enter 不提交。
  - `test/undo_test.dart`（+2，Windows 宿主）：macOS 平台 ⌘Z 撤销 / ⇧⌘Z 重做 / ⌘Y 重做；Windows 平台 ⌘Z 不触发撤销。
  - `test/zen_mode_test.dart`（+1）：macOS 平台 ⌘⇧F 进出专注、⌘F 仍是搜索不切专注。
  - `test/app_widget_test.dart`（+1）：macOS 平台搜索框提示为 `（⌘F）`、⌘N 新建日记。
  - `test/llama_paths_test.dart`（+1）：设置页引擎说明文案三平台分支。
  - 说明：`debugDefaultTargetPlatformOverride` 必须在测试体结束前复位（flutter_test 的不变式检查早于
    tearDown/addTearDown），各用例用 `try/finally` 复位。
- 文档：`docs/development.md` macOS 小节补快捷键判断依据、界面文案与测试写法；`docs/project.md` §12.3 记第二步。
- 版本号 `1.0.0+13 → 1.0.0+14`（显示 1.0.0.14）。

## 原因

第一步的主修饰键判断用 `Platform.isMacOS`，在 Windows/Arch 开发机上无法通过界面测试验证 ⌘ 行为；
界面里的快捷键提示也全是 `Ctrl+…`，设置页内置引擎说明只有 Windows/Linux 两套文案，macOS 会误显示 Linux 说明。

## 调研结论（Flutter macOS embedder 行为，供真机核对）

- `FlutterViewController.mm`（FlutterViewWrapper）的 `performKeyEquivalent:`：当 firstResponder 是 FlutterView
  且不是 TextInputPlugin 重派的同一事件时，直接把组合键交给 `[_flutterView keyDown:event]` 并返回 YES；
  否则交回 `super`（走主菜单 / 文本输入）。
- `FlutterTextInputPlugin.mm` 的 `performKeyEquivalent:`：文本框聚焦时把事件标记 KeyEquivalent 后转给
  keyboardManager；`handleKeyEvent:` 中若 `NSTextInputContext` 未产生输出（如 ⌘Q），返回 NO 让事件继续冒泡给菜单。
- 因此 Flutter 自带的 `DefaultTextEditingShortcuts` 的 `meta` 映射（⌘Z→撤销、⇧⌘Z→重做、⌘C/V/X/A）与我们
  `Focus.onKeyEvent` 里的 ⌘ 快捷键会先于主菜单处理；`MainMenu.xib` 里默认的 Undo/Redo/Cut/Copy/Paste/Find
  菜单项主要在 Flutter 未处理时兜底。**真机仍需核对**：菜单点击「撤销/重做」（走 `undo:`/`redo:` 选择器）
  目前无对应实现；`Preferences…`（⌘,）在模板里未接 action；⌘F 在无自定义焦点时可能落到 Find 菜单项。
- 参考：https://api.flutter.dev/macos-embedder/_flutter_view_controller_8mm_source.html 、
  https://api.flutter.dev/macos-embedder/_flutter_text_input_plugin_8mm_source.html

## 风险

- 界面测试是在 Windows 宿主机上把 `defaultTargetPlatform` 覆盖成 macOS 跑 Material 应用：验证的是我们代码里
  平台分支与按键处理逻辑，**不等价于** macOS 真机 AppKit 路由、菜单栏拦截与字体排版。
- `primaryShortcutLabel` 在 macOS 把 `Alt+` 换成 `⌥`、`Shift+` 换成 `⇧`；现有文案只用到 `Shift+`，
  `Alt+` 分支无调用方也无测试（保留为约定）。
- 文案改动只在 `TargetPlatform.macOS` 分支生效；Windows/Arch 现有界面与断言不变（搜索框提示仍 `（Ctrl+F）`）。
- 设置页引擎说明为静态文案，仍无法在无 Mac 环境验证真实后端链与 Metal（Metal 的行为由单测模拟）。

## 验证数据（2026-12-22，Windows 本地）

- `flutter test test/platform_keys_test.dart test/macos_shortcuts_test.dart test/llama_paths_test.dart test/undo_test.dart test/zen_mode_test.dart`：35 通过。
- `flutter test test/undo_test.dart test/app_widget_test.dart`：30 通过。
- `pwsh -NoProfile -File scripts/verify.ps1 -Local`（bump 后）：analyze 0 issue，**670 测试全过**（基线 658 + 12 新增），
  `pubspec.lock` 无改动。
- Arch 同步后跑平台中立测试（`platform_keys_test` 5 + `macos_shortcuts_test` 5 + `llama_paths_test` 11）与 analyze 结果见同步记录。

## 回滚

还原本提交修改的 `platform_keys.dart`、三处界面文件、`llama_engine.dart`、五个测试与文档，删除
`test/macos_shortcuts_test.dart` 与本文档，版本号回退到 `1.0.0+13`；无数据库/数据格式变更。