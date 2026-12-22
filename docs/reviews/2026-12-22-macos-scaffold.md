# 2026-12-22 macOS 站起步：脚手架 + Metal 后端 + 下载脚本 + Ctrl/Cmd 主修饰键（§11 多端移植）

## 范围

- `apps/client_flutter/macos/`（新增，28 文件，git 模板来自 `flutter create --platforms=macos`）：
  - `Runner/Configs/AppInfo.xcconfig`：`PRODUCT_NAME = MDiary`、`PRODUCT_COPYRIGHT = Copyright © 2026 MDiary`；
    Bundle ID 保持模板的 `com.mdiary.mdiary`，部署目标 macOS 12.0，`CODE_SIGN_IDENTITY = "-"`（本地 ad-hoc）。
  - `Runner/MainFlutterWindow.swift`：`setContentSize(1280×820)`、`contentMinSize(720×520)`、`center()`
    （对齐 Windows/Linux 默认窗口与最小尺寸）。
  - `Runner/DebugProfile.entitlements`：`app-sandbox=false`（附注释）、`allow-jit`、`network.server`、
    `network.client`；`Runner/Release.entitlements`：`app-sandbox=false`（附注释）、`network.client`。
  - `Runner/Info.plist`：加 `CFBundleDisplayName=MDiary`、`NSHighResolutionCapable=true`。
- `apps/client_flutter/.metadata`：`migration.platforms` 补 `macos` 条目；`analysis_options.yaml` exclude 加 `macos/**`。
- `apps/client_flutter/lib/core/platform_keys.dart`（新增）：`isPrimaryModifierPressed(HardwareKeyboard, {bool? macos})`
  = Ctrl 或（macOS 上）⌘ Command；`macos` 可显式传入便于平台中立单测。
- 快捷键接入（替换 5 处 `isControlPressed`）：
  - `lib/features/entry_editor_page.dart` 3 处（页面级撤销/重做、正文撤销/重做、正文重做 `Ctrl+Shift+Z`）；
  - `lib/features/home_page.dart` 1 处（`N` 新建、`S` 保存、`Shift+F` 专注等全局快捷键）；
  - `lib/ui/md_fix/block_source_editor.dart` 1 处（块源码编辑器 `Ctrl/Cmd+Enter` 提交）。
- `apps/client_flutter/lib/rag/llama_engine.dart`：
  - `enum LlamaBackend { cuda, vulkan, metal, cpu }`；`metal` 标签 `Metal（Apple GPU）`、`dirName=metal`、`usesGpu=true`；
  - 新增纯函数 `llamaBackendOrder({required platformKey, hasCuda, hasVulkan})`：
    windows → 按 DLL 探测的 `[cuda?, vulkan?, cpu]`；macos → `[metal, cpu]`；其余 → `[vulkan?, cpu]`；
  - `detectLlamaBackends()` 改为先探测（macOS 不再检查 `libvulkan.so.1`）再调 `llamaBackendOrder`。
    macOS 下 `ensure` 走 `bin/metal/llama-server`、`--n-gpu-layers 999`，起不来按既有降级链切 CPU。
- `scripts/fetch-llama-server-macos.sh`（新增，git 可执行位）：下载 llama.cpp 的
  `llama-b<TAG>-bin-macos-arm64.tar.gz`（默认取最近 15 个 prerelease 中第一个带该资产的；`--release b<N>`、
  `--dest`、`-h`）；直连失败换 gh-proxy/ghfast/ghproxy 镜像，缓存 `${TMPDIR:-/tmp}/mdiary-llama-dl`；
  **按 macOS BSD find 兼容写法**（无 `-printf`/`-perm -u+x`）：用 `-exec dirname` 定位解压层，bash glob 白名单
  只拷 `llama-server | *.dylib | *.so* | LICENSE* | README*`（保留符号链接，裁掉 CLI 工具），落 `bin/metal/`；
  默认输出 `<仓库>/dist/llama-macos`，非 arm64 macOS 跳过运行自检只提示。
- 测试：
  - `test/platform_keys_test.dart`（新增，3 测，平台中立）：无修饰键 false；Ctrl 全平台 true；
    Meta 只在 macOS true（`simulateKeyDownEvent(metaLeft)` + `HardwareKeyboard.instance`）。
  - `test/llama_paths_test.dart`（+2 测）：`llamaBackendOrder` 五种组合；macOS `Metal` 后端用
    `bin/metal/llama-server` 拉起且 `--n-gpu-layers 999`，Metal 进程立刻退出时降级 CPU 仍就绪（`_FakeProcess` 加 `exitImmediately`）。
- 文档：`docs/development.md` 新增 macOS 小节；`docs/builtin-engine.md` 新增 macOS 小节；
  `docs/architecture.md` 脚本清单；`docs/project.md` §11.2 表 llama_engine 行、§11.6、§12.3；
  `README.md` 快捷键 ⌘ 说明 + macOS 构建段。
- 版本号 `1.0.0+12 → 1.0.0+13`（显示 1.0.0.13）。

## 原因

按 `docs/project.md` §11 顺序 Linux 站完成后进入 macOS 站。当前没有 Mac 构建机（只有 Windows 本地、Arch WSL、
云端 Linux），先落地不依赖 Xcode 的部分：脚手架、跨平台代码适配（主修饰键、Metal 后端识别）、二进制获取脚本与单测；
Xcode 构建、签名公证与真机验证留待有 Mac 时进行。

## 风险

- **未编译**：`macos/` 脚手架从未经 `xcodebuild` 编译，Swift 改动（窗口尺寸/居中）与 entitlements/Info.plist
  的语法正确性仅靠模板与人工检查，首次在 Mac 构建可能需要修小问题（如 `MainFlutterWindow.swift` 的
  `self.center()` 调用位置、Swift 版本）。
- **签名与分发未定**：`CODE_SIGN_IDENTITY = "-"` 只能本机运行；对外分发 dmg 需 Apple Developer ID（$99/年）
  签名 + 公证；上架 Mac App Store 需改回沙盒并逐项申请 entitlement（与当前「自选数据目录 / 自管 llama 二进制」冲突）。
- **仅 arm64 llama 资产**：llama.cpp 目前只发 `macos-arm64`，Intel Mac 无官方 `llama-server`（脚本会落空，
  需自行编译 x64 放 `bin/cpu/`）；下载脚本已在 Arch 实测取包与解压布局（17.1 MB → 35 MB），但二进制未在 macOS 执行过。
- **沙盒关闭**：Release 未开沙盒，若后续要上架需重构数据目录与子进程模型。
- **单测覆盖面**：`test/platform_keys_test.dart` 用 `simulateKeyDownEvent` 验证修饰键状态；真实 macOS 的 ⌘
  按键事件、菜单栏（Flutter macOS 默认 MainMenu 会拦部分 ⌘ 快捷键，如 ⌘Z/⌘Q，需真机核对 Edit 菜单与自定义
  undo 是否冲突）、撤销/重做与系统文本框行为的交互未验证。
- **其他未验证项（需 Mac 真机）**：`flutter_secure_storage` Keychain（需签名后的 app 才稳定，ad-hoc 签名下
  Keychain 访问可能弹窗/失败）、`pasteboard` 贴图、`desktop_drop` 拖拽、`AppPaths` 回落 Application Support、
  位置记忆文件、字体回落（苹方/Menlo）。
- `verify.ps1` 只覆盖 Windows 宿主；Arch 上需重跑 `test/platform_keys_test.dart` 与 `test/llama_paths_test.dart` 确认平台中立。

## 验证数据（2026-12-22，Windows 本地）

- `flutter test test/llama_paths_test.dart test/platform_keys_test.dart test/llama_engine_test.dart`：21 通过
  （llama_paths 10、platform_keys 3、llama_engine 8）。
- `pwsh -NoProfile -File scripts/verify.ps1 -Local`：analyze 0 issue，**658 测试全过**（基线 653 + 5 新增）；
  `pubspec.lock` 无改动。
- `bash scripts/fetch-llama-server-macos.sh --release b13590 --dest /tmp/mdiary_llama_macos_check`（Arch WSL）：
  `bash -n` 语法通过；直连超时 20s 后自动重试成功，下载 17.06 MB；解压后 `bin/metal/` 含
  `llama-server`（可执行）、`libggml*.dylib` / `libllama*.dylib` / `libmtmd*.dylib`（含 `.1`/`.1.3.0` 等符号链接）、
  `LICENSE`，CLI 工具已裁掉，目录 **35 MB**；非 arm64 宿主跳过 `--version` 自检并提示。
- Arch 平台中立测试与 analyze 结果见提交后同步记录（`--concurrency=1` 跑上述两个测试文件）。

## 回滚

删除新增文件（`apps/client_flutter/macos/`、`lib/core/platform_keys.dart`、`test/platform_keys_test.dart`、
`scripts/fetch-llama-server-macos.sh`），还原本提交涉及的 15 处修改并回退版本号到 `1.0.0+12` 即可；
无数据库/数据格式变更。