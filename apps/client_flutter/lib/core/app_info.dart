/// 版本号的唯一来源。
///
/// 发布包是普通 exe，构建期不读 `pubspec.yaml`（不想为此引入 package_info 之类依赖），
/// 所以这里手写一份、由 `test/app_version_test.dart` 守着必须与 `pubspec.yaml` 一致：
/// 哪天只改了 pubspec 忘了这里，测试会直接红。
///
/// 出包流程：改 `pubspec.yaml` 的 `version: x.y.z+n` → 同步这两个常量 → 跑测试。
const String appVersion = '1.0.0';

/// `version: x.y.z+n` 里的 `n`（构建号）。
const int appBuildNumber = 12;

/// 界面上显示的短版本号。
const String appVersionLabel = 'v$appVersion';

/// 设置页/关于里显示的完整版本号。
const String appVersionFull = '$appVersion+$appBuildNumber';
