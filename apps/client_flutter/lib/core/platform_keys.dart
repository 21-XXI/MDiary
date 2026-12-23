import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool _isMac(TargetPlatform? platform) =>
    (platform ?? defaultTargetPlatform) == TargetPlatform.macOS;

/// 快捷键的主修饰键：Windows/Linux 是 Ctrl，macOS 是 Command（⌘）。
///
/// 组合键（Ctrl/Cmd+Z、Y、N、S、F、Enter 等）统一走这里判断；
/// macOS 上也接受 Ctrl（外接 PC 键盘或跨端习惯仍可用 Ctrl），Windows/Linux 不认 Meta。
///
/// 平台用 [TargetPlatform]（默认 [defaultTargetPlatform]）而不是 `Platform.isMacOS`：
/// 生产环境两者一致，测试里可用 `debugDefaultTargetPlatformOverride` 把平台切成 macOS
/// 来验证界面层的 ⌘ 快捷键。
bool isPrimaryModifierPressed(
  HardwareKeyboard keyboard, {
  TargetPlatform? platform,
}) {
  return keyboard.isControlPressed ||
      (_isMac(platform) && keyboard.isMetaPressed);
}

/// 当前宿主平台键：`'windows' | 'macos' | 'linux' | 'android' | 'ios'`
/// （与 AppPaths / LlamaEngine 的约定一致）。
///
/// 走 [defaultTargetPlatform]，单测可用 `debugDefaultTargetPlatformOverride` 切平台。
String hostPlatformKey({TargetPlatform? platform}) {
  switch (platform ?? defaultTargetPlatform) {
    case TargetPlatform.windows:
      return 'windows';
    case TargetPlatform.macOS:
      return 'macos';
    case TargetPlatform.android:
      return 'android';
    case TargetPlatform.iOS:
      return 'ios';
    default:
      return 'linux';
  }
}

/// 是否移动端（Android / iOS）：移动端走沙箱数据目录、隐藏 RAG/agent/多库/自更新等桌面能力（§11.3）。
bool isMobilePlatform({TargetPlatform? platform}) {
  final target = platform ?? defaultTargetPlatform;
  return target == TargetPlatform.android || target == TargetPlatform.iOS;
}

/// 是否桌面端（Windows / macOS / Linux），与 [isMobilePlatform] 互斥。
bool isDesktopPlatform({TargetPlatform? platform}) =>
    !isMobilePlatform(platform: platform);

/// 界面文案里的主修饰键标签：macOS 为 `⌘`，其余平台为 `Ctrl`。
String primaryModifierLabel({TargetPlatform? platform}) =>
    _isMac(platform) ? '⌘' : 'Ctrl';

/// 组合键文案：Windows/Linux `Ctrl+Shift+Z`，macOS `⌘⇧Z`（`Shift+`→`⇧`、`Alt+`→`⌥`）。
String primaryShortcutLabel(String keys, {TargetPlatform? platform}) {
  if (!_isMac(platform)) return 'Ctrl+$keys';
  return '⌘${keys.replaceAll('Shift+', '⇧').replaceAll('Alt+', '⌥')}';
}