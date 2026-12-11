import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 轻量代码着色（无第三方依赖，不引 WebView）。
///
/// 只做「够用」的正则级分词：注释、字符串、数字、关键字、函数名、类型名。
/// 目标不是语义准确，而是让预览里 js/python/dart/bash 不再是清一色灰字。
///
/// 词法规则按语言族切换，未收录的语言退化成「字符串 + 注释 + 数字」。
class MdCodeLanguage {
  const MdCodeLanguage({
    this.keywords = const <String>{},
    this.types = const <String>{},
    this.lineComments = const <String>[],
    this.hashComment = false,
    this.blockComment = true,
    this.strings = const <String>['"', "'"],
    this.caseSensitive = true,
  });

  final Set<String> keywords;
  final Set<String> types;
  final List<String> lineComments;
  final bool hashComment;
  final bool blockComment;
  final List<String> strings;
  final bool caseSensitive;

  static MdCodeLanguage of(String lang) {
    final key = lang.toLowerCase().trim();
    if (key.startsWith('dart')) return _dart;
    if (key.startsWith('js') ||
        key.startsWith('javascript') ||
        key.startsWith('ts') ||
        key.startsWith('typescript') ||
        key == 'jsx' ||
        key == 'tsx' ||
        key == 'json5') {
      return _js;
    }
    if (key.startsWith('py')) return _python;
    if (key.startsWith('sh') ||
        key.startsWith('bash') ||
        key == 'zsh' ||
        key == 'powershell' ||
        key == 'ps1' ||
        key == 'shell' ||
        key == 'console') {
      return _shell;
    }
    if (key == 'yaml' || key == 'yml' || key == 'toml' || key == 'ini') return _yaml;
    if (key == 'sql') return _sql;
    if (key == 'c' ||
        key == 'h' ||
        key == 'cpp' ||
        key == 'c++' ||
        key == 'cc' ||
        key == 'hpp' ||
        key == 'rust' ||
        key == 'go' ||
        key == 'java' ||
        key == 'kotlin' ||
        key == 'swift' ||
        key == 'cs' ||
        key == 'csharp') {
      return _cFamily;
    }
    if (key == 'json' || key == 'text' || key == 'plain' || key.isEmpty) {
      return _plain;
    }
    return _plain;
  }

  static const MdCodeLanguage _plain = MdCodeLanguage(
    blockComment: false,
    strings: <String>['"', "'"],
  );

  static const MdCodeLanguage _dart = MdCodeLanguage(
    keywords: <String>{
      'abstract', 'as', 'assert', 'async', 'await', 'break', 'case', 'catch',
      'class', 'const', 'continue', 'covariant', 'default', 'deferred', 'do',
      'dynamic', 'else', 'enum', 'export', 'extends', 'extension', 'external',
      'factory', 'false', 'final', 'finally', 'for', 'Function', 'get', 'hide',
      'if', 'implements', 'import', 'in', 'interface', 'is', 'late', 'library',
      'mixin', 'new', 'null', 'on', 'operator', 'part', 'required', 'rethrow',
      'return', 'sealed', 'set', 'show', 'static', 'super', 'switch', 'sync',
      'this', 'throw', 'true', 'try', 'typedef', 'var', 'void', 'when', 'while',
      'with', 'yield', 'build', 'override',
    },
    types: <String>{
      'int', 'double', 'num', 'String', 'bool', 'List', 'Map', 'Set', 'Future',
      'Stream', 'Object', 'Widget', 'BuildContext', 'Color', 'TextStyle',
    },
    lineComments: <String>['//'],
  );

  static const MdCodeLanguage _js = MdCodeLanguage(
    keywords: <String>{
      'async', 'await', 'break', 'case', 'catch', 'class', 'const', 'continue',
      'debugger', 'default', 'delete', 'do', 'else', 'enum', 'export',
      'extends', 'false', 'finally', 'for', 'from', 'function', 'get', 'if',
      'implements', 'import', 'in', 'instanceof', 'interface', 'let', 'new',
      'null', 'of', 'package', 'private', 'protected', 'public', 'return',
      'set', 'static', 'super', 'switch', 'this', 'throw', 'true', 'try',
      'type', 'typeof', 'undefined', 'var', 'void', 'while', 'with', 'yield',
      'as', 'satisfies',
    },
    types: <String>{
      'string', 'number', 'boolean', 'any', 'unknown', 'never', 'object',
      'Array', 'Promise', 'Map', 'Set', 'Record', 'Partial', 'Readonly',
    },
    lineComments: <String>['//'],
  );

  static const MdCodeLanguage _python = MdCodeLanguage(
    keywords: <String>{
      'and', 'as', 'assert', 'async', 'await', 'break', 'class', 'continue',
      'def', 'del', 'elif', 'else', 'except', 'False', 'finally', 'for',
      'from', 'global', 'if', 'import', 'in', 'is', 'lambda', 'None', 'nonlocal',
      'not', 'or', 'pass', 'raise', 'return', 'True', 'try', 'while', 'with',
      'yield', 'match', 'case', 'self',
    },
    types: <String>{'int', 'float', 'str', 'bool', 'list', 'dict', 'set', 'tuple'},
    lineComments: <String>['#'],
    hashComment: true,
    strings: <String>['"', "'"],
  );

  static const MdCodeLanguage _shell = MdCodeLanguage(
    keywords: <String>{
      'if', 'then', 'else', 'elif', 'fi', 'for', 'while', 'do', 'done', 'case',
      'esac', 'function', 'return', 'in', 'export', 'local', 'readonly', 'set',
      'unset', 'source', 'echo', 'cd', 'git', 'npm', 'pnpm', 'yarn', 'flutter',
      'dart', 'python', 'pip', 'curl', 'grep', 'sed', 'awk', 'mkdir', 'rm',
      'cp', 'mv', 'ls', 'cat', 'sudo', 'param', 'begin', 'process', 'try',
      'catch', 'finally',
    },
    lineComments: <String>['#'],
    hashComment: true,
  );

  static const MdCodeLanguage _yaml = MdCodeLanguage(
    keywords: <String>{'true', 'false', 'null', 'yes', 'no', 'on', 'off'},
    lineComments: <String>['#'],
    hashComment: true,
  );

  static const MdCodeLanguage _sql = MdCodeLanguage(
    keywords: <String>{
      'select', 'from', 'where', 'insert', 'into', 'values', 'update', 'set',
      'delete', 'create', 'table', 'index', 'drop', 'alter', 'join', 'left',
      'right', 'inner', 'outer', 'on', 'group', 'by', 'order', 'having',
      'limit', 'offset', 'and', 'or', 'not', 'null', 'as', 'distinct', 'union',
      'primary', 'key', 'foreign', 'references',
    },
    types: <String>{'text', 'integer', 'real', 'blob', 'numeric', 'varchar', 'date'},
    lineComments: <String>['--'],
    caseSensitive: false,
  );

  static const MdCodeLanguage _cFamily = MdCodeLanguage(
    keywords: <String>{
      'auto', 'break', 'case', 'char', 'class', 'const', 'continue', 'default',
      'do', 'double', 'else', 'enum', 'extern', 'false', 'float', 'for', 'goto',
      'if', 'inline', 'int', 'long', 'namespace', 'new', 'nullptr', 'private',
      'protected', 'public', 'register', 'return', 'short', 'signed', 'sizeof',
      'static', 'struct', 'switch', 'template', 'this', 'throw', 'true', 'try',
      'typedef', 'typename', 'union', 'unsigned', 'using', 'virtual', 'void',
      'volatile', 'while', 'fn', 'let', 'mut', 'impl', 'trait', 'pub', 'use',
      'match', 'mod', 'func', 'go', 'defer', 'chan', 'package', 'import',
      'interface', 'var', 'val', 'fun', 'when', 'object', 'data', 'suspend',
    },
    types: <String>{
      'size_t', 'uint8_t', 'uint16_t', 'uint32_t', 'int32_t', 'int64_t',
      'bool', 'string', 'vector', 'std',
    },
    lineComments: <String>['//'],
  );
}

/// 令牌类型。
enum MdTokenKind { plain, comment, string, number, keyword, type, func, punct }

class MdToken {
  const MdToken(this.text, this.kind);
  final String text;
  final MdTokenKind kind;
}

/// 把一段代码切成令牌序列（纯函数，可单测）。
List<MdToken> tokenizeMdCode(String code, MdCodeLanguage lang) {
  final tokens = <MdToken>[];
  final buffer = StringBuffer();
  var i = 0;

  void flushPlain() {
    if (buffer.isEmpty) return;
    tokens.add(MdToken(buffer.toString(), MdTokenKind.plain));
    buffer.clear();
  }

  void emit(int end, MdTokenKind kind) {
    flushPlain();
    tokens.add(MdToken(code.substring(i, end), kind));
    i = end;
  }

  bool startsWithAt(String needle) => code.startsWith(needle, i);

  bool isIdentStart(String ch) => RegExp(r'[A-Za-z_$]').hasMatch(ch);
  bool isIdentPart(String ch) => RegExp(r'[A-Za-z0-9_$]').hasMatch(ch);
  bool isDigit(String ch) => RegExp(r'[0-9]').hasMatch(ch);

  while (i < code.length) {
    final ch = code[i];

    // 块注释
    if (lang.blockComment && startsWithAt('/*')) {
      final end = code.indexOf('*/', i + 2);
      emit(end < 0 ? code.length : end + 2, MdTokenKind.comment);
      continue;
    }

    // 行注释
    String? linePrefix;
    for (final prefix in lang.lineComments) {
      if (startsWithAt(prefix)) {
        linePrefix = prefix;
        break;
      }
    }
    if (linePrefix != null) {
      final end = code.indexOf('\n', i);
      emit(end < 0 ? code.length : end, MdTokenKind.comment);
      continue;
    }

    // 字符串
    final quote = lang.strings.firstWhere(
      (q) => startsWithAt(q),
      orElse: () => '',
    );
    if (quote.isNotEmpty) {
      var cursor = i + quote.length;
      var closed = false;
      while (cursor < code.length) {
        final c = code[cursor];
        if (c == '\\') {
          cursor += 2;
          continue;
        }
        if (c == quote) {
          cursor++;
          closed = true;
          break;
        }
        if (c == '\n') break; // 不跨行，避免未闭合字符串吃掉整段
        cursor++;
      }
      emit(closed ? cursor : cursor, MdTokenKind.string);
      continue;
    }

    // 数字
    if (isDigit(ch) || (ch == '.' && i + 1 < code.length && isDigit(code[i + 1]))) {
      var cursor = i;
      while (cursor < code.length &&
          RegExp(r'[0-9a-fA-FxX._]').hasMatch(code[cursor])) {
        cursor++;
      }
      emit(cursor, MdTokenKind.number);
      continue;
    }

    // 标识符 / 关键字
    if (isIdentStart(ch)) {
      var cursor = i;
      while (cursor < code.length && isIdentPart(code[cursor])) {
        cursor++;
      }
      final word = code.substring(i, cursor);
      final probe = lang.caseSensitive ? word : word.toLowerCase();
      final keywords = lang.caseSensitive
          ? lang.keywords
          : lang.keywords.map((k) => k.toLowerCase()).toSet();
      final types = lang.caseSensitive
          ? lang.types
          : lang.types.map((k) => k.toLowerCase()).toSet();
      MdTokenKind kind = MdTokenKind.plain;
      if (keywords.contains(probe)) {
        kind = MdTokenKind.keyword;
      } else if (types.contains(probe)) {
        kind = MdTokenKind.type;
      } else {
        var lookahead = cursor;
        while (lookahead < code.length && code[lookahead] == ' ') {
          lookahead++;
        }
        if (lookahead < code.length && code[lookahead] == '(') {
          kind = MdTokenKind.func;
        } else if (word.length > 1 && word[0] == word[0].toUpperCase() &&
            RegExp(r'[A-Za-z]').hasMatch(word[0])) {
          kind = MdTokenKind.type;
        }
      }
      flushPlain();
      tokens.add(MdToken(word, kind));
      i = cursor;
      continue;
    }

    buffer.write(ch);
    i++;
  }
  flushPlain();
  return tokens;
}

/// 令牌配色：按亮/暗主题给一套克制的方案（不抢正文的颜色）。
class MdCodePalette {
  MdCodePalette(Brightness brightness)
    : comment = brightness == Brightness.dark
          ? const Color(0xFF7C8B7A)
          : const Color(0xFF7A8B72),
      string = brightness == Brightness.dark
          ? const Color(0xFFC3A26D)
          : const Color(0xFF9A6A18),
      number = brightness == Brightness.dark
          ? const Color(0xFF8FBF9F)
          : const Color(0xFF2F7D4F),
      keyword = brightness == Brightness.dark
          ? const Color(0xFF9CB4E8)
          : const Color(0xFF2C5CA8),
      type = brightness == Brightness.dark
          ? const Color(0xFF8ED1C4)
          : const Color(0xFF0E7A6B),
      func = brightness == Brightness.dark
          ? const Color(0xFFE0B0C8)
          : const Color(0xFF9B3F6B);

  final Color comment;
  final Color string;
  final Color number;
  final Color keyword;
  final Color type;
  final Color func;

  Color? of(MdTokenKind kind) => switch (kind) {
    MdTokenKind.comment => comment,
    MdTokenKind.string => string,
    MdTokenKind.number => number,
    MdTokenKind.keyword => keyword,
    MdTokenKind.type => type,
    MdTokenKind.func => func,
    _ => null,
  };
}

/// 代码块：语言角标 + 复制按钮 + 着色正文。
class CodeBlockView extends StatelessWidget {
  const CodeBlockView({
    super.key,
    required this.source,
    required this.lang,
    this.fontSize = 13,
  });

  final String source;
  final String lang;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final palette = MdCodePalette(theme.brightness);
    final tokens = tokenizeMdCode(source, MdCodeLanguage.of(lang));
    final base = TextStyle(
      fontFamily: 'Cascadia Mono',
      fontFamilyFallback: const <String>['Consolas', 'Microsoft YaHei'],
      fontSize: fontSize,
      height: 1.55,
      color: scheme.onSurface,
    );
    final label = lang.trim().isEmpty ? 'text' : lang.trim();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 4, 0),
            child: Row(
              children: <Widget>[
                Text(
                  label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.4,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '复制代码',
                  visualDensity: VisualDensity.compact,
                  iconSize: 15,
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: source));
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        const SnackBar(
                          content: Text('代码已复制'),
                          duration: Duration(seconds: 2),
                        ),
                      );
                  },
                  icon: const Icon(Icons.copy),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: SizedBox(
              width: double.infinity,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SelectableText.rich(
                  TextSpan(
                    style: base,
                    children: <TextSpan>[
                      for (final token in tokens)
                        TextSpan(
                          text: token.text,
                          style: token.kind == MdTokenKind.plain
                              ? null
                              : base.copyWith(
                                  color: palette.of(token.kind) ?? base.color,
                                  fontStyle: token.kind == MdTokenKind.comment
                                      ? FontStyle.italic
                                      : null,
                                ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
