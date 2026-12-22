import 'package:flutter/foundation.dart';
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
    for (final platform in TargetPlatform.values) {
      expect(
        isPrimaryModifierPressed(HardwareKeyboard.instance, platform: platform),
        isFalse,
        reason: '$platform',
      );
    }
  });

  test('Ctrl：所有平台都算主修饰键', () async {
    await withKeys(<LogicalKeyboardKey>[LogicalKeyboardKey.controlLeft], () async {
      for (final platform in TargetPlatform.values) {
        expect(
          isPrimaryModifierPressed(
            HardwareKeyboard.instance,
            platform: platform,
          ),
          isTrue,
          reason: '$platform',
        );
      }
    });
  });

  test('Meta（⌘）：只在 macOS 算主修饰键，Windows/Linux 不认', () async {
    await withKeys(<LogicalKeyboardKey>[LogicalKeyboardKey.metaLeft], () async {
      expect(
        isPrimaryModifierPressed(
          HardwareKeyboard.instance,
          platform: TargetPlatform.macOS,
        ),
        isTrue,
      );
      expect(
        isPrimaryModifierPressed(
          HardwareKeyboard.instance,
          platform: TargetPlatform.windows,
        ),
        isFalse,
      );
      expect(
        isPrimaryModifierPressed(
          HardwareKeyboard.instance,
          platform: TargetPlatform.linux,
        ),
        isFalse,
      );
    });
  });

  test('不传 platform 时跟随 defaultTargetPlatform（可被测试覆盖成 macOS）', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await withKeys(<LogicalKeyboardKey>[LogicalKeyboardKey.metaLeft], () async {
        expect(isPrimaryModifierPressed(HardwareKeyboard.instance), isTrue);
      });
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('快捷键文案：Windows/Linux 用 Ctrl+，macOS 用 ⌘ 并把 Shift 写成 ⇧', () {
    expect(primaryModifierLabel(platform: TargetPlatform.windows), 'Ctrl');
    expect(primaryModifierLabel(platform: TargetPlatform.linux), 'Ctrl');
    expect(primaryModifierLabel(platform: TargetPlatform.macOS), '⌘');
    expect(
      primaryShortcutLabel('Z', platform: TargetPlatform.windows),
      'Ctrl+Z',
    );
    expect(
      primaryShortcutLabel('Shift+Z', platform: TargetPlatform.linux),
      'Ctrl+Shift+Z',
    );
    expect(primaryShortcutLabel('N', platform: TargetPlatform.macOS), '⌘N');
    expect(
      primaryShortcutLabel('Shift+Z', platform: TargetPlatform.macOS),
      '⌘⇧Z',
    );
    expect(
      primaryShortcutLabel('Shift+F', platform: TargetPlatform.macOS),
      '⌘⇧F',
    );
    expect(
      primaryShortcutLabel('Enter', platform: TargetPlatform.macOS),
      '⌘Enter',
    );
  });
}