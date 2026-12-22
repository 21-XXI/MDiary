# 2026-12-22 macOS 站第四步：平台分支复查与缺口修补（§11 多端移植）

## 范围

排查 `lib/` 下所有 `Platform.is*` / `defaultTargetPlatform` / `TargetPlatform` / MethodChannel / 硬编码路径与
文案，把 macOS（及顺带 Linux）会走错的几处补齐。没有 Mac 也能做且平台中立可测的部分：

- **应用内自更新仅 Windows**（`lib/core/updater.dart`、`lib/features/update_dialog.dart`、
  `lib/features/settings_page.dart`）：
  - `updater.dart` 新增 `supportsInPlaceUpdate({TargetPlatform? platform})`：`defaultTargetPlatform == windows`
    时为真（生产环境等价 `Platform.isWindows`，测试可切平台）。
  - `maybeAutoCheckUpdate`：非 Windows 直接返回，不再启动 24h 静默检查（原本会把 Releases 里的
    `MDiary-<版本>-windows-x64.zip` 当成新版本弹窗，macOS/Linux 用户点了也装不了）。
  - 设置页「关于」卡片：`if (supportsInPlaceUpdate()) const _CheckUpdateTile()`，macOS/Linux 不显示
    「检查更新（下载后自动覆盖重启）」一行。
  - `checkForUpdatesInteractive`：非 Windows 返回「当前平台暂不支持应用内更新，请到 GitHub Releases 页面
    手动下载。」；`_canInstallInPlace` 改调 `supportsInPlaceUpdate()`。
- **密钥存储文案按平台**（`lib/core/secret_store.dart`、`settings_page.dart`）：
  - 新增 `secretStorageLabel(platformKey)`：Windows `Windows DPAPI`、macOS `macOS 钥匙串（Keychain）`、
    Linux `系统密钥环（libsecret）`。
  - 设置页「开启云端模型」确认框（原「用 Windows DPAPI 加密」）与模型页脚注（原「云端 Key 用 Windows DPAPI
    加密」）改为按平台取文案。
- **平台键统一**（`lib/core/platform_keys.dart`、`settings_page.dart`）：
  - 新增 `hostPlatformKey({TargetPlatform? platform})` → `windows`/`macos`/`linux`（非三端归入 linux，
    移动端移植时再细分）。
  - 设置页内置引擎说明两处内联三元表达式改调 `hostPlatformKey()`。
- **启动失败诊断页数据目录**（`lib/core/app_paths.dart`、`lib/main.dart`）：
  - `AppPaths.platformDataDir({env, platformKey})`：只拼默认平台数据目录、不探测不创建（`init()` 抛错时
    `root` 未赋值也能展示正确路径）。
  - `_StartupFailureApp` 原 `'$exeDir\\${AppPaths.portableDirName}'` /
    `'${Platform.environment['APPDATA'] ?? ''}\\${AppPaths.dataDirName}'` 改为
    `p.join(exeDir, AppPaths.portableDirName)` / `AppPaths.platformDataDir()`；macOS 显示
    `~/Library/Application Support/MDiary`，Linux 显示 `~/.local/share/MDiary` 或 `$XDG_DATA_HOME/MDiary`。
- **llama 缺二进制提示按平台**（`lib/rag/llama_engine.dart` `preflight`）：
  - macOS 提示 `scripts/fetch-llama-server-macos.sh` 与 `metal/cpu`（原统一提示 `.sh` 与 `cuda/vulkan/cpu`）；
    Windows 仍 `fetch-llama-server.ps1` / `cuda/vulkan/cpu`，Linux `fetch-llama-server.sh` / `vulkan/cpu`。
- 测试：
  - 新增 `test/platform_branches_test.dart`（平台中立 4 测）：`hostPlatformKey` 三端、`secretStorageLabel`
    三端、`supportsInPlaceUpdate` 三端、`AppPaths.platformDataDir` 三端（macOS / Linux 默认 / Linux XDG /
    Windows）。
  - `test/llama_paths_test.dart`（+1）：macOS 平台键缺二进制提示 `fetch-llama-server-macos.sh` 与
    `metal/cpu`，`bin/metal/llama-server` 被识别。
- 文档：`docs/development.md` macOS 小节补「平台分支复查」；`docs/project.md` §12.3 记第四步。
- 版本号 `1.0.0+15 → 1.0.0+16`（显示 1.0.0.16）。

## 排查结论（无需改动 / 已覆盖）

- `Platform.is*` 全部命中清单：`app_paths`（三端回落，已有测试）、`clipboard_image`（macOS/Linux 已走
  pasteboard 包）、`secret_store`（Linux 预检 + Windows 旧密文兼容）、`system_open`（Windows 走通道/
  `rundll32`，macOS `open`，Linux `xdg-open`）、`settings_page`（字体候选，已按平台）、`update_dialog`
  （本次改为 `supportsInPlaceUpdate`）、`llama_cuda`（只被 Windows 的 `_ensureCudaBackend` 调用，
  `_ensureCudaBackend` 首行 `if (!Platform.isWindows) return;`）、`llama_engine`（探测/平台键/安装器已按平台）。
- MethodChannel 只有 `mdiary/clipboard`（剪贴板图片 GDI+，Windows-only，其它平台走 pasteboard）与
  `mdiary/shell`（`ShellExecuteW`，其它平台 `open`/`xdg-open` 回落）；macOS runner 无需新增原生代码。
- 硬编码路径只剩 `AppPaths` 内的平台回落与文档注释；`web_tools.dart` 的 Windows UA 只是给网页抓取的
  请求头，无平台耦合。
- `llama_cuda.dart` 下载仅在 Windows 触发；`resolvedExecutable` 在 macOS 是 `.app/Contents/MacOS/MDiary`，
  便携目录候选与 Linux 一致，无需特判。

## 风险

- `supportsInPlaceUpdate` 用 `defaultTargetPlatform` 而不是 `Platform.isWindows`：桌面三端生产环境一致；
  但若将来有测试把 `debugDefaultTargetPlatformOverride` 设成 windows 跑 settings 页，会看到 Windows 才有的
  「检查更新」行（属预期）。
- 设置页「开启云端模型」确认框文案依赖 `secretStorageLabel(hostPlatformKey())`：Windows 文案从
  「Windows DPAPI」扩展为读取函数，输出不变；仅删掉了 `const Text`。
- `AppPaths.platformDataDir` 只给展示用（启动失败页），不参与实际解析顺序；真正的候选顺序仍是
  `resolve()`。
- preflight 文案改动不影响引擎行为，仅提示文本；`llama_engine_test.dart` 断言只查 `fetch-llama-server` 子串。
- 仍然没有 Mac 真机：设置页 / 启动失败页 / 更新门控只做了平台中立的纯函数测试，未在 macOS 真机 UI 上点测。

## 验证数据（2026-12-22，Windows 本地）

- `flutter test test/platform_branches_test.dart test/llama_paths_test.dart test/updater_test.dart test/platform_keys_test.dart test/macos_shortcuts_test.dart`：30 通过（4 + 12 + 4 + 5 + 5）。
- `flutter analyze`：No issues found。
- `pwsh -NoProfile -File scripts/verify.ps1 -Local`（bump 后）：analyze 0 issue，**678 测试全过**（基线 673 + 5 新增），`pubspec.lock` 无改动。
- Arch 同步后：见同步记录（平台中立 `platform_branches` 4 + `llama_paths` 12 + `updater` 4 + `platform_keys` 5 + `macos_shortcuts` 5 + `macos_menu_xib` 3）。

## 回滚

还原本提交的 `updater.dart`、`update_dialog.dart`、`secret_store.dart`、`platform_keys.dart`、`app_paths.dart`、
`main.dart`、`llama_engine.dart`、`settings_page.dart`、`llama_paths_test.dart` 与文档；删除
`test/platform_branches_test.dart` 与本文档，版本号回退到 `1.0.0+15`；无数据库/数据格式变更。