import 'package:flutter/material.dart';

/// 一个可交互模块的规格：fenced 语言 + 解析/序列化 + 渲染器。
///
/// 状态以 JSON 内嵌在主 md 的 fenced 代码块里（语言即模块 id，单一真源）；
/// 交互编辑通过 [ModuleChanged] 回写代码块内容。
abstract class ModuleSpec {
  /// fenced 块语言，如 `mdiary-todo`。
  String get lang;

  /// 展示名（错误卡片/补全用）。
  String get title;

  /// 解析 JSON 为状态；非法抛 [ModuleParseException]。
  Object parse(String json);

  /// 状态序列化为稳定键序 JSON（人机编辑友好）。
  String serialize(Object state);

  /// 渲染交互组件；[onChanged] 为 null 时只读。
  Widget build(
    BuildContext context,
    Object state,
    void Function(String newJson)? onChanged,
  );
}

class ModuleParseException implements Exception {
  ModuleParseException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 注册式模块表：新模块只需 register 一个 [ModuleSpec]，引擎不改。
class ModuleRegistry {
  ModuleRegistry._();

  static final Map<String, ModuleSpec> _specs = <String, ModuleSpec>{};

  static void register(ModuleSpec spec) {
    _specs[spec.lang] = spec;
  }

  static ModuleSpec? specFor(String lang) => _specs[lang];

  static Set<String> get langs => _specs.keys.toSet();

  static bool isModuleLang(String lang) => _specs.containsKey(lang);
}
