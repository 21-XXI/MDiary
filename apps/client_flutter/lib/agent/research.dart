import 'dart:io';

import 'package:path/path.dart' as p;

import '../rag/web_tools.dart';

/// 一篇待落盘的材料（搜索结果的正文或摘要）。
class MaterialDraft {
  const MaterialDraft({
    required this.title,
    required this.url,
    required this.fileName,
    required this.text,
    this.note = '',
    this.snippet = '',
  });

  final String title;
  final String url;
  final String fileName;
  final String text;

  /// 抓正文失败等提示；空表示正常。
  final String note;
  final String snippet;

  int get chars => text.length;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'url': url,
    'file_name': fileName,
    'chars': chars,
    'text': text,
    if (note.isNotEmpty) 'note': note,
    if (snippet.isNotEmpty) 'snippet': snippet,
  };

  factory MaterialDraft.fromJson(Map<String, Object?> json) => MaterialDraft(
    title: '${json['title'] ?? ''}',
    url: '${json['url'] ?? ''}',
    fileName: '${json['file_name'] ?? ''}',
    text: '${json['text'] ?? ''}',
    note: '${json['note'] ?? ''}',
    snippet: '${json['snippet'] ?? ''}',
  );
}

typedef ResearchSearch = Future<List<WebSearchHit>> Function(
  String query, {
  int k,
});
typedef ResearchFetch = Future<String> Function(String url, {int maxChars});

/// 「找资料」流水线：搜索 → 抓正文 → 组成带来源头的 .md 草稿。
///
/// **只产出草稿，不写盘**；写盘由界面在用户确认、且目录已授权后调 [write]。
class ResearchService {
  ResearchService({
    ResearchSearch? search,
    ResearchFetch? fetch,
    DateTime Function()? clock,
  }) : _search = search ?? searchWeb,
       _fetch = fetch ?? fetchWebText,
       _clock = clock ?? DateTime.now;

  final ResearchSearch _search;
  final ResearchFetch _fetch;
  final DateTime Function() _clock;

  Future<List<MaterialDraft>> collect(
    String topic, {
    int k = 5,
    int perDocChars = 4000,
  }) async {
    final hits = await _search(topic.trim(), k: k);
    final drafts = <MaterialDraft>[];
    final used = <String>{};
    for (final hit in hits) {
      if (drafts.length >= k) break;
      if (hit.url.isEmpty || !used.add(hit.url)) continue;
      var body = '';
      var note = '';
      try {
        body = await _fetch(hit.url, maxChars: perDocChars);
      } on Object catch (error) {
        body = hit.snippet;
        note = '正文抓取失败（$error），以下是搜索摘要';
      }
      if (body.trim().isEmpty) {
        body = hit.snippet;
        note = '页面没有可读正文，以下是搜索摘要';
      }
      if (body.trim().isEmpty) continue;
      final index = drafts.length + 1;
      drafts.add(
        MaterialDraft(
          title: hit.title.trim().isEmpty ? '未命名资料 $index' : hit.title.trim(),
          url: hit.url,
          snippet: hit.snippet,
          fileName: safeFileName(index, hit.title),
          note: note,
          text: _compose(
            title: hit.title,
            url: hit.url,
            topic: topic,
            body: body,
            note: note,
          ),
        ),
      );
    }
    if (drafts.isEmpty) {
      throw const WebUnavailable('搜索到了结果，但都没抓到正文；换一个关键词再试');
    }
    return drafts;
  }

  /// 把草稿写到 [folder]（调用方必须先用 AgentConfig.canExportTo 校验授权）。
  Future<List<String>> write(List<MaterialDraft> drafts, String folder) async {
    final dir = Directory(folder);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final files = <String>[];
    for (final draft in drafts) {
      var name = draft.fileName;
      var file = File(p.join(dir.path, name));
      var suffix = 2;
      while (file.existsSync()) {
        name = draft.fileName.replaceFirst(
          RegExp(r'\.md$'),
          '-$suffix.md',
        );
        file = File(p.join(dir.path, name));
        suffix++;
      }
      file.writeAsStringSync(draft.text, flush: true);
      files.add(file.path);
    }
    return files;
  }

  String _compose({
    required String title,
    required String url,
    required String topic,
    required String body,
    required String note,
  }) {
    final now = _clock();
    final stamp =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
    return '# ${title.trim().isEmpty ? '学习资料' : title.trim()}\n\n'
        '> 来源：$url\n'
        '> 主题：$topic\n'
        '> 抓取：$stamp（agent）\n'
        '${note.isEmpty ? '' : '> 说明：$note\n'}'
        '\n${body.trim()}\n';
  }

  /// `01-标题.md`：去掉 Windows 非法字符、压长度（中文按字算）。
  static String safeFileName(int index, String title) {
    var clean = title
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (clean.isEmpty) clean = '资料';
    if (clean.length > 40) clean = clean.substring(0, 40).trim();
    final prefix = index.toString().padLeft(2, '0');
    return '$prefix-$clean.md';
  }
}
