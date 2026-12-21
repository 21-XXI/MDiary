import 'dart:io';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../data/meta_repository.dart';

/// 外观设置（主题 / 界面字体 / 编辑器字体与字号）：独立 ChangeNotifier。
///
/// MaterialApp 只监听它：输入、保存、搜索等高频 notify 不再重建整棵组件树。
/// 纯值 notifier：持久化由 AppState 用**当前** metaRepo 负责（切换库后仓储会重绑，
/// 这里不能持有构造时的旧仓储）。AppState 保留同名 getter/setter 做委托，
/// 页面调用点不变。
class AppearanceSettings extends ChangeNotifier {
  /// 各平台系统自带的等宽字体（Windows Cascadia Mono / macOS Menlo / Linux Noto Sans Mono CJK SC）。
  static final String _defaultEditorFont = AppTheme.defaultEditorFont(
    linux: Platform.isLinux,
    macos: Platform.isMacOS,
  );

  ThemeMode _themeMode = ThemeMode.system;
  double _editorFontSize = 16;
  String _uiFont = '';
  String _editorFont = _defaultEditorFont;

  ThemeMode get themeMode => _themeMode;
  double get editorFontSize => _editorFontSize;
  String get uiFont => _uiFont;
  String get editorFont => _editorFont;

  /// 从 app_meta 读回（启动与切换库后由 AppState 传入当前仓储调用）。
  void load(MetaRepository meta) {
    _themeMode = switch (meta.get('theme_mode')) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    _editorFontSize = ((meta.getInt('editor_font_size') ?? 16).toDouble())
        .clamp(12, 28);
    _uiFont = meta.get('ui_font') ?? '';
    _editorFont = meta.get('editor_font') ?? _defaultEditorFont;
  }

  void setThemeMode(ThemeMode mode) {
    _themeMode = mode;
    notifyListeners();
  }

  void setUiFont(String font) {
    _uiFont = font.trim();
    notifyListeners();
  }

  void setEditorFont(String font) {
    _editorFont = font.trim().isEmpty ? _defaultEditorFont : font.trim();
    notifyListeners();
  }

  void setEditorFontSize(double size) {
    _editorFontSize = size.clamp(12, 28);
    notifyListeners();
  }
}
