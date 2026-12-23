import 'package:flutter/services.dart';

/// 其他 App 分享进来的内容：文本和/或已复制到应用缓存的本地文件路径。
class SharedContent {
  const SharedContent({this.text, this.paths = const <String>[]});

  final String? text;

  /// 原生侧把 content:// 流复制到缓存目录后的绝对路径列表。
  final List<String> paths;

  bool get isEmpty => (text == null || text!.trim().isEmpty) && paths.isEmpty;

  static SharedContent? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final rawText = raw['text'];
    final rawPaths = raw['paths'];
    final paths = rawPaths is List
        ? rawPaths.whereType<String>().where((p) => p.isNotEmpty).toList()
        : const <String>[];
    final content = SharedContent(
      text: rawText is String && rawText.trim().isNotEmpty ? rawText : null,
      paths: paths,
    );
    return content.isEmpty ? null : content;
  }
}

/// Android 原生分享接收通道（MainActivity 里的 `mdiary/share` MethodChannel）。
///
/// 冷启动：原生把 ACTION_SEND 的内容存成 pending，Dart 启动后调 `getInitialShare` 取走；
/// 热启动：`onNewIntent` 主动 `invokeMethod('onShare', payload)`。
class MobileShareChannel {
  const MobileShareChannel._();

  static const MethodChannel channel = MethodChannel('mdiary/share');

  static Future<SharedContent?> takeInitial() async {
    try {
      final raw = await channel.invokeMethod<Object?>('getInitialShare');
      return SharedContent.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static void listen(void Function(SharedContent content) onShared) {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onShare') {
        final content = SharedContent.fromMap(call.arguments);
        if (content != null) onShared(content);
      }
      return null;
    });
  }

  static void stopListening() {
    channel.setMethodCallHandler(null);
  }
}
