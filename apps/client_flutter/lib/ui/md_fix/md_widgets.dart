import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';

import 'md_image_size.dart';

/// 片段级渲染组件：公式、Mermaid、Callout、嵌入、附件提示、错误卡片、图片。
///
/// 与旧 `lib/ui/markdown_extras.dart` / `markdown_view.dart` 的组件保持同名同形，
/// 额外增加：Callout 卡片（含折叠）、远程图片、图片灯箱。

class MathErrorChip extends StatelessWidget {
  const MathErrorChip({super.key, required this.tex, required this.message});

  final String tex;
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            '公式解析失败：$message',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
          const SizedBox(height: 2),
          SelectableText(tex, style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// 块级公式：居中、超宽横向滚动。
class MathBlockView extends StatelessWidget {
  const MathBlockView({super.key, required this.tex});

  final String tex;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Math.tex(
          tex,
          mathStyle: MathStyle.display,
          textStyle: theme.textTheme.bodyLarge ?? const TextStyle(),
          onErrorFallback: (error) =>
              MathErrorChip(tex: tex, message: error.message),
        ),
      ),
    );
  }
}

/// Mermaid 源码卡片（真渲染仍待 WebView2 解开）。
class MermaidCard extends StatelessWidget {
  const MermaidCard({super.key, required this.source});

  final String source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final codeStyle = TextStyle(
      fontFamily: 'Cascadia Mono',
      fontFamilyFallback: const <String>['Consolas', 'Microsoft YaHei'],
      fontSize: 12.5,
      height: 1.5,
    );
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  Icons.account_tree_outlined,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Text('Mermaid 图', style: theme.textTheme.labelLarge),
                const Spacer(),
                Text(
                  '源码',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.6,
                ),
                borderRadius: BorderRadius.circular(8),
              ),
              child: SelectableText(source, style: codeStyle),
            ),
            const SizedBox(height: 6),
            Text(
              '当前版本展示源码；粘贴到 mermaid.live 可看渲染效果。',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Callout 的语义配色与图标（未收录的类型回落 note）。
class CalloutStyle {
  const CalloutStyle(this.label, this.icon, this.color);
  final String label;
  final IconData icon;
  final Color color;

  static CalloutStyle of(String type) {
    switch (type) {
      case 'note':
        return const CalloutStyle(
          '提示',
          Icons.sticky_note_2_outlined,
          Color(0xFF4C8DFF),
        );
      case 'info':
        return const CalloutStyle('信息', Icons.info_outline, Color(0xFF4C8DFF));
      case 'abstract':
      case 'summary':
      case 'tldr':
        return const CalloutStyle(
          '摘要',
          Icons.article_outlined,
          Color(0xFF00A3B4),
        );
      case 'todo':
        return const CalloutStyle(
          '待办',
          Icons.check_circle_outline,
          Color(0xFF4C8DFF),
        );
      case 'tip':
      case 'hint':
      case 'important':
        return const CalloutStyle(
          '技巧',
          Icons.lightbulb_outline,
          Color(0xFF00A37A),
        );
      case 'success':
      case 'check':
      case 'done':
        return const CalloutStyle('成功', Icons.task_alt, Color(0xFF12A150));
      case 'question':
      case 'help':
      case 'faq':
        return const CalloutStyle('疑问', Icons.help_outline, Color(0xFF8E6BFF));
      case 'warning':
      case 'caution':
      case 'attention':
        return const CalloutStyle(
          '注意',
          Icons.warning_amber_rounded,
          Color(0xFFCC8A00),
        );
      case 'failure':
      case 'fail':
      case 'missing':
        return const CalloutStyle('失败', Icons.close, Color(0xFFD9534F));
      case 'danger':
      case 'error':
        return const CalloutStyle(
          '危险',
          Icons.dangerous_outlined,
          Color(0xFFD9534F),
        );
      case 'bug':
        return const CalloutStyle(
          '缺陷',
          Icons.bug_report_outlined,
          Color(0xFFD9534F),
        );
      case 'example':
        return const CalloutStyle(
          '示例',
          Icons.science_outlined,
          Color(0xFF8E6BFF),
        );
      case 'plan':
        return const CalloutStyle(
          '计划',
          Icons.event_note_outlined,
          Color(0xFF5B6CFF),
        );
      case 'review':
        return const CalloutStyle(
          '周报',
          Icons.rate_review_outlined,
          Color(0xFF8E6BFF),
        );
      case 'quote':
        return const CalloutStyle('引用', Icons.format_quote, Color(0xFF7A7A7A));
      default:
        return CalloutStyle(
          type,
          Icons.sticky_note_2_outlined,
          const Color(0xFF4C8DFF),
        );
    }
  }
}

/// 提示框：左色条 + 底色 + 标题；计划类带任务进度、勾选、复制与「顺延未完成」。
class CalloutCard extends StatefulWidget {
  const CalloutCard({
    super.key,
    required this.type,
    required this.body,
    this.title = '',
    this.folded = false,
    this.ai = false,
    this.onCheckbox,
    this.onRollover,
    this.onEdit,
    this.bodyBuilder,
  });

  final String type;
  final String title;
  final String body;
  final bool folded;

  /// AI 生成的便签（`[!ai-plan]`），标题栏显示 AI 徽标。
  final bool ai;

  /// 正文任务序号分配器；由视图按整篇顺序注入。
  final int Function()? onCheckbox;

  /// 点「顺延未完成」时回传未勾选任务文字；null 不显示该按钮。
  final void Function(List<String> tasks)? onRollover;

  /// 渲染层编辑：打开这段便签的源码。
  final VoidCallback? onEdit;

  /// 正文渲染器（由视图注入，复用同一套 styleSheet / inlineSyntax）。
  final Widget Function(String body, int Function()? onCheckbox)? bodyBuilder;

  @override
  State<CalloutCard> createState() => _CalloutCardState();
}

class CalloutTaskStats {
  const CalloutTaskStats(this.total, this.done, this.open);

  final int total;
  final int done;
  final List<String> open;

  bool get allDone => total > 0 && done == total;
}

CalloutTaskStats calloutTaskStats(String body) {
  var total = 0;
  var done = 0;
  final open = <String>[];
  final pattern = RegExp(r'^\s*[-*+]\s+\[([ xX])\]\s*(.*)$', multiLine: true);
  for (final match in pattern.allMatches(body)) {
    total++;
    final text = match.group(2)!.trim();
    if (match.group(1)!.toLowerCase() == 'x') {
      done++;
    } else {
      open.add(text);
    }
  }
  return CalloutTaskStats(total, done, open);
}

class _CalloutCardState extends State<CalloutCard> {
  late bool _open = !widget.folded;

  CalloutTaskStats get _stats => calloutTaskStats(widget.body);

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.body.trim()));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(const SnackBar(content: Text('已复制便签正文')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = CalloutStyle.of(widget.type);
    final stats = _stats;
    final color = stats.allDone ? const Color(0xFF12A150) : style.color;
    final heading = widget.title.trim().isEmpty
        ? style.label
        : widget.title.trim();
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border(left: BorderSide(color: color, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 6, 4),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 420;
                  return Row(
                    children: <Widget>[
                      Icon(
                        stats.allDone ? Icons.task_alt : style.icon,
                        size: 16,
                        color: color,
                      ),
                      const SizedBox(width: 6),
                      if (widget.ai) ...<Widget>[
                        _AiBadge(color: color),
                        const SizedBox(width: 5),
                      ],
                      Expanded(
                        child: Text(
                          heading,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: color,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (stats.total > 0)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: color.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            stats.allDone
                                ? '已完成'
                                : '${stats.done}/${stats.total}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: color,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      if (!compact) ...<Widget>[
                        if (stats.total > 0)
                          _TinyIconButton(
                            tooltip: '复制正文',
                            icon: Icons.copy_all_outlined,
                            color: color,
                            onPressed: _copy,
                          ),
                        if (widget.onEdit != null)
                          _TinyIconButton(
                            tooltip: '编辑便签源码',
                            icon: Icons.edit_outlined,
                            color: color,
                            onPressed: widget.onEdit!,
                          ),
                        if (stats.open.isNotEmpty && widget.onRollover != null)
                          _TinyIconButton(
                            tooltip: '顺延未完成',
                            icon: Icons.redo,
                            color: color,
                            onPressed: () => widget.onRollover!(stats.open),
                          ),
                      ],
                      if (compact)
                        PopupMenuButton<String>(
                          tooltip: '更多',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 30,
                            height: 30,
                          ),
                          icon: Icon(Icons.more_horiz, size: 17, color: color),
                          onSelected: (value) {
                            switch (value) {
                              case 'copy':
                                _copy();
                              case 'edit':
                                widget.onEdit?.call();
                              case 'rollover':
                                widget.onRollover?.call(stats.open);
                            }
                          },
                          itemBuilder: (menuContext) =>
                              <PopupMenuEntry<String>>[
                                if (stats.total > 0)
                                  const PopupMenuItem<String>(
                                    value: 'copy',
                                    child: Text('复制正文'),
                                  ),
                                if (widget.onEdit != null)
                                  const PopupMenuItem<String>(
                                    value: 'edit',
                                    child: Text('编辑便签源码'),
                                  ),
                                if (stats.open.isNotEmpty &&
                                    widget.onRollover != null)
                                  PopupMenuItem<String>(
                                    value: 'rollover',
                                    child: Text('顺延未完成（${stats.open.length}）'),
                                  ),
                              ],
                        ),
                      _TinyIconButton(
                        tooltip: _open ? '折叠' : '展开',
                        icon: _open ? Icons.expand_less : Icons.expand_more,
                        color: color,
                        onPressed: () => setState(() => _open = !_open),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
          if (stats.total > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 0),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: stats.total == 0 ? 0 : stats.done / stats.total,
                  minHeight: 3,
                  backgroundColor: color.withValues(alpha: 0.12),
                  valueColor: AlwaysStoppedAnimation<Color>(color),
                ),
              ),
            ),
          if (_open && widget.body.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 4, 10, 8),
              child: MarkdownBodyProxy(
                body: widget.body,
                builder: widget.bodyBuilder,
                onCheckbox: widget.onCheckbox,
              ),
            ),
        ],
      ),
    );
  }
}

class _AiBadge extends StatelessWidget {
  const _AiBadge({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(Icons.auto_awesome, size: 9, color: color),
          const SizedBox(width: 2),
          Text(
            'AI',
            style: TextStyle(
              fontSize: 9,
              height: 1.2,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

class _TinyIconButton extends StatelessWidget {
  const _TinyIconButton({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 15),
      color: color,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 26, height: 26),
      padding: EdgeInsets.zero,
      onPressed: onPressed,
    );
  }
}

/// Callout 正文的渲染入口：由 MarkdownViewPlus 注入，避免组件层反向依赖视图。
class MarkdownBodyProxy extends StatelessWidget {
  const MarkdownBodyProxy({
    super.key,
    required this.body,
    this.builder,
    this.onCheckbox,
  });

  final String body;
  final Widget Function(String body, int Function()? onCheckbox)? builder;
  final int Function()? onCheckbox;

  @override
  Widget build(BuildContext context) {
    final build = builder;
    if (build == null) {
      return Text(body, style: Theme.of(context).textTheme.bodyMedium);
    }
    return build(body, onCheckbox);
  }
}

/// `![[slug]]` 嵌入卡片：摘要 + 打开。
class EmbedCard extends StatelessWidget {
  const EmbedCard({
    super.key,
    required this.slug,
    required this.text,
    required this.onOpen,
  });

  final String slug;
  final String? text;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final body = text?.trim() ?? '';
    final excerpt = body.length <= 200 ? body : '${body.substring(0, 200)}…';
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.description_outlined, size: 16, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '嵌入 · $slug',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.primary,
                  ),
                ),
              ),
              IconButton(
                tooltip: '打开子笔记',
                icon: const Icon(Icons.open_in_new, size: 16),
                onPressed: onOpen,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            body.isEmpty ? '（子笔记不存在或为空）' : excerpt,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// 模块 JSON 损坏 / 未知语言：保留原文可见。
class ModuleErrorCard extends StatelessWidget {
  const ModuleErrorCard({super.key, required this.title, required this.raw});

  final String title;
  final String raw;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.error.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.error_outline, size: 16, color: scheme.error),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            raw,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'Cascadia Mono',
            ),
          ),
        ],
      ),
    );
  }
}

/// 附件名字标签：彩色 + 可点。
class AttachmentChip extends StatelessWidget {
  const AttachmentChip({
    super.key,
    required this.label,
    required this.missing,
    this.onTap,
  });

  final String label;
  final bool missing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = missing ? scheme.error : scheme.tertiary;
    final background = missing
        ? scheme.errorContainer
        : scheme.tertiaryContainer;
    return Material(
      color: background.withValues(alpha: 0.35),
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                missing ? Icons.link_off : Icons.attach_file,
                size: 14,
                color: color,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!missing) ...<Widget>[
                const SizedBox(width: 4),
                Icon(Icons.open_in_new, size: 12, color: color),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 远程图片判定（`http(s)://` 才联网，其余走内容寻址本地库）。
bool isRemoteRef(String reference) {
  final uri = reference.trim().toLowerCase();
  return uri.startsWith('http://') || uri.startsWith('https://');
}

/// 预览图片：远程直连、本地内容寻址、点击进灯箱。
///
/// 与旧实现相比新增：`http(s)` 用 [Image.network]（旧版一律显示「附件缺失」）。
Widget mdImageWidget(
  BuildContext context, {
  required String reference,
  String? alt,
  required String? Function(String reference) resolveLocalPath,
  required String Function(String reference, String? alt) nameOf,
  void Function(String reference)? onOpen,
  double? maxWidth,
  double? maxHeight,
  double? widthFactor,
}) {
  final uri = reference.trim();
  final isRemote = isRemoteRef(uri);
  final name = nameOf(uri, alt);

  /// `![图|320]` / `![图|50%]` 的尺寸约束；没写尺寸就原样。
  Widget sized(Widget child) {
    if (widthFactor != null) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final available = constraints.maxWidth;
          final width = available.isFinite
              ? available * widthFactor
              : double.infinity;
          return SizedBox(width: width, child: child);
        },
      );
    }
    if (maxWidth == null && maxHeight == null) return child;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: maxWidth ?? double.infinity,
        maxHeight: maxHeight ?? double.infinity,
      ),
      child: child,
    );
  }

  if (isRemote) {
    final image = Image.network(
      uri,
      fit: BoxFit.contain,
      loadingBuilder: (context, child, progress) => progress == null
          ? child
          : const Padding(
              padding: EdgeInsets.all(12),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
      errorBuilder: (context, error, stack) => AttachmentChip(
        label: '网络图片加载失败：$uri',
        missing: true,
        onTap: onOpen == null ? null : () => onOpen(uri),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          GestureDetector(
            onTap: () => showMdLightbox(context, image),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: sized(image),
            ),
          ),
          const SizedBox(height: 4),
          AttachmentChip(
            label: name,
            missing: false,
            onTap: onOpen == null ? null : () => onOpen(uri),
          ),
        ],
      ),
    );
  }

  final path = resolveLocalPath(uri);
  if (path == null) {
    return AttachmentChip(
      label: '附件缺失：$name',
      missing: true,
      onTap: onOpen == null ? null : () => onOpen(uri),
    );
  }
  // 非图片附件（PDF/文档等）被 `![]()` 嵌入时按文件卡片显示：
  // 文件在库里，只是不能当图片解码，不再误报「附件缺失」。
  if (!isImageRef(uri)) {
    return AttachmentChip(
      label: name,
      missing: false,
      onTap: onOpen == null ? null : () => onOpen(uri),
    );
  }
  final image = Image.file(
    File(path),
    fit: BoxFit.contain,
    cacheWidth: 1600,
    errorBuilder: (context, error, stack) => AttachmentChip(
      label: '无法预览：$name',
      missing: false,
      onTap: onOpen == null ? null : () => onOpen(uri),
    ),
  );
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        GestureDetector(
          onTap: () => showMdLightbox(context, image),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: sized(image),
          ),
        ),
        const SizedBox(height: 4),
        AttachmentChip(
          label: name,
          missing: false,
          onTap: onOpen == null ? null : () => onOpen(uri),
        ),
      ],
    ),
  );
}

/// 图片灯箱：全屏黑底，可双指/滚轮缩放，点背景关闭。
Future<void> showMdLightbox(BuildContext context, Widget image) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.86),
    builder: (dialogContext) => GestureDetector(
      onTap: () => Navigator.of(dialogContext).pop(),
      child: Stack(
        children: <Widget>[
          Center(
            child: InteractiveViewer(minScale: 0.8, maxScale: 5, child: image),
          ),
          Positioned(
            right: 12,
            top: 12,
            child: IconButton(
              tooltip: '关闭',
              onPressed: () => Navigator.of(dialogContext).pop(),
              icon: const Icon(Icons.close, color: Colors.white),
            ),
          ),
        ],
      ),
    ),
  );
}
