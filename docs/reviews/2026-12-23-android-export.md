# 2026-12-23 Android 站第六步：SAF / 系统分享导出 + release 签名配置与出包脚本

## 范围

- **Android 文件通道（`mdiary/files`）**
  - 新增 `apps/client_flutter/lib/core/mobile_files.dart`：`SafDirectoryExporter` / `SystemFileSharer` typedef；
    `MobileFilesChannel` 封装 `MethodChannel('mdiary/files')` 的 `exportDirectory` / `shareFile`，
    `MissingPluginException` / `PlatformException` 一律静默返回 `false`；`exportDirectoryToSaf` / `shareFileWithSystem`
    默认实现供 `AppState` 注入。
  - `android/app/src/main/kotlin/com/mdiary/mdiary/MainActivity.kt`：注册 `mdiary/files` 通道。
    - `exportDirectory`：`registerForActivityResult(ActivityResultContracts.StartActivityForResult())` 拉起
      `ACTION_OPEN_DOCUMENT_TREE`（带读写/持久授权 flag），后台线程用 `DocumentsContract.createDocument`
      递归写入所选目录树（目录用 `MIME_TYPE_DIR`，文件按扩展名给 MIME：md/zip/图片/txt/json/pdf），
      `takePersistableUriPermission` 失败忽略；返回 `true/false`，用户取消回 `null`。
    - `shareFile`：后台线程把导出 `.md` 拷入 `cacheDir/share_out/<安全文件名>`，`FileProvider.getUriForFile`
      生成 `content://`（authority `${applicationId}.fileprovider`），主线程调 `ACTION_SEND` chooser
      （`EXTRA_STREAM` + `EXTRA_SUBJECT` + `FLAG_GRANT_READ_URI_PERMISSION`），无可用目标回 `false`。
  - `AndroidManifest.xml`：添加 `androidx.core.content.FileProvider`（`exported=false`、`grantUriPermissions=true`、
    `@xml/file_paths`）；新增 `android/app/src/main/res/xml/file_paths.xml`，仅暴露 `cacheDir/share_out/`。
  - `android/app/build.gradle.kts`：显式声明 `androidx.core:core:1.13.0`（FileProvider）。
- **状态层与导出分流**
  - `lib/state/app_state.dart`：构造新增可注入 `safDirectoryExporter` / `systemFileSharer`；
    `_createExportStagingDir` 在 `<dataRoot>/.export_staging/<label>_<微秒>` 建暂存目录（`dataRootPath` 为空时用
    `Directory.systemTemp`），`_cleanupStagingDir` 递归清理（异常吞掉）；`_requireFreshEntry` 统一过滤已删条目。
  - 新增 `exportCurrentToSaf(entry)`（暂存导出 `.md` + `assets/` → SAF 目录选择 → 清理，返回是否完成）、
    `shareCurrentEntry(entry)`（暂存导出后调 `systemFileSharer(mdPath, mimeType: 'text/markdown', subject: 标题或
    'MDiary 导出')`）、`exportEntriesToSaf(entries)`（批量暂存后一次 SAF 选择，取消/空返回 0）。
  - `exportLibrary()`：移动端不走 `file_picker`（Android SAF 树 URI 的 `toFilePath` 会抛 `UnsupportedError`），
    改为暂存生成 zip → `safDirectoryExporter` 拷贝到所选目录，取消返回 null，完成后清理暂存；桌面端原
    `pickDirectory + exportZip` 不变。
  - `importLibrary()`：移动端直接返回 null（待后续 SAF 导入通道）；桌面端不变。
- **界面**
  - `lib/features/entry_editor_page.dart`：`_export` 移动端改调 `exportCurrentToSaf`，提示「已导出到所选目录」/
    「已取消导出」；新增 `_shareEntry`（调 `shareCurrentEntry`，提示「已调起系统分享」/「分享未完成」）；
    移动端编辑工具菜单「导出为 .md」占位改为 `mobile-menu-export`，新增「分享 .md」`mobile-menu-share`；
    底部工具栏新增 `mobile-share-button`（`Icons.share_outlined`，子笔记模式隐藏）。
  - `lib/features/home_page.dart`：`_batchExport` 移动端改调 `exportEntriesToSaf`，成功清空多选并提示
    「已导出 N 篇到所选目录」；取消保留多选；桌面端仍走目录选择 + `exportEntriesToDirectory`。
  - `lib/features/settings_page.dart`：整库导出提示移动端显示「到 所选目录」；移动端隐藏「从目录导入 .md」；
    顺手修 360dp 窄屏下字体两个 `DropdownButtonFormField` 横向溢出（加 `isExpanded: true`）。
- **release 签名与出包脚本**
  - `android/app/build.gradle.kts`：读取 `rootProject.file("key.properties")` 的
    `storeFile/storePassword/keyAlias/keyPassword`；四项齐全配置 `signingConfigs.create("release")` 并用于
    `buildTypes.release`，缺文件或字段不全时回退 `signingConfigs.getByName("debug")`，字段不全打 Gradle 警告。
  - 新增 `scripts/package_android.sh`（Linux / WSL Arch / macOS）：参数 `--skip-build`、`--skip-pub-get`、
    `--no-aab`（默认同时出 APK + AAB）、`--require-signing`（缺有效 `key.properties` 退出 3）；从 pubspec 取版本，
    `flutter build apk --release --no-tree-shake-icons` + `flutter build appbundle --release --no-tree-shake-icons`；
    用 `ANDROID_HOME`/`ANDROID_SDK_ROOT` 下最高 build-tools 的 `apksigner verify --print-certs` 与
    `aapt2 dump badging` 校验（缺失则提示跳过）；产物拷为 `dist/MDiary-<版本>-android.apk` / `.aab`，
    校验和追加到 `dist/SHA256SUMS.txt`。
- **测试**
  - 新增平台中立 `test/mobile_files_test.dart`（3 测）：`exportDirectory` 参数与返回值、原生异常/未实现静默
    false、`shareFile` 参数与异常静默。
  - 新增 Windows 专属 `test/mobile_export_test.dart`（8 测）：状态层 5（`exportCurrentToSaf`、`shareCurrentEntry`、
    `exportEntriesToSaf`、`exportLibrary` 移动端、桌面端导出回落）、移动界面 3（编辑器分享+菜单导出、批量导出
    清空多选、设置页隐藏目录导入+整库导出 SAF）。
  - `test/android_scaffold_test.dart`：扩 FileProvider / `file_paths.xml` / `mdiary/files` / SAF 与 FileProvider
    调用 / core 依赖 / 签名配置回退 / `package_android.sh` 静态守卫（新增 1 测，共 5 测）。
  - `test/touch_ui_test.dart`：批量导出用例改为 mock `MobileFilesChannel.channel` 捕获 SAF 暂存目录并断言
    提示「已导出 2 篇到所选目录」（原写入 `nextDirectory` 的桌面路径断言随移动端分流更新）。
- 文档：`docs/development.md` Android 小节新增 SAF 导出/签名/出包脚本说明；`docs/project.md` §11.3/§11.6/§12.2
  更新第六步落地与待办；`README.md` Android 段与出包命令更新；版本号 `1.0.0+22 → 1.0.0+23`。

## 原因

`docs/project.md` §11.3 要求移动端保留导出（系统分享/SAF）。Android 上 `file_picker` 返回的目录是 SAF
`content://` 树 URI，`uri.toFilePath()` 会直接抛 `UnsupportedError`，单篇/批量/整库导出实际不可用；同时单篇
导出需要系统分享入口，发布前也需要可复现的 release 出包脚本与正式签名接入点。本步补齐移动端导出主链路，
并把正式 keystore 留为用户拍板项（脚本/构建已可识别 `android/key.properties`，不入库）。

## 风险

- 真机未测：SAF 目录选择、`DocumentsContract.createDocument` 在不同 DocumentsProvider（本地存储/第三方网盘）
  对重名文件的行为、大附件写入耗时、系统分享 chooser 目标接收 `.md` 与读取授权、release 签名安装与升级覆盖，
  均需真机手工验收（§11.7）。
- 单篇系统分享只发送 `.md` 文件，不附带 `assets/` 图片；要保留附件请用「导出为 .md」（SAF 目录，含 assets/）
  或整库导出 zip。
- 移动端导出 staging 位于 `<数据根>/.export_staging/`，正常路径 `finally` 清理；进程被杀可能残留空目录/文件，
  后续可加启动清理（当前不影响数据浏览）。
- 移动端暂不提供「从目录导入 .md」（UI 已隐藏，`importLibrary()` 移动端返回 null）；待后续 SAF 导入通道。
- 未配置 `android/key.properties` 时 release 包仍用 debug 签名（脚本会明确警告）；正式上架前必须补正式 keystore
  并用 `--require-signing` 重新出包；`key.properties`/`*.jks` 已 gitignore。
- Windows 上补了 `DropdownButtonFormField.isExpanded` 修复 360dp 设置页字体下拉溢出，可能轻微改变桌面窄窗口下
  下拉框布局（文本随宽度收缩，不影响功能）。

## 验证数据（2026-12-23）

- Windows：`flutter analyze` 0 issue；`pwsh -NoProfile -File scripts/verify.ps1 -Local`（bump 后）全量
  **724 测试通过**（基线 712 + 新增 12：mobile_files 3 + mobile_export 8 + scaffold +1）。
- Arch（2026-12-23 回填，提交 `0e8e159` 同步后）：
  - 平台中立测试 **28 通过**（mobile_files 3 + touch_features 7 + mobile_platform 6 +
    platform_branches 4 + android_scaffold 5 + macos_menu_xib 3）；`flutter analyze` 72 条既有 SDK
    deprecation info（0 error / 0 warning，新增 1 条来自 `mobile_export_test.dart` 的 material import）；
    `bash -n scripts/package_android.sh` 通过，`--help` 正常输出头部用法。
  - `bash scripts/package_android.sh --require-signing`（未配 `android/key.properties`）退出码 **3**，
    提示缺少有效 `android/key.properties` 四项，未启动构建。
  - `bash scripts/package_android.sh`（默认 APK + AAB，无 key.properties 回退 debug 签名）成功：
    - `dist/MDiary-1.0.0-android.apk` **69,155,914 字节**（66.0 MB），sha256
      `cbe33359bd17870a35983be09fd536e230ff476e430d96e25f619fa7b458fe12`；
    - `dist/MDiary-1.0.0-android.aab` **65,480,775 字节**（62.4 MB），sha256
      `fc173b8e39722f7139981f8e5e01661fd28587eb1b5bbc82935063d226cdbdeb`；
    - `apksigner verify --verbose --print-certs`：Verifies true，v2 签名 true，Signer #1
      `C=US, O=Android, CN=Android Debug`（RSA 2048，SHA-256 `8eff7b4e...6ba16d`，符合未配置
      key.properties 的回退预期）；
    - `aapt2 dump badging`：`com.mdiary.mdiary`、versionCode **23** / versionName **1.0.0**、
      compileSdk/targetSdk 36、`INTERNET`/`USE_BIOMETRIC`/`USE_FINGERPRINT` 权限、label `MDiary`；
    - `aapt2 dump xmltree AndroidManifest.xml`：确认 `androidx.core.content.FileProvider`（authority
      `com.mdiary.mdiary.fileprovider`、exported=false、grantUriPermissions=true、`FILE_PROVIDER_PATHS`
      指向 `@0x7f110000`）与 `MainActivity`。
  - 产物 `dist/` 留在 Arch（不在 Windows 仓库）；`pubspec.lock` 已还原，Arch `git status -s` 干净。
  - 未实跑：正式 keystore 签名分支（需用户拍板生成/保管 keystore；仅验证了 key.properties 缺失回退与
    Gradle 配置编译通过）、真机 SAF 目录写入/系统分享。

## 回滚

还原 `lib/core/mobile_files.dart`（删除）、`lib/state/app_state.dart` / `entry_editor_page.dart` /
`home_page.dart` / `settings_page.dart`、Android `MainActivity.kt` / `AndroidManifest.xml` /
`res/xml/file_paths.xml`（删除）/ `build.gradle.kts`、`scripts/package_android.sh`（删除）、测试与文档改动，
版本号回退 `1.0.0+22`；无数据库 schema 变更。