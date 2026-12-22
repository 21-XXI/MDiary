import 'dart:io';

import 'package:flutter/services.dart';

/// 快捷键的主修饰键：Windows/Linux 是 Ctrl，macOS 是 Command（⌘）。
///
/// 组合键（Ctrl/Cmd+Z、Y、N、S、F、Enter 等）统一走这里判断；
/// macOS 上也接受 Ctrl（外接 PC 键盘或跨端习惯仍可用 Ctrl），Windows/Linux 不认 Meta。
/// [macos] 可显式传入，便于单测脱离宿主平台。
bool isPrimaryModifierPressed(HardwareKeyboard keyboard, {bool? macos}) {
  final isMac = macos ?? Platform.isMacOS;
  return keyboard.isControlPressed || (isMac && keyboard.isMetaPressed);
}