# 2026-12-21 clipboard_image 补 macOS/Linux 回落（平台抽象层 3/4）

## 范围

- `lib/core/clipboard_image.dart`：macOS/Linux 分支接 pasteboard 包；
  Windows 路径（runner GDI+ 通道）原样保留。
- 新增依赖 `pasteboard: ^0.6.2`。
- `core/app_paths.dart` **核查后无需改动**：`_platformBase` 已有 macOS
  Application Support / Linux XDG_DATA_HOME·~/.local/share 回落，
  app_paths_test 已覆盖 macos/linux 两分支（185/199 行）。
- 文档同步：project.md §11.2 两行、architecture.md 目录树。

## 改动

1. `ClipboardImage.read()` 按平台分发：Windows 走 `mdiary/clipboard` 通道；
   macOS/Linux 走 `Pasteboard.image`（PNG 字节）；其余平台返回 null
   （移动端走相册/拍照，§11.4）。失败语义统一为 null，调用方零改动
   （唯一调用点 app_state 的可注入 reader）。
2. pasteboard 同时带 Windows 插件实现，但 Windows 分支不调用它，
   行为与体积影响仅限插件注册；构建已验证。

## 风险与遗留

- **macOS/Linux 真机未验证**（本机仅 Windows）：NSPasteboard/GTK 剪贴板读取、
  PNG 格式一致性留到各自移植站实测；Linux 构建需要 GTK 开发头文件，届时登记。
- 移动端剪贴板图片明确不做（非目标），返回 null 与旧行为一致。
- 截图粘贴的 UI 入口（工具栏/快捷键）仍按 Windows 习惯展示，
  移植站按平台可用性调整提示文案。

## 验证数据（2026-12-21）

- `flutter analyze`：0 issue（11.2s）。
- `flutter build windows --release`：成功（65.5s，pasteboard 插件编译通过）。
- `verify.ps1 -Local`：analyze 0 issue + **634 测试全过**
  （paste_screenshot_test 走通道 mock，Windows 语义不变）。

## 回滚方式

- `git revert <本提交>`：回到仅 Windows 的剪贴板读取，移除 pasteboard 依赖。