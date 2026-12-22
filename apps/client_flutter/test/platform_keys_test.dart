import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/platform_keys.dart';

/// 快捷键主修饰键：Windows/Linux 是 Ctrl，macOS 是 Command（⌘，也接受 Ctrl）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> withKeys(
    List<LogicalKeyboardKey> keys,
    Future<void> Function() body,
  ) async {
    for (final key in keys) {
      await simulateKeyDownEvent(key);
    }
    try {
      await body();
    } finally {
      for (final key in keys.reversed) {
        await simulateKeyUpEvent(key);
      }
    }
  }

  test('没有修饰键：哪个平台都不算主修饰键', () {
    expect(isPrimaryModifierPressed(HardwareKeyboard.instance, macos: true), isFalse);
    expect(isPrimaryModifierPressed(HardwareKeyboard.instance, macos: false), isFalse);
  });

  test('Ctrl：所有平台都算主修饰键', () async {
    await withKeys(<LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft], () async {
      expect(isPrimaryModifierPressed(HardwareKeyboard.instance, macos: true), isTrue);
      expect(isPrimaryModifierPressed(HardwareKeyboard.instance, macos: false), isTrue);
    });
  });

  test('Meta（⌘）：只在 macOS 算主修饰键，Windows/Linux 不认', () async {
    await withKeys(<LogicalKeyboardKey>[LogicalKeyboardKey.metaLeft], () async {
      expect(isPrimaryModifierPressed(HardwareKeyboard.instance, macos: true), isTrue);
      expect(isPrimaryModifierPressed(HardwareKeyboard.instance, macos: false), isFalse);
    });
  });
}