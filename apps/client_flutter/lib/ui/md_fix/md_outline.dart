import 'package:flutter/material.dart';

import 'md_segments.dart';

/// 一条大纲项：标题文字 + 层级 + slug + 在分段数组里的下标。
class MdHeading {
  const MdHeading({
    required this.level,
    required this.text,
    required this.slug,
    required this.segmentIndex,
  });

  final int level;
  final String text;
  final String slug;
  final int segmentIndex;

  @override
  String toString() => 'H$level $text ($slug)';
}

/// 从分段结果里抽大纲（纯函数）。
List<MdHeading> mdHeadingsOf(List<MdSegment> segments) {
  final result = <MdHeading>[];
  final seen = <String, int>{};
  for (var i = 0; i < segments.length; i++) {
    final segment = segments[i];
    if (segment.kind != MdSegmentKind.heading) continue;
    // 空标题（刚打 `# ` 还没写内容）占一块但不上大纲，免得 TOC 出现空行。
    if ((segment.headingText ?? '').trim().isEmpty) continue;
    final base = segment.headingSlug ?? 'section';
    // 同名标题按 GitHub 规则加序号后缀，保证锚点唯一
    final count = seen.update(base, (value) => value + 1, ifAbsent: () => 0);
    final slug = count == 0 ? base : '$base-$count';
    result.add(
      MdHeading(
        level: segment.headingLevel,
        text: segment.headingText ?? '',
        slug: slug,
        segmentIndex: i,
      ),
    );
  }
  return result;
}

/// 直接从正文取大纲（TOC 面板外部调用无需先分段）。
List<MdHeading> mdHeadings(String data) => mdHeadingsOf(splitMdSegments(data));

/// 预览的跳转通道：视图 attach 自己，外部（TOC 面板 / 锚点链接）调 [jumpTo]。
class MdPreviewController extends ChangeNotifier {
  void Function(int segmentIndex)? _jump;
  List<MdHeading> _headings = const <MdHeading>[];
  int? _activeSegmentIndex;

  List<MdHeading> get headings => _headings;
  int? get activeSegmentIndex => _activeSegmentIndex;

  /// 当前所在小节（滚到哪个标题就算哪个）。
  MdHeading? get activeHeading {
    final index = _activeSegmentIndex;
    if (index == null) return null;
    MdHeading? found;
    for (final heading in _headings) {
      if (heading.segmentIndex <= index) {
        found = heading;
      } else {
        break;
      }
    }
    return found;
  }

  void attach(void Function(int segmentIndex) jump) => _jump = jump;

  void detach() => _jump = null;

  void updateHeadings(List<MdHeading> headings) {
    _headings = headings;
    notifyListeners();
  }

  void updateActive(int? segmentIndex) {
    if (_activeSegmentIndex == segmentIndex) return;
    _activeSegmentIndex = segmentIndex;
    notifyListeners();
  }

  /// 按标题文字或 slug 跳转；成功返回 true。
  bool jumpToSlug(String rawSlug) {
    final slug = _normalize(rawSlug);
    if (slug.isEmpty) return false;
    for (final heading in _headings) {
      if (heading.slug == slug) {
        _jump?.call(heading.segmentIndex);
        return true;
      }
    }
    // 退化匹配：URL 编码、大小写、空格/连字符差异
    for (final heading in _headings) {
      if (_normalize(heading.text) == slug) {
        _jump?.call(heading.segmentIndex);
        return true;
      }
    }
    return false;
  }

  static String _normalize(String input) {
    var value = input.trim();
    if (value.startsWith('#')) value = value.substring(1);
    try {
      value = Uri.decodeComponent(value);
    } on ArgumentError {
      // 保留原串
    }
    return mdSlugify(value.replaceAll('%20', ' '));
  }
}

/// 大纲面板：点条目跳转，当前小节高亮。可选折叠。
class MdTocPanel extends StatelessWidget {
  const MdTocPanel({
    super.key,
    required this.controller,
    this.width = 210,
    this.padding = const EdgeInsets.fromLTRB(8, 8, 12, 8),
  });

  final MdPreviewController controller;
  final double width;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SizedBox(
      width: width,
      child: AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final headings = controller.headings;
          final active = controller.activeHeading;
          return Container(
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
              border: Border(
                left: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
                  child: Row(
                    children: <Widget>[
                      Icon(Icons.toc, size: 15, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Text(
                        '大纲',
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${headings.length}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: headings.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            '还没有标题',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.only(bottom: 12),
                          itemCount: headings.length,
                          itemBuilder: (context, index) {
                            final heading = headings[index];
                            final isActive = active != null &&
                                active.segmentIndex == heading.segmentIndex;
                            return InkWell(
                              onTap: () => controller.jumpToSlug(heading.slug),
                              child: Container(
                                padding: EdgeInsets.fromLTRB(
                                  12.0 + (heading.level - 1).clamp(0, 4) * 8,
                                  4,
                                  8,
                                  4,
                                ),
                                decoration: isActive
                                    ? BoxDecoration(
                                        color: scheme.primaryContainer
                                            .withValues(alpha: 0.55),
                                        border: Border(
                                          left: BorderSide(
                                            color: scheme.primary,
                                            width: 2,
                                          ),
                                        ),
                                      )
                                    : null,
                                child: Text(
                                  heading.text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight: isActive
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                    color: isActive
                                        ? scheme.onPrimaryContainer
                                        : scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 标题渲染样式：与 [mdFixStyleSheet] 的 h1–h6 保持一致。
TextStyle mdHeadingStyle(BuildContext context, int level) {
  final theme = Theme.of(context);
  final base = theme.textTheme;
  return switch (level) {
    1 => base.headlineSmall?.copyWith(fontWeight: FontWeight.w700, height: 1.5) ??
        const TextStyle(fontWeight: FontWeight.w700),
    2 => base.titleLarge?.copyWith(fontWeight: FontWeight.w700, height: 1.5) ??
        const TextStyle(fontWeight: FontWeight.w700),
    3 => base.titleMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.5) ??
        const TextStyle(fontWeight: FontWeight.w600),
    4 => base.titleSmall?.copyWith(fontWeight: FontWeight.w600, height: 1.5) ??
        const TextStyle(fontWeight: FontWeight.w600),
    _ => base.bodyLarge?.copyWith(fontWeight: FontWeight.w600, height: 1.5) ??
        const TextStyle(fontWeight: FontWeight.w600),
  };
}
