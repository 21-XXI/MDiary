import 'package:flutter/material.dart';

import 'md_autocomplete.dart';

/// `[[` 补全浮层的内容（只管画，位置和显隐由宿主决定）。
///
/// 典型接法：把 `TextField` 和这个面板放进同一个 `Stack`，
/// 面板自带 `Material` 卡片和键盘提示，点一下或按 Enter 调 [onPick]。
class MdAutocompletePanel extends StatelessWidget {
  const MdAutocompletePanel({
    super.key,
    required this.items,
    required this.onPick,
    this.activeIndex = 0,
    this.maxHeight = 220,
    this.width = 260,
  });

  final List<MdCompletionItem> items;
  final ValueChanged<MdCompletionItem> onPick;
  final int activeIndex;
  final double maxHeight;
  final double width;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width, maxHeight: maxHeight),
      child: Material(
        elevation: 6,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: ListView.builder(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: items.length,
          itemBuilder: (context, index) {
            final item = items[index];
            final active = index == activeIndex;
            return InkWell(
              onTap: () => onPick(item),
              child: Container(
                color: active
                    ? scheme.primaryContainer.withValues(alpha: 0.6)
                    : Colors.transparent,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.link,
                      size: 14,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(child: _label(context, item)),
                    if (item.hint != null)
                      Text(
                        item.hint!,
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _label(BuildContext context, MdCompletionItem item) {
    final base = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final text = item.label;
    if (item.matchLength <= 0 ||
        item.matchStart < 0 ||
        item.matchStart + item.matchLength > text.length) {
      return Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    }
    return RichText(
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      text: TextSpan(
        style: base,
        children: <TextSpan>[
          TextSpan(text: text.substring(0, item.matchStart)),
          TextSpan(
            text: text.substring(
              item.matchStart,
              item.matchStart + item.matchLength,
            ),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          TextSpan(text: text.substring(item.matchStart + item.matchLength)),
        ],
      ),
    );
  }
}
