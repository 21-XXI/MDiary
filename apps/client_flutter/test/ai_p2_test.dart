import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/rag/attachment_text.dart';
import 'package:mdiary/rag/pdf_text.dart';
import 'package:mdiary/rag/rag_service.dart';

/// P2：PDF 轻量抽取 / chunk 抽取式摘要 / 启发式重排。
void main() {
  Uint8List pdfWith(String streamContent, {bool flate = false}) {
    final body = flate
        ? ZLibCodec().encode(latin1.encode(streamContent))
        : latin1.encode(streamContent);
    final builder = BytesBuilder()
      ..add(latin1.encode('%PDF-1.4\n1 0 obj\n<< /Length ${body.length} >>\nstream\n'))
      ..add(body)
      ..add(latin1.encode('\nendstream\nendobj\ntrailer\n<< >>\n%%EOF'));
    return builder.takeBytes();
  }

  test('PDF：未压缩流取 Tj 文本', () {
    final bytes = pdfWith('BT /F1 12 Tf (hello diary) Tj ET');
    expect(extractPdfText(bytes), contains('hello diary'));
  });

  test('PDF：Flate 流解压后取 TJ 数组字符串', () {
    final bytes = pdfWith(
      'BT /F1 12 Tf [(west) (lake)] TJ ET',
      flate: true,
    );
    final text = extractPdfText(bytes);
    expect(text, contains('west'));
    expect(text, contains('lake'));
  });

  test('PDF：UTF-16BE hex 字符串解码', () {
    final bytes = pdfWith('BT <FEFF4F60597D> Tj ET');
    expect(extractPdfText(bytes), contains('你好'));
  });

  test('PDF：非 PDF / 无文本流返回空', () {
    expect(extractPdfText(Uint8List.fromList(latin1.encode('not a pdf'))), '');
    expect(extractPdfText(pdfWith('1 0 0 rg 0 0 m 10 10 l S')), '');
  });

  test('extractAttachmentText：pdf 文件走抽取', () async {
    final dir = Directory.systemTemp.createTempSync('mdiary_pdf_');
    final file = File('${dir.path}/a.pdf');
    file.writeAsBytesSync(pdfWith('BT (attachment body) Tj ET'));
    final text = await extractAttachmentText(file.path);
    expect(text, contains('attachment body'));
    dir.deleteSync(recursive: true);
  });

  test('chunkSummary：首句截断 ≤120 字', () {
    expect(RagService.chunkSummary('今天去了西湖。后面还有很多。'), '今天去了西湖。');
    final long = '长' * 200;
    expect(RagService.chunkSummary(long).length, lessThanOrEqualTo(121));
    expect(RagService.chunkSummary('  '), '');
  });

  test('rerankScore：查询词覆盖高的命中排前', () {
    final covered = RagHit(
      chunkId: 'a',
      kind: 'entry',
      label: '杭州',
      text: '西湖 边 走了 很久',
      snippet: '',
      date: DateTime.now(),
      score: 0.030,
    );
    final unrelated = RagHit(
      chunkId: 'b',
      kind: 'entry',
      label: '其它',
      text: '完全 无关 的 内容',
      snippet: '',
      date: DateTime.now(),
      score: 0.032,
    );
    expect(
      RagService.rerankScore(covered, '西湖 走了'),
      greaterThan(RagService.rerankScore(unrelated, '西湖 走了')),
    );
  });
}
