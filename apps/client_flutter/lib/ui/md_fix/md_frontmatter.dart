/// Frontmatter 往返保真（纯 Dart）。
///
/// 旧实现 `lib/data/markdown_document.dart` 的问题：导入只解析扁平 `key: value`，
/// 导出只写 `title/date/tags`，`aliases`、`status`、`created`、嵌套数组等**全部丢失**。
///
/// 这里的做法：保留 `---` 之间的**原始行**（[MdFrontmatter.rawBlock]），
/// 导出时只覆盖本程序管理的键，其余行原样写回。纯 Dart，可单测。
library;

class MdFrontmatter {
  const MdFrontmatter({
    required this.meta,
    required this.body,
    this.rawBlock,
  });

  /// 扁平键值（兼容旧行为；值型键如 `tags: [a, b]` 会被展开成标签列表）。
  final Map<String, String> meta;

  /// 正文（去掉 frontmatter 与紧跟的一个空行）。
  final String body;

  /// `---` 之间的原始文本（不含首尾分隔线）；没有 frontmatter 时为 null。
  final String? rawBlock;

  String? get title {
    final value = meta['title']?.trim();
    return (value == null || value.isEmpty) ? null : value;
  }

  DateTime? get date => parseFrontmatterDate(meta['date']);

  List<String> get tags {
    final raw = meta['tags']?.trim();
    if (raw == null || raw.isEmpty) return const <String>[];
    final cleaned = raw.replaceAll('[', '').replaceAll(']', '');
    return cleaned
        .split(',')
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
  }
}

MdFrontmatter parseMdFrontmatter(String content) {
  var text = content;
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final normalized = text.replaceAll('\r\n', '\n');
  if (!normalized.startsWith('---')) {
    return MdFrontmatter(meta: const <String, String>{}, body: normalized);
  }
  final lines = normalized.split('\n');
  var end = -1;
  for (var i = 1; i < lines.length; i++) {
    if (lines[i].trim() == '---') {
      end = i;
      break;
    }
  }
  if (end < 0) {
    return MdFrontmatter(meta: const <String, String>{}, body: normalized);
  }
  final rawBlock = lines.sublist(1, end).join('\n');
  final meta = <String, String>{};
  for (final line in lines.sublist(1, end)) {
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    final key = line.substring(0, colon).trim().toLowerCase();
    var value = line.substring(colon + 1).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      final quote = value[0];
      value = value.substring(1, value.length - 1);
      if (quote == '"') value = _unescapeDoubleQuoted(value);
    }
    if (key.isNotEmpty) meta[key] = value;
  }
  final body = lines.sublist(end + 1).join('\n');
  return MdFrontmatter(
    meta: meta,
    rawBlock: rawBlock,
    body: body.replaceFirst(RegExp(r'^\n'), ''),
  );
}

/// 生成带 frontmatter 的文本：**保留 [rawBlock] 里的其它键**，只覆盖 [overrides]。
///
/// [overrides] 的键按原样写出（值里的 YAML 敏感字符自动加引号）；
/// 被覆盖的键若是多行写法（`key:` + 缩进列表），其续行会一并替换掉。
String buildMdFrontmatter({
  String? rawBlock,
  required Map<String, String> overrides,
  required String body,
}) {
  final normalizedBody = body.replaceAll('\r\n', '\n').trimRight();
  final lines = <String>[
    if (rawBlock != null && rawBlock.isNotEmpty) ...rawBlock.split('\n'),
  ];
  for (final entry in overrides.entries) {
    final key = entry.key.toLowerCase();
    final value = entry.value;
    if (value.isEmpty) continue;
    final index = lines.indexWhere(
      (line) => line.trimLeft().toLowerCase().startsWith('$key:'),
    );
    final rendered = '${entry.key}: ${_yamlScalar(value)}';
    if (index < 0) {
      lines.add(rendered);
    } else {
      lines[index] = rendered;
      final cursor = index + 1;
      while (cursor < lines.length && _isContinuationLine(lines[cursor])) {
        lines.removeAt(cursor);
      }
    }
  }
  // 去掉因覆盖而变空的键（例如 tags 清空不应留下 `tags:` 空键）
  for (final entry in overrides.entries) {
    if (entry.value.isNotEmpty) continue;
    lines.removeWhere(
      (line) => line.trimLeft().toLowerCase().startsWith('${entry.key.toLowerCase()}:'),
    );
  }
  final buffer = StringBuffer()
    ..writeln('---')
    ..writeln(lines.join('\n'))
    ..writeln('---')
    ..writeln();
  if (normalizedBody.isNotEmpty) {
    buffer
      ..write(normalizedBody)
      ..writeln();
  }
  return buffer.toString();
}

bool _isContinuationLine(String line) {
  if (line.trim().isEmpty) return false;
  if (line.startsWith(' ') || line.startsWith('\t')) return true;
  return line.trimLeft().startsWith('- ');
}

String _yamlScalar(String value) {
  final needsQuote =
      value.contains(':') ||
      value.contains('#') ||
      value.contains('"') ||
      value.contains('\\') ||
      value != value.trim();
  if (!needsQuote) return value;
  final escaped = value.replaceAll('\\', r'\\').replaceAll('"', r'\"');
  return '"$escaped"';
}

String _unescapeDoubleQuoted(String value) {
  final buffer = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final char = value[i];
    if (char == '\\' && i + 1 < value.length) {
      final next = value[i + 1];
      if (next == '"' || next == '\\') {
        buffer.write(next);
        i++;
        continue;
      }
    }
    buffer.write(char);
  }
  return buffer.toString();
}

/// `2026-12-10` / `2026/12/10` / ISO 串，做月日范围校验。
DateTime? parseFrontmatterDate(String? raw) {
  final trimmed = raw?.trim() ?? '';
  if (trimmed.isEmpty) return null;
  final match = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$').firstMatch(trimmed);
  if (match != null) {
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final date = DateTime(year, month, day);
    if (date.year != year || date.month != month || date.day != day) return null;
    return date;
  }
  final iso = DateTime.tryParse(trimmed);
  if (iso == null) return null;
  final head = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(trimmed);
  if (head != null) {
    if (iso.month != int.parse(head.group(2)!) || iso.day != int.parse(head.group(3)!)) {
      return null;
    }
  }
  return iso;
}
