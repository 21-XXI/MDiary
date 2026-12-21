# 2026-12-21 Linux runner 脚手架入库（§11 多端移植 · Linux 站起步）

## 范围

- 新增 `apps/client_flutter/linux/`（由 Arch WSL 中 Flutter 3.50.3
  `flutter create --platforms=linux --org com.mdiary --project-name mdiary .` 生成，
  已剔除 `flutter/ephemeral` 与默认 `test/widget_test.dart`）。
  入库 10 个文件：`.gitignore`、`CMakeLists.txt`、`flutter/CMakeLists.txt`、
  `flutter/generated_plugin_registrant.cc/.h`、`flutter/generated_plugins.cmake`、
  `runner/CMakeLists.txt`、`runner/main.cc`、`runner/my_application.cc`、
  `runner/my_application.h`。
- 手工调整（4 处）：
  1. `linux/runner/my_application.cc`：窗口标题 `"mdiary"` → `"MDiary"`（对齐 Windows runner）；
  2. 同文件：默认窗口尺寸 1280×720 → 1280×820（对齐 Windows runner 初始尺寸）；
  3. `analysis_options.yaml` exclude 追加 `- linux/**`（模板生成 C++ 不参与 dart analyze）；
  4. `.metadata` 追加 linux 平台条目（create/base revision 493b58a7f9…，为 Arch 侧 SDK；
     原有 windows/web 的 c197ca… 条目不动）。
- **未带回**：Arch 侧 `flutter create` 顺带改写的 `pubspec.lock`（镜像 URL + 新版解析）
  与 .metadata revision 漂移——避免把 SDK 版本差异混入 Windows 主线的锁文件。
- 文档同步：`docs/project.md` §11.6 Linux 行与 §12.3 队列补 Linux 站进展。

## 已通过的外部验证（Arch WSL · Flutter 3.50.3）

- `flutter build linux --release` 成功：`build/linux/x64/release/bundle/mdiary`（bundle 32MB，
  含 flutter_secure_storage_linux / desktop_drop / pasteboard / sqlite3_flutter_libs 插件 .so）。
- WSLg 实测：进程存活 8s，仅 Impeller OpenGLESSDF 日志 + 无害光标主题告警。
- Linux 测试：`flutter test --concurrency=1` 32 个平台中立文件 **260 通过 + 1 skipped**；
  57 个 `@TestOn('windows')` 文件按设计不跑。
- 备注：Arch 侧 `flutter analyze` 71 条 info 级 deprecation（3.50.3 较新于 Windows 侧，本次改动未引入）。

## 风险与遗留

- Linux 打包（AppImage）、libsecret/gnome-keyring 真实往返、字体路径、启动脚本尚未做，
  属 Linux 站剩余项（project.md §11.6）。
- `llama_engine` / `llama_cuda` / `updater` 的 Linux 构建替换仍在 §11.2 待办。
- `generated_plugin_registrant.*` 与 `generated_plugins.cmake` 由 flutter pub get 自动重写，
  插件增删时需重新生成（与 Windows 的 generated_plugin_registrant 同机制）。
- 实机验证并入下次发布门槛（与 secret_store / desktop_drop / MSI 实机项一起）。

## 验证数据（2026-12-21）

- Windows 侧 `verify.ps1 -Local`：analyze 0 issue + **634 测试全过**（bump 后复跑）。
- Arch 侧构建与测试数据见上。

## 回滚方式

- `git revert <本提交>`：删除 `linux/` 目录与对应 exclude/metadata 条目，Windows 不受影响。