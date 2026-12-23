# 2026-12-23 Android 站构建环境跑通：AGP 9.1.1 + Gradle 内存下调 + 首次 debug APK 构建通过

## 范围

- `apps/client_flutter/android/settings.gradle.kts`：`com.android.application` 插件版本 `9.1.0 → 9.1.1`
  （Flutter 3.50.3 要求 AGP ≥ 9.1.1，模板/Windows 3.47.9 生成的 9.1.0 在 Arch 上直接失败）。
- `apps/client_flutter/android/gradle.properties`：`org.gradle.jvmargs` 由模板
  `-Xmx8G -XX:MaxMetaspaceSize=4G -XX:ReservedCodeCacheSize=512m` 下调为
  `-Xmx4G -XX:MaxMetaspaceSize=1G -XX:ReservedCodeCacheSize=256m`（保留 `HeapDumpOnOutOfMemoryError`），
  并加两行中文注释说明原因（Arch WSL 约 8GB 内存，Gradle + Kotlin 双 daemon 同时起会吃紧/OOM）。
- `apps/client_flutter/test/android_scaffold_test.dart`：在既有「Gradle」守卫测试里补两条断言——AGP 必须写 9.1.1、
  `gradle.properties` 的 jvmargs 必须为 4G/1G/256m（不改测试数，仍 4 测）。
- 文档：`docs/development.md` Android 小节更新（Gradle/AGP 版本与原因、构建环境 Arch 实装明细与构建命令、
  首次构建实测数据、Gradle 9.3.1 弃用预警、静态守卫补充、未验证项）；`docs/project.md` §11.6 Android 行与
  §12.3 队列追加本次构建结果；`docs/reviews/2026-12-23-android-scaffold.md` 回填 Arch 同步记录。
- 版本号 `1.0.0+18 → 1.0.0+19`（显示 1.0.0.19）。
- 未入库的构建环境（仅在 Arch 虚拟机内）：`~/android-sdk`（cmdline-tools 13114758 + platform-tools +
  platforms 34/35/36 + build-tools 36.0.0/36.1.0 + CMake 3.22.1，约 3.1GB）、`~/.gradle` 缓存（约 5.1GB）、
  `android/local.properties`（已 gitignore）、构建产物 `build/app/outputs/flutter-apk/app-debug.apk`。

## 原因

§11 顺序推进到 Android：脚手架（`f38fa11`）之后需要真实构建验证 Gradle/AGP/插件组合。Arch WSL 装好
JDK 17 与 Android SDK 后第一次 `flutter build apk --debug --no-tree-shake-icons` 在插件校验阶段失败
（`Android Gradle Plugin version 9.1.0 is lower than Flutter's minimum supported version 9.1.1`），
升级 AGP 后第二次构建成功。同时把内存参数从模板 8G/4G 降到 4G/1G，避免在 8GB 的 Arch WSL 上被 OOM 杀，
Windows 16GB 下同样够用。

## 风险

- 改 AGP 9.1.0→9.1.1 对 Windows 侧 Flutter 3.47.9 也应兼容（更高小版本），但 Windows 未装 SDK 未实跑；
  若后续 Windows 装 SDK 首次构建有差异需再核。
- jvmargs 降为 4G/1G 对当前模块足够（首次构建成功、内存峰值约 5.3GB/7.7GB 含其它 daemon）；
  若以后引入大型原生模块（如 NDK/llama.cpp 安卓编译）可能需再调大。
- Flutter 3.50.3 对 Gradle 9.3.1 发「support … will soon be dropped，至少升到 9.5.0」的警告，本次**未升**
  （非阻断），后续升级 Flutter/Gradle 时需一起处理并复验。
- 首次构建时 AGP/插件自动下载了 `platforms;android-34`、`platforms;android-35` 与 `CMake 3.22.1`；
  这是插件子工程（如 flutter_secure_storage / sqlite3）的默认 compileSdk/CMake 需求，属正常消费，不改变主工程 36。
- debug APK 用 Android Debug 证书签名、169MB（含三 ABI 与调试符号），只适合本地验证，不可分发；
  release 签名 keystore 与 release/AAB 构建仍未做。
- 真机/模拟器安装启动仍未验证（Arch WSL 无图形真机/模拟器）；`flutter pub get` 在 Arch 改写 `pubspec.lock`
  的问题属环境差异，已在同步流程里 `git checkout --` 还原。

## 验证数据（2026-12-23）

- Arch WSL（Flutter 3.50.3，`JAVA_HOME=/usr/lib/jvm/java-17-openjdk`，`ANDROID_HOME=/home/dev/android-sdk`）：
  - `flutter doctor`：`[✓] Android toolchain - develop for Android devices (Android SDK version 36.1.0)`。
  - 第一次 `flutter build apk --debug --no-tree-shake-icons`：13m25s，失败于
    `Failed to apply plugin 'dev.flutter.flutter-gradle-plugin'` → AGP 9.1.0 < 9.1.1。
  - 升 AGP 9.1.1 后第二次：`flutter build apk --debug --no-tree-shake-icons` 671.7s 成功，
    `✓ Built build/app/outputs/flutter-apk/app-debug.apk`，exit=0。
  - APK：169,065,602 字节，sha256 `0f8de875710c380ad63294ddfbf913632685f97f280847a84b2c118d5ffed4bc`。
  - `aapt2 dump badging`：`package: name='com.mdiary.mdiary' versionCode='18' versionName='1.0.0'`
    `compileSdkVersion='36'`、`targetSdkVersion:'36'`、`uses-permission: INTERNET`、
    `application-label:'MDiary'`、`launchable-activity: com.mdiary.mdiary.MainActivity`、
    `native-code: 'arm64-v8a' 'armeabi-v7a' 'x86_64'`（各含 `libflutter.so` + `libsqlite3.so`）。
  - `apksigner verify --print-certs`：`Signer #1 certificate DN: C=US, O=Android, CN=Android Debug`，校验通过。
  - Arch `git status` 干净（`pubspec.lock` 已还原）；`android/local.properties` 生成 `flutter.sdk=/home/dev/flutter`、
    `sdk.dir=/home/dev/android-sdk`、`flutter.versionName=1.0.0`、`flutter.versionCode=18`。
- Windows 本地（bump 后）：`pwsh -NoProfile -File scripts/verify.ps1 -Local` → analyze 0 issue，**682 测试全过**，
  `pubspec.lock` 无改动。
- 同步 Arch 后（2026-12-23 回填）：平台中立测试 11 通过；`flutter analyze` 68 条既有 SDK deprecation info（0 error）；`flutter build apk --debug --no-tree-shake-icons` 671.7s 成功，`app-debug.apk` 169,065,602 字节（versionCode 18）。

## 回滚

还原 `android/settings.gradle.kts` 的 AGP 版本到 9.1.0、`android/gradle.properties` 的 jvmargs 到模板值，
撤回 `test/android_scaffold_test.dart` 新增断言与文档改动，版本号回退 `1.0.0+18`；Arch 侧环境（SDK/Gradle 缓存）
无需回滚。无数据/数据库变更。