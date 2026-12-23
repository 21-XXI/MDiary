# 2026-12-23 Android 站第五步：触屏首发四项（分享 / 拍照 / 手势与底部工具栏 / 应用锁）

## 范围

- **分享接收（§11.4.1）**
  - 新增 `apps/client_flutter/lib/core/share_receiver.dart`：`SharedContent`（`text` + 本地文件 `paths`，
    `fromMap` 过滤非字符串/空串）；`MobileShareChannel` 走 `MethodChannel('mdiary/share')`：冷启动
    `takeInitial()` 调 `getInitialShare`（`MissingPluginException` / `PlatformException` 静默返回 null），
    热启动 `listen()` 处理原生 `onShare` 推送，`stopListening` 取消。
  - `lib/app.dart`：`MDiaryApp` 改 `StatefulWidget`；`initState` 移动端监听通道并拉取冷启动 pending，
    `dispose` 停止监听；`_applyShared` 调 `state.importSharedContent`，toast 报追加项数或失败原因；
    `home` 包 `AppLockGate(child: HomePage())`。
  - `lib/state/app_state.dart`：`importSharedContent` 把文本按段追加进今天的日记（`ensureDailyEntry`），
    逐个存在文件走 `attachPath` 追加 `markdownLink`，`draftChanged(immediate: true)` + `flushNow()`；
    空内容/文件全不存在返回 0，单文件失败不影响其余。
  - Android 原生：`MainActivity.kt` 改继承 `FlutterFragmentActivity`，注册 `mdiary/share` 通道：
    `getInitialShare` 后台线程解析启动 Intent（`ACTION_SEND` / `ACTION_SEND_MULTIPLE`），`onNewIntent`
    热启动推送 `onShare`；`EXTRA_TEXT` 回传，`EXTRA_STREAM` / `clipData` 的 `content://` 流拷入
    `cacheDir/incoming_share`（≤100MB，文件名取 `OpenableColumns.DISPLAY_NAME` 并清洗），`file://` 直接回传路径；
    `AndroidManifest.xml` 加 `USE_BIOMETRIC` 权限与两条 `SEND`/`SEND_MULTIPLE`（`*/*` + DEFAULT）intent-filter。
- **拍照直入今日（§11.4.2）**
  - `pubspec.yaml` 新增 `image_picker: ^1.2.4`；新增 `lib/core/camera_capture.dart`（`CapturedImage`、
    `captureImageFromCamera`：`ImagePicker().pickImage(source: camera, maxWidth: 2560, imageQuality: 88)`）。
  - `AppState.capturePhoto(entry)`：按 `照片-YYYYMMDD-HHMMSS.{jpg/jpeg/png/webp/heic}` 命名并 `attachBytes`；
    `AppState` 构造函数可注入 `cameraCapture/biometricCheck/biometricAvailable`（测试隔离）。
  - `entry_editor_page.dart`：`_takePhoto` 拍照入库并 `_insertMarkdown(markdownLink)`；移动端底部工具栏
    直接「拍照」按钮（`mobile-camera-button`）+ 附件菜单「拍照」（`mobile-attach-camera`）与「选择文件」。
- **列表手势与编辑器移动工具栏（§11.4.3）**
  - `lib/ui/widgets.dart`：`EntryListTile` 增 `selecting/checked/onLongPress`，多选时左侧显示勾选框。
  - `lib/features/home_page.dart`：移动端列表用 `Dismissible` 包条目——右滑 `togglePin` 置顶/取消置顶，
    左滑 `deleteEntry` 移入回收站，动作在 `confirmDismiss` 完成并返回 false 避免 dismissed 残留；
    长按进入多选（`_checkedEntryIds` + `entry-selection-bar`：退出、已选数、全选/取消全选、批量打标签
    （`TextFormField` 弹窗，空格/逗号/顿号分隔，合并已有标签）、批量导出（`pickDirectory` +
    `exportEntriesToDirectory`））；`PopScope` 多选状态下先退多选再退编辑页；选择时点击条目切换勾选。
  - `lib/state/app_state.dart`：`exportEntriesToDirectory`（`flushNow` 后逐篇 `entryRepo.findById` 过滤已删，
    `markdownIo.exportEntry`，返回成功篇数）。
  - `lib/features/entry_editor_page.dart`：`_buildToolbar(mobile: true)` 隐藏桌面大图标（表情、任务、符号、
    子笔记、附件、截图、历史、专注、导出、置顶、删除），保留编辑工具菜单（补历史/导出/置顶/删除项）；
    新增 `_buildMobileBottomBar`（`editor-mobile-toolbar`，48 高横向滚动）：撤销、重做、符号与公式、表情、
    拍照、附件菜单、任务进度、历史版本；位于主 `Column` / 子笔记 `Column` 底部，随 `adjustResize` 吸键盘上方，
    专注模式自动隐藏；`_insertMarkdown` 的 `draftChanged` 走既有 800ms 防抖保存。
- **生物识别 / 桌面密码应用锁（§11.4.4）**
  - 新增 `lib/core/app_lock.dart`：`generateLockSalt`（16 字节随机 base64Url）、`hashLockPassword`
    （sha256(`$salt:$password`) base64Url）、`verifyLockPassword` 定长比较。
  - 新增 `lib/core/biometric_lock.dart`：`authenticateBiometricPrompt` 调 `local_auth` 3.0.4
    `authenticate(biometricOnly: false, persistAcrossBackgrounding: true)`（可回退设备锁屏凭据），
    `deviceBiometricAvailable` 调 `isDeviceSupported()`，异常统一返回 false。
  - `pubspec.yaml` 新增 `local_auth: ^3.0.4`；Android `styles.xml` / `values-night/styles.xml` 的
    `LaunchTheme` 父主题改 `Theme.AppCompat.DayNight.NoActionBar`，`build.gradle.kts` 显式加
    `androidx.appcompat:appcompat:1.7.1`（local_auth README 要求）。
  - `AppState`：`app_meta` 键 `app_lock_enabled / app_lock_salt / app_lock_hash`；
    `appLockEnabled / appLockPasswordSet / appLockBiometricAvailable / authenticateAppLockBiometric /
    enableBiometricAppLock / enablePasswordAppLock / verifyAppLockPassword / disableAppLock`（均 notify；
    关闭/清空盐哈希）。**仅门锁，不加密数据库文件**（SQLCipher 留 v1.1）。
  - 新增 `lib/features/app_lock_gate.dart`：`AppLockGate`（`app-lock-screen`）监听 `AppLifecycleState`：
    `paused/hidden` 重锁并清密码错误，`resumed` 移动端自动重试生物识别；首次挂载若已启用也会自动尝试；
    移动端按钮 `app-lock-biometric`（验证中禁用），桌面端密码框 `app-lock-password` + `app-lock-unlock`；
    错误 `app-lock-error`；设置页关闭锁时立即放行。
  - `lib/features/settings_page.dart`：新增「安全」`SectionLabel` + `_AppLockCard`（`app-lock-switch`）：
    移动端启用先查可用再验证、关闭需再验证；桌面端启用弹「设置应用锁密码」双输入（`app-lock-password-input` /
    `app-lock-password-confirm` / `app-lock-password-save`，至少 4 位且两次一致），已启用时提供修改密码
    （`app-lock-change-password`），关闭需输入当前密码校验；副标题注明门锁不加密库文件。
- **测试**
  - 新增 `test/touch_features_test.dart`（平台中立 7 测）：锁哈希 2、`SharedContent.fromMap` 2、
    `MobileShareChannel` 冷启动/异常静默/热启动与停止监听 3。
  - 新增 `test/touch_ui_test.dart`（11 测）：状态层 `capturePhoto` / `importSharedContent` /
    `exportEntriesToDirectory` / 应用锁启用关闭 4；桌面密码门锁、移动端生物识别门锁、桌面设置页开锁对话框 3；
    移动端底部栏+拍照、右滑置顶/左滑删除、长按多选批量标签/导出+返回键退多选、冷+热启动分享 4。
  - `test/android_scaffold_test.dart`：更新为 `FlutterFragmentActivity` / `mdiary/share` / `onNewIntent` /
    `ACTION_SEND_MULTIPLE` / `USE_BIOMETRIC` / 分享 intent-filter / AppCompat 主题与依赖断言。
  - `test/zen_mode_test.dart`：4 个桌面用例补 `TargetPlatform.windows` 包装（`flutter_test` 默认 platform 为
    android，现在会走移动布局并隐藏桌面工具栏，导致 `zen-toggle` 找不到）；macOS 用例保持自带 override。
- 文档：`docs/development.md` Android 小节补触屏首发四项与未验证项；`docs/project.md` §11.4 落地说明、
  §11.6 Android 行更新；`README.md` Android 段补四项说明；版本号 `1.0.0+21 → 1.0.0+22`。

## 原因

`docs/project.md` §11.4 规定 Android v3.0 触屏首发四项：分享接收（移动端随手收集主入口，桌面拖拽对等物）、
拍照直入今日、列表手势 + 编辑器工具栏吸键盘上方、生物识别应用锁（先门锁，库加密留 v1.1，桌面密码锁同步）。
响应式三档已让界面在手机尺寸可用，本步补齐触屏主路径的采集、整理与隐私入口。

## 风险

- 真机未测：系统分享面板目标/冷热启动 URI 授权与缓存拷贝、相机权限与真实拍照、指纹/面容与设备凭据回退、
  软键盘弹起时底部工具栏的 `adjustResize` 表现、左右滑手势与系统返回手势的冲突，均需真机手工验收（§11.7）。
- 应用锁只是门锁：库文件/附件仍是明文，root 或文件管理器可直接读取；SQLCipher 库加密按计划留 v1.1。
  密码为单轮加盐 SHA-256（仅防顺手翻看，不抗离线强破解）。
- 分享文件拷贝上限 100MB，超限或读取失败会跳过该文件；多文件分享中单个失败不影响其他项。
- 移动端编辑器隐藏了桌面大图标，专注模式切换/导出/置顶/删除走顶部「编辑工具」菜单，子笔记底部栏只保留
  撤销/重做/符号/表情/历史；桌面端（>840dp 与 Windows/macOS/Linux）界面保持原样。
- `local_auth` 要求 Android Activity 为 `FlutterFragmentActivity` 且启动主题为 AppCompat；首次构建会拉
  `androidx.appcompat` 传递依赖（网络慢时多等一会）。
- 全量测试 712 通过（基线 694 + 新增 18），analyze 0 issue；`zen_mode_test` 桌面用例补平台 override 属于
  测试适配（原有断言不变）。

## 验证数据（2026-12-23）

- Windows：`flutter analyze` 0 issue；定向 `flutter test test/touch_features_test.dart test/touch_ui_test.dart`
  18 通过；bump 后 `pwsh -NoProfile -File scripts/verify.ps1 -Local` → analyze 0 issue，**全量测试 712 通过**。
- Arch 同步后（2026-12-23 回填）：平台中立测试 24 通过（touch_features 7 + mobile_platform 6 +
  platform_branches 4 + android_scaffold 4 + macos_menu_xib 3）；`flutter analyze` 71 条既有 SDK
  deprecation info（0 error，含 touch_ui_test 同类 1 条）；`flutter build apk --debug
  --no-tree-shake-icons` 145.1s 成功，`app-debug.apk` 170,573,128 字节（sha256
  `17fb4ddfc183823fb7a9175f421c259c3c083e0e295aac549e78422b6a510c56`，versionCode 22 / versionName
  1.0.0）；aapt2 校验 MAIN 包名、`INTERNET` + `USE_BIOMETRIC` + `USE_FINGERPRINT` 权限、
  `ACTION_SEND` / `ACTION_SEND_MULTIPLE` 分享目标与 `MainActivity`；`pubspec.lock` 已还原，`git status` 干净。

## 回滚

还原 `pubspec.yaml`/`pubspec.lock` 与生成的 plugin registrant，删除 `lib/core/{app_lock,biometric_lock,camera_capture,share_receiver}.dart`、
`lib/features/app_lock_gate.dart`、`test/{touch_features,touch_ui}_test.dart`，还原 `app.dart` / `app_state.dart` /
`home_page.dart` / `entry_editor_page.dart` / `settings_page.dart` / `widgets.dart`、Android 的 `MainActivity.kt` /
`AndroidManifest.xml` / `styles.xml`（含 night）/ `build.gradle.kts`、测试与文档改动，版本号回退 `1.0.0+21`。
无数据库破坏性 schema 变更（仅新增 `app_meta` 键）；回滚后已写入的 `app_lock_*` 键无害可忽略。