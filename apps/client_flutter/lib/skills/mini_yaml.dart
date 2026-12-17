/// 极简 YAML 子集：只覆盖 `SKILL.md` frontmatter 用得到的语法。
///
/// 支持：`key: value`、行内列表 `[a, b]`、`key:` 下挂 map 或 `- ...` 列表、
/// `|` 块文本、引号字符串、布尔/数字。不支持锚点、多文档、复杂嵌套。
/// 不引第三方 yaml 包，是为了让离线构建与旧 pub 缓存也能直接跑。
class MiniYaml {
  const MiniYaml._();

  static Map<String, Object?> parse(String source) {
    final lines = _prepare(source);
    if (lines.isEmpty) return <String, Object?>{};
    final result = _parseBlock(lines, 0, lines.first.indent);
    return result.value is Map<String, Object?>
        ? result.value! as Map<String, Object?>
        : <String, Object?>{};
  }

  static List<_Line> _prepare(String source) {
    final out = <_Line>[];
    for (final raw in source.split(RegExp(r'\r?\n'))) {
      final expanded = raw.replaceAll('\t', '  ');
      final trimmed = expanded.trimLeft();
      if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
      out.add(_Line(expanded.length - trimmed.length, trimmed.trimRight()));
    }
    return out;
  }

  static _Parsed _parseBlock(List<_Line> lines, int index, int indent) {
    if (index >= lines.length) return const _Parsed(null, 0);
    if (lines[index].text.startsWith('-')) {
      return _parseList(lines, index, indent);
    }
    return _parseMap(lines, index, indent);
  }

  static _Parsed _parseMap(List<_Line> lines, int index, int indent) {
    final map = <String, Object?>{};
    var i = index;
    while (i < lines.length) {
      final line = lines[i];
      if (line.indent < indent) break;
      if (line.indent > indent) break;
      if (line.text.startsWith('-')) break;
      final colon = line.text.indexOf(':');
      if (colon <= 0) {
        i++;
        continue;
      }
      final key = line.text.substring(0, colon).trim();
      final rest = line.text.substring(colon + 1).trim();
      if (rest == '|' || rest == '>') {
        i++;
        final buffer = <String>[];
        while (i < lines.length && lines[i].indent > indent) {
          buffer.add(lines[i].text);
          i++;
        }
        map[key] = buffer.join('\n');
        continue;
      }
      if (rest.isEmpty) {
        i++;
        if (i < lines.length && lines[i].indent > indent) {
          final child = _parseBlock(lines, i, lines[i].indent);
          map[key] = child.value;
          i = child.next;
        } else {
          map[key] = null;
        }
        continue;
      }
      map[key] = _scalar(rest);
      i++;
    }
    return _Parsed(map, i);
  }

  static _Parsed _parseList(List<_Line> lines, int index, int indent) {
    final list = <Object?>[];
    var i = index;
    while (i < lines.length) {
      final line = lines[i];
      if (line.indent != indent || !line.text.startsWith('-')) break;
      final rest = line.text.substring(1).trim();
      if (rest.isEmpty) {
        i++;
        if (i < lines.length && lines[i].indent > indent) {
          final child = _parseBlock(lines, i, lines[i].indent);
          list.add(child.value);
          i = child.next;
        } else {
          list.add(null);
        }
        continue;
      }
      final colon = rest.indexOf(':');
      if (rest.startsWith('{') && rest.endsWith('}')) {
        final item = <String, Object?>{};
        for (final pair in _splitTopLevel(
          rest.substring(1, rest.length - 1),
        )) {
          final split = pair.indexOf(':');
          if (split <= 0) continue;
          item[pair.substring(0, split).trim()] = _scalar(
            pair.substring(split + 1).trim(),
          );
        }
        list.add(item);
        i++;
        continue;
      }
      if (colon > 0 && !rest.startsWith('[')) {
        final item = <String, Object?>{};
        final key = rest.substring(0, colon).trim();
        final value = rest.substring(colon + 1).trim();
        i++;
        if (value.isEmpty && i < lines.length && lines[i].indent > indent) {
          final child = _parseBlock(lines, i, lines[i].indent);
          item[key] = child.value;
          i = child.next;
        } else {
          item[key] = value.isEmpty ? null : _scalar(value);
        }
        // 同一项后续的 key: value（缩进大于列表项）
        while (i < lines.length &&
            lines[i].indent > indent &&
            !lines[i].text.startsWith('-')) {
          final extra = lines[i];
          final extraColon = extra.text.indexOf(':');
          if (extraColon <= 0) {
            i++;
            continue;
          }
          final extraKey = extra.text.substring(0, extraColon).trim();
          final extraValue = extra.text.substring(extraColon + 1).trim();
          i++;
          if (extraValue.isEmpty &&
              i < lines.length &&
              lines[i].indent > extra.indent) {
            final child = _parseBlock(lines, i, lines[i].indent);
            item[extraKey] = child.value;
            i = child.next;
          } else {
            item[extraKey] = extraValue.isEmpty ? null : _scalar(extraValue);
          }
        }
        list.add(item);
        continue;
      }
      list.add(_scalar(rest));
      i++;
    }
    return _Parsed(list, i);
  }

  static List<String> _splitTopLevel(String text) {
    final parts = <String>[];
    final buffer = StringBuffer();
    var depth = 0;
    for (final rune in text.runes) {
      final char = String.fromCharCode(rune);
      if (char == '[' || char == '{') depth++;
      if (char == ']' || char == '}') depth--;
      if (char == ',' && depth == 0) {
        parts.add(buffer.toString());
        buffer.clear();
        continue;
      }
      buffer.write(char);
    }
    if (buffer.toString().trim().isNotEmpty) parts.add(buffer.toString());
    return parts;
  }

  static Object? _scalar(String raw) {
    var text = raw.trim();
    if (text.length >= 2 &&
        ((text.startsWith('"') && text.endsWith('"')) ||
            (text.startsWith("'") && text.endsWith("'")))) {
      text = text.substring(1, text.length - 1);
    }
    if (text.startsWith('[') && text.endsWith(']')) {
      final inner = text.substring(1, text.length - 1).trim();
      if (inner.isEmpty) return <Object?>[];
      return <Object?>[
        for (final item in inner.split(',')) _scalar(item.trim()),
      ];
    }
    if (text == 'true') return true;
    if (text == 'false') return false;
    if (text == 'null' || text == '~') return null;
    final intValue = int.tryParse(text);
    if (intValue != null) return intValue;
    final doubleValue = double.tryParse(text);
    if (doubleValue != null) return doubleValue;
    return text;
  }
}

class _Line {
  const _Line(this.indent, this.text);

  final int indent;
  final String text;
}

class _Parsed {
  const _Parsed(this.value, this.next);

  final Object? value;
  final int next;
}
