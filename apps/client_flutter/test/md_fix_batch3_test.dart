import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/ui/md_fix/md_link_store.dart';
import 'package:mdiary/ui/md_fix/md_links.dart';
import 'package:sqlite3/sqlite3.dart';

/// 第 3 批对照基线：库级 wiki 链接 / 反链 / 改名重接线 / note_link 索引。
void main() {
  group('抽取链接', () {
    test('wiki / 别名 / 标题 / 嵌入 / md 链接 全部抽到', () {
      const body = '''
去 [[学习笔记]] 看看
快捷方式 [[学习笔记|点这里]]
精确到小节 [[学习笔记#九月]]
嵌入 ![[学习笔记]]
也支持标准写法 [学习笔记](./sub/学习笔记.md)
''';
      final links = extractMdLinks(body);
      expect(links.length, 5);
      expect(links[0].kind, MdLinkKind.wiki);
      expect(links[0].target, '学习笔记');
      expect(links[1].alias, '点这里');
      expect(links[2].heading, '九月');
      expect(links[3].kind, MdLinkKind.embed);
      expect(links[4].kind, MdLinkKind.note);
      expect(links[4].target, '学习笔记');
    });

    test('代码块与行内代码里的链接不算', () {
      const body = '''
正文 [[真链接]]

```dart
// [[假链接]]
```

`[[也是假]]`
''';
      final links = extractMdLinks(body);
      expect(links.map((l) => l.target).toList(), <String>['真链接']);
    });

    test('纯页内锚点标记为 internal，不参与反链', () {
      const body = '跳 [[#九月]]';
      final link = extractMdLinks(body).single;
      expect(link.kind, MdLinkKind.anchor);
      expect(link.isInternal, isTrue);
      expect(link.heading, '九月');
    });

    test('网络图片 / 附件引用不算笔记链接', () {
      const body = '![图](https://a.com/x.png) ![图](assets/abc.png)';
      expect(extractMdLinks(body), isEmpty);
    });
  });

  group('slug 归一', () {
    test('中文保留、空白与标点折成连字符', () {
      expect(normalizeSlug('学习 笔记'), '学习-笔记');
      expect(normalizeSlug('a/b:c*d'), 'a-b-c-d');
      expect(normalizeSlug('  '), 'note');
    });

    test('路径 → slug', () {
      expect(noteSlugOf('./sub/学习笔记.md'), '学习笔记');
      expect(noteSlugOf('学习笔记.md'), '学习笔记');
      expect(noteSlugOf('%E5%AD%A6%E4%B9%A0.md'), '学习');
    });
  });

  group('内存反链索引', () {
    final docs = <MdNoteDoc>[
      MdNoteDoc(
        key: 'e1',
        slug: '主笔记一',
        title: '主笔记一',
        entryId: 'e1',
        body: '见 [[子笔记甲]] 与 [[子笔记乙|乙]]',
      ),
      MdNoteDoc(
        key: 'e2',
        slug: '主笔记二',
        title: '主笔记二',
        entryId: 'e2',
        body: '也引用了 [[子笔记甲#第二节]]，还有断链 [[不存在的笔记]]',
      ),
      MdNoteDoc(
        key: 'n1',
        slug: '子笔记甲',
        title: '子笔记甲',
        entryId: 'e1',
        isAttachment: true,
        body: '子笔记内容，回头链 [[主笔记一]]',
      ),
    ];
    final index = MdBacklinkIndex(docs);

    test('反链去重并带摘录', () {
      final rows = index.backlinksOf('子笔记甲');
      expect(rows.map((d) => d.key).toList(), <String>['e1', 'e2']);
      final hits = index.backlinkHits('子笔记甲');
      expect(hits.length, 2);
      expect(hits.first.link.excerpt, contains('子笔记甲'));
    });

    test('自引用被排除', () {
      expect(
        index.backlinksOf('子笔记甲', excludeKey: 'e1').map((d) => d.key),
        <String>['e2'],
      );
    });

    test('断链与孤立文档', () {
      expect(index.brokenTargets, contains('不存在的笔记'));
      expect(index.orphans().map((d) => d.slug), <String>['主笔记二']);
    });

    test('出链', () {
      expect(
        index.forwardLinks('e1').map((l) => l.target).toList(),
        <String>['子笔记甲', '子笔记乙'],
      );
    });
  });

  group('改名重接线', () {
    test('别名、标题、嵌入都改，前缀相同的不误伤', () {
      const body = '''
[[旧名]]
[[旧名|别名]]
[[旧名#小节]]
![[旧名]]
[[旧名字]] 不该动
```
[[旧名]]
```
''';
      final next = rewriteMdSlugRefs(body, '旧名', '新名');
      expect(next, contains('[[新名]]'));
      expect(next, contains('[[新名|别名]]'));
      expect(next, contains('[[新名#小节]]'));
      expect(next, contains('![[新名]]'));
      expect(next, contains('[[旧名字]]'));
      // 围栏内保持原样
      final fenced = next.split('```')[1];
      expect(fenced, contains('[[旧名]]'));
    });

    test('引用行号定位跳过代码块', () {
      const body = '第一行\n[[目标]]\n```\n[[目标]]\n```\n[[目标#节]]\n';
      expect(mdRefLines(body, '目标'), <int>[2, 6]);
    });
  });

  group('note_link 索引（内存库）', () {
    late Database db;
    late MdLinkStore store;

    setUp(() {
      db = sqlite3.openInMemory();
      db.execute(
        'CREATE TABLE entries (id TEXT PRIMARY KEY, title TEXT, entry_date INTEGER)',
      );
      db.execute(
        'CREATE TABLE attachments (id TEXT PRIMARY KEY, entry_id TEXT, '
        'sha256 TEXT, filename TEXT)',
      );
      db.execute(
        "INSERT INTO entries VALUES ('e1', '第一篇', 20261210), "
        "('e2', '第二篇', 20261209)",
      );
      db.execute(
        "INSERT INTO attachments VALUES ('a1', 'e1', 'sha1', '学习笔记.md')",
      );
      store = MdLinkStore(db);
    });

    tearDown(() => db.dispose());

    test('ensureSchema 幂等', () {
      store.ensureSchema();
      store.ensureSchema();
      final tables = db.select(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='note_link'",
      );
      expect(tables.length, 1);
    });

    test('reindexEntry 后能查到反链，重复索引不重复计数', () {
      store.reindexEntry(entryId: 'e1', body: '见 [[学习笔记]] 和 [[学习笔记#二]]');
      store.reindexEntry(entryId: 'e2', body: '也见 [[学习笔记]]');
      store.reindexEntry(entryId: 'e2', body: '也见 [[学习笔记]]'); // 重复调用
      final rows = store.backlinksOf('学习笔记');
      expect(rows.length, 2);
      final e2 = rows.firstWhere((r) => r.entryId == 'e2');
      expect(e2.hits, 1, reason: '重复索引应先删后插');
      expect(e2.entryTitle, '第二篇');
    });

    test('子笔记反链带文件名', () {
      store.reindexNote(
        entryId: 'e1',
        noteRef: 'sha1',
        body: '子笔记里引用 [[学习笔记]]',
      );
      final rows = store.backlinksOf('学习笔记');
      final noteRow = rows.firstWhere((r) => r.fromNote);
      expect(noteRow.noteFilename, '学习笔记.md');
      expect(noteRow.label, '学习笔记.md');
    });

    test('resolveSlug 子笔记优先于同名日记', () {
      db.execute("UPDATE entries SET title = '学习笔记' WHERE id = 'e2'");
      final target = store.resolveSlug('学习笔记')!;
      expect(target.isNote, isTrue);
      expect(target.attachmentId, 'a1');
      expect(store.resolveSlug('第一篇')!.isNote, isFalse);
      expect(store.resolveSlug('没有这个'), isNull);
    });

    test('renameSlug 改索引、referrerEntryIds 给批处理入口', () {
      store.reindexEntry(entryId: 'e1', body: '[[旧名]]');
      store.reindexEntry(entryId: 'e2', body: '[[旧名]]');
      expect(store.referrerEntryIds('旧名'), <String>{'e1', 'e2'});
      store.renameSlug('旧名', '新名');
      expect(store.backlinksOf('旧名'), isEmpty);
      expect(store.backlinksOf('新名').length, 2);
      expect(store.referrerEntryIds('新名'), <String>{'e1', 'e2'});
    });

    test('brokenSlugs 列出找不到目标的', () {
      store.reindexEntry(entryId: 'e1', body: '[[没有这个]] [[学习笔记]]');
      expect(store.brokenSlugs(), <String>['没有这个']);
    });

    test('deleteEntry 清掉引用方行', () {
      store.reindexEntry(entryId: 'e1', body: '[[学习笔记]]');
      store.deleteEntry('e1');
      expect(store.backlinksOf('学习笔记'), isEmpty);
    });

    test('reindexAll 全量重建', () {
      store.reindexAll(
        entries: <({String entryId, String body})>[
          (entryId: 'e1', body: '[[学习笔记]]'),
          (entryId: 'e2', body: '[[第一篇]]'),
        ],
        notes: <({String entryId, String noteRef, String body})>[
          (entryId: 'e1', noteRef: 'sha1', body: '[[第一篇]]'),
        ],
      );
      expect(store.backlinksOf('学习笔记').length, 1);
      expect(store.backlinksOf('第一篇').length, 2);
      expect(store.outgoingOf('e1').length, 2);
    });
  });
}
