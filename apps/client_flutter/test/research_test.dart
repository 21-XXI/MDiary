import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:mdiary/agent/research.dart';
import 'package:mdiary/rag/web_tools.dart';

const _bingRss = '''
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0"><channel>
<item>
  <title>傅里叶变换 - 维基百科</title>
  <link>https://example.org/fourier</link>
  <description>傅里叶变换把信号从时域变到频域 &amp; 反过来。</description>
</item>
<item>
  <title><![CDATA[直观理解傅里叶变换 - 知乎]]></title>
  <link>https://zhuanlan.zhihu.com/p/123456</link>
  <description><![CDATA[用<em>旋转</em>的圆来解释。]]></description>
</item>
<item>
  <title>没有链接的条目</title>
  <description>应被跳过</description>
</item>
</channel></rss>
''';

void main() {
  group('web_tools', () {
    test('parseBingRss 解析标题/链接/摘要并跳过缺链接条目', () {
      final hits = parseBingRss(_bingRss);
      expect(hits, hasLength(2));
      expect(hits.first.title, contains('傅里叶变换'));
      expect(hits.first.url, startsWith('https://example.org/'));
      expect(hits.first.snippet, contains('&'));
      expect(hits[1].title, '直观理解傅里叶变换 - 知乎');
      expect(hits[1].snippet, isNot(contains('<em>')));
    });

    test('parseBingRss 对空串/坏 XML 返回空表', () {
      expect(parseBingRss(''), isEmpty);
      expect(parseBingRss('<html>nope</html>'), isEmpty);
    });

    test('parseDuckDuckGo 解 uddg 跳转链并取摘要', () {
      const html = '''
<div class="result">
  <a class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fa&amp;rut=x">示例 A</a>
  <a class="result__snippet">这是 A 的摘要</a>
</div>
''';
      final hits = parseDuckDuckGo(html);
      expect(hits, hasLength(1));
      expect(hits.single.url, 'https://example.com/a');
      expect(hits.single.snippet, '这是 A 的摘要');
    });

    test('htmlToText 去脚本样式、保留段落、解实体', () {
      const html = '''
<html><head><style>body{color:red}</style>
<script>var a = 1 < 2;</script></head>
<body><h1>标题</h1><p>第一段&amp;内容</p><p>第二段&nbsp;尾巴</p>
<!-- 注释 --><div> <span>嵌套</span> 文本</div></body></html>
''';
      final text = htmlToText(html);
      expect(text, isNot(contains('color:red')));
      expect(text, isNot(contains('var a')));
      expect(text, isNot(contains('注释')));
      expect(text, contains('标题'));
      expect(text, contains('第一段&内容'));
      expect(text.split('\n'), contains('嵌套 文本'));
    });

    test('searchQueryPlan：中文多词先搜最长的词，英文/单词原样', () {
      expect(searchQueryPlan('傅里叶变换 直观理解'), <String>[
        '傅里叶变换',
        '傅里叶变换 直观理解',
      ]);
      expect(searchQueryPlan('python list comprehension'), <String>[
        'python list comprehension',
      ]);
      expect(searchQueryPlan('傅里叶变换'), <String>['傅里叶变换']);
      expect(searchQueryPlan('  '), isEmpty);
      // 词都很短（<3 字）时不拆，避免拿「入门」这种泛词去搜
      expect(searchQueryPlan('入门 路线'), <String>['入门 路线']);
    });

    test('looksRelevant：挡掉 Bing 按首字返回的无关结果', () {
      const junk = <WebSearchHit>[
        WebSearchHit(
          title: '傅（汉语文字）_百度百科',
          url: 'https://example.com/fu',
          snippet: '此字始见于战国金文',
        ),
      ];
      const good = <WebSearchHit>[
        WebSearchHit(
          title: '最浅显易懂的傅里叶变换公式和原理',
          url: 'https://example.com/ft',
          snippet: '从时域到频域',
        ),
      ];
      expect(looksRelevant(const <WebSearchHit>[], '傅里叶变换'), isFalse);
      expect(looksRelevant(junk, '傅里叶变换 直观理解'), isFalse);
      expect(looksRelevant(good, '傅里叶变换 直观理解'), isTrue);
    });
  });

  group('ResearchService', () {
    Future<List<WebSearchHit>> fakeHits(String query, {int k = 5}) async =>
        <WebSearchHit>[
      const WebSearchHit(
        title: '文章一：概念',
        url: 'https://example.com/one',
        snippet: '一的摘要',
      ),
      const WebSearchHit(
        title: '文章二：推导',
        url: 'https://example.com/two',
        snippet: '二的摘要',
      ),
      const WebSearchHit(
        title: '文章二重复',
        url: 'https://example.com/two',
        snippet: '重复链接应去掉',
      ),
    ];

    test('collect：抓正文成功用正文，失败退摘要并标注', () async {
      final service = ResearchService(
        search: fakeHits,
        fetch: (url, {int maxChars = 6000}) async {
          if (url.endsWith('/two')) throw const WebUnavailable('HTTP 403');
          return '正文内容' * 10;
        },
        clock: () => DateTime(2026, 12, 10),
      );
      final drafts = await service.collect('傅里叶变换', k: 5);
      expect(drafts, hasLength(2));
      expect(drafts[0].note, isEmpty);
      expect(drafts[0].text, contains('> 来源：https://example.com/one'));
      expect(drafts[0].text, contains('2026-12-10'));
      expect(drafts[1].note, contains('HTTP 403'));
      expect(drafts[1].text, contains('二的摘要'));
      expect(drafts[0].fileName, '01-文章一：概念.md');
    });

    test('collect：全部失败抛 WebUnavailable', () async {
      final service = ResearchService(
        search: (q, {int k = 5}) async => const <WebSearchHit>[],
      );
      expect(
        () => service.collect('什么都没有'),
        throwsA(isA<WebUnavailable>()),
      );
    });

    test('safeFileName 去非法字符、压长度、补序号', () {
      expect(ResearchService.safeFileName(1, 'a/b:c*?"<>|d'), '01-a b c d.md');
      expect(ResearchService.safeFileName(12, ''), '12-资料.md');
      final long = '长' * 100;
      final name = ResearchService.safeFileName(3, long);
      expect(p.basenameWithoutExtension(name).length, 3 + 40);
    });

    test('write 建目录、重名加 -2', () async {
      final dir = Directory.systemTemp.createTempSync('mdiary-research-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final draft = MaterialDraft(
        title: 'A',
        url: 'https://example.com',
        fileName: '01-A.md',
        text: '# A\n\n正文',
      );
      final service = ResearchService();
      final first = await service.write(<MaterialDraft>[draft], dir.path);
      final second = await service.write(<MaterialDraft>[draft], dir.path);
      expect(File(first.single).existsSync(), isTrue);
      expect(p.basename(second.single), '01-A-2.md');
      expect(File(first.single).readAsStringSync(), contains('正文'));

      final nested = p.join(dir.path, 'sub', 'deep');
      final third = await service.write(<MaterialDraft>[draft], nested);
      expect(Directory(nested).existsSync(), isTrue);
      expect(File(third.single).existsSync(), isTrue);
    });

    test('MaterialDraft JSON 往返', () {
      const draft = MaterialDraft(
        title: 'T',
        url: 'https://e.com',
        fileName: '01-T.md',
        text: 'body',
        note: 'n',
        snippet: 's',
      );
      final back = MaterialDraft.fromJson(draft.toJson());
      expect(back.title, 'T');
      expect(back.fileName, '01-T.md');
      expect(back.note, 'n');
      expect(back.snippet, 's');
      expect(back.chars, 4);
    });
  });
}
