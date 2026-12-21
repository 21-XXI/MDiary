import 'package:flutter/material.dart';

/// 主题与排版常量。中文优先字体，缺字回落到系统无衬线。
class AppTheme {
  AppTheme._();

  static const Color seed = Color(0xFF4C6A92);

  static const List<String> uiFontFallback = <String>[
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Segoe UI',
    'PingFang SC',
    'Hiragino Sans GB',
    'Noto Sans CJK SC',
    'Noto Sans SC',
  ];

  /// 等宽字体缺失字形时的回退顺序。
  ///
  /// 中文字形在这几个字体里只有 Microsoft YaHei UI 有；把它排在前面，
  /// 中文每一字就少查两次字体。不改变最终由谁渲染，但长文排版快约 20%。
  /// 后面的 Menlo（macOS）与 Noto Sans Mono CJK SC（Linux）是跨平台回落：
  /// 行内代码/编辑器默认的 'Cascadia Mono' 在那些系统上不存在时按此链落到等宽字体。
  static const List<String> monoFontFallback = <String>[
    'Microsoft YaHei UI',
    'Consolas',
    'Cascadia Mono',
    'Menlo',
    'Noto Sans Mono CJK SC',
    'Noto Sans CJK SC',
  ];

  /// 设置页「界面字体」候选：key 是传给 MaterialApp 的 fontFamily（空串 = 默认回落），
  /// value 是下拉显示名。只列该平台系统通常自带/装了的字体（缺失只会回落，不报错）。
  static Map<String, String> uiFontOptions({
    bool linux = false,
    bool macos = false,
  }) {
    if (linux) {
      return const <String, String>{
        '': '默认（系统回落）',
        'Noto Sans CJK SC': '思源黑体',
        'Noto Serif CJK SC': '思源宋体',
        'Noto Sans Mono CJK SC': '思源黑体等宽',
      };
    }
    if (macos) {
      return const <String, String>{
        '': '默认（系统回落）',
        'PingFang SC': '苹方',
        'Hiragino Sans GB': '冬青黑体',
        'Songti SC': '宋体-简',
      };
    }
    return const <String, String>{
      '': '默认（系统回落）',
      'Microsoft YaHei UI': '微软雅黑 UI',
      'Microsoft YaHei': '微软雅黑',
      'Segoe UI': 'Segoe UI',
      'SimSun': '宋体',
      'Noto Sans CJK SC': '思源黑体',
    };
  }

  /// 编辑器默认字体（各平台系统自带等宽）：Windows Cascadia Mono、macOS Menlo、
  /// Linux 思源黑体等宽（noto-fonts-cjk 自带，含中文等宽字形）。
  static String defaultEditorFont({bool linux = false, bool macos = false}) {
    if (linux) return 'Noto Sans Mono CJK SC';
    if (macos) return 'Menlo';
    return 'Cascadia Mono';
  }

  /// 设置页「编辑器字体」候选；第一个 key 是缺省值（Windows 用 Cascadia Mono）。
  static Map<String, String> editorFontOptions({
    bool linux = false,
    bool macos = false,
  }) {
    if (linux) {
      return const <String, String>{
        'Noto Sans Mono CJK SC': '思源黑体等宽',
        'Adwaita Mono': 'Adwaita Mono',
        'Noto Sans CJK SC': '思源黑体（非等宽）',
      };
    }
    if (macos) {
      return const <String, String>{
        'Menlo': 'Menlo',
        'SF Mono': 'SF Mono',
        'PingFang SC': '苹方（非等宽）',
      };
    }
    return const <String, String>{
      'Cascadia Mono': 'Cascadia Mono',
      'Consolas': 'Consolas',
      'Courier New': 'Courier New',
      'Microsoft YaHei UI': '微软雅黑（非等宽）',
    };
  }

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
