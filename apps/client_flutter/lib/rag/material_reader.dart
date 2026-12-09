import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'attachment_text.dart';
import 'pdf_text.dart';

/// 文件夹里的一份材料（抽取后的文本；二进制只留元数据行）。
class MaterialFile {
  const MaterialFile({
    required this.name,
    required this.relative,
    required this.text,
    required this.binary,
  });

  final String name;
  final String relative;
  final String text;
  final bool binary;
}

class MaterialReadResult {
  const MaterialReadResult({
    required this.files,
    required this.text,
    required this.names,
    required this.warnings,
  });

  final List<MaterialFile> files;
  final String text;
  final Set<String> names;
  final List<String> warnings;
}

/// 一键读取文件夹内多格式资料（md/txt/pdf/docx/html/代码/表格…），
/// 拼成带文件头的材料文本；图片等二进制只留元数据行（文件名仍可作附件引用）。
///
/// [maxChars] 是**硬上限**：之前只判断「当前还没满就整份追加」，一个 10 万字的 PDF
/// 就能把 20 万字预算顶到 27 万字，云端按 token 计费/限长时直接爆上下文。
/// [maxCharsPerFile] > 0 时单份文件也截断，避免一份教材吃掉全部预算。
Future<MaterialReadResult> readMaterials(
  String directory, {
  int maxFiles = 200,
  int maxChars = 200000,
  int maxCharsPerFile = 0,
}) async {
  final root = Directory(directory);
  if (!await root.exists()) {
    throw const MaterialException('文件夹不存在');
  }
  final paths = <File>[];
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final stat = await entity.stat();
    if (stat.size > 2 * 1024 * 1024) continue;
    paths.add(entity);
    if (paths.length >= maxFiles) break;
  }
  if (paths.isEmpty) {
    throw const MaterialException('这个文件夹里没有可读文件');
  }
  paths.sort((a, b) => a.path.compareTo(b.path));

  final files = <MaterialFile>[];
  final names = <String>{};
  final warnings = <String>[];
  final buffer = StringBuffer();
  var truncated = false;
  var fileTruncated = false;
  for (final file in paths) {
    final relative = p.relative(file.path, from: root.path);
    final name = p.basename(file.path);
    names.add(name);
    final bytes = await file.readAsBytes();
    final ext = p.extension(name).replaceFirst('.', '').toLowerCase();
    String text;
    var binary = false;
    if (ext == 'pdf') {
      text = extractPdfText(bytes);
      if (text.isEmpty) {
        binary = true;
        text = '[PDF 无可抽文本（扫描件/加密）] $name';
        warnings.add('PDF 无可抽文本：$name');
      }
    } else if (ext == 'docx') {
      text = _docxText(bytes) ?? '';
      if (text.isEmpty) {
        binary = true;
        text = '[DOCX 解析失败] $name';
        warnings.add('DOCX 解析失败：$name');
      }
    } else if (ext == 'html' || ext == 'htm' || ext == 'xml') {
      text = _stripMarkup(utf8.decode(bytes, allowMalformed: true));
    } else if (textLikeExtensions.contains(ext) || ext.isEmpty) {
      text = utf8.decode(bytes, allowMalformed: true);
    } else {
      binary = true;
      text = '[二进制附件] $name（${bytes.length} 字节）';
    }
    files.add(
      MaterialFile(name: name, relative: relative, text: text, binary: binary),
    );
    if (maxCharsPerFile > 0 && text.length > maxCharsPerFile) {
      text = '${text.substring(0, maxCharsPerFile)}\n…（本文件超长，只取前 $maxCharsPerFile 字）';
      fileTruncated = true;
    }
    final remaining = maxChars - buffer.length;
    if (remaining <= 0) {
      truncated = true;
      break;
    }
    final block = '===== 文件：$relative =====\n$text\n\n';
    if (block.length <= remaining) {
      buffer.write(block);
    } else {
      buffer
        ..write(block.substring(0, remaining))
        ..write('\n…（材料总长超过 $maxChars 字符，后面不再发送）\n');
      truncated = true;
      break;
    }
  }
  if (fileTruncated) {
    warnings.add('有文件超过 $maxCharsPerFile 字符，只取了前面部分');
  }
  if (truncated) {
    warnings.add('材料超过 $maxChars 字符，超出部分不参与切分/排期');
  }
  return MaterialReadResult(
    files: files,
    text: buffer.toString(),
    names: names,
    warnings: warnings,
  );
}

String _stripMarkup(String html) {
  var text = html
      .replaceAll(RegExp(r'<(script|style)[\s\S]*?</\1>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</(p|div|li|h[1-6]|tr)>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), ' ');
  text = text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'");
  return text.replaceAll(RegExp(r'[ \t]+'), ' ').trim();
}

/// 迷你 ZIP 读取：只取 word/document.xml（docx 正文），store/deflate 均支持。
String? _docxText(Uint8List bytes) {
  try {
    final central = <int>[];
    for (var i = 0; i + 46 < bytes.length; i++) {
      if (bytes[i] == 0x50 &&
          bytes[i + 1] == 0x4b &&
          bytes[i + 2] == 0x01 &&
          bytes[i + 3] == 0x02) {
        central.add(i);
      }
    }
    for (final offset in central) {
      final nameLen = bytes[offset + 28] | (bytes[offset + 29] << 8);
      final name = utf8.decode(
        bytes.sublist(offset + 46, offset + 46 + nameLen),
        allowMalformed: true,
      );
      if (name != 'word/document.xml') continue;
      final compSize = bytes[offset + 20] |
          (bytes[offset + 21] << 8) |
          (bytes[offset + 22] << 16) |
          (bytes[offset + 23] << 24);
      final local = bytes[offset + 42] |
          (bytes[offset + 43] << 8) |
          (bytes[offset + 44] << 16) |
          (bytes[offset + 45] << 24);
      final localNameLen = bytes[local + 26] | (bytes[local + 27] << 8);
      final localExtraLen = bytes[local + 28] | (bytes[local + 29] << 8);
      final method = bytes[local + 8] | (bytes[local + 9] << 8);
      final dataStart = local + 30 + localNameLen + localExtraLen;
      final raw = bytes.sublist(dataStart, dataStart + compSize);
      final xmlBytes = method == 8 ? ZLibCodec(raw: true).decode(raw) : raw;
      final xml = utf8.decode(xmlBytes, allowMalformed: true);
      return _stripMarkup(
        xml.replaceAll('</w:p>', '\n').replaceAll('<w:tab/>', '\t'),
      );
    }
  } on Object {
    return null;
  }
  return null;
}

class MaterialException implements Exception {
  const MaterialException(this.message);
  final String message;

  @override
  String toString() => message;
}
