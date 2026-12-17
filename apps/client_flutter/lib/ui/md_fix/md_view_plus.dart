import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../core/emoji.dart';
import '../../modules/block_edit.dart';
import '../../modules/module_spec.dart';
import 'block_source_editor.dart';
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
    this.onCalloutRollover,
    this.editable = false,
    this.onSegmentCommit,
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

  /// 计划便签「顺延未完成」：回传该便签原文与未勾选任务。
  final void Function(String rawCallout, List<String> tasks)? onCalloutRollover;

  /// 渲染层直接书写：段落/标题点开就地改，复杂块弹源码。
  final bool editable;

  /// 提交一段源码替换：`[start, end)` → [replacement]。
  final void Function(int start, int end, String replacement)? onSegmentCommit;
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

  /// 正在就地编辑的块；-1 表示文末新建的块。
  int? _editingIndex;
  int _editToken = 0;
  int _editStart = 0;
  int _editEnd = 0;
  String _editRaw = '';
  Timer? _editTimer;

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
    // 编辑中父层会随自动保存重建，但这一块的源码还在输入框里，
    // 不能拿新正文重新分段，否则光标和正在输入的内容会被冲掉。
    if (_editingIndex != null) return;
    _prepare();
  }

  @override
  void dispose() {
    _editTimer?.cancel();
    if (_editingIndex != null &&
        _editStart >= 0 &&
        _editEnd >= _editStart &&
        _editEnd <= widget.data.length &&
        widget.data.substring(_editStart, _editEnd) != _editRaw) {
      widget.onSegmentCommit?.call(_editStart, _editEnd, _editRaw);
    }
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

  String _rawOf(MdSegment segment) {
    if (segment.sourceStart < 0 ||
        segment.sourceEnd <= segment.sourceStart ||
        segment.sourceEnd > widget.data.length) {
      return '';
    }
    return widget.data.substring(segment.sourceStart, segment.sourceEnd);
  }

  /// 点开一个块：把这一块换成源码输入框，原地编辑。
  void _startEditing(int index) {
    if (_editingIndex == index) return;
    _finishEditing();
    if (index < 0 || index >= _segments.length) return;
    final segment = _segments[index];
    final raw = _rawOf(segment);
    if (raw.isEmpty) return;
    setState(() {
      _editingIndex = index;
      _editToken++;
      _editStart = segment.sourceStart;
      _editEnd = segment.sourceEnd;
      _editRaw = raw;
    });
  }

  /// 文末新建一块：先补分隔空行，再把新片段放进输入框。
  void _startNewBlock(String token) {
    final commit = widget.onSegmentCommit;
    if (commit == null) return;
    if (_editingIndex != null) {
      // 先把上一块写回，等父层用新正文重建后再算文末偏移。
      _finishEditing();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _startNewBlock(token);
      });
      return;
    }
    final current = widget.data;
    final separator = current.isEmpty
        ? ''
        : (current.endsWith('\n\n')
              ? ''
              : (current.endsWith('\n') ? '\n' : '\n\n'));
    final at = current.length;
    if (separator.isNotEmpty) commit(at, at, separator);
    final start = at + separator.length;
    commit(start, start, token);
    setState(() {
      _editingIndex = -1;
      _editToken++;
      _editStart = start;
      _editEnd = start + token.length;
      _editRaw = token;
    });
  }

  void _onEditorChanged(String value) {
    _editRaw = value;
    _editTimer?.cancel();
    _editTimer = Timer(const Duration(milliseconds: 600), _commitEditing);
  }

  void _commitEditing() {
    _editTimer?.cancel();
    _editTimer = null;
    final index = _editingIndex;
    if (index == null) return;
    final value = _editRaw;
    final text = widget.data;
    if (_editStart < 0 || _editEnd < _editStart || _editEnd > text.length) {
      return;
    }
    if (text.substring(_editStart, _editEnd) == value) return;
    widget.onSegmentCommit?.call(_editStart, _editEnd, value);
    _editEnd = _editStart + value.length;
  }

  /// 结束编辑：把最后一次输入写回，再按新正文重新分段。
  void _finishEditing() {
    if (_editingIndex == null) return;
    _commitEditing();
    setState(() {
      _editingIndex = null;
      _editRaw = '';
    });
    _prepare();
  }

  /// 文末插入面板：选中一个符号模板，直接进入编辑。
  Future<void> _showBlockInserter() async {
    final token = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => BlockInserterSheet(
        onPick: (value) => Navigator.of(sheetContext).pop(value),
      ),
    );
    if (token == null || !mounted) return;
    _startNewBlock(token);
  }

  /// 在某个块的上面/下面插入：选完模板就地插进去，并立刻打开它的源码框。
  Future<void> _insertBlockAt(int offset) async {
    final token = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => BlockInserterSheet(
        onPick: (value) => Navigator.of(sheetContext).pop(value),
      ),
    );
    if (token == null || !mounted) return;
    if (_editingIndex != null) {
      _finishEditing();
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _insertBlockAtNow(offset, token);
      });
      return;
    }
    _insertBlockAtNow(offset, token);
  }

  void _insertBlockAtNow(int offset, String token) {
    final commit = widget.onSegmentCommit;
    if (commit == null) return;
    final current = widget.data;
    final at = offset.clamp(0, current.length);
    final plan = planBlockInsertion(current, at, token);
    final insertedLength = plan.text.length - current.length;
    if (insertedLength <= 0) return;
    commit(at, at, plan.text.substring(at, at + insertedLength));
    _openEditorWhenReady(plan.start);
  }

  /// 等父层把新正文送回来（重分段）后，把刚插入的那一块换成源码输入框。
  ///
  /// 父层数据是异步回来的，这里按帧重试几次；实在等不到就只是"插入成功"，
  /// 用户点一下块也能进编辑，不会卡住。
  void _openEditorWhenReady(int start, [int tries = 0]) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_editingIndex != null) return;
      final index = _segments.indexWhere(
        (segment) => segment.sourceStart == start,
      );
      if (index >= 0) {
        _startEditing(index);
        return;
      }
      if (tries >= 6) return;
      // 父层新正文还没到：再要一帧继续等。
      SchedulerBinding.instance.scheduleFrame();
      _openEditorWhenReady(start, tries + 1);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (widget.data.trim().isEmpty && !widget.editable) {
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
    final withToc = !widget.useTocPanel
        ? body
        : Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(child: body),
              MdTocPanel(controller: _controller, width: widget.tocWidth),
            ],
          );
    if (!widget.editable) return withToc;
    return Stack(
      children: <Widget>[
        Positioned.fill(child: withToc),
        Positioned(
          right: 18,
          bottom: 18,
          child: FloatingActionButton.small(
            heroTag: 'md-plus-insert',
            tooltip: '插入块',
            onPressed: _showBlockInserter,
            child: const Icon(Icons.add),
          ),
        ),
      ],
    );
  }

  Widget _buildList(BuildContext context) {
    final taskBases = <int>[];
    var taskTotal = 0;
    for (final segment in _segments) {
      taskBases.add(taskTotal);
      taskTotal += _taskCount(segment);
    }
    Widget segmentWidget(BuildContext context, int index) {
      final isNewBlock = _editingIndex == -1 && index == _segments.length;
      if (_editingIndex == index || isNewBlock) {
        return BlockSourceEditor(
          key: ValueKey<String>('src-editor-$_editToken'),
          raw: _editRaw,
          label: _editLabel(index),
          onChanged: _onEditorChanged,
          onDone: _finishEditing,
        );
      }
      if (index >= _segments.length) {
        return EmptyBlockHint(onTap: () => _startNewBlock(''));
      }
      final segment = _segments[index];
      final child = _renderSegment(context, index, segment, taskBases);
      if (!widget.editable ||
          widget.onSegmentCommit == null ||
          segment.sourceStart < 0 ||
          segment.sourceEnd <= segment.sourceStart) {
        return child;
      }
      final withActions = _blockInsertActions(
        segment,
        segment.kind == MdSegmentKind.text ||
                segment.kind == MdSegmentKind.heading
            ? EditableBlockTap(
                key: ValueKey<String>('edit-$index'),
                onTap: () => _startEditing(index),
                child: child,
              )
            : child,
      );
      if (segment.kind == MdSegmentKind.text ||
          segment.kind == MdSegmentKind.heading) {
        return withActions;
      }
      return Stack(
        children: <Widget>[
          withActions,
          Positioned(
            top: 2,
            right: 2,
            child: Material(
              color: Theme.of(context).colorScheme.surface
                  .withValues(alpha: 0.9),
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: '编辑源码',
                icon: const Icon(Icons.edit_outlined, size: 15),
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 28,
                  height: 28,
                ),
                padding: EdgeInsets.zero,
                onPressed: () => _startEditing(index),
              ),
            ),
          ),
        ],
      );
    }

    final extra = _editingIndex == -1 ? 1 : 0;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight) {
          return Padding(
            padding: widget.padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (var i = 0; i < _segments.length + extra; i++)
                  segmentWidget(context, i),
                if (_segments.isEmpty && _editingIndex == null)
                  EmptyBlockHint(onTap: () => _startNewBlock('')),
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
            itemCount:
                _segments.length +
                extra +
                (_segments.isEmpty && _editingIndex == null ? 1 : 0),
            itemBuilder: segmentWidget,
          ),
        );
      },
    );
  }

  String _editLabel(int index) {
    if (index < 0 || index >= _segments.length) return '新块';
    switch (_segments[index].kind) {
      case MdSegmentKind.heading:
        return '标题';
      case MdSegmentKind.callout:
        return '便签';
      case MdSegmentKind.code:
        return '代码块';
      case MdSegmentKind.math:
        return '公式';
      case MdSegmentKind.mermaid:
        return 'Mermaid';
      case MdSegmentKind.module:
        return '模块';
      case MdSegmentKind.embed:
        return '子笔记';
      case MdSegmentKind.text:
        return '正文';
    }
  }

  Widget _renderSegment(
    BuildContext context,
    int index,
    MdSegment segment,
    List<int> taskBases,
  ) {
    var localTask = 0;
    int nextTask() => taskBases[index] + localTask++;
    switch (segment.kind) {
      case MdSegmentKind.text:
        return _markdownBody(
          context,
          segment.text!,
          onCheckbox: widget.onTaskToggle == null ? null : nextTask,
          interactiveTasks: widget.onTaskToggle != null,
          selectable: !widget.editable,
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
            selectable: !widget.editable,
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
        final source =
            segment.sourceStart >= 0 && segment.sourceEnd > segment.sourceStart
            ? widget.data.substring(segment.sourceStart, segment.sourceEnd)
            : '';
        return CalloutCard(
          type: segment.calloutType ?? 'note',
          title: segment.calloutTitle ?? '',
          body: segment.calloutBody ?? '',
          folded: segment.calloutFolded,
          ai: segment.calloutAi,
          onCheckbox: widget.onTaskToggle == null ? null : nextTask,
          onRollover: widget.onCalloutRollover == null
              ? null
              : (tasks) => widget.onCalloutRollover!(source, tasks),
          onEdit: widget.editable && widget.onSegmentCommit != null
              ? () => _startEditing(index)
              : null,
          bodyBuilder: (body, onCheckbox) => Padding(
            padding: const EdgeInsets.only(top: 2),
            child: _markdownBody(
              context,
              body,
              interactiveTasks: widget.onTaskToggle != null,
              onCheckbox: onCheckbox,
            ),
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

  /// 给每个块挂上"在这块上面/下面插入"的悬停按钮（见 [_BlockInsertBar]）。
  Widget _blockInsertActions(MdSegment segment, Widget child) {
    return _BlockInsertBar(
      aboveOffset: segment.sourceStart,
      belowOffset: segment.sourceEnd,
      onInsert: _insertBlockAt,
      child: child,
    );
  }

  /// 片段里的任务 checkbox 数量；用于给每个片段分配稳定的全局序号，
  /// 折叠或懒加载时不会错位。
  int _taskCount(MdSegment segment) {
    final text = switch (segment.kind) {
      MdSegmentKind.text => segment.text,
      MdSegmentKind.callout => segment.calloutBody,
      _ => null,
    };
    if (text == null || text.isEmpty) return 0;
    return RegExp(
      r'^\s*[-*+]\s+\[[ xX]\]',
      multiLine: true,
    ).allMatches(text).length;
  }

  Widget _markdownBody(
    BuildContext context,
    String markdown, {
    bool interactiveTasks = true,
    int Function()? onCheckbox,
    MarkdownStyleSheet? styleSheet,
    bool selectable = true,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return MarkdownBody(
      data: normalizeTableBreaks(markdown),
      selectable: selectable,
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
MarkdownStyleSheet mdHeadingOnlyStyleSheet(
  BuildContext context,
  TextStyle? style,
) {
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
    h1: theme.textTheme.headlineSmall?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.5,
    ),
    h2: theme.textTheme.titleLarge?.copyWith(
      fontWeight: FontWeight.w700,
      height: 1.5,
    ),
    h3: theme.textTheme.titleMedium?.copyWith(
      fontWeight: FontWeight.w600,
      height: 1.5,
    ),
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

/// 块右侧的「上方插入 / 下方插入」小药丸：只在鼠标悬停这块时露出来。
///
/// 渲染视图原来是"只能往文末加块"，中间要插内容得回源码模式找位置。
/// 这里把插入点下放到每一块的上下边界，点哪个就在哪个方向插，
/// 插入后立刻打开这一块的源码框，接着写就行。
class _BlockInsertBar extends StatefulWidget {
  const _BlockInsertBar({
    required this.aboveOffset,
    required this.belowOffset,
    required this.onInsert,
    required this.child,
  });

  /// 在这块上方插入时的插入点（块的起点）。
  final int aboveOffset;

  /// 在这块下方插入时的插入点（块的终点）。
  final int belowOffset;

  final void Function(int offset) onInsert;
  final Widget child;

  @override
  State<_BlockInsertBar> createState() => _BlockInsertBarState();
}

class _BlockInsertBarState extends State<_BlockInsertBar> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget button(IconData icon, String tip, int offset) {
      return IconButton(
        tooltip: tip,
        icon: Icon(icon, size: 15),
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints.tightFor(width: 26, height: 26),
        padding: EdgeInsets.zero,
        color: scheme.onSurfaceVariant,
        onPressed: () => widget.onInsert(offset),
      );
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      // 单行块（分隔线、空段落）也要留出按钮的高度，不然按钮会撑破块的布局。
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Stack(
          children: <Widget>[
            widget.child,
            if (_hover)
              Positioned(
                top: 0,
                right: 2,
                child: Material(
                  color: scheme.surface.withValues(alpha: 0.94),
                  elevation: 1,
                  borderRadius: BorderRadius.circular(14),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      button(
                        Icons.arrow_upward,
                        '在这块上方插入',
                        widget.aboveOffset,
                      ),
                      button(
                        Icons.arrow_downward,
                        '在这块下方插入',
                        widget.belowOffset,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
