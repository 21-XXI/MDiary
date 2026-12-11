import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../core/emoji.dart';
import '../../modules/module_spec.dart';
import 'md_code.dart';
import 'md_frontmatter.dart';
import 'md_image_size.dart';
import 'md_inline.dart';
import 'md_outline.dart';
import 'md_segments.dart';
import 'md_table_break.dart';
import 'md_widgets.dart';

/// 增强版预览（与 [MarkdownView] 同签名，可直接替位）。
///
/// 第 1 批：围栏感知分段、Callout、`==高亮==`、`%%注释%%`、`\$` 转义、
/// wiki 别名/标题、远程图片 + 灯箱。
/// 第 2 批：代码块独立成段并着色；标题成段 + slug；预览内锚点跳转；
/// 可选右栏大纲（[useTocPanel]）或外部传入 [controller] 自建 TOC。
class MarkdownViewPlus extends StatefulWidget {
  const MarkdownViewPlus({
    super.key,
    required this.data,
    required this.resolveLocalPath,
    this.resolveName,
    this.onOpenLink,
    this.padding = const EdgeInsets.fromLTRB(24, 16, 24, 64),
    this.emoji = const <String, String>{},
    this.onModuleChanged,
    this.onTaskToggle,
    this.resolveNote,
    this.onWikiLink,
    this.controller,
    this.scrollController,
    this.useTocPanel = false,
    this.tocWidth = 200,
    this.codeFontSize = 13,
  });

  final String data;
  final String? Function(String reference) resolveLocalPath;
  final String? Function(String reference)? resolveName;
  final void Function(String reference)? onOpenLink;
  final EdgeInsets padding;
  final Map<String, String> emoji;
  final void Function(String lang, int index, String newJson)? onModuleChanged;
  final void Function(int index, bool checked)? onTaskToggle;
  final String? Function(String slug)? resolveNote;

  /// wiki 跳转（带标题锚点时比 [onOpenLink] 多一个信息）；不传则回落 `wiki:slug`。
  final void Function(String slug, String? heading)? onWikiLink;

  /// 大纲/跳转通道；传了就自动 attach，可配 [useTocPanel] 或自己摆一个 [MdTocPanel]。
  final MdPreviewController? controller;

  /// 外部滚动控制（做「分栏同步滚动」时传同一个给编辑器侧）。
  final ScrollController? scrollController;

  /// 右侧内建大纲栏。
  final bool useTocPanel;
  final double tocWidth;
  final double codeFontSize;

  @override
  State<MarkdownViewPlus> createState() => _MarkdownViewPlusState();
}

class _MarkdownViewPlusState extends State<MarkdownViewPlus> {
  final Map<int, GlobalKey> _headingKeys = <int, GlobalKey>{};
  ScrollController? _ownScroll;
  List<MdSegment> _segments = const <MdSegment>[];
  List<MdHeading> _headings = const <MdHeading>[];

  /// 外部没传 controller 时也要有：`useTocPanel` 与页内锚点都靠它。
  final MdPreviewController _ownController = MdPreviewController();
  MdPreviewController get _controller => widget.controller ?? _ownController;

  ScrollController get _scroll => widget.scrollController ?? _ownScroll!;

  @override
  void initState() {
    super.initState();
    _ownScroll = ScrollController();
    _prepare();
    _controller.attach(_jumpToSegment);
  }

  @override
  void didUpdateWidget(covariant MarkdownViewPlus oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _controller.attach(_jumpToSegment);
    }
    _prepare();
  }

  @override
  void dispose() {
    _controller.detach();
    _ownScroll?.dispose();
    super.dispose();
  }

  void _prepare() {
    final source = applyEmoji(widget.data, widget.emoji);
    // 预览隐藏 frontmatter（与 Obsidian「属性」一致）：库里存的是正文，
    // 但外部 .md 直接粘进来时顶部会有 ---，不该显成一段横线加键值。
    final doc = parseMdFrontmatter(source);
    _segments = splitMdSegments(
      doc.rawBlock == null ? source : doc.body,
      isModuleLang: ModuleRegistry.isModuleLang,
    );
    _headings = mdHeadingsOf(_segments);
    // 大纲刷新要等一帧，避免在 build 期间通知监听者
    final controller = _controller;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      controller.updateHeadings(_headings);
    });
  }

  /// 滚动到第 [index] 段。锚点/大纲都走这里。
  ///
  /// ListView 是懒构建的，先按比例估偏移、跳过去、等这一帧建完再确认；
  /// 没建到就按已构建区间往目标方向推进，最多 8 轮。
  Future<void> _jumpToSegment(int index) async {
    if (!mounted || index < 0 || index >= _segments.length) return;
    final scroll = _scroll;
    if (!scroll.hasClients) return;
    final total = _segments.length;
    final max = scroll.position.maxScrollExtent;
    var target = total <= 1 ? 0.0 : max * index / total;
    final approx = total == 0 ? 0.0 : max / total;
    for (var attempt = 0; attempt < 8; attempt++) {
      scroll.jumpTo(target.clamp(0.0, max));
      await SchedulerBinding.instance.endOfFrame;
      if (!mounted) return;
      final headingContext = _headingKeys[index]?.currentContext;
      if (headingContext != null && headingContext.mounted) {
        await Scrollable.ensureVisible(
          headingContext,
          alignment: 0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
        _updateActive();
        return;
      }
      int? builtMin;
      int? builtMax;
      _headingKeys.forEach((i, key) {
        if (key.currentContext == null) return;
        builtMin ??= i;
        if (i > (builtMax ?? i)) builtMax = i;
      });
      if (builtMax == null) return;
      if (index > builtMax!) {
        target += (index - builtMax!) * approx;
      } else if (index < (builtMin ?? 0)) {
        target -= ((builtMin ?? 0) - index) * approx;
      }
      target = target.clamp(0.0, max);
    }
  }

  void _updateActive() {
    final controller = _controller;
    if (!mounted) return;
    final scroll = _scroll;
    if (!scroll.hasClients) return;
    var active = 0;
    var found = false;
    _headingKeys.forEach((index, key) {
      final context = key.currentContext;
      if (context == null) return;
      final box = context.findRenderObject();
      if (box is! RenderBox) return;
      final position = box.localToGlobal(Offset.zero);
      if (position.dy <= 96) {
        if (!found || index > active) {
          active = index;
          found = true;
        }
      }
    });
    controller.updateActive(found ? active : null);
  }

  /// 页内锚点 `[文字](#slug)`：命中标题就跳，跳不到交给外部（默认什么都不做）。
  void _onAnchor(String href) {
    if (_controller.jumpToSlug(href)) return;
    widget.onOpenLink?.call(href);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.data.trim().isEmpty) {
      return Center(
        child: Text(
          '还没有内容',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final body = _buildList(context);
    if (!widget.useTocPanel) return body;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(child: body),
        MdTocPanel(controller: _controller, width: widget.tocWidth),
      ],
    );
  }

  Widget _buildList(BuildContext context) {
    var taskIndex = 0;
    Widget segmentWidget(BuildContext context, int index) {
      final segment = _segments[index];
      switch (segment.kind) {
        case MdSegmentKind.text:
          return _markdownBody(
            context,
            segment.text!,
            onCheckbox: () {
              final current = taskIndex;
              taskIndex++;
              return current;
            },
          );
        case MdSegmentKind.heading:
          final key = _headingKeys.putIfAbsent(index, () => GlobalKey());
          return Padding(
            key: key,
            padding: EdgeInsets.only(
              top: segment.headingLevel <= 2 ? 18 : 12,
              bottom: 4,
            ),
            // 走 MarkdownBody 而不是纯 Text：标题里的 **粗体**、`代码`、==高亮==
            // 才不会露原文等号星号。
            child: _markdownBody(
              context,
              '${'#' * segment.headingLevel.clamp(1, 6)} ${segment.headingText ?? ''}',
              interactiveTasks: false,
              styleSheet: mdHeadingOnlyStyleSheet(
                context,
                mdHeadingStyle(context, segment.headingLevel),
              ),
            ),
          );
        case MdSegmentKind.code:
          return CodeBlockView(
            source: segment.source ?? '',
            lang: segment.codeLang ?? '',
            fontSize: widget.codeFontSize,
          );
        case MdSegmentKind.math:
          return MathBlockView(tex: segment.tex!);
        case MdSegmentKind.mermaid:
          return MermaidCard(source: segment.source!);
        case MdSegmentKind.callout:
          return CalloutCard(
            type: segment.calloutType ?? 'note',
            title: segment.calloutTitle ?? '',
            body: segment.calloutBody ?? '',
            folded: segment.calloutFolded,
            bodyBuilder: (body) => Padding(
              padding: const EdgeInsets.only(top: 2),
              child: _markdownBody(context, body, interactiveTasks: false),
            ),
          );
        case MdSegmentKind.embed:
          final ref = segment.slug ?? '';
          // `![[图.png|320]]`：图片嵌入走图片渲染（带尺寸），其余仍走子笔记嵌入卡
          if (isImageRef(ref)) {
            final dimension = segment.embedSize == null
                ? null
                : parseMdDimension(segment.embedSize!);
            return mdImageWidget(
              context,
              reference: ref,
              alt: ref,
              resolveLocalPath: widget.resolveLocalPath,
              nameOf: _attachmentName,
              onOpen: widget.onOpenLink,
              maxWidth: dimension?.$1,
              maxHeight: dimension?.$2,
              widthFactor: dimension?.$3,
            );
          }
          return EmbedCard(
            slug: ref,
            text: widget.resolveNote?.call(ref),
            onOpen: () => widget.onOpenLink?.call('wiki:$ref'),
          );
        case MdSegmentKind.module:
          return _moduleBlock(context, segment);
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight) {
          return Padding(
            padding: widget.padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (var i = 0; i < _segments.length; i++) segmentWidget(context, i),
              ],
            ),
          );
        }
        return NotificationListener<ScrollNotification>(
          onNotification: (notification) {
            if (notification is ScrollUpdateNotification ||
                notification is ScrollEndNotification) {
              _updateActive();
            }
            return false;
          },
          child: ListView.builder(
            controller: _scroll,
            padding: widget.padding,
            itemCount: _segments.length,
            itemBuilder: segmentWidget,
          ),
        );
      },
    );
  }

  Widget _moduleBlock(BuildContext context, MdSegment segment) {
    final spec = ModuleRegistry.specFor(segment.moduleLang!);
    if (spec == null) {
      return ModuleErrorCard(
        title: '未知模块：${segment.moduleLang}',
        raw: segment.moduleContent ?? '',
      );
    }
    try {
      final state = spec.parse(segment.moduleContent ?? '');
      return spec.build(context, state, (newJson) {
        widget.onModuleChanged?.call(spec.lang, segment.moduleIndex, newJson);
      });
    } on Object catch (error) {
      return ModuleErrorCard(
        title: '${spec.title} 数据损坏：$error',
        raw: segment.moduleContent ?? '',
      );
    }
  }

  Widget _markdownBody(
    BuildContext context,
    String markdown, {
    bool interactiveTasks = true,
    int Function()? onCheckbox,
    MarkdownStyleSheet? styleSheet,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return MarkdownBody(
      data: normalizeTableBreaks(markdown),
      selectable: true,
      fitContent: styleSheet != null,
      styleSheet: styleSheet ?? mdFixStyleSheet(context),
      inlineSyntaxes: <md.InlineSyntax>[
        MdWikiEmbedSyntax(),
        MdEscapedDollarSyntax(),
        MdHighlightSyntax(),
        MdMathInlineSyntax(),
        MdWikiSyntax(),
        MdCellBreakSyntax(),
      ],
      builders: <String, MarkdownElementBuilder>{
        'mathinline': MdMathInlineBuilder(),
        'mdh': MdHighlightBuilder(),
        'mdcbr': MdCellBreakBuilder(),
        'wikiembed': MdWikiEmbedBuilder(
          resolveLocalPath: widget.resolveLocalPath,
          nameOf: _attachmentName,
          onOpen: widget.onOpenLink,
        ),
        'wiki': MdWikiLinkBuilder(
          onTap: (slug, heading) {
            if (widget.onWikiLink != null) {
              widget.onWikiLink!(slug, heading);
            } else {
              widget.onOpenLink?.call('wiki:$slug');
            }
          },
        ),
      },
      checkboxBuilder: (checked) {
        final index = onCheckbox?.call() ?? 0;
        final icon = Icon(
          checked ? Icons.check_box : Icons.check_box_outline_blank,
          size: 18,
          color: checked ? scheme.primary : scheme.onSurfaceVariant,
        );
        if (widget.onTaskToggle == null || !interactiveTasks) return icon;
        return GestureDetector(
          onTap: () => widget.onTaskToggle!(index, !checked),
          child: icon,
        );
      },
      imageBuilder: (uri, title, alt) {
        final spec = MdImageSpec.parse(alt);
        return mdImageWidget(
          context,
          reference: uri.toString(),
          alt: spec.text.isEmpty ? alt : spec.text,
          resolveLocalPath: widget.resolveLocalPath,
          nameOf: _attachmentName,
          onOpen: widget.onOpenLink,
          maxWidth: spec.width,
          maxHeight: spec.height,
          widthFactor: spec.widthFactor,
        );
      },
      onTapLink: (text, href, title) {
        if (href == null) return;
        if (href.startsWith('#')) {
          _onAnchor(href);
          return;
        }
        widget.onOpenLink?.call(href);
      },
    );
  }

  String _attachmentName(String reference, String? alt) {
    final fromAlt = (alt ?? '').trim();
    if (fromAlt.isNotEmpty && fromAlt != reference) return fromAlt;
    final fromStore = (widget.resolveName?.call(reference) ?? '').trim();
    if (fromStore.isNotEmpty) return fromStore;
    var ref = reference.startsWith('assets/')
        ? reference.substring('assets/'.length)
        : reference;
    final dot = ref.lastIndexOf('.');
    if (dot > 0) ref = ref.substring(0, dot);
    return ref.length > 10 ? '${ref.substring(0, 8)}…' : ref;
  }
}

/// 只给标题用的样式表：h1–h6 统一成当前层级的一套字，`p` 兜底防解析成段落。
MarkdownStyleSheet mdHeadingOnlyStyleSheet(BuildContext context, TextStyle? style) {
  final base = MarkdownStyleSheet.fromTheme(Theme.of(context));
  return base.copyWith(
    p: style,
    h1: style,
    h2: style,
    h3: style,
    h4: style,
    h5: style,
    h6: style,
  );
}

/// 预览样式表：在旧 `_buildStyleSheet` 基础上保持观感一致。
MarkdownStyleSheet mdFixStyleSheet(BuildContext context) {
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final base = MarkdownStyleSheet.fromTheme(theme);
  return base.copyWith(
    p: theme.textTheme.bodyLarge?.copyWith(height: 1.75, fontSize: 15.5),
    h1: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700, height: 1.5),
    h2: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, height: 1.5),
    h3: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.5),
    blockquote: theme.textTheme.bodyMedium?.copyWith(
      color: theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.75),
      height: 1.7,
    ),
    blockquoteDecoration: BoxDecoration(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      border: Border(left: BorderSide(color: scheme.primary, width: 3)),
    ),
    blockquotePadding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    code: TextStyle(
      fontFamily: 'Cascadia Mono',
      fontFamilyFallback: const <String>['Consolas', 'Microsoft YaHei'],
      fontSize: 13.5,
      backgroundColor: scheme.surfaceContainerHighest,
      color: scheme.onSurface,
    ),
    codeblockDecoration: BoxDecoration(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(8),
    ),
    codeblockPadding: const EdgeInsets.all(12),
    listBullet: theme.textTheme.bodyLarge,
    tableBorder: TableBorder.all(color: scheme.outlineVariant, width: 1),
    tableCellsPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    horizontalRuleDecoration: BoxDecoration(
      border: Border(top: BorderSide(color: scheme.outlineVariant, width: 1)),
    ),
    a: TextStyle(
      color: scheme.tertiary,
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationColor: scheme.tertiary,
    ),
  );
}
