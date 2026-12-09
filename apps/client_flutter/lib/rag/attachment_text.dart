import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:path/path.dart' as p;

import 'pdf_text.dart';

/// 可以直接抽文本的附件类型（其余只索引元数据）。
const Set<String> textLikeExtensions = <String>{
  'txt',
  'text',
  'md',
  'markdown',
  'csv',
  'tsv',
  'json',
  'jsonl',
  'log',
  'yml',
  'yaml',
  'xml',
  'html',
  'htm',
  'css',
  'js',
  'mjs',
  'ts',
  'dart',
  'py',
  'go',
  'java',
  'kt',
  'c',
  'h',
  'cpp',
  'hpp',
  'cs',
  'rs',
  'rb',
  'php',
  'sql',
  'sh',
  'bash',
  'ps1',
  'bat',
  'ini',
  'toml',
  'cfg',
  'conf',
  'properties',
};

/// 读取文本类附件的正文；PDF 走轻量抽取；其余二进制返回 null（只索引元数据）。
///
/// [maxBytes] 限制读入量，避免一个超大日志把内存吃满。
Future<String?> extractAttachmentText(
  String path, {
  int maxBytes = 1024 * 1024,
}) async {
  if (path.isEmpty) return null;
  final extension = p.extension(path).replaceFirst('.', '').toLowerCase();
  final file = File(path);
  if (!await file.exists()) return null;
  if (extension == 'pdf') {
    // 压缩流需要比文本更多的读入量；上限 2MB 防内存失控。
    final length = await file.length();
    final end = length < 2 * 1024 * 1024 ? length : 2 * 1024 * 1024;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(0, end)) {
      builder.add(chunk);
    }
    final text = extractPdfText(builder.takeBytes());
    return text.isEmpty ? null : text;
  }
  if (!textLikeExtensions.contains(extension)) return null;
  final length = await file.length();
  final end = length < maxBytes ? length : maxBytes;
  final builder = BytesBuilder(copy: false);
  await for (final chunk in file.openRead(0, end)) {
    builder.add(chunk);
  }
  try {
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  } on Object {
    return null;
  }
}
