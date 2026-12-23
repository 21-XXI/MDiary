import 'package:flutter/services.dart';

/// Android SAF 目录导出：把本地目录（导出的 .md + assets/ 或整库 .zip）整体写入
/// 用户在系统文件选择器里选中的目录树。
typedef SafDirectoryExporter = Future<bool> Function(
  String sourceDir, {
  String? title,
});

/// Android 系统分享单个导出文件（编辑器「分享 .md」）。
typedef SystemFileSharer = Future<bool> Function(
  String path, {
  String? mimeType,
  String? subject,
});

/// Android 原生文件通道（MainActivity 里的 `mdiary/files` MethodChannel）。
///
/// - `exportDirectory`：拉起 ACTION_OPEN_DOCUMENT_TREE，用 DocumentsContract 递归
///   把 `sourceDir` 里的文件拷进用户选的目录树；
/// - `shareFile`：把文件拷进 cacheDir/share_out 并经 FileProvider 生成 content://，
///   调起 ACTION_SEND 系统分享面板。
///
/// 非 Android/MissingPluginException/PlatformException 一律安静返回 false，
/// 由调用方决定提示取消或失败。
class MobileFilesChannel {
  const MobileFilesChannel._();

  static const MethodChannel channel = MethodChannel('mdiary/files');

  static Future<bool> exportDirectory(String sourceDir, {String? title}) async {
    try {
      final ok = await channel.invokeMethod<bool>('exportDirectory', {
        'sourceDir': sourceDir,
        'title': title ?? '选择导出位置',
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<bool> shareFile(
    String path, {
    String? mimeType,
    String? subject,
  }) async {
    try {
      final ok = await channel.invokeMethod<bool>('shareFile', {
        'path': path,
        'mimeType': mimeType ?? 'application/octet-stream',
        'subject': subject,
      });
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

Future<bool> exportDirectoryToSaf(String sourceDir, {String? title}) =>
    MobileFilesChannel.exportDirectory(sourceDir, title: title);

Future<bool> shareFileWithSystem(
  String path, {
  String? mimeType,
  String? subject,
}) => MobileFilesChannel.shareFile(path, mimeType: mimeType, subject: subject);
