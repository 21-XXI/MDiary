import 'dart:io';

import 'package:flutter/material.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../core/emoji.dart';
import '../modules/module_spec.dart';
import 'markdown_extras.dart';
import 'md_fix/md_image_size.dart';
import 'md_fix/md_links.dart' show attachmentGroupPrefix;

/// Markdown 预览。附件图片走本地内容寻址库；找不到时给出可见的占位提示，
/// 而不是静默空白（对应验收 D2/E1）。
///
/// 附件名字来自三处，优先级从高到低：
/// 1. 正文里的 alt 文本（新写入的引用形如 `![西湖.png](assets/<sha>.png)`）；
/// 2. [resolveName]（老数据只有 `![](assets/<sha>.png)`，用数据库里的原始文件名补上）；
/// 3. hash 短码兜底。
///
/// 名字渲染成彩色小标签，点一下就用系统默认程序打开附件。
class MarkdownView extends StatelessWidget {
  const MarkdownView({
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
  });

  final String data;

  /// `assets/<sha>.<ext>` -> 本地绝对路径；返回 null 表示缺失。
  final String? Function(String reference) resolveLocalPath;

  /// `assets/<sha>.<ext>` -> 附件原始文件名；返回 null 表示查不到。
  final String? Function(String reference)? resolveName;
  final void Function(String reference)? onOpenLink;
  final EdgeInsets padding;

  /// 短代码 → 表情；为空时不做替换。
  final Map<String, String> emoji;

  /// 交互模块编辑回写：(lang, moduleIndex, newJson)；null 时模块只读。
  /// 调用方负责把新 JSON 写回正文对应代码块并落库。
  final void Function(String lang, int index, String newJson)? onModuleChanged;

  /// 普通任务列表 `- [ ]` 预览勾选回写：(全局序号, 新勾选态)；null 时静态。
  final void Function(int index, bool checked)? onTaskToggle;

  /// `![[slug]]` 嵌入用：按 slug 取子笔记正文；null 时嵌入卡片显示缺失。
  final String? Function(String slug)? resolveNote;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final source = applyEmoji(data, emoji);
    if (source.trim().isEmpty) {
      return Center(
        child: Text(
          '还没有内容',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    final segments = splitMarkdownSegments(source);
    var taskIndex = 0;
    Widget segmentWidget(BuildContext context, int index) {
      final segment = segments[index];
      if (segment.text != null) {
        return _markdownBody(context, segment.text!, () => taskIndex++);
      }
      if (segment.math != null) return MathBlockView(tex: segment.math!);
      if (segment.mermaid != null) {
        return MermaidCard(source: segment.mermaid!);
      }
      if (segment.embedSlug != null) {
        return _EmbedCard(
          slug: segment.embedSlug!,
          text: resolveNote?.call(segment.embedSlug!),
          onOpen: () => onOpenLink?.call('wiki:${segment.embedSlug}'),
        );
      }
      return _moduleBlock(context, segment);
    }

    // 有界高度才懒渲染（长文只构建可见片段）；无界调用方回退 Column 全建。
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedHeight) {
          return Padding(
            padding: padding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (var i = 0; i < segments.length; i++)
                  segmentWidget(context, i),
              ],
            ),
          );
        }
        return ListView.builder(
          padding: padding,
          itemCount: segments.length,
          itemBuilder: segmentWidget,
        );
      },
    );
  }

  Widget _moduleBlock(BuildContext context, MarkdownSegment segment) {
    final spec = ModuleRegistry.specFor(segment.moduleLang!);
    if (spec == null) {
      return _ModuleErrorCard(
        title: '未知模块：${segment.moduleLang}',
        raw: segment.moduleContent ?? '',
      );
    }
    try {
      final state = spec.parse(segment.moduleContent ?? '');
      return spec.build(context, state, (newJson) {
        onModuleChanged?.call(spec.lang, segment.moduleIndex, newJson);
      });
    } on Object catch (error) {
      return _ModuleErrorCard(
        title: '${spec.title} 数据损坏：$error',
        raw: segment.moduleContent ?? '',
      );
    }
  }

  Widget _markdownBody(
    BuildContext context,
    String markdown,
    int Function() nextTaskIndex,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return MarkdownBody(
      data: markdown,
      selectable: true,
      styleSheet: _buildStyleSheet(context),
      inlineSyntaxes: <md.InlineSyntax>[MathInlineSyntax(), WikiInlineSyntax()],
      builders: <String, MarkdownElementBuilder>{
        'mathinline': MathInlineBuilder(),
        'wiki': _WikiLinkBuilder(
          onTap: (slug) => onOpenLink?.call('wiki:$slug'),
        ),
      },
      checkboxBuilder: (checked) {
        final index = nextTaskIndex();
        final icon = Icon(
          checked ? Icons.check_box : Icons.check_box_outline_blank,
          size: 18,
          color: checked ? scheme.primary : scheme.onSurfaceVariant,
        );
        if (onTaskToggle == null) return icon;
        return GestureDetector(
          onTap: () => onTaskToggle!(index, !checked),
          child: icon,
        );
      },
      imageBuilder: (uri, title, alt) {
        final reference = uri.toString();
        final path = resolveLocalPath(reference);
        final name = _attachmentName(reference, alt);
        final open = onOpenLink == null ? null : () => onOpenLink!(reference);
        if (path == null) {
          return _AttachmentChip(
            label: '附件缺失：$name',
            missing: true,
            onTap: open,
          );
        }
        // 非图片附件被 `![]()` 嵌入：按文件卡片显示，不误报缺失。
        if (!isImageRef(reference)) {
          return _AttachmentChip(label: name, missing: false, onTap: open);
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              GestureDetector(
                onTap: open,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: Image.file(
                    File(path),
                    fit: BoxFit.contain,
                    cacheWidth: 1600,
                    errorBuilder: (context, error, stack) => _AttachmentChip(
                      label: '无法预览：$name',
                      missing: false,
                      onTap: open,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              _AttachmentChip(label: name, missing: false, onTap: open),
            ],
          ),
        );
      },
      onTapLink: (text, href, title) {
        if (href != null && onOpenLink != null) onOpenLink!(href);
      },
    );
  }

  String _attachmentName(String reference, String? alt) {
    final fromAlt = (alt ?? '').trim();
    if (fromAlt.isNotEmpty && fromAlt != reference) return fromAlt;
    final fromStore = (resolveName?.call(reference) ?? '').trim();
    if (fromStore.isNotEmpty) return fromStore;
    var ref = reference.startsWith('assets/')
        ? reference.substring('assets/'.length)
        : reference;
    final dot = ref.lastIndexOf('.');
    if (dot > 0) ref = ref.substring(0, dot);
    return ref.length > 10 ? '${ref.substring(0, 8)}…' : ref;
  }

  MarkdownStyleSheet _buildStyleSheet(BuildContext context) {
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
      tableCellsPadding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 6,
      ),
      horizontalRuleDecoration: BoxDecoration(
        border: Border(top: BorderSide(color: scheme.outlineVariant, width: 1)),
      ),
      // 附件（`[文件名](assets/<sha>.ext)`）也走链接渲染：用强调色，和正文区分开。
      a: TextStyle(
        color: scheme.tertiary,
        fontWeight: FontWeight.w600,
        decoration: TextDecoration.underline,
        decorationColor: scheme.tertiary,
      ),
    );
  }
}

/// wiki 内链渲染：下划线主色文字，点击应用内打开子笔记。
class _WikiLinkBuilder extends MarkdownElementBuilder {
  _WikiLinkBuilder({required this.onTap});

  final void Function(String slug) onTap;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final slug = element.textContent;
    final scheme = Theme.of(context).colorScheme;
    if (slug.startsWith(attachmentGroupPrefix)) {
      final group = slug.substring(attachmentGroupPrefix.length);
      return GestureDetector(
        onTap: () => onTap(slug),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.secondaryContainer,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.folder_outlined,
                size: 14,
                color: scheme.onSecondaryContainer,
              ),
              const SizedBox(width: 4),
              Text(
                group.isEmpty ? '附件组' : group,
                style: (preferredStyle ?? parentStyle ?? const TextStyle())
                    .copyWith(
                      color: scheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
          ),
        ),
      );
    }
    return GestureDetector(
      onTap: () => onTap(slug),
      child: Text(
        '[[$slug]]',
        style: (preferredStyle ?? parentStyle ?? const TextStyle()).copyWith(
          color: scheme.primary,
          decoration: TextDecoration.underline,
        ),
      ),
    );
  }
}

/// `![[slug]]` 嵌入卡片：子笔记摘要 + 打开按钮。
class _EmbedCard extends StatelessWidget {
  const _EmbedCard({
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

/// 模块块 JSON 损坏/未知语言：保留原文可见，不吞内容。
class _ModuleErrorCard extends StatelessWidget {
  const _ModuleErrorCard({required this.title, required this.raw});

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

/// 附件名字标签：彩色 + 可点，点开用系统默认程序查看/编辑。
class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({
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
