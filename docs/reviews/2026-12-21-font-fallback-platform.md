# 2026-12-21 字体回落链与设置页字体候选按平台区分（§11 多端移植 · Linux 站）

## 范围

- `lib/core/theme.dart`：
  - `uiFontFallback` 追加 `PingFang SC`、`Hiragino Sans GB`、`Noto Sans SC`（原有 Windows 字体顺序不变）；
  - `monoFontFallback` 追加 `Noto Sans Mono CJK SC`、`Noto Sans CJK SC`；
  - 新增 `AppTheme.uiFontOptions({linux, macos})`、`editorFontOptions({linux, macos})`、
    `defaultEditorFont({linux, macos})`：按平台给字体候选与默认编辑器字体
    （Windows 原样；macOS 苹方/Menlo；Linux 思源黑体/思源宋体/思源黑体等宽）。
- `lib/features/settings_page.dart`：外观卡片两个字体下拉改用 `AppTheme.*Options(...)`，
  删除本地 `_uiFonts` / `_editorFonts` 常量。
- `lib/state/appearance.dart`：默认编辑器字体由写死 `'Cascadia Mono'` 改为
  `AppTheme.defaultEditorFont(linux: Platform.isLinux, macos: Platform.isMacOS)`。
- 新增 `test/font_options_test.dart`（平台中立，3 个测试）。
- 文档：`docs/design-assets.md` 字体回落链、`docs/markdown.md` 字体表、
  `docs/development.md` Linux 小节、`docs/project.md` §11.6 / §12.3。

## 原因

Arch 里 `fc-list` 实测只有 Noto Sans/Serif/Mono CJK 与 Adwaita 字体：原回落链和设置页
候选全是 Windows 字体名，Linux 下编辑器中文/拉丁字形全靠引擎兜底，设置页选任何字体都无效。

## 风险

- Windows 行为不变：回落链前缀、两套候选表、默认编辑器字体与原先完全一致。
- Linux 的候选字体依赖 `noto-fonts-cjk`（Arch 已装）；缺字体只会回落到系统默认，不报错。
- macOS 分支只过单测，未实机验证。

## 验证数据（2026-12-21）

- Windows：`flutter test test/font_options_test.dart test/appearance_test.dart
  test/markdown_editor_test.dart` 15 通过；`verify.ps1 -Local` analyze 0 issue + 640 测试全过（bump 后复跑）。
- Arch：`flutter test --concurrency=1 test/font_options_test.dart` 3/3 通过；
  `flutter analyze` 仅剩新 SDK 的 deprecation info（数量 71 → 67，无 error/warning）；
  `bash scripts/package_linux.sh --skip-pub-get --smoke` 重新出 AppImage 并试跑 10 秒存活。

## 回滚方式

- `git revert <本提交>`：回落链、候选表、默认编辑器字体回到仅 Windows 版本。