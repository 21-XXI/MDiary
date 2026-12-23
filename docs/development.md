# 开发指南

> 面向贡献者/续接开发。软件介绍与安装见仓库根 [README](../README.md)，
> 文档总入口见 [docs/README.md](README.md)。

## 目录结构

```
MDiary/
  apps/client_flutter/     Flutter 客户端（全部代码）
  docs/                    需求、架构、验收、提交审查记录
  scripts/                 构建/校验/出包脚本
  skills/                  内置管线提示词（蒸馏/分词/排期，生成 skill_prompts.g.dart）
  tool/                    提示词生成与引擎验证工具
  .gitmessage              提交模板（改动/原因/风险/验证/回滚）
```

## 日常开发

前置：Flutter 3.47.x（Dart 3.13）、Visual Studio 2022 生成工具（C++ 桌面工作负载）。
本机 flutter 在 `C:\src\flutter\bin`（不在 PATH）。

```powershell
cd apps/client_flutter
flutter pub get
flutter run -d windows          # 调试运行
flutter analyze                 # 静态检查（门槛：0 issue）
flutter test                    # 单测（含真实 SQLite 集成测试；当前 631）
```

打包用仓库根的脚本，**不要直接在中文路径下 `flutter build`**：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\build.ps1          # 增量构建
powershell -ExecutionPolicy Bypass -File scripts\build.ps1 -Clean   # 清理后全量构建
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1 -Local  # 本地提交门槛：analyze + test（提示词未变自动跳过生成）
powershell -ExecutionPolicy Bypass -File scripts\verify.ps1         # 云端发布门槛：提示词重生成 + analyze + test + build + 冒烟
```

> **为什么需要脚本**：Flutter 的 Windows 构建链（CMake → MSBuild）会把含中文的工程路径按
> ANSI(GBK) 转码，出现 `Unable to read file ...\app.dill` 构建失败。脚本在仓库路径含非 ASCII
> 字符时自动创建 ASCII 目录联接 `C:\mdiary_build` 并从那里构建，仓库位置与 Git 历史不受影响。

产物：`apps/client_flutter/build/windows/x64/runner/Release/mdiary.exe`（整个 `Release` 目录一起分发）。

## 出包与安装包

```powershell
powershell -ExecutionPolicy Bypass -File scripts\package.ps1    # 发布目录 + zip + SHA256
powershell -ExecutionPolicy Bypass -File scripts\make-msi.ps1   # 自签名 MSI（per-user 安装）
```

- MSI 用 Python 标准库 msilib 建库（`scripts/make_msi.py`），装到 `%LOCALAPPDATA%\MDiary`，
  带开始菜单快捷方式，支持覆盖安装/降级；自签名证书首次运行自动创建（其他机器会有
  SmartScreen 提示，属预期）。**不用 WiX light**：其临时目录 ACE 创建在本机高完整性
  进程下需要被禁用的特权；msilib 走 FCI + COM 无此问题。msilib 在 Python 3.13 移除，
  升级 Python 时需换方案。
- 前置：`dist\llama\bin\{cpu,vulkan}` 已就位（`scripts\fetch-llama-server.ps1`）。
  **CUDA 默认不随主包**：应用内首次使用 AI 时按需下载 Release 资产
  `MDiary-<ver>-llama-cuda-addon.zip`（`package.ps1` 默认单独出这个增强包，发布时一并上传）；
  `-WithCuda` 则把 CUDA 并入主包（离线场景）。模型不随包分发。
- 版本号唯一来源：`pubspec.yaml` 的 `version`，同步 `lib/core/app_info.dart`
  （`app_version_test.dart` 守着一致性）；Runner.rc 经 CMake 宏自动取四段版本。

### Linux（AppImage，2026-12-21 起）

在 WSL Arch（Flutter 3.50.3）或任意带 Flutter 的 Linux 中，从仓库根执行：

```bash
bash scripts/package_linux.sh                 # flutter build linux --release + 组装 AppDir + AppImage
bash scripts/package_linux.sh --skip-build    # 复用已有 build/linux/x64/release/bundle
bash scripts/package_linux.sh --smoke         # 出包后试跑 10 秒（WSLg/X11，退出码 124 即存活正常）
```

- 产物：`dist/MDiary-<版本>-linux-x64.AppImage`（约 13 MB），校验和追加到 `dist/SHA256SUMS.txt`。
- AppDir 布局：bundle 整份放 `usr/mdiary/`（二进制按自身目录找 `lib/` 与 `data/`），
  `AppRun` 转调它；`.desktop` + `app_icon.png`（从 `app_icon.ico` 抽出的 256×256 帧，
  存 `linux/runner/resources/app_icon.png`）。构建同样带 `--no-tree-shake-icons`。
- 工具前置：`appimagetool-x86_64.AppImage` 与 `runtime-x86_64` 放到 `~/tools/`
  （或 `$APPIMAGETOOL` / `$APPIMAGE_RUNTIME`）。GitHub 直连慢时经 gh-proxy 镜像拉：
  `https://gh-proxy.com/https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage`
  与 `.../type2-runtime/releases/download/continuous/runtime-x86_64`。
- 数据目录：AppImage 内 `/tmp/.mount_*` 只读，`AppPaths` 自动落到
  `$XDG_DATA_HOME/MDiary`（默认 `~/.local/share/MDiary`），日志首行会写明回落原因；
  也可用 `MDIARY_HOME` 显式指定。位置记忆文件在 macOS/Linux 放
  `<应用数据目录>/MDiary/mdiary-location.txt`（Windows 仍是 exe 旁），所以 AppImage 下
  「设置里更改数据目录」也能记住新目录。
- 内置 llama 引擎：`scripts/fetch-llama-server.sh` 下载 Linux 版 `llama-server`
  （llama.cpp b13589 起，`--all` 探测到的后端全下：有 `libvulkan.so.1` 下 Vulkan，CPU 兜底；
  Linux 无 CUDA 增强包，NVIDIA 走 Vulkan）。产物默认 `dist/llama-linux/bin/<后端>/`，
  `package_linux.sh` 自动拷进 AppImage 的 `usr/mdiary/llama/`（`--no-llama` 跳过，
  `MDIARY_LLAMA_DIR` 可指定别的源；只留 `llama-server` + 同目录 `.so`，CPU 49 MB / Vulkan 63 MB，
  AppImage 单 CPU 约 30.2 MB、cpu+vulkan 双后端 41.2 MB）。Vulkan 版需要系统有 `libvulkan.so.1`
  （Arch：`vulkan-icd-loader`；WSL2 还可装 `vulkan-dzn` 走 D3D12 用宿主 GPU、`vulkan-tools` 用
  `vulkaninfo` 检查）——探测到 `libvulkan.so.1` 才会下 Vulkan，否则只下 CPU；运行时 Vulkan 起不来
  自动降级 CPU（Arch WSL 实测：dzn 认出 GTX 1660 Ti，Vulkan 4.1 s 就绪；假失败时 0.9 s 切 CPU）。
  AppImage 只读 mount 下二进制照样可执行；**模型固定落可写数据目录**
  `<应用数据目录>/llama/models/`（Linux 默认 `~/.local/share/MDiary/llama/models/`，首次使用
  按需下载 qwen3-8b / bge-m3，也可手动放 GGUF；设置 → 模型 填文件名即可）。目录解析见
  `resolveLlamaPaths()`：Linux/macOS 二进制先找 `<exeDir>/llama`（随包）再找数据目录；
  Windows 仍是 `<exeDir>/llama` 一个根。`MDIARY_LLAMA_HOME` 显式指定时二进制与数据都跟它走。
- 字体：回落链与设置页候选按平台区分（`AppTheme.uiFontFallback / monoFontFallback /
  uiFontOptions / editorFontOptions / defaultEditorFont`）；Linux 默认编辑器字体为
  `Noto Sans Mono CJK SC`（`noto-fonts-cjk`），设置页只列 Linux 本有的思源黑体/宋体/等宽。

### macOS（2026-12-22 起：脚手架 + 代码/单测，构建与实机待 Mac）

需在带 Xcode 的 Mac 上构建（当前开发机为 Windows + Arch WSL，尚无 Mac 构建机）：

```bash
flutter pub get
flutter run -d macos                  # 调试
flutter build macos --release         # 产物 build/macos/Build/Products/Release/MDiary.app
bash scripts/fetch-llama-server-macos.sh   # 下载 llama-server 到 dist/llama-macos（打包时随 .app 带进 Contents/MacOS/llama/）
bash scripts/package_macos.sh         # 一键出包：build → 放 llama → 重签名（默认 ad-hoc）→ dist/*.zip 与 *.dmg + SHA256
bash scripts/package_macos.sh --sign "Developer ID Application: …"   # 对外分发用 Developer ID（hardened runtime + 时间戳）
```

- 出包脚本 `scripts/package_macos.sh`：`--skip-build` / `--skip-pub-get` / `--no-llama` / `--llama-dir DIR` /
  `--no-dmg` / `--sign IDENTITY`（默认 `$MDIARY_SIGN_IDENTITY` 或 `-` 即 ad-hoc）。流程：`ditto` 复制
  `MDiary.app` 到 `build/macos/package/<名字>/` → 把 `dist/llama-macos/bin/{metal,cpu}` 拷到
  `MDiary.app/Contents/MacOS/llama/bin/<后端>`（与 `resolveLlamaPaths` 约定一致，模型不随包）→ 去隔离属性 →
  `codesign --force --deep` 重签（加过文件原签名即失效）→ `ditto -c -k` 出 zip → `hdiutil` 出 dmg（含
  `/Applications` 快捷方式）→ 校验和追加到 `dist/SHA256SUMS.txt`。非 Darwin 直接报错退出（Linux/Windows
  只能 `bash -n` 检查语法）。ad-hoc 包拷到别的 Mac 需右键打开或去 `com.apple.quarantine`；Developer ID 包需
  手动 `xcrun notarytool submit --wait` + `xcrun stapler staple`。

- 脚手架：`macos/` 由 `flutter create --platforms=macos` 模板而来，已定制：产品名 `MDiary`、
  Bundle ID `com.mdiary.mdiary`、部署目标 macOS 12.0、窗口默认 1280×820 / 最小 720×520 并居中
  （`Runner/MainFlutterWindow.swift`）、`Info.plist` 加 `CFBundleDisplayName` / `NSHighResolutionCapable`。
- 沙盒关闭：`Runner/DebugProfile.entitlements` 与 `Runner/Release.entitlements` 均 `app-sandbox=false`，
  只留 `network.client`（Debug 另留 `network.server` / `allow-jit` 给 Flutter 调试）。原因：绿色版要访问
  用户任选的数据目录、执行用户放的 `llama-server` 子进程、读写 `~/Library/Application Support`；
  开沙盒要逐项弹窗授权，和现有「设置里换数据目录 / 自管 llama 二进制」模型冲突。上架 Mac App Store
  需要改回沙盒；独立分发 dmg 则要 Apple Developer ID 签名 + 公证（待定）。
- 数据目录：`AppPaths` 在 macOS 回退 `~/Library/Application Support/MDiary`（含 `logs/`、
  `llama/models/`、位置记忆 `mdiary-location.txt`）；`MDIARY_HOME` 覆盖照旧。
- 快捷键主修饰键：`lib/core/platform_keys.dart` 的 `isPrimaryModifierPressed()` ——
  Windows/Linux 认 Ctrl，macOS 认 ⌘（Command）并兼容 Ctrl。判断依据是 `defaultTargetPlatform`
  （`TargetPlatform`，可传 `platform:` 覆盖），不是 `Platform.isMacOS`：生产环境两者一致，
  测试里可用 `debugDefaultTargetPlatformOverride = TargetPlatform.macOS` 把整套界面切到 macOS 验证
  ⌘ 快捷键（`test/macos_shortcuts_test.dart` 平台中立；`undo_test` / `zen_mode_test` / `app_widget_test`
  各有 macOS 用例；`debugDefaultTargetPlatformOverride` 须在测试体内 try/finally 复位，flutter_test
  的不变式检查早于 tearDown）。已替换 5 处原 `isControlPressed` 判断：编辑器撤销/重做
  （`entry_editor_page.dart` 3 处）、全局快捷键新建 `N` / 保存 `S` / 专注 `F`（`home_page.dart`）、
  块源码编辑器的提交（`block_source_editor.dart`，原 Ctrl+Enter，macOS 为 ⌘+Enter）。
- 界面快捷键文案：`primaryModifierLabel()` / `primaryShortcutLabel('Shift+Z')` 按平台生成——
  Windows/Linux `Ctrl+Z` / `Ctrl+Shift+Z`，macOS `⌘Z` / `⌘⇧Z` / `⌘Enter`。已覆盖编辑器菜单
  （撤销/重做/查找替换/命令面板）与 tooltip（粘贴截图/专注模式）、首页搜索框提示与空库提示
  （`按 ⌘N 开始写第一篇`）、设置页快捷键列表（`⌘ + N` 等）。
- 主菜单精简：`Runner/Base.lproj/MainMenu.xib` 去掉模板里 Flutter 不实现的菜单项——App 菜单删掉无 action 的
  `Preferences…`（⌘,，设置入口在应用内左栏/设置按钮）；Edit 菜单只留 Cut / Copy / Paste / Select All，
  删掉 Undo / Redo、Paste and Match Style、Delete 以及 Find / Spelling and Grammar / Substitutions /
  Transformations / Speech 子菜单（对应 `undo:` `redo:` `performFindPanelAction:` `pasteAsPlainText:`
  `showGuessPanel:` `toggleAutomatic*:` `uppercaseWord:` `startSpeaking:` `centerSelectionInVisibleArea:`
  等 AppKit 选择器，Flutter 自绘文本输入不响应，留着是点不动的灰色项；撤销/重做/查找/专注由 Flutter 侧
  `platform_keys.dart` 与编辑器按钮/「更多」菜单接管）。保留系统项（About / Services / Hide / Quit）、
  View > Enter Full Screen、Window（Minimize / Zoom / Bring All to Front）与空 Help。
  `test/macos_menu_xib_test.dart`（平台中立 3 测）静态守卫：保留的选择器/菜单存在、已删项不再出现、
  `menuItem` 标签配平；无需 Mac 即可在 Arch/Windows 跑。模板原文可从 `git show a40838e:…/MainMenu.xib` 对照。
- 字体：`AppTheme` 在 macOS 候选为 苹方 / 冬青黑体 / 宋体-简，编辑器默认 `Menlo`（回落链仅单测覆盖）。
- 内置 llama 引擎：`scripts/fetch-llama-server-macos.sh` 下载 llama.cpp 的 `macos-arm64` 预编译包
  （如 b13590，17.1 MB → 解压约 35 MB），只留 `llama-server` + `*.dylib` + LICENSE 放 `bin/metal/`；
  `detectLlamaBackends()` 在 macOS 走 `llamaBackendOrder(platformKey: 'macos')` = `[metal, cpu]`，
  ensure 时 `--n-gpu-layers 999`，起不来降级 CPU。llama.cpp 目前**只发 arm64**（Apple Silicon）；
  Intel Mac 需自行编译 x64 `llama-server` 放 `bin/cpu/`。设置页「内置引擎」说明文案按平台区分
  （`llamaBackendChainLabel` / `llamaBackendPlatformNote`：macOS 显示 `Metal → CPU` 与 Metal 说明）。
- 平台分支复查（2026-12-22 第四步，无 Mac 可先修的缺口）：
  - 应用内自更新只支持 Windows：`updater.dart` 新增 `supportsInPlaceUpdate({platform})`（判断走
    `defaultTargetPlatform`，仅 `TargetPlatform.windows` 为真）；`maybeAutoCheckUpdate` 在 macOS/Linux 直接返回，
    设置页「关于」卡片里也只有 Windows 显示「检查更新」一行——避免把 Releases 里的 Windows zip 当成更新弹给
    用户；`checkForUpdatesInteractive` 在其它平台返回「请到 GitHub Releases 手动下载」。
  - 密钥存储文案不再写死 Windows DPAPI：`secret_store.dart` 新增 `secretStorageLabel(platformKey)`
    （Windows `Windows DPAPI` / macOS `macOS 钥匙串（Keychain）` / Linux `系统密钥环（libsecret）`），
    设置页「开启云端模型」确认框与模型页脚注按平台显示。
  - 平台键统一：`platform_keys.dart` 新增 `hostPlatformKey({platform})`（`windows`/`macos`/`linux`），
    设置页内核引擎说明改调它（原先两处内联三元表达式）。
  - 启动失败诊断页：`AppPaths.platformDataDir({env, platformKey})` 只拼默认平台数据目录不探测；
    `main.dart` 的 `_StartupFailureApp` 不再手拼 `\\portableDirName` / `%APPDATA%\\…`，用 `p.join` 与
    `platformDataDir()`。
  - 内置引擎 `preflight` 缺二进制提示按平台：macOS 提示 `scripts/fetch-llama-server-macos.sh` 与 `metal/cpu`
    后端（Linux `vulkan/cpu`，Windows `cuda/vulkan/cpu`）。
  - 测试：`test/platform_branches_test.dart`（平台中立 4 测）覆盖 `hostPlatformKey` / `secretStorageLabel` /
    `supportsInPlaceUpdate` / `AppPaths.platformDataDir` 三端分支；`llama_paths_test` 补 macOS preflight 1 测。
- 尚未验证（需 Mac 真机）：`xcodebuild` 编译 / 签名 / 公证、窗口尺寸与菜单、Keychain（flutter_secure_storage）、
  pasteboard 贴图、desktop_drop 拖拽、Metal 实测与降级、位置记忆文件；窗口位置记忆未实现（桌面仍用同一套）。
  实机验收项统一登记在 `docs/manual-test-desktop.md`（macOS M1–M19），云端发布门槛/真机验收时打勾回填。

### Android（2026-12-23 起：脚手架/移动回落/响应式/触屏四项/SAF 导出与出包脚本，Arch debug/release 构建通过，真机待测）

- 脚手架：`android/` 由 `flutter create --platforms=android --org com.mdiary --project-name mdiary .` 模板而来，
  已定制：应用名 `MDiary`（`AndroidManifest.xml`）、`applicationId` / `namespace` = `com.mdiary.mdiary`（与 macOS
  Bundle ID 一致）、`minSdk = flutter.minSdkVersion`（3.47 为 24）、`targetSdk` / `compileSdk` = 36、
  `versionCode/versionName` 继承 pubspec 的 `version`（如 `1.0.0+19` → 19 / 1.0.0，每次 `bump.ps1` 自动变）、Kotlin/JVM 17。
  主 manifest 加了 `INTERNET` 权限（内置 llama 走 127.0.0.1 随机端口同样需要；模型下载/云端模型/检查更新也依赖）。
- Gradle：`android/gradle/wrapper`（wrapper jar + `gradlew`/`gradlew.bat`）**入库**（与 flutter 模板默认的
  `android/.gitignore` 不同，已去掉那三行忽略，新克隆没装全局 gradle 也能构建）；`local.properties`、
  `GeneratedPluginRegistrant.java`、`gradle-wrapper` 缓存、`key.properties`、`*.keystore/*.jks` 不入库。
  Gradle 9.3.1 + AGP 9.1.1 + Kotlin 2.4.0；**AGP 不能用模板的 9.1.0**：Flutter 3.50+（Arch 3.50.3）要求
  AGP ≥ 9.1.1，低了 `assembleDebug` 直接报 `Failed to apply plugin 'dev.flutter.flutter-gradle-plugin'` 失败。
  `android/gradle.properties` 的 `org.gradle.jvmargs` 从模板 `-Xmx8G -XX:MaxMetaspaceSize=4G` 下调为
  `-Xmx4G -XX:MaxMetaspaceSize=1G -XX:ReservedCodeCacheSize=256m`（Arch WSL 仅 ~8GB 内存，Gradle + Kotlin
  双 daemon 同时起会吃紧/OOM；Windows 16GB 也够用）。
- 插件：`sqlite3_flutter_libs`、`flutter_secure_storage`、`file_picker`、`desktop_drop`、`pasteboard` 都声明了
  Android 支持（见 `.flutter-plugins-dependencies` 的 `android:` 段），脚手架阶段无需改插件依赖。
  `desktop_drop` / `pasteboard` 在移动端是否与桌面同语义（§11.3 计划用分享接收替代拖拽/截图粘贴）等真机再核。
- 构建环境（**Arch WSL 已装好并实测通过**；Windows 本机仍未装 JDK/Android SDK，`flutter doctor` 报
  `Unable to locate Android SDK`）：
  - Arch 侧：`jdk17-openjdk`（`JAVA_HOME=/usr/lib/jvm/java-17-openjdk`）、cmdline-tools `~/android-sdk/cmdline-tools/latest`
    （13114758），`sdkmanager` 装 `platform-tools`、`platforms;android-36`、`build-tools;36.0.0`、`build-tools;36.1.0`
    （首次构建时插件还自动拉了 `platforms;android-34/35` 与 `CMake 3.22.1`；SDK 共约 3.1GB，`~/.gradle` 约 5.1GB）；
    `flutter config --android-sdk "$HOME/android-sdk"`，`flutter doctor` 的 Android toolchain 显示 ✓（SDK 36.1.0）。
  - 构建命令（Arch，带镜像与 JDK/SDK 环境变量）：`flutter build apk --debug --no-tree-shake-icons`
    → `build/app/outputs/flutter-apk/app-debug.apk`；release：`flutter build apk --release --no-tree-shake-icons`、
    `flutter build appbundle --release` → AAB（商店用）。手机与平板同一 APK（§11.1）。
  - 首次构建会下载 Gradle 9.3.1 发行包（~768MB）与 AGP/Kotlin 依赖（网络慢时约 10+ 分钟），之后走缓存。
  - 已实测（2026-12-23，Arch 3.50.3）：`app-debug.apk` 169,065,602 字节，包名 `com.mdiary.mdiary`、
    versionCode 18 / versionName 1.0.0、compileSdk/targetSdk 36、`INTERNET` 权限、ABI `arm64-v8a` /
    `armeabi-v7a` / `x86_64`、调试签名校验通过。注意 Arch 跑完 `pub get` 会改写 `pubspec.lock`，记得 `git checkout`
    还原；`android/gradle.properties` / `settings.gradle.kts` 的改动已入库。
  - 已知告警（未处理）：Arch Flutter 3.50.3 对 Gradle 9.3.1 发「support … will soon be dropped，至少升到 9.5.0」
    的警告（不影响当前构建）；后续升级 Gradle 时再复验。
- 移动端平台回落层（2026-12-23 落地，§11.2/§11.3）：
  - `platform_keys.dart`：`hostPlatformKey` 补 `android` / `ios`（不再把移动端归为 `linux`）；新增
    `isMobilePlatform` / `isDesktopPlatform`（走 `defaultTargetPlatform`，单测可切平台）。
  - `app_paths.dart`：移动端数据根 = `path_provider` 的 `getApplicationSupportDirectory()` 沙箱下的 `MDiary`
    （来源新增 `DataRootSource.appSandbox`，`app_state.dataRootSourceLabel` 显示「应用沙盒目录（Android/iOS）」）；
    移动端忽略位置记忆 `mdiary-location.txt` 与 exe 目录（系统只读），不提供换目录/多库；`locationDirectory`
    返回 null；只有沙箱不可写才退临时目录；`MDIARY_HOME` 仍最高优先（调试/测试）。桌面端候选链不变。
    `pubspec.yaml` 新增直接依赖 `path_provider: ^2.1.7`（此前只是传递依赖）。
  - 入口隐藏（§11.3）：首页隐藏 RAG 按钮与右侧 Agent 栏（`main.dart` 移动端不再包 `DropTarget`）；启动时
    移动端不启 RAG 日常后台任务（增量索引 / 日报 / 灵魂档案）；设置页隐藏「模型」「隐私与云端」「切换 / 新建库」
    「导入新库」「合并库」「快捷键」与「在资源管理器中打开」按钮（附件缓存菜单只留清空）；自更新仅 Windows
    原本已隐藏；启动失败页按移动端给出提示与 `p.join` 日志路径。星图保留；`ClipboardImage.read` 移动端返回 null（既有）。
  - 内置 llama 引擎：`llamaEngineSupportedOnPlatform('android'|'ios') == false`，`preflight` 直接返回
    「移动端（android/ios）不提供内置 llama 引擎…」；`llamaBackendChainLabel/PlatformNote` 补移动端文案。
  - `secretStorageLabel` 补 `android` → `Android Keystore`、`ios` → `iOS 钥匙串（Keychain）`。
  - 未做/待真机：触摸交互、`AppPaths` 沙箱真实读写/Keystore 往返、相册/拍照/SAF 导出/分享接收、
    Android 字体候选按平台细分（当前仍显示桌面候选，缺失时回落系统字体）。
- 响应式三档断点（2026-12-23 落地，§11.2）：
  - 新增 `lib/ui/responsive.dart`：`LayoutWidth.{compact,medium,expanded}`、`layoutWidthFor(width)`
    （`<600dp` 紧凑、`600–840dp` 中等、`>840dp` 扩展）、`mediumListPaneWidth`（窗口 38%，夹 240–320）、断点常量。
  - `home_page.dart` 按档位切换：compact 单栏（列表页 ↔ 编辑器整页切换，`compact-list-pane` / `compact-editor-pane`；
    `PopScope` 拦截系统返回键先回列表；日历 + 三级导航收进左侧 `Drawer`）；medium 两栏（`medium-list-pane` 列表 +
    编辑器，日历 + 三级导航收进 `endDrawer`，不显示 Agent 栏）；expanded 维持原桌面三栏与 Agent 栏。compact/medium
    列表页头部新增「日历与三级导航」抽屉按钮；列表点条目、新建、星图/RAG 带回落、搜索命中子笔记在 compact 自动进入编辑页。
  - `entry_editor_page.dart`：新增可选 `onBack`，非空时主笔记工具栏与子笔记头部显示 `editor-back-to-list`
    返回按钮；桌面/两栏为 null 不显示（既有界面不变）。
  - 测试：新增 `test/responsive_test.dart`（5 测：纯函数边界与列宽 2 测 + 360x720 紧凑 / 800x700 中等 /
    1280x820 扩展 3 个 widget 用例，覆盖抽屉、列表↔编辑切换、系统返回键、无溢出）；`ai_assistant_test.dart`
    桌面用例显式设 1280x820 视口（flutter_test 默认 800x600 属中等档，无 Agent 栏）。
- 触屏首发四项（2026-12-23 落地，§11.4）：
  - 分享接收：新增 `lib/core/share_receiver.dart`（`SharedContent.fromMap`；`MobileShareChannel` 走
    `MethodChannel('mdiary/share')`，冷启动 `getInitialShare` / 热启动 `onShare`）；`app.dart` 改为
    `StatefulWidget`，启动监听并 `importSharedContent` 把文本段落 + 附件 `markdownLink` 追加进今天的日记；
    `MainActivity.kt` 改继承 `FlutterFragmentActivity` + 通道实现，接 `ACTION_SEND` / `ACTION_SEND_MULTIPLE`，
    `content://` 流拷贝到 `cacheDir/incoming_share`（≤100MB）后回传本地路径；Manifest 加分享 intent-filter 与
    `USE_BIOMETRIC`。
  - 拍照直入今日：`pubspec.yaml` 新增 `image_picker ^1.2.4`；`lib/core/camera_capture.dart` 封装系统相机
    （`maxWidth 2560` / `imageQuality 88`）；`AppState.capturePhoto` 按 `照片-YYYYMMDD-HHMMSS.ext` 命名并走
    `attachBytes`；移动端编辑器底部工具栏与附件菜单均提供「拍照」入口。
  - 列表手势与移动工具栏：移动端列表 `Dismissible` 右滑置顶 / 左滑进回收站（`confirmDismiss` 执行动作后
    返回 false 让列表按新状态重建）；长按进入多选（`entry-selection-bar`：全选 / 批量打标签 / 批量导出到目录
    `exportEntriesToDirectory`）；`PopScope` 先退多选再退编辑页；`EntryListTile` 增 `selecting/checked/onLongPress`；
    `entry_editor_page.dart` 移动端隐藏桌面大图标，改为底部 48 高横向滚动工具栏（撤销/重做/符号/表情/附件菜单/
    拍照/任务/历史），位于 `Column` 底部随 `adjustResize` 吸键盘上方；子笔记同样支持底部栏。
  - 应用锁（门锁，不加密库文件；SQLCipher 留 v1.1）：`lib/core/app_lock.dart`（16 字节随机盐 +
    sha256(`$salt:$password`) + 定长比较）；`lib/core/biometric_lock.dart`（`local_auth`，
    `biometricOnly:false` 可回退设备锁屏凭据）；`settings_page.dart` 新增「安全」分组 `_AppLockCard`
    （移动端生物识别启用/关闭，桌面端密码设置/修改；关闭/修改需再验证）；`app_lock_gate.dart` 门锁页
    （冷启动与后台 `paused/hidden` 重锁，移动端回到前台自动重试生物识别，桌面端密码解锁）；
    `AppState` 用 `app_meta` 存 `app_lock_enabled/salt/hash`。Android 侧 `MainActivity` 继承
    `FlutterFragmentActivity`、`styles.xml` 与 `values-night/styles.xml` 的 `LaunchTheme` 改
    `Theme.AppCompat.DayNight.NoActionBar`、`build.gradle.kts` 显式 `androidx.appcompat:appcompat:1.7.1`。
  - 测试：新增平台中立 `test/touch_features_test.dart`（7 测：锁哈希 2、SharedContent 2、
    MobileShareChannel 3）；`test/touch_ui_test.dart`（11 测：状态层 4、应用锁界面 3、移动触屏 4）；
    `android_scaffold_test.dart` 扩分享/生物识别/主题守卫；`zen_mode_test.dart` 桌面用例补
    `TargetPlatform.windows` 包装（`flutter_test` 默认 platform 为 android，会走新的移动布局）。
  - 未验证：真机分享目标、相机/相册、指纹面容与设备凭据、软键盘遮挡与手势实测待真机。
- SAF / 系统分享导出（2026-12-23 第六步落地，§11.3）：
  - `lib/core/mobile_files.dart`：`MobileFilesChannel` 封装 `MethodChannel('mdiary/files')`；
    `SafDirectoryExporter` / `SystemFileSharer` typedef；`MissingPluginException` / `PlatformException` 静默返回 false。
  - `AppState` 构造新增可注入 `safDirectoryExporter` / `systemFileSharer`；新增
    `exportCurrentToSaf(entry)`、`shareCurrentEntry(entry)`、`exportEntriesToSaf(entries)`；暂存目录统一用
    `<数据根>/.export_staging/<label>_<微秒>`，写完立即递归清理；`exportLibrary()` 移动端先生成 zip 再经 SAF
    写入所选目录；`importLibrary()` 移动端直接返回 null（设置页同步隐藏「从目录导入 .md」）。桌面端
    `exportCurrent` / `exportEntriesToDirectory` / `exportLibrary` 目录选择链路不变。
  - 界面：编辑器移动端底部栏新增 `mobile-share-button`（分享 .md），编辑工具菜单新增「分享 .md」与
    「导出为 .md」/多选批量导出/设置页整库导出均按平台走：移动端 SAF、桌面端原文件夹选择；提示语移动端显示
    「已导出到所选目录」/「已调起系统分享」，不再暴露沙盒暂存路径。
  - Android 原生：`MainActivity.kt` 注册 `mdiary/files` 通道；`exportDirectory` 用
    `registerForActivityResult(ActivityResultContracts.StartActivityForResult())` 拉起 `ACTION_OPEN_DOCUMENT_TREE`，
    后台线程用 `DocumentsContract.createDocument` 递归写入文件/目录（按扩展名给 MIME，含 md/zip/图片）；
    `shareFile` 把 `.md` 拷进 `cacheDir/share_out/` 后经 `FileProvider.getUriForFile` 生成 `content://` 并调
    `ACTION_SEND` chooser；`AndroidManifest.xml` 增加 `androidx.core.content.FileProvider`
    （`${applicationId}.fileprovider`）与 `res/xml/file_paths.xml`（只暴露 `cacheDir/share_out/`）；
    `build.gradle.kts` 显式依赖 `androidx.core:core:1.13.0`。
  - release 签名：`android/app/build.gradle.kts` 读取 `rootProject.file("key.properties")`（四项
    `storeFile/storePassword/keyAlias/keyPassword` 齐全才启用 `signingConfigs.release`，否则回退 debug 签名
    并打 Gradle 警告）；`android/.gitignore` 已忽略 `key.properties` / `*.jks`。正式 keystore 尚未生成
    （待用户拍板保管），不得提交入库。
  - 出包脚本：新增 `scripts/package_android.sh`（Linux / WSL Arch / macOS）：
    `bash scripts/package_android.sh` 默认构建 release APK + AAB，`--no-aab` 只出 APK，`--skip-build` 复用产物，
    `--skip-pub-get`，`--require-signing` 缺有效 `key.properties` 直接退出（exit 3）；构建后打印
    `apksigner verify --print-certs` 与 `aapt2 dump badging`（找不到 build-tools 时给提示跳过），产物拷到
    `dist/MDiary-<版本>-android.apk` / `.aab`，校验和追加到 `dist/SHA256SUMS.txt`。
  - 测试：新增平台中立 `test/mobile_files_test.dart`（3 测：exportDirectory/shareFile 参数与异常静默）；
    `test/mobile_export_test.dart`（8 测：状态层 SAF/分享/批量/整库/桌面回落 5 + 移动界面编辑器/批量/设置 3）；
    `test/android_scaffold_test.dart` 扩 FileProvider/`mdiary/files`/签名配置/出包脚本守卫。
  - 未验证：真机 SAF 选择目录、DocumentsProvider 写入同名覆盖/重名行为、系统分享面板目标、release 签名实机
    安装与升级覆盖；见 `docs/project.md` §11.3 与 §12.3 队列。
- SAF 目录导入（2026-12-23 第七步落地，§11.3）：
  - `lib/core/mobile_files.dart`：新增 `SafDirectoryImporter` typedef 与
    `MobileFilesChannel.importDirectory(targetDir, {title})`（`MissingPluginException` /
    `PlatformException` 静默返回 false），顶层 `importDirectoryFromSaf`。
  - `AppState` 构造新增可注入 `safDirectoryImporter`；暂存辅助收拢为
    `_createStagingDir(bucket, label)`，导入用 `<数据根>/.import_staging/library_<微秒>`；
    `importLibrary()` 移动端先经原生 SAF 把所选目录树拷进暂存目录（取消/失败返回 null），
    再走 `markdownIo.importDirectory` 解析入库并 `refresh()`，`finally` 清理暂存；桌面端
    `pickDirectory + importDirectory` 不变。
  - 界面：设置页移动端恢复「从目录导入 .md」入口（副标题说明递归导入所选目录全部 .md，重复跳过），
    成功提示沿用导入/跳过/失败计数。
  - Android 原生：`MainActivity.kt` 的 `mdiary/files` 通道新增 `importDirectory`，复用
    `safTreeLauncher` 的 `ACTION_OPEN_DOCUMENT_TREE`；`copyTreeToDirectory` →
    `copyTreeChildren` 用 `DocumentsContract.buildChildDocumentsUriUsingTree` + `query`
    （documentId/displayName/mimeType）递归遍历，目录 `mkdirs`、文件 `openInputStream` 拷贝，
    `sanitizeFileName` 处理非法字符与 `.`/`..`；取消回 null，失败回 false。
  - 测试：`test/mobile_files_test.dart` 增 `importDirectory` 参数/异常静默（共 4 测）；
    `test/mobile_export_test.dart` 状态层增移动端导入循环/重复跳过/取消清理、设置页界面改为
    验证恢复导入入口并走 SAF（共 9 测）；`test/android_scaffold_test.dart` 增导入相关静态守卫。
  - 未验证：真机 SAF 树遍历、网盘类 DocumentsProvider、大目录拷贝耗时/空间、重名覆盖；原生拷贝
    当前不设总量上限，任一文件失败即整体返回 false（与取消同样无提示）。
- 静态守卫：`test/android_scaffold_test.dart`（平台中立 5 测）锁住应用名、`INTERNET`/`USE_BIOMETRIC` 权限、
  包名/版本继承、分享 intent-filter、`FlutterFragmentActivity` + `mdiary/share` 通道、AppCompat/Core 依赖、
  `FileProvider` + `res/xml/file_paths.xml`、`mdiary/files` 通道与 SAF 导入/导出/分享实现、release 签名配置回退、
  AGP 9.1.1 与 `-Xmx4G` jvmargs、`scripts/package_android.sh` 关键步骤、wrapper 入库与 `.metadata` 五平台条目
  （`flutter create` 曾覆盖 `.metadata` 只剩 root+android，已手动补回）。
- 尚未验证：真机/模拟器安装启动（Arch WSL 无图形真机与模拟器）、响应式三档真机触控实测、触摸交互、
  SAF 导出/系统分享/SAF 导入真机表现、分享接收、触屏首发四项（§11.4）真机表现；正式 release keystore 配置、
  真机安装与升级覆盖、AAB 上架校验；见 `docs/project.md` §11.3/§11.4 与 §12.3 队列。

### Linux API Key 存储（libsecret / gnome-keyring）

- 真 Linux 桌面：GNOME/KDE 登录后 gnome-keyring 已解锁并持有 D-Bus 名
  `org.freedesktop.secrets`，`flutter_secure_storage` 直接用（本仓库 AppImage 实测于 Arch WSL，见下）。
- WSL / 无桌面登录管理器：gnome-keyring 不会自启，先手动起一次（密码是 dev 用户密码，
  首次会创建 `~/.local/share/keyrings/login.keyring`）：
  ```bash
  echo -n "arch123" | gnome-keyring-daemon --daemonize --unlock --components=secrets
  busctl --user status org.freedesktop.secrets   # 确认属主（应显示 PID）
  ```
  没起 keyring 时 App 不会卡死：`SecretStore.init()` 先用 `gdbus` 查总线名属主（不触发激活），
  没有属主直接降级为内存后端（`isSecure=false`，本次会话 Key 有效、重启需重填），日志记
  「系统安全存储不可用」。**不要**让 D-Bus 自己激活 gnome-keyring：`--start` 拉起的 daemon
  会卡在解锁提示上，libsecret 的同步调用会连 Dart 事件循环一起冻住；遇到残留的
  `gnome-keyring-daemon --start --foreground` 先 `pkill -f gnome-keyring-daemon` 再按上面起。
- 集成测试（`integration_test/`，跑真 Linux 桌面进程，需 `-d linux` 与 WSLg/X11）：
  ```bash
  # keyring 已解锁：第一次写入、第二次（新进程）读回并释放
  rm -f /tmp/mdiary_secret_test_ref.txt
  flutter test integration_test/secret_store_linux_test.dart -d linux   # 跑两次
  # keyring 已停：预检降级、不卡死、不残留激活的 daemon
  flutter test integration_test/secret_store_linux_degrade_test.dart -d linux
  ```
  两次运行的写法见测试文件头注释（第一次 protect 把 `fss:` 引用写临时文件，第二次只靠
  `SecretStore.init()` 从 keyring 读回）。

RAG 见 [`rag.md`](rag.md)：首页 ✦ 入口，三页签「问答 / 日报 / 档案」；
本地 AI 由内置引擎提供（默认 `qwen3-8b` + `bge-m3`，首次使用自动下载，见
[`builtin-engine.md`](builtin-engine.md)），也支持 OpenAI 兼容云端。
命令行：`dart run tool/rag_search.dart --root <库目录> --reindex`。

## 数据位置

| 内容 | 路径 |
|---|---|
| 数据库 | `<exe 目录>\MDiaryData\db\mdiary.sqlite`（默认库；设置里可换到任意目录） |
| 库列表 | `<exe 目录>\MDiaryData\libraries.json`（当前库 + 最近用过的库） |
| 附件缓存 | `<exe 目录>\MDiaryData\attachments\<sha256前两位>\<sha256>.<ext>`（字节在库里，删了会自动重建） |
| 错误日志 | `<exe 目录>\MDiaryData\logs\error.log`（发生异常时才创建，超过 1 MB 轮转为 `error.log.old`） |
| 位置记忆 | Windows：`<exe 目录>\mdiary-location.txt`；macOS/Linux：`<应用数据目录>/MDiary/mdiary-location.txt`（如 `~/.local/share/MDiary/`，AppImage 程序目录只读，改放这里） |
| 环境变量覆盖 | `MDIARY_HOME`（实际数据目录为 `%MDIARY_HOME%\MDiary`，测试/CI 用） |

**默认就地存放（绿色版）**：首次启动在 `mdiary.exe` 同目录建 `MDiaryData\`，数据库、附件、日志都在里面；
连同 exe 整个目录拷走即可搬家。exe 目录不可写（放在 `Program Files` 等）时依次退到
`%APPDATA%\MDiary`、系统临时目录，首页顶部会常驻提示实际使用的目录，设置页给出原因。

**更换数据目录**：设置 → 数据 → 「更改数据目录」，在资源管理器里选个文件夹即可。
程序会逐文件复制数据库与附件并校验大小，校验通过后切换到新目录、删除旧目录，
新位置记录在 `mdiary-location.txt`（重启后继续用新目录）；任何一步失败都会原地回滚，旧数据不动。

备份 = 复制整个数据目录，或使用「整库导出」得到纯 Markdown 副本。
程序内「备份数据库」生成的是 `<库目录>/backups/mdiary-*.sqlite`，**只含日记主库**；
`rag/index.sqlite`（可重建的索引）与 `rag/reports/`、`soul.md`（生成物）不在备份里。
「还原备份」会先用当前库另存一份 `mdiary-before-restore-*.sqlite`，再覆盖主库并清空 AI 索引让其重建。

## 提交规范

每次提交必须先 `git diff --staged` 自审，并按 `.gitmessage` 填写五段审查意见
（改动/原因/风险/验证/回滚）；改代码/打包/配置的提交需要留档审查记录写入
`docs/reviews/`（纯文档提交可省略）。提交历史中每条 commit 都可以独立回滚。

提交后可用脚本核验最近若干条提交是否真的包含五段审查意见：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\check-commits.ps1 -Count 10
```

（匹配仍在 Git 侧完成，PS 5.1 下也无中文解码问题；每条提交先一次 `--all-match` 判五段齐全，不合规才逐段定位缺失。）

## 版本推进（2026-12-18 新规）

四段版本 `A.B.C.D`（pubspec `A.B.C+D`，Runner.rc 经 CMake 宏自动继承）：

| 场景 | 命令 | 版本动作 | 门槛 |
|---|---|---|---|
| 本地提交 | `scripts\bump.ps1 -Local` | D+1，不打 tag | `verify.ps1 -Local`（analyze + test） |
| 云端发布 | `scripts\bump.ps1 -Release` | C+1、D 归零，提交后打 tag `vA.B.C.D` | `verify.ps1` 全量 + `package.ps1` + `make-msi.ps1` |

`bump.ps1` 同步 pubspec / `app_info.dart` / README 徽章与最新版文案 / Runner.rc 回落值，
不自动 commit/tag（按提交规范自审后手动提交）；`-DryRun` 只预览不写。
B（功能线）/ A（破坏性变更）手动调整。完整规则见 `docs/project.md` §12.2。

冒烟测试（`smoke.ps1`）只终止与测试 exe **同路径**的 mdiary 进程，
不影响已安装或正在运行的其他实例。

## 本机环境备注

- 沙箱对工作区树（`Desktop\log`）内 exe 强制 Low 完整性启动：安装/测试程序放
  `C:\MDiary` 等工作区外目录，数据目录同理。
- MCP 的 `MDIARY_SQLITE_DLL` 指发布包稳定副本（如 `C:\MDiary\sqlite3.dll`），
  指 build 目录会被构建进程锁定。
- 网络：curl 直连 github.com 不通但 git push 正常；api.nuget.org 经 azure.cn 可达。
- PowerShell 5.1 按 GBK 读无 BOM 的 UTF-8 脚本：中文注释可能引发解析怪象；
  MSI SQL 字符串用单引号（双引号内反引号是转义符）。