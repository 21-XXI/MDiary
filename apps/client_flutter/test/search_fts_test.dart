@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/bigram.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/data/entry_repository.dart';
import 'package:mdiary/data/search_index.dart';
import 'package:mdiary/data/tag_repository.dart';
import 'package:sqlite3/open.dart';

/// 检索升级：二元切分 + FTS5 索引的一致性、排序与自愈。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late AppDatabase db;
  late EntryRepository entries;
  late TagRepository tags;

  setUp(() {
    db = AppDatabase.inMemory();
    entries = EntryRepository(db);
    tags = TagRepository(db);
  });

  tearDown(() => db.dispose());

  test('切分：中文出单字+二字，拉丁出整词', () {
    expect(bigramIndexText('杭州'), '杭 杭州 州');
    expect(bigramIndexText('Django 框架'), 'django 框 框架 架');
    expect(bigramIndexText('，。！'), '');
    expect(bigramQueryTokens('杭州'), <String>['杭州']);
    expect(bigramQueryTokens('雨'), <String>['雨']);
    expect(bigramQueryTokens('Django'), <String>['django']);
    expect(bigramQueryTokens('雨,杭州'), <String>['雨', '杭州']);
    expect(buildFtsMatchExpression('   '), isNull);
    expect(buildFtsMatchExpression('杭州 下雨'), '("杭州") AND ("下雨")');
  });

  test('中文子串与跨词命中；拉丁按整词不按前缀', () {
    final a = entries.create(deviceId: 'dev', body: '今天杭州下雨了');
    final b = entries.create(deviceId: 'dev', body: '北京晴天');
    final c = entries.create(deviceId: 'dev', body: '用 django 写日记');

    List<String> ids(String keyword) =>
        entries.query(keyword: keyword).map((e) => e.id).toList();

    expect(ids('杭州'), <String>[a.id]);
    expect(ids('州下'), <String>[a.id], reason: '跨词相邻二字也能命中');
    expect(ids('雨'), <String>[a.id], reason: '单字兜底');
    expect(ids('上海'), isEmpty);
    expect(ids('django'), <String>[c.id]);
    expect(ids('Django'), <String>[c.id], reason: '拉丁忽略大小写');
    expect(
      ids('djan'),
      <String>[c.id],
      reason: '整词不命中时由 LIKE 兜底，前缀也能被宽容召回',
    );
    expect(ids('晴天'), <String>[b.id]);
  });

  test('标题命中排在正文命中之前', () {
    final bodyHit = entries.create(deviceId: 'dev', body: '杭州的雨');
    final titleHit = entries.create(deviceId: 'dev', title: '杭州', body: '别的');
    final result = entries.query(keyword: '杭州');
    expect(result.map((e) => e.id).toList(), <String>[titleHit.id, bodyHit.id]);
  });

  test('写入 / 改名 / 标签变动都会同步索引', () {
    final entry = entries.create(deviceId: 'dev', body: '海边旅行');
    expect(entries.query(keyword: '海边').single.id, entry.id);

    entries.saveContent(entry.id, body: '改成爬山');
    expect(entries.query(keyword: '海边'), isEmpty);
    expect(entries.query(keyword: '爬山').single.id, entry.id);

    tags.setTags(entry.id, <String>['露营', '周末']);
    expect(entries.query(keyword: '露营').single.id, entry.id);
    // 走标签过滤入口同样能查到
    expect(entries.query(tag: '周末').single.id, entry.id);

    tags.rename('露营', '野营');
    expect(entries.query(keyword: '露营'), isEmpty);
    expect(entries.query(keyword: '野营').single.id, entry.id);

    tags.remove('野营');
    expect(entries.query(keyword: '野营'), isEmpty);
    expect(entries.query(keyword: '爬山').single.id, entry.id);
  });

  test('回收站里的日记不出现在正常搜索结果，回收站搜索仍能命中', () {
    final entry = entries.create(deviceId: 'dev', body: '要删掉的秘密');
    entries.softDelete(entry.id);
    expect(entries.query(keyword: '秘密'), isEmpty);
    expect(entries.query(keyword: '秘密', deleted: true).single.id, entry.id);

    entries.restore(entry.id);
    expect(entries.query(keyword: '秘密').single.id, entry.id);

    entries.softDelete(entry.id);
    entries.purge(entry.id);
    expect(entries.query(keyword: '秘密', deleted: true), isEmpty);
    // 物理删除后索引里也不留 id
    final hits = SearchIndex(db).searchIds('秘密');
    expect(hits, isEmpty);
  }, skip: skip);

  test('索引与条目数不一致时 ensureFresh 会整体重建', () {
    final a = entries.create(deviceId: 'dev', body: '第一篇内容');
    entries.create(deviceId: 'dev', body: '第二篇内容');
    db.raw.execute('DELETE FROM entry_fts');
    expect(entries.searchIndex.searchIds('第一篇'), isEmpty, reason: '索引被清空');
    // 检索本身有 LIKE 兜底，所以用户视角仍然查得到 —— 自愈是为了排序与相关度不丢。
    expect(entries.query(keyword: '第一篇'), hasLength(1));

    entries.searchIndex.ensureFresh();
    expect(entries.searchIndex.searchIds('第一篇'), <String>[a.id]);
    expect(entries.query(keyword: '第二篇'), hasLength(1));
  }, skip: skip);
}

String? _locateSqlite3() {
  final fromEnv = Platform.environment['MDIARY_SQLITE_DLL'];
  if (fromEnv != null && File(fromEnv).existsSync()) return fromEnv;
  for (final candidate in <String>[
    'build/windows/x64/runner/Release/sqlite3.dll',
    'build/windows/x64/runner/Debug/sqlite3.dll',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }
  return null;
}
