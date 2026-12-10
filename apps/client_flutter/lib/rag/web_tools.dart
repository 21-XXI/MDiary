import 'dart:convert';
import 'dart:io';

/// 一条搜索结果。
class WebSearchHit {
  const WebSearchHit({
    required this.title,
    required this.url,
    this.snippet = '',
  });

  final String title;
  final String url;
  final String snippet;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'url': url,
    'snippet': snippet,
  };
}

/// 联网不可用（网络、地区限制、全部搜索源失败）。
class WebUnavailable implements Exception {
  const WebUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 搜索：先 cn.bing.com 的 RSS（国内可达、结构稳定），失败再退回 DuckDuckGo HTML。
///
/// 之前只有 DDG HTML：国内直接连不上（实测 000），MCP 的 web_search 等于摆设。
///
/// **多词中文要拆**：Bing RSS 对「傅里叶变换 直观理解」这种带空格的中文查询会退化，
/// 只按第一个字（「傅」）返回字典页。所以先用最长的词搜，再补整句、合并去重。
Future<List<WebSearchHit>> searchWeb(String query, {int k = 8}) async {
  final text = query.trim();
  if (text.isEmpty) throw const WebUnavailable('搜索词为空');
  final errors = <String>[];

  final merged = <String, WebSearchHit>{};
  for (final term in searchQueryPlan(text)) {
    try {
      final xml = await _get(
        Uri.parse(
          'https://cn.bing.com/search?q=${Uri.encodeQueryComponent(term)}'
          '&format=rss&mkt=zh-CN',
        ),
      );
      final hits = parseBingRss(xml);
      if (hits.isEmpty) {
        errors.add('Bing「$term」返回 0 条');
        continue;
      }
      if (!looksRelevant(hits, text)) {
        errors.add('Bing「$term」结果不相关');
        continue;
      }
      for (final hit in hits) {
        merged.putIfAbsent(hit.url, () => hit);
      }
      if (merged.length >= k) break;
    } on Object catch (error) {
      errors.add('Bing「$term」：$error');
    }
  }
  if (merged.isNotEmpty) return merged.values.take(k).toList();

  try {
    final html = await _get(
      Uri.parse(
        'https://html.duckduckgo.com/html/?q=${Uri.encodeQueryComponent(text)}',
      ),
    );
    final hits = parseDuckDuckGo(html);
    if (hits.isNotEmpty) return hits.take(k).toList();
    errors.add('DuckDuckGo 返回 0 条');
  } on Object catch (error) {
    errors.add('DuckDuckGo：$error');
  }

  throw WebUnavailable('联网搜索失败（${errors.join('；')}）。可以先用 /计划 <本地资料目录>');
}

/// 搜索词计划：中文多词查询时先搜最长的词（≥3 字），再补整句。
///
/// 纯英文/单词查询原样返回，避免把 `python list comprehension` 拆成单个词。
List<String> searchQueryPlan(String query) {
  final text = query.trim();
  if (text.isEmpty) return const <String>[];
  final tokens = text
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList();
  if (tokens.length < 2 || !_hasCjk(text)) return <String>[text];
  final cjk = tokens.where(_hasCjk).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final plan = <String>[];
  if (cjk.isNotEmpty && cjk.first.length >= 3) plan.add(cjk.first);
  if (!plan.contains(text)) plan.add(text);
  return plan;
}

/// 结果是否像「真的搜到了」：前三条里至少有一条标题/摘要含查询中的某个词。
///
/// Bing RSS 偶尔会返回完全无关的内容（见 [searchWeb] 注释），必须挡掉。
bool looksRelevant(List<WebSearchHit> hits, String query) {
  if (hits.isEmpty) return false;
  final tokens = query
      .split(RegExp(r'\s+'))
      .where((token) => token.length >= 2)
      .toList();
  if (tokens.isEmpty) return true;
  for (final hit in hits.take(3)) {
    final blob = '${hit.title} ${hit.snippet}';
    for (final token in tokens) {
      if (blob.contains(token)) return true;
    }
  }
  return false;
}

bool _hasCjk(String text) => RegExp(r'[\u4e00-\u9fa5]').hasMatch(text);

/// 正文少于这个字数就当「没抓到」（反爬页、登录墙常只剩站名）。
const int _minBodyChars = 120;

/// 抓网页正文：只允许 http/https，限 2 MB / [maxChars] 字，脚本样式全 strip。
Future<String> fetchWebText(String url, {int maxChars = 6000}) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    throw const WebUnavailable('只支持 http/https 链接');
  }
  final body = await _get(uri, maxBytes: 2 * 1024 * 1024);
  final text = htmlToText(body);
  if (text.trim().isEmpty) {
    throw const WebUnavailable('页面没有可读正文（可能需要登录或只有脚本）');
  }
  if (text.trim().length < _minBodyChars) {
    // 百度百科等站点对抓取只回站名，别把「百度百科」4 个字当成正文。
    throw const WebUnavailable('正文太短（多为反爬或登录墙），改用搜索摘要');
  }
  // JS 单页应用抓下来常只剩标题重复（如「动手学深度学习」刷屏），按段落数再挡一次。
  final paragraphs = text
      .split('\n')
      .where((line) => line.trim().length >= 20)
      .length;
  if (paragraphs < 2) {
    throw const WebUnavailable('正文像是脚本渲染的空壳（只有标题重复），改用搜索摘要');
  }
  return text.length <= maxChars ? text : '${text.substring(0, maxChars)}…';
}

Future<String> _get(Uri uri, {int maxBytes = 512 * 1024}) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    final request = await client.getUrl(uri);
    request.headers.set(
      'User-Agent',
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120.0 Safari/537.36',
    );
    request.headers.set('Accept-Language', 'zh-CN,zh;q=0.9,en;q=0.6');
    final response = await request.close().timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      await response.drain<void>();
      throw WebUnavailable('HTTP ${response.statusCode}');
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
      if (bytes.length >= maxBytes) break;
    }
    return utf8.decode(bytes, allowMalformed: true);
  } on SocketException catch (error) {
    throw WebUnavailable('连不上：${error.message}');
  } finally {
    client.close(force: true);
  }
}

/// 解析 Bing RSS：`<item><title/><link/><description/>`。
List<WebSearchHit> parseBingRss(String xml) {
  final out = <WebSearchHit>[];
  for (final match in RegExp(
    r'<item>([\s\S]*?)</item>',
    caseSensitive: false,
  ).allMatches(xml)) {
    final block = match.group(1)!;
    final title = _tag(block, 'title');
    final link = _tag(block, 'link');
    if (title.isEmpty || link.isEmpty) continue;
    out.add(
      WebSearchHit(
        title: _clean(title),
        url: _clean(link),
        snippet: _clean(_tag(block, 'description')),
      ),
    );
  }
  return out;
}

/// 解析 DuckDuckGo HTML 结果（标题/直链/摘要），最多 8 条。
List<WebSearchHit> parseDuckDuckGo(String html) {
  final out = <WebSearchHit>[];
  final pattern = RegExp(
    r'<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>'
    r'[\s\S]*?class="result__snippet"[^>]*>([\s\S]*?)</a>',
    caseSensitive: false,
  );
  for (final match in pattern.allMatches(html)) {
    var url = _clean(match.group(1)!);
    final uddg = Uri.tryParse(url)?.queryParameters['uddg'];
    if (uddg != null && uddg.isNotEmpty) url = uddg;
    out.add(
      WebSearchHit(
        title: _clean(match.group(2)!),
        url: url,
        snippet: _clean(match.group(3)!),
      ),
    );
    if (out.length >= 8) break;
  }
  return out;
}

/// HTML → 纯文本：去 script/style/注释与标签，压空白，保留段落换行。
String htmlToText(String html) {
  var text = html
      .replaceAll(RegExp(r'<script[\s\S]*?</script>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<style[\s\S]*?</style>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<noscript[\s\S]*?</noscript>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<!--[\s\S]*?-->'), ' ');
  text = text.replaceAll(
    RegExp(r'</(p|div|li|h[1-6]|tr|section|article|br)>', caseSensitive: false),
    '\n',
  );
  text = text
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), ' ');
  text = _decodeEntities(text);
  final lines = <String>[];
  for (final raw in text.split('\n')) {
    final line = raw.replaceAll(RegExp(r'[ \t\u00a0]+'), ' ').trim();
    if (line.isEmpty) continue;
    lines.add(line);
  }
  return lines.join('\n');
}

String _tag(String block, String name) {
  final cdata = RegExp(
    '<$name>\\s*<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>\\s*</$name>',
    caseSensitive: false,
  ).firstMatch(block);
  if (cdata != null) return cdata.group(1)!.trim();
  final plain = RegExp(
    '<$name>([\\s\\S]*?)</$name>',
    caseSensitive: false,
  ).firstMatch(block);
  return plain?.group(1)?.trim() ?? '';
}

String _clean(String value) => _decodeEntities(value.replaceAll(RegExp(r'<[^>]+>'), ' '))
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String _decodeEntities(String text) => text
    .replaceAll('&amp;', '&')
    .replaceAll('&lt;', '<')
    .replaceAll('&gt;', '>')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll('&#x27;', "'")
    .replaceAll('&nbsp;', ' ')
    .replaceAllMapped(RegExp(r'&#(\d+);'), (match) {
      final code = int.tryParse(match.group(1)!);
      return code == null ? match.group(0)! : String.fromCharCode(code);
    })
    .replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (match) {
      final code = int.tryParse(match.group(1)!, radix: 16);
      return code == null ? match.group(0)! : String.fromCharCode(code);
    });
