import 'dart:io';

import 'package:flutter/services.dart';
import 'package:pasteboard/pasteboard.dart';

/// 读取剪贴板里的图片。
///
/// - Windows：runner 侧 GDI+ 编码成 PNG（`mdiary/clipboard` 通道，既有路径）；
/// - macOS/Linux：pasteboard 包（NSPasteboard / GTK 剪贴板，PNG 字节），
///   真机验证在各自移植站进行；
/// - 移动端：不支持剪贴板图片，走相册/拍照入口（§11.4）。
///
/// 读不到（没有图片 / 平台不支持 / 通道不存在）都返回 null，
/// 调用方只需要处理「拿到 bytes」和「null」两种情况。
typedef ClipboardImageReader = Future<Uint8List?> Function();

class ClipboardImage {
  ClipboardImage._();

  static const MethodChannel channel = MethodChannel('mdiary/clipboard');

  static Future<Uint8List?> read() async {
    if (Platform.isWindows) {
      try {
        final bytes = await channel.invokeMethod<Uint8List>('readImagePng');
        if (bytes == null || bytes.isEmpty) return null;
        return bytes;
      } on MissingPluginException {
        return null;
      } on PlatformException {
        return null;
      }
    }
    if (Platform.isMacOS || Platform.isLinux) {
      try {
        final bytes = await Pasteboard.image;
        if (bytes == null || bytes.isEmpty) return null;
        return bytes;
      } on Object {
        // 剪贴板无图片 / 后端不可用：与 Windows 路径同语义，静默返回 null。
        return null;
      }
    }
    return null;
  }
}
