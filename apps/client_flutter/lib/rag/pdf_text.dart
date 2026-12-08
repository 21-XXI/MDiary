import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 轻量 PDF 文本抽取（纯 Dart，无原生依赖）：
/// 扫描 stream/endstream，Flate 流用 ZLib 解压，取 BT/ET 块里的 Tj/TJ 字符串。
/// 只覆盖常见「文本型 PDF」；扫描件/加密/复杂编码返回空（回落元数据索引）。
String extractPdfText(Uint8List bytes, {int maxChars = 100 * 1024}) {
  final latin = latin1.decode(bytes, allowInvalid: true);
  final buffer = StringBuffer();
  final streamPattern = RegExp(r'stream\r?\n');
  var searchFrom = 0;
  while (buffer.length < maxChars) {
    final start = streamPattern.firstMatch(latin.substring(searchFrom));
    if (start == null) break;
    final contentStart = searchFrom + start.end;
    final end = latin.indexOf('endstream', contentStart);
    if (end < 0) break;
    searchFrom = end + 9;
    final raw = bytes.sublist(contentStart, end);
    String? content;
    if (_looksLikeTextOps(raw)) {
      content = latin1.decode(raw, allowInvalid: true);
    } else {
      try {
        content = latin1.decode(
          ZLibCodec().decode(raw),
          allowInvalid: true,
        );
      } on Object {
        continue; // 非 Flate 或损坏：跳过
      }
    }
    _collectText(content, buffer, maxChars);
  }
  return buffer.toString().trim();
}

bool _looksLikeTextOps(Uint8List raw) {
  final head = latin1.decode(
    raw.sublist(0, raw.length < 4096 ? raw.length : 4096),
    allowInvalid: true,
  );
  return head.contains('BT') && (head.contains('Tj') || head.contains('TJ'));
}

void _collectText(String content, StringBuffer buffer, int maxChars) {
  final blocks = RegExp(r'BT([\s\S]*?)ET').allMatches(content);
  for (final block in blocks) {
    final body = block.group(1)!;
    final line = StringBuffer();
    // (string) Tj 与 [ (a) (b) ] TJ 里的圆括号字符串
    for (final match in RegExp(r'\(((?:\\.|[^\\()])*)\)').allMatches(body)) {
      line.write(_unescapePdf(match.group(1)!));
    }
    // <hex> Tj
    for (final match in RegExp(r'<([0-9A-Fa-f\s]+)>').allMatches(body)) {
      line.write(_decodeHex(match.group(1)!));
    }
    final text = line.toString().trim();
    if (text.isEmpty) continue;
    buffer.writeln(text);
    if (buffer.length >= maxChars) return;
  }
}

String _unescapePdf(String value) => value
    .replaceAll(r'\n', '\n')
    .replaceAll(r'\r', '\r')
    .replaceAll(r'\t', '\t')
    .replaceAll(r'\(', '(')
    .replaceAll(r'\)', ')')
    .replaceAll(r'\\', '\\');

String _decodeHex(String hex) {
  final clean = hex.replaceAll(RegExp(r'\s'), '');
  final bytes = <int>[];
  for (var i = 0; i + 1 < clean.length; i += 2) {
    bytes.add(int.parse(clean.substring(i, i + 2), radix: 16));
  }
  if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
    return String.fromCharCodes(
      <int>[
        for (var i = 2; i + 1 < bytes.length; i += 2)
          (bytes[i] << 8) | bytes[i + 1],
      ],
    );
  }
  return latin1.decode(bytes, allowInvalid: true);
}
