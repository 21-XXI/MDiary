# 2026-12-23 Android 站第七步：移动端 SAF 导入 .md

## 范围

- **Android 文件通道（`mdiary/files`）**
  - `apps/client_flutter/lib/core/mobile_files.dart`：新增 `SafDirectoryImporter` typedef；
    `MobileFilesChannel.importDirectory(targetDir, {title})` 调用同通道 `importDirectory`，
    `MissingPluginException` / `PlatformException` 静默返回 false；新增顶层
    `importDirectoryFromSaf` 供 `AppState` 注入。
  - `android/app/src/main/kotlin/com/mdiary/mdiary/MainActivity.kt`：复用 `safTreeLauncher`
    （`ActivityResultContracts.StartActivityForResult` + `ACTION_OPEN_DOCUMENT_TREE`）新增 mode
    `import`。用户选目录后后台线程 `copyTreeToDirectory` → `copyTreeChildren`：
    `DocumentsContract.buildChildDocumentsUriUsingTree` + `query` 读取
    `COLUMN_DOCUMENT_ID / COLUMN_DISPLAY_NAME / COLUMN_MIME_TYPE`，目录用
    `MIME_TYPE_DIR` 递归 `mkdirs`，文件 `openInputStream` 以 64 KB 缓冲拷进 `targetDir`；
    `sanitizeFileName` 替换 `\ / : * ? " < > |` 并把空名 / `.` / `..` 兜底为 `_`。
    用户取消回 `null`，成功/失败回 `true/false`；`targetDir` 为空或是已有文件时报
    `INVALID_TARGET`，选目录弹窗已打开时报 `BUSY`。
- **状态层导入分流**
  - `lib/state/app_state.dart`：构造新增可注入 `safDirectoryImporter`（默认
    `importDirectoryFromSaf`）；暂存目录辅助方法收拢为 `_createStagingDir(bucket, label)`，
    导出仍用 `.export_staging`，新增 `_createImportStagingDir` 使用
    `<dataRoot>/.import_staging/library_<微秒>`（`dataRootPath` 为空时用 `Directory.systemTemp`）。
  - `importLibrary()` 移动端：创建导入暂存目录 → 调 `safDirectoryImporter`（title
    「选择包含 .md 的目录」，用户取消或失败返回 null）→ `markdownIo.importDirectory(staging, deviceId)`
    → `refresh()` → `finally` 递归清理暂存；桌面端 `pickDirectory + importDirectory` 不变。
- **界面**
  - `lib/features/settings_page.dart`：移动端恢复「从目录导入 .md」入口（原第六步隐藏），
    mobile 副标题改为「选择系统文件目录，递归导入其中全部 .md；重复内容跳过」，桌面副标题不变；
    成功提示沿用「导入 N 篇，跳过重复 M 篇，K 个文件失败」。
- **测试**
  - 平台中立 `test/mobile_files_test.dart`：新增 `importDirectory` 参数传递与原生异常/未实现静默
    1 测（共 4 测）。
  - Windows 专属 `test/mobile_export_test.dart`：状态层新增 `importLibrary` 移动端用例
    （SAF 暂存目录写入 2 篇 .md → 导入 2 篇 → 再次导入全部跳过 2 篇 → 取消返回 null 且每次
    暂存目录独立并已清理）；设置页界面用例改为验证移动端恢复「从目录导入 .md」并走 SAF 暂存
    （提示「导入 1 篇，跳过重复 0 篇」）+ 整库导出仍走 SAF（共 9 测）。
  - `test/android_scaffold_test.dart`：扩张 `importDirectory` / `copyTreeToDirectory` /
    `buildChildDocumentsUriUsingTree` / `sanitizeFileName` 静态守卫（仍 5 测）。
- 文档：`docs/development.md` Android 小节新增 SAF 导入说明与测试计数；`docs/project.md`
  §11.3/§11.6/§12.3 更新第七步落地与待办；`README.md` Android 段补目录导入说明；
  版本号 `1.0.0+23 → 1.0.0+24`。

## 原因

第六步为避免 Android 上 `file_picker` 的 `content://` 树 URI 调 `toFilePath()` 抛
`UnsupportedError`，把移动端导出切到原生 SAF，并临时隐藏「从目录导入 .md」。
本步补齐移动端导入对等能力：用同一 `ACTION_OPEN_DOCUMENT_TREE` 选择目录，原生把目录树拷入
应用沙盒暂存目录，Dart 侧复用现有的 `markdownIo.importDirectory` 解析 front matter、标签、
相对附件引用与日期文件夹推断，无需改动导入解析逻辑。

## 风险

- 真机未测：不同 DocumentsProvider（本地存储 / 第三方网盘）的树遍历、嵌套目录、授权持久化、
  `openInputStream` 失败/超时、超大目录拷贝耗时与进度提示均待真机验收（§11.7）。
- 原生导入会拷贝所选目录树中的**全部文件**到应用沙盒暂存目录（含非 .md 文件与未引用附件），
  以保持与桌面目录导入一致的相对路径/日期文件夹附件语义；目前没有总大小上限，选到超大目录
  可能占用沙盒空间并拖慢导入；`importDirectory` 只对 >10 MB 的 .md 跳过，附件仍会先拷进暂存。
- `sanitizeFileName` 后同目录下同名文件可能互相覆盖；高版本 Android 的文件选择器可能不允许
  直接选择存储根目录，需选具体子目录。
- 任一文件读取失败会让原生整体返回 false（与用户取消同样回到 null，界面不提示失败），
  暂存目录由 `finally` 清理；进程被杀可能残留 `.import_staging`，当前不影响数据浏览。
- Windows 单测只覆盖 Dart 侧注入与真实文件解析，Kotlin 拷贝逻辑仅由 Arch release 构建与静态
  守卫验证，未在设备上执行。

## 验证数据（2026-12-23）

- Windows：`flutter analyze` 0 issue；`pwsh -NoProfile -File scripts/verify.ps1 -Local`（bump 后）全量
  **726 测试通过**（基线 724 + 新增 2：mobile_files +1、mobile_export +1）。
- Arch（2026-12-23 回填，提交 `17f4e74` 同步后）：
  - 平台中立测试 **29 通过**（mobile_files 4 + touch_features 7 + mobile_platform 6 +
    platform_branches 4 + android_scaffold 5 + macos_menu_xib 3，日志 `/tmp/arch_test7.log`）；
    `flutter analyze` 72 条既有 SDK deprecation info（0 error / 0 warning，`/tmp/arch_analyze7.log`）。
  - `bash scripts/package_android.sh`（默认 release APK + AAB，无 `android/key.properties`
    回退 debug 签名）成功（`/tmp/package_android7.log`），Kotlin 新通道逻辑随 release 构建编译通过：
    - `dist/MDiary-1.0.0-android.apk` **69,254,218 字节**（66.0 MB），sha256
      `cde1ac8e8dfbbda8754e133844801fe3d1d95cade7bd3f201744df673a4c3c37`；
    - `dist/MDiary-1.0.0-android.aab` **65,563,778 字节**（62.5 MB），sha256
      `97d220c50b2dc40c48d2acbe88a9858349d059ed657b7e0d8977c10aa19bb929`；
    - `apksigner verify --verbose --print-certs`：Verifies，Signer #1
      `C=US, O=Android, CN=Android Debug`（SHA-256 `8eff7b4e...6ba16d`，回退签名符合预期）；
    - `aapt2 dump badging`：`com.mdiary.mdiary`、versionCode **24** / versionName **1.0.0**、
      compileSdk/targetSdk 36、`INTERNET`/`USE_BIOMETRIC`/`USE_FINGERPRINT` 权限、label `MDiary`。
  - 产物 `dist/` 留在 Arch（不在 Windows 仓库）；`pubspec.lock` 已还原，Arch `git status -s` 干净。
  - 未实跑：原生 `importDirectory` 在真机 SAF 上的目录遍历/拷贝与导入结果（仅编译与静态守卫覆盖）。

## 回滚

还原 `lib/core/mobile_files.dart`、`lib/state/app_state.dart`、`lib/features/settings_page.dart`、
Android `MainActivity.kt`、测试与文档改动，版本号回退 `1.0.0+23`；无数据库 schema 变更。