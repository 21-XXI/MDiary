import 'dart:async';

import 'package:flutter/material.dart';

/// 防抖预览：正文每敲一个字都全量重解析会吃掉帧率（旧实现如此），
/// 这里把「输入 → 重排」解耦成 [delay] 一次的批次。
///
/// 用法：
/// ```dart
/// DebouncedMarkdownPreview(
///   controller: _bodyController,
///   builder: (context, text) => MarkdownViewPlus(data: text, ...),
/// )
/// ```
class DebouncedMarkdownPreview extends StatefulWidget {
  const DebouncedMarkdownPreview({
    super.key,
    required this.controller,
    required this.builder,
    this.delay = const Duration(milliseconds: 250),
  });

  final TextEditingController controller;
  final Widget Function(BuildContext context, String text) builder;
  final Duration delay;

  @override
  State<DebouncedMarkdownPreview> createState() => _DebouncedMarkdownPreviewState();
}

class _DebouncedMarkdownPreviewState extends State<DebouncedMarkdownPreview> {
  Timer? _timer;
  late String _text = widget.controller.text;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant DebouncedMarkdownPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
      _text = widget.controller.text;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    _timer?.cancel();
    _timer = Timer(widget.delay, () {
      if (!mounted) return;
      final next = widget.controller.text;
      if (next == _text) return;
      setState(() => _text = next);
    });
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _text);
}
