import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:markdown/markdown.dart' as md;

import 'md_widgets.dart';

/// 图片尺寸语法：`![图|320](x.png)`、`![图|320x200](x.png)`、`![图|50%](x.png)`、
/// `![[图.png|320]]`。
///
/// Obsidian 把尺寸写在 alt 段的 `|` 后面；flutter_markdown 会把整段当 alt 交出来，
/// 所以这里只做「从 alt 里把尺寸剥出来」这一件事，渲染仍复用 [mdImageWidget]。
class MdImageSpec {
  const MdImageSpec({
    required this.text,
    this.width,
    this.height,
    this.widthFactor,
  });

  /// 去掉尺寸后的显示名 / alt。
  final String text;

  /// 像素宽（`320`）。
  final double? width;

  /// 像素高（`320x200` 的后半段）。
  final double? height;

  /// 百分比宽（`50%` → 0.5），按容器宽度算。
  final double? widthFactor;

  bool get hasSize => width != null || height != null || widthFactor != null;

  static const MdImageSpec empty = MdImageSpec(text: '');

  /// 解析 alt：只认最后一段 `|` 后能完全匹配尺寸的写法，其余原样当文字。
  ///
  /// `图|320` → text=图, width=320
  /// `图|320x200` → text=图, width=320, height=200
  /// `图|50%` → text=图, widthFactor=0.5
  /// `图|说明` → text=`图|说明`（不动）
  factory MdImageSpec.parse(String? alt) {
    final raw = (alt ?? '').trim();
    if (raw.isEmpty) return empty;
    final pipe = raw.lastIndexOf('|');
    if (pipe < 0) return MdImageSpec(text: raw);
    final head = raw.substring(0, pipe).trim();
    final tail = raw.substring(pipe + 1).trim();
    final dimension = parseMdDimension(tail);
    if (dimension == null) return MdImageSpec(text: raw);
    return MdImageSpec(
      text: head,
      width: dimension.$1,
      height: dimension.$2,
      widthFactor: dimension.$3,
    );
  }
}

/// `320` / `320x200` / `50%` → (宽, 高, 宽占比)；解析不了返回 null。
(double?, double?, double?)? parseMdDimension(String value) {
  final text = value.trim().toLowerCase();
  if (text.isEmpty) return null;
  final percent = RegExp(r'^(\d+(?:\.\d+)?)%$').firstMatch(text);
  if (percent != null) {
    final factor = double.parse(percent.group(1)!) / 100;
    if (factor <= 0 || factor > 4) return null;
    return (null, null, factor.clamp(0.05, 1.0));
  }
  final size = RegExp(r'^(\d+(?:\.\d+)?)(?:x(\d+(?:\.\d+)?))?$').firstMatch(text);
  if (size == null) return null;
  final width = double.parse(size.group(1)!);
  final height = size.group(2) == null ? null : double.parse(size.group(2)!);
  if (width <= 0) return null;
  return (width, height, null);
}

/// 判断一个引用是不是图片（`![[x.png|320]]` 里 x 是图还是笔记）。
bool isImageRef(String reference) {
  final uri = reference.trim().toLowerCase();
  if (isRemoteRef(uri)) return true;
  const suffixes = <String>[
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
    '.svg',
    '.avif',
    '.heic',
  ];
  return suffixes.any(uri.endsWith);
}

/// `![[图.png|320]]`：Obsidian 的嵌入语法（本批只做图片嵌入）。
///
/// 注意：注册顺序必须排在 `MdWikiSyntax` **之前**，否则 `![[ ]]` 会被拆成
/// 一个 `!` 文本 + 一条 wiki 内链。
class MdWikiEmbedSyntax extends md.InlineSyntax {
  MdWikiEmbedSyntax() : super(r'!\[\[([^\[\]\n]+)\]\]', startCharacter: 0x21);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    final full = (match[1] ?? '').trim();
    if (full.isEmpty) {
      parser.addNode(md.Text(match[0]!));
      return true;
    }
    var ref = full;
    String? sizePart;
    final pipe = full.indexOf('|');
    if (pipe >= 0) {
      ref = full.substring(0, pipe).trim();
      sizePart = full.substring(pipe + 1).trim();
    }
    var heading = '';
    final hash = ref.indexOf('#');
    if (hash >= 0) {
      heading = ref.substring(hash + 1).trim();
      ref = ref.substring(0, hash).trim();
    }
    if (ref.isEmpty) {
      // `![[#小节]]` 这种没有目标，退化成普通文本
      parser.addNode(md.Text(match[0]!));
      return true;
    }
    final dimension = sizePart == null ? null : parseMdDimension(sizePart);
    final element = md.Element.text('wikiembed', ref)..attributes['ref'] = ref;
    if (dimension != null) {
      if (dimension.$1 != null) {
        element.attributes['width'] = dimension.$1!.toStringAsFixed(0);
      }
      if (dimension.$2 != null) {
        element.attributes['height'] = dimension.$2!.toStringAsFixed(0);
      }
      if (dimension.$3 != null) {
        element.attributes['factor'] = dimension.$3!.toString();
      }
    }
    if (heading.isNotEmpty) element.attributes['heading'] = heading;
    parser.addNode(element);
    return true;
  }
}

/// `wikiembed` 元素的渲染：图片走 [mdImageWidget]，非图片退化成「嵌入卡」提示。
class MdWikiEmbedBuilder extends MarkdownElementBuilder {
  MdWikiEmbedBuilder({
    required this.resolveLocalPath,
    required this.nameOf,
    this.onOpen,
  });

  final String? Function(String reference) resolveLocalPath;
  final String Function(String reference, String? alt) nameOf;
  final void Function(String reference)? onOpen;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final ref = element.attributes['ref'] ?? element.textContent;
    if (ref.isEmpty) return null;
    final width = double.tryParse(element.attributes['width'] ?? '');
    final height = double.tryParse(element.attributes['height'] ?? '');
    final factor = double.tryParse(element.attributes['factor'] ?? '');
    if (!isImageRef(ref)) {
      return AttachmentChip(
        label: '嵌入：$ref${element.attributes['heading'] == null ? '' : '#${element.attributes['heading']}'}',
        missing: false,
        onTap: onOpen == null ? null : () => onOpen!(ref),
      );
    }
    return mdImageWidget(
      context,
      reference: ref,
      alt: ref,
      resolveLocalPath: resolveLocalPath,
      nameOf: nameOf,
      onOpen: onOpen,
      maxWidth: width,
      maxHeight: height,
      widthFactor: factor,
    );
  }
}
