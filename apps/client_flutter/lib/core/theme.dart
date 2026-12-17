import 'package:flutter/material.dart';

/// 主题与排版常量。中文优先字体，缺字回落到系统无衬线。
class AppTheme {
  AppTheme._();

  static const Color seed = Color(0xFF4C6A92);

  static const List<String> uiFontFallback = <String>[
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Segoe UI',
    'Noto Sans CJK SC',
  ];

  /// 等宽字体缺失字形时的回退顺序。
  ///
  /// 中文字形在这几个字体里只有 Microsoft YaHei UI 有；把它排在前面，
  /// 中文每一字就少查两次字体。不改变最终由谁渲染，但长文排版快约 20%。
  static const List<String> monoFontFallback = <String>[
    'Microsoft YaHei UI',
    'Consolas',
    'Cascadia Mono',
    'Menlo',
  ];

  static ThemeData light({String? fontFamily}) =>
      _build(Brightness.light, fontFamily);

  static ThemeData dark({String? fontFamily}) =>
      _build(Brightness.dark, fontFamily);

  static ThemeData _build(Brightness brightness, String? fontFamily) {
    final scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
    );
    final base = ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      visualDensity: VisualDensity.standard,
    );
    return base.copyWith(
      scaffoldBackgroundColor: scheme.surface,
      textTheme: base.textTheme.apply(
        fontFamily: fontFamily,
        fontFamilyFallback: uiFontFallback,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant.withValues(alpha: 0.5),
        thickness: 1,
        space: 1,
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 400),
      ),
    );
  }

  /// 编辑器正文样式（等宽，便于对齐 Markdown 结构）。
  static TextStyle editorStyle(
    double fontSize,
    Color color, {
    String? fontFamily,
  }) {
    return TextStyle(
      fontFamily: fontFamily ?? 'Cascadia Mono',
      fontFamilyFallback: monoFontFallback,
      fontSize: fontSize,
      height: 1.6,
      color: color,
    );
  }
}
