/// 中日韩文字的检索切分：**二元切分（bigram）+ 单字兜底**，拉丁整词保留。
///
/// 为什么不用第三方分词库：`.md` 明文是产品承诺的一部分，搜索不能因为词库缺失
/// 就退化成不可用；二元切分不依赖词表、对长尾词（人名、地名、自造词）召回稳定，
/// 代价是索引比"真分词"大一些 —— 日记体量下完全可接受。
///
/// 约定：
/// - 索引侧：中文段输出「每个单字 + 每个相邻二字」，拉丁/数字段输出整词（小写）；
/// - 查询侧：单字词查单字 token，多字词只查二元 token（更精确），拉丁词查整词。
/// - 标点、空白、emoji 一律当分隔符，不进索引。
library;

/// 连续的中日韩字符（含假名、全角字母数字之外的块）。
bool _isCjk(int rune) {
  return (rune >= 0x3040 && rune <= 0x30FF) || // 平假名、片假名
      (rune >= 0x3400 && rune <= 0x4DBF) || // 扩展 A
      (rune >= 0x4E00 && rune <= 0x9FFF) || // 基本汉字
      (rune >= 0xAC00 && rune <= 0xD7AF) || // 韩文音节
      (rune >= 0xF900 && rune <= 0xFAFF); // 兼容汉字
}

bool _isWordChar(int rune) {
  return (rune >= 0x30 && rune <= 0x39) || // 0-9
      (rune >= 0x41 && rune <= 0x5A) || // A-Z
      (rune >= 0x61 && rune <= 0x7A) || // a-z
      rune == 0x5F || // _
      (rune >= 0xC0 && rune <= 0x24F && rune != 0xD7 && rune != 0xF7); // 带音标拉丁
}

/// 把文本切成索引词元。返回空格分隔的 token 串（直接写进 FTS 列）。
String bigramIndexText(String text) {
  if (text.isEmpty) return '';
  final out = <String>[];
  final runes = text.runes.toList(growable: false);
  var i = 0;
  while (i < runes.length) {
    final rune = runes[i];
    if (_isCjk(rune)) {
      final start = i;
      while (i < runes.length && _isCjk(runes[i])) {
        i++;
      }
      final segment = String.fromCharCodes(runes.sublist(start, i));
      for (var k = 0; k < segment.length; k++) {
        out.add(segment.substring(k, k + 1));
        if (k + 2 <= segment.length) out.add(segment.substring(k, k + 2));
      }
      continue;
    }
    if (_isWordChar(rune)) {
      final start = i;
      while (i < runes.length && _isWordChar(runes[i])) {
        i++;
      }
      out.add(String.fromCharCodes(runes.sublist(start, i)).toLowerCase());
      continue;
    }
    i++;
  }
  return out.join(' ');
}

/// 把一个查询词切成 token：单字 → 一个字；多字中文 → 相邻二字；拉丁 → 整词。
///
/// 混排（"杭州django"、"雨,杭州"）按索引侧同样的方式分段，标点只当分隔符。
List<String> bigramQueryTokens(String term) {
  final trimmed = term.trim();
  if (trimmed.isEmpty) return const <String>[];
  final runes = trimmed.runes.toList(growable: false);
  final tokens = <String>[];
  var i = 0;
  while (i < runes.length) {
    final rune = runes[i];
    if (_isCjk(rune)) {
      final start = i;
      while (i < runes.length && _isCjk(runes[i])) {
        i++;
      }
      final segment = String.fromCharCodes(runes.sublist(start, i));
      if (segment.length == 1) {
        tokens.add(segment);
      } else {
        for (var k = 0; k + 2 <= segment.length; k++) {
          tokens.add(segment.substring(k, k + 2));
        }
      }
      continue;
    }
    if (_isWordChar(rune)) {
      final start = i;
      while (i < runes.length && _isWordChar(runes[i])) {
        i++;
      }
      tokens.add(String.fromCharCodes(runes.sublist(start, i)).toLowerCase());
      continue;
    }
    i++;
  }
  return tokens;
}

/// 生成 FTS5 的 MATCH 表达式；没有任何可用词元时返回 null。
///
/// 词之间 AND，词内（二元的每个片段）也 AND —— 等价于"每个词的每个相邻二字
/// 都要出现"，即子串语义，误召回很低。
String? buildFtsMatchExpression(String query) {
  final terms = query
      .split(RegExp(r'\s+'))
      .map((term) => term.trim())
      .where((term) => term.isNotEmpty)
      .toList(growable: false);
  if (terms.isEmpty) return null;
  final groups = <String>[];
  for (final term in terms) {
    final tokens = bigramQueryTokens(term);
    if (tokens.isEmpty) continue;
    groups.add(
      tokens.map((token) => '"${token.replaceAll('"', '""')}"').join(' AND '),
    );
  }
  if (groups.isEmpty) return null;
  return groups.map((group) => '($group)').join(' AND ');
}

/// 查询词的"原始字符串"清单，用于高亮与命中片段（比 token 更适合展示）。
List<String> queryHighlightTerms(String query) {
  return query
      .split(RegExp(r'\s+'))
      .map((term) => term.trim())
      .where((term) => term.isNotEmpty)
      .toList(growable: false);
}
