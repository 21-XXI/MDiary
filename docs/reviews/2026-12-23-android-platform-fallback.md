# 2026-12-23 Android 站第三步：移动端平台回落层（沙箱数据目录 + 隐藏桌面能力 + llama 拒绝 + 密钥存储名称）

## 范围

- `apps/client_flutter/lib/core/platform_keys.dart`：
  - `hostPlatformKey` 五端映射：windows / macos / linux / android / ios（此前移动端被归为 `linux`）；
  - 新增 `isMobilePlatform` / `isDesktopPlatform`（走 `defaultTargetPlatform`，单测可切平台）。
- `apps/client_flutter/lib/core/app_paths.dart`：
  - `DataRootSource` 新增 `appSandbox`（移动端应用沙箱目录）；
  - `AppPaths.init` 移动端分支：`locationStore = DataLocationStore(null)`，数据根
    `<getApplicationSupportDirectory()>/MDiary`（Android 应用私有 files、iOS Library/Application Support），
    不读 `mdiary-location.txt`、不看 exe 目录；桌面端候选链不变；
  - `AppPaths.resolve` 新增 `sandboxBase` 参数：`android`/`ios` 下候选 = `MDIARY_HOME`（唯一）→ `sandboxBase/MDiary`
    （`appSandbox`）→ 临时目录；忽略 `storedLocation` / `resolvedExecutable`；
  - `locationDirectory` 移动端返回 null；`exeDirectory` 移动端返回 null；`_platformKey` 补 android/ios；
    `platformDataDir` 移动端只认 `sandboxBase`（没传时返回目录名 `MDiary` 作诊断提示）。
- `apps/client_flutter/pubspec.yaml`：新增直接依赖 `path_provider: ^2.1.7`（此前仅为传递依赖，lock 仅依赖类型变化）。
- `apps/client_flutter/lib/core/secret_store.dart`：`secretStorageLabel` 补 `android` → `Android Keystore`、
  `ios` → `iOS 钥匙串（Keychain）`。
- `apps/client_flutter/lib/rag/llama_engine.dart`：新增 `llamaEngineSupportedOnPlatform`（android/ios 为 false）；
  `_hostPlatformKey` 补 android/ios；`preflight` 移动端直接返回「移动端（…）不提供内置 llama 引擎…」；
  `llamaBackendChainLabel/PlatformNote` 补移动端文案。
- `apps/client_flutter/lib/main.dart`：移动端不包 `DropTarget`（拖拽由后续分享接收替代）；移动端不启动
  RAG 日常后台任务（增量索引/日报/灵魂档案）；启动失败页按移动端切换提示、错误日志路径改 `p.join`。
- `apps/client_flutter/lib/features/home_page.dart`：移动端隐藏头部 RAG 按钮、右侧 Agent 栏（含收起态
  `_AgentRail`）与数据目录提示条的「打开目录」；星图保留。
- `apps/client_flutter/lib/features/settings_page.dart`：移动端隐藏「模型」「隐私与云端」「切换 / 新建库」
  「导入新库」「合并库」「快捷键」各块，以及当前库/程序数据目录的「在资源管理器中打开」按钮；附件缓存菜单
  移动端只保留「清空缓存」；自更新项原本就只在 Windows 显示。
- `apps/client_flutter/lib/state/app_state.dart`：`dataRootSourceLabel` 增 `appSandbox` →「应用沙盒目录（Android/iOS）」。
- 测试：
  - 新增平台中立 `test/mobile_platform_test.dart`（6 测）：Android/iOS 落 `sandboxBase/MDiary` 且忽略
    storedLocation/exe、沙箱不可写退临时目录带原因、`MDIARY_HOME` 仍唯一优先、`locationDirectory` 为 null 且
    `DataLocationStore(null)` 读空写抛错、`platformDataDir` 移动端拼 sandboxBase、llama 移动端不支持（preflight/文案）。
  - `test/platform_branches_test.dart` 扩为五端（hostPlatformKey、secretStorageLabel、`isMobilePlatform/ isDesktopPlatform`、
    supportsInPlaceUpdate 移动端 false）。
  - `test/app_widget_test.dart` 新增 1 测（Windows 跑，切 `TargetPlatform.android`）：首页无 RAG/Agent 入口、星图保留；
    设置页无模型/隐私与云端/多库/快捷键/检查更新，当前库与程序数据目录仍在。
  - 适配 flutter_test 默认平台：`flutter_test` 默认把 `defaultTargetPlatform` 设为 Android，移动端分支生效后
    桌面界面用例会看不到 RAG/Agent 入口；`ai_assistant_test.dart`、`layout_test.dart`、`rag_ui_test.dart`、
    `app_widget_test.dart` 四个文件统一改为 `desktopTestWidgets` 包装（测试体内切 `TargetPlatform.windows`、
    finally 清空），既有 macOS/Android 用例仍自行覆盖平台。
- 文档：`docs/development.md` Android 小节新增移动端平台回落层条目；`docs/project.md` §11.2 两行、§11.6 Android 行、
  §12.3 队列更新；`README.md` Android 构建段补 Arch 已打通与沙箱说明；新增本审查单。
- 版本号 `1.0.0+19 → 1.0.0+20`（显示 1.0.0.20）。

## 原因

§11.2 平台抽象层在 Android 站进入 UI 重构前先把移动端运行时回落补齐：桌面端依赖 exe 旁的绿色版目录、
位置记忆文件、多库切换与「资源管理器打开」，在 Android/iOS 沙箱里都不成立；§11.3 要求移动端隐藏 RAG /
蒸馏 skill / agent / 自更新等。先落数据目录、入口隐藏与引擎拒绝，再做响应式三档与触屏交互。

## 风险

- 移动端沙箱实际读写依赖 `path_provider` 的 `getApplicationSupportDirectory()`（Android 走 MethodChannel），
  本次只在 Windows 单测注入 `sandboxBase` 验证解析逻辑；真机行为（目录可写、重启后数据仍在）需真机验证。
- Android Keystore 走 `flutter_secure_storage` 默认实现，未在真机做写入/重启读取往返；密钥仍只存本机。
- 隐藏的仅是入口与后台任务：RAG/agent/MCP 代码仍编译进 APK（体积与依赖保留），后续如需瘦身再做；
  headless 参数在移动端也无实际调用路径。
- 移动端设置页仍显示「整库导出」「从目录导入 .md」等文件选择项（`file_picker` 在 Android 可用但目录选择
  语义与 SAF 待验证），§11.3 计划的系统分享/SAF 导出留到移动端功能站做；字体候选也仍沿用桌面列表
  （缺失回落系统字体），响应式/字体站再细分。
- 桌面端行为不变：`isMobilePlatform()` 在 Windows/macOS/Linux 为 false，既有界面与路径链保持不变；单测全量回归。
- 新增直接依赖 `path_provider` 原本已在 lock/插件注册中（APK 本就打包 path_provider_android），预计不增加体积。

## 验证数据（2026-12-23）

- Windows：`flutter pub get`（仅 lock 依赖类型变化）→ `flutter analyze` 0 issue；定向
  `flutter test test/mobile_platform_test.dart test/platform_branches_test.dart` 10 通过；
  `app_widget_test --plain-name "Android："` 1 通过；bump 后 `pwsh -NoProfile -File scripts/verify.ps1 -Local`
  → analyze 0 issue，**全量测试 689 通过**（基线 682 + mobile_platform 6 + app_widget 新增 1）。
- Arch 同步后（2026-12-23 回填）：平台中立测试 17 通过（mobile_platform 6 + platform_branches 4 + android_scaffold 4 + macos_menu_xib 3）；`flutter analyze` 68 条既有 SDK deprecation info；重建 `app-debug.apk` 56.1s 成功，169,066,610 字节（sha256 `fc85abcca3383bc645c48f559382a95b9116f97d1e74fe92e254e9acb6cd3749`，versionCode 20 / versionName 1.0.0）。

## 回滚

撤销上述文件改动（`platform_keys.dart`、`app_paths.dart`、`secret_store.dart`、`llama_engine.dart`、`main.dart`、
`home_page.dart`、`settings_page.dart`、`app_state.dart`、`pubspec.yaml`/`pubspec.lock`），删除
`test/mobile_platform_test.dart`、还原 `platform_branches_test.dart` / `app_widget_test.dart` 新增断言与文档改动，
版本号回退 `1.0.0+19`；无数据库/数据格式变更，桌面端行为不受影响。