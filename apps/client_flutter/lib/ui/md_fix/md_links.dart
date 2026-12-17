/// wiki 链接与反链的纯逻辑层（不碰数据库，可单测）。
///
/// 补齐 Obsidian 语义里最核心的一条：`[[slug]]` 是**库级**引用，不是「本篇子笔记」。
/// 这里只做「从正文抽链接 / 建反链索引 / 改名重接线」三件事；
/// 落库（`note_link` 表）在 `md_link_store.dart`，两者可以分开接。
library;

import 'md_segments.dart';

/// 一条从正文里抽出来的链接。
class MdLinkRef {
  const MdLinkRef({
    required this.kind,
    required this.target,
    required this.ordinal,
    this.heading,
    this.alias,
    this.excerpt = '',
    this.raw = '',
  });

  /// wiki（`[[a]]`）/ embed（`![[a]]`）/ note（`[x](a.md)`）/ anchor（`[[#小节]]`）。
  final MdLinkKind kind;

  /// 目标 slug；anchor 类型时为空串。
  final String target;
  final String? heading;
  final String? alias;

  /// 出现位置（按出现顺序编号，便于定位与 diff）。
  final int ordinal;

  /// 所在行（截断 80 字），反链面板做预览用。
  final String excerpt;
  final String raw;

  bool get isInternal => kind == MdLinkKind.anchor;
}

enum MdLinkKind { wiki, embed, note, anchor }

final RegExp _wikiPattern = RegExp(r'(!?)\[\[([^\[\]\n]+)\]\]');

/// 附件组引用前缀：`[[组:名]]` 在当前日记的附件组内解析，不进库级反链。
const String attachmentGroupPrefix = '组:';
final RegExp _mdLinkPattern = RegExp(
  r'\[([^\]\n]*)\]\(\s*([^)\s]+?)\s*(?:"[^"]*")?\s*\)',
);
final RegExp _inlineCode = RegExp(r'`[^`\n]*`');

/// 从正文里抽所有 wiki / 嵌入 / 本地 md 链接。
///
/// 代码块与行内代码里的内容不算链接（靠分段器与行内码剥离保证）。
List<MdLinkRef> extractMdLinks(String body) {
  final result = <MdLinkRef>[];
  var ordinal = 0;
  for (final segment in splitMdSegments(body)) {
    if (segment.kind != MdSegmentKind.text) continue;
    final text = (segment.text ?? '').replaceAll(_inlineCode, '');
    if (!text.contains('[[') && !text.contains('](')) continue;
    for (final line in text.split('\n')) {
      final trimmedLine = line.trim();
      if (trimmedLine.isEmpty) continue;
      final excerpt = trimmedLine.length <= 80
          ? trimmedLine
          : '${trimmedLine.substring(0, 80)}…';

      for (final match in _wikiPattern.allMatches(line)) {
        final bang = match.group(1) == '!';
        final inner = (match.group(2) ?? '').trim();
        if (inner.isEmpty) continue;
        // 附件组引用在本篇内解析，不入库级链接/反链索引。
        if (inner.startsWith(attachmentGroupPrefix)) continue;
        var target = inner;
        String? alias;
        final pipe = inner.indexOf('|');
        if (pipe >= 0) {
          target = inner.substring(0, pipe).trim();
          final shown = inner.substring(pipe + 1).trim();
          if (shown.isNotEmpty) alias = shown;
        }
        String? heading;
        final hash = target.indexOf('#');
        if (hash >= 0) {
          heading = target.substring(hash + 1).trim();
          target = target.substring(0, hash).trim();
        }
        if (heading != null && heading.isEmpty) heading = null;
        final isAnchor = target.isEmpty && heading != null;
        result.add(
          MdLinkRef(
            kind: isAnchor
                ? MdLinkKind.anchor
                : (bang ? MdLinkKind.embed : MdLinkKind.wiki),
            target: target,
            heading: heading,
            alias: alias,
            ordinal: ordinal++,
            excerpt: excerpt,
            raw: match.group(0)!,
          ),
        );
      }

      for (final match in _mdLinkPattern.allMatches(line)) {
        final href = (match.group(2) ?? '').trim();
        if (href.startsWith('#')) continue; // 页内锚点交给预览自己处理
        if (!_looksLikeNoteHref(href)) continue;
        result.add(
          MdLinkRef(
            kind: MdLinkKind.note,
            target: noteSlugOf(href),
            ordinal: ordinal++,
            excerpt: excerpt,
            raw: match.group(0)!,
          ),
        );
      }
    }
  }
  return result;
}

bool _looksLikeNoteHref(String href) {
  final lower = href.toLowerCase();
  if (lower.startsWith('http://') ||
      lower.startsWith('https://') ||
      lower.startsWith('mailto:') ||
      lower.startsWith('data:') ||
      lower.startsWith('assets/')) {
    return false;
  }
  return lower.endsWith('.md');
}

/// `folder/我的笔记.md` → `我的笔记`（与 [noteSlug] 同口径）。
String noteSlugOf(String href) {
  var value = href.replaceAll('\\', '/');
  final slash = value.lastIndexOf('/');
  if (slash >= 0) value = value.substring(slash + 1);
  final dot = value.lastIndexOf('.');
  if (dot > 0) value = value.substring(0, dot);
  try {
    value = Uri.decodeComponent(value);
  } on ArgumentError {
    // 保留原串
  }
  return normalizeSlug(value);
}

/// 文件名 / 标题 → slug：空白与非法字符归一为 `-`，保留中文。
String normalizeSlug(String value) {
  final cleaned = value
      .trim()
      .replaceAll(RegExp(r'[\s\\/:*?"<>|#\[\]]+'), '-')
      .replaceAll(RegExp(r'-{2,}'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return cleaned.isEmpty ? 'note' : cleaned;
}

/// 一篇可被引用的文档（主笔记或子笔记）。
class MdNoteDoc {
  const MdNoteDoc({
    required this.key,
    required this.slug,
    required this.title,
    required this.body,
    this.entryId,
    this.isAttachment = false,
  });

  /// 唯一键（entry_id 或 attachment_id）。
  final String key;
  final String slug;
  final String title;
  final String body;
  final String? entryId;

  /// true 表示这是「子笔记」（附件里的 .md）。
  final bool isAttachment;
}

/// 反链索引：内存版，适合「打开一篇笔记时算它的反链」。
class MdBacklinkIndex {
  MdBacklinkIndex(Iterable<MdNoteDoc> docs) {
    for (final doc in docs) {
      _docs[doc.key] = doc;
      _bySlug.putIfAbsent(doc.slug, () => <String>[]).add(doc.key);
      for (final link in extractMdLinks(doc.body)) {
        if (link.isInternal) continue;
        _forward.putIfAbsent(doc.key, () => <MdLinkRef>[]).add(link);
        _backward.putIfAbsent(link.target, () => <String>{});
        _backward[link.target]!.add(doc.key);
      }
    }
  }

  final Map<String, MdNoteDoc> _docs = <String, MdNoteDoc>{};
  final Map<String, List<String>> _bySlug = <String, List<String>>{};
  final Map<String, List<MdLinkRef>> _forward = <String, List<MdLinkRef>>{};
  final Map<String, Set<String>> _backward = <String, Set<String>>{};

  MdNoteDoc? docOf(String key) => _docs[key];

  /// 某篇的正面链接。
  List<MdLinkRef> forwardLinks(String key) =>
      List<MdLinkRef>.unmodifiable(_forward[key] ?? const <MdLinkRef>[]);

  /// 谁引用了这个 slug（返回引用者的文档，去重、跳过自引用）。
  List<MdNoteDoc> backlinksOf(String slug, {String? excludeKey}) {
    final keys = _backward[normalizeSlug(slug)] ?? const <String>{};
    return <MdNoteDoc>[
      for (final key in keys)
        if (key != excludeKey && _docs[key] != null) _docs[key]!,
    ];
  }

  /// 反链条目（带摘录与位置），反链面板直接渲染。
  List<MdBacklinkHit> backlinkHits(String slug, {String? excludeKey}) {
    final normalized = normalizeSlug(slug);
    final hits = <MdBacklinkHit>[];
    for (final entry in _forward.entries) {
      if (entry.key == excludeKey) continue;
      final doc = _docs[entry.key];
      if (doc == null) continue;
      for (final link in entry.value) {
        if (link.target != normalized) continue;
        hits.add(MdBacklinkHit(doc: doc, link: link));
      }
    }
    hits.sort((a, b) => a.link.ordinal.compareTo(b.link.ordinal));
    return hits;
  }

  /// 引用了不存在目标的 slug（断链），Obsidian 里会显示为待创建笔记。
  Set<String> get brokenTargets => <String>{
    for (final slug in _backward.keys)
      if (!_bySlug.containsKey(slug)) slug,
  };

  /// 没有任何入链的文档。
  List<MdNoteDoc> orphans() => <MdNoteDoc>[
    for (final doc in _docs.values)
      if ((_backward[doc.slug] ?? const <String>{}).isEmpty) doc,
  ];
}

/// 反链面板的一行。
class MdBacklinkHit {
  const MdBacklinkHit({required this.doc, required this.link});
  final MdNoteDoc doc;
  final MdLinkRef link;
}

/// 改名重接线：把正文里指向 [oldSlug] 的引用改成 [newSlug]，代码块内不动。
///
/// `[[old]]`、`[[old|别名]]`、`[[old#小节]]`、`![[old]]` 都会改；
/// `[[older]]` 这种前缀相同的不会被误伤（靠 next 字符判定）。
String rewriteMdSlugRefs(String body, String oldSlug, String newSlug) {
  final from = normalizeSlug(oldSlug);
  final to = normalizeSlug(newSlug);
  if (from == to || from.isEmpty) return body;
  final pattern = RegExp(r'(!?\[\[)' + RegExp.escape(from) + r'(?=[\]|#])');
  final lines = body.split('\n');
  final out = <String>[];
  FenceInfo? fence;
  for (final line in lines) {
    if (fence != null) {
      if (fenceCloseOf(line, fence)) fence = null;
      out.add(line);
      continue;
    }
    final open = fenceOpenOf(line);
    if (open != null) {
      fence = open;
      out.add(line);
      continue;
    }
    out.add(line.replaceAllMapped(pattern, (match) => '${match.group(1)}$to'));
  }
  return out.join('\n');
}

/// 一篇文档里所有「指向 [slug] 的引用」所在行号（1 起），跳转定位用。
List<int> mdRefLines(String body, String slug) {
  final target = normalizeSlug(slug);
  final pattern = RegExp(r'\[\[(?:' + RegExp.escape(target) + r')(?=[\]|#])');
  final result = <int>[];
  final lines = body.split('\n');
  FenceInfo? fence;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (fence != null) {
      if (fenceCloseOf(line, fence)) fence = null;
      continue;
    }
    final open = fenceOpenOf(line);
    if (open != null) {
      fence = open;
      continue;
    }
    if (pattern.hasMatch(line)) result.add(i + 1);
  }
  return result;
}
