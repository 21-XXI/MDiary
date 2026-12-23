# 2026-12-23 Android 站第一步：Android 脚手架 + 权限/包名/wrapper 配置 + 静态守卫（§11 多端移植）

## 范围

- 执行 `flutter create --platforms=android --org com.mdiary --project-name mdiary .` 生成 `android/`（24 文件）：
  Gradle Kotlin DSL（`build.gradle.kts`、`settings.gradle.kts`、`gradle.properties`、Gradle 9.3.1 wrapper）、
  `app/src/main|debug|profile` manifest、`MainActivity.kt`、启动主题/图标资源、
  `android/.gitignore`。`analysis_options.yaml` 自动加了 `- android/**` exclude。
- 定制：
  - `android/app/src/main/AndroidManifest.xml`：`android:label="MDiary"`（模板为 `mdiary`）；manifest 级加
    `INTERNET` 权限（注释说明：内置 llama 走 127.0.0.1 随机端口同样需要、模型下载/云端模型/检查更新联网；
    debug manifest 虽有，但 release 只认主 manifest）。
  - `android/app/build.gradle.kts`：确认 `namespace` / `applicationId` = `com.mdiary.mdiary`（与 macOS Bundle ID
    一致）；补注释说明 minSdk 24 / targetSdk 36 / compileSdk 36 来自 Flutter 3.47、手机平板同一 APK；
    release `signingConfig` 仍为 debug（注释标明正式 keystore + key.properties 待做）；Kotlin/JVM 17。
  - `android/.gitignore`：去掉模板对 `gradlew` / `gradlew.bat` / `gradle-wrapper.jar` 的三行忽略（wrapper 入库，
    没装全局 gradle 也能构建）；保留 `/local.properties`、`GeneratedPluginRegistrant.java`、`.cxx/`、
    `key.properties`、`*.keystore`、`*.jks` 忽略。
  - `.metadata`：`flutter create` 把既有 `web` / `linux` / `macos` 条目覆盖成只剩 `root` + `android`；已手动还原
    并补上 `android` 条目（root/web/linux/macos/android 五项齐全）。
  - 删除 `flutter create` 生成的模板计数器测试 `test/widget_test.dart`；还原被 `pub get` 改写的 `pubspec.lock`。
- 新增 `test/android_scaffold_test.dart`（平台中立 4 测，Windows/Arch 都跑）：
  1. manifest：`MDiary`、`INTERNET` 权限、`.MainActivity`、`singleTop`、embedding v2、LAUNCHER intent；
  2. Gradle：namespace/applicationId `com.mdiary.mdiary`、min/target/versionCode/versionName 继承 flutter、
     JavaVersion 17 / JVM_17、`include(":app")`、`google()`/`mavenCentral()`、`MainActivity.kt` 包名；
  3. wrapper 入库：`.gitignore` 不忽略 `gradlew`/`gradlew.bat`/`gradle-wrapper.jar`，仍忽略 `local.properties`/
     `key.properties`，四个 wrapper 文件存在；
  4. `.metadata` 同时保留 root/web/linux/macos/android。
- 插件核对：`.flutter-plugins-dependencies` 的 `android:` 段含 `sqlite3_flutter_libs`、`flutter_secure_storage`、
  `file_picker`（android_file_picker）、`desktop_drop`、`pasteboard`、`path_provider_android`、`jni` 等，全部有
  Android 实现，脚手架阶段无需改 `pubspec.yaml`。
- 文档：`docs/development.md` 新增「Android」小节（脚手架构型、Gradle、插件、构建环境缺口、签名待办、守卫测试、
  未验证项）；`README.md` 构建段补 Android；`docs/project.md` §11.6 Android 行与 §12.3 记第一步。
- 版本号 `1.0.0+17 → 1.0.0+18`（显示 1.0.0.18）。

## 原因

§11 移植顺序 Linux（完成）→ macOS（代码侧收尾）→ Android。Android 是手机+平板一站，先落脚手架并锁住包名/
应用名/权限/wrapper 入库等易被重新 `flutter create` 冲掉的配置，再进入构建环境安装与响应式改造。

## 风险

- **没有 Android SDK / JDK**：Windows（`flutter doctor`：Unable to locate Android SDK）与 Arch WSL 均未安装，
  本次没有执行任何 Gradle/APK 构建；`build.gradle.kts` 注释、manifest、wrapper 文件只做了静态检查与 XML/文本
  守卫测试，首次 `flutter build apk` 的真实报错（AGP 9.1 + Gradle 9.3.1 + Kotlin 2.4 组合、依赖下载）待验证。
- `android/gradle.properties` 沿用模板 `-Xmx8G`；本机 16GB 内存下 Gradle + Kotlin 双 daemon 可能吃紧，
  若首次构建内存不足需下调（如 `-Xmx4G`）。
- release 仍用 debug 签名，不能直接上架/升级签名一致性要求；正式 keystore 待做（`key.properties` 已忽略）。
- `INTERNET` 权限加在 release 主 manifest：对纯本地使用无副作用；若以后要求离线隐私声明需在文档说明。
- `desktop_drop` / `pasteboard` 在 Android 的语义与桌面不同（§11.3 计划改用分享接收/相册选择），是否继续打包
  进 APK 等响应式与移动端改造时再定。
- `.metadata` 是手工补的 android 条目（revision 取 flutter create 写入值 `c197ca…`），仅影响 `flutter migrate`
  的基線判断，不妨碍构建。

## 验证数据（2026-12-23，Windows 本地）

- `flutter test test/android_scaffold_test.dart`：4 通过。
- `git check-ignore -v`：`local.properties`、`GeneratedPluginRegistrant.java` 被忽略；`gradlew` 不再被忽略。
- `pwsh -NoProfile -File scripts/verify.ps1 -Local`（bump 后）：analyze 0 issue，**682 测试全过**（基线 678 + 4 新增），`pubspec.lock` 无改动。
- Arch 同步后：平台中立 `android_scaffold` 4 测 + `platform_branches` 4 测 + `macos_menu_xib` 3 测等 11 测通过，`flutter analyze` 仅既有 SDK deprecation info，`git status` 干净。

## 回滚

删除 `apps/client_flutter/android/`、`test/android_scaffold_test.dart` 与本文档；还原 `.metadata`、
`analysis_options.yaml`、`README.md`、`docs/development.md`、`docs/project.md`，版本号回退到 `1.0.0+17`；
无数据库/数据格式变更。