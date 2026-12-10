// 联网自检：验证 Bing RSS 搜索、正文抓取和「找资料」组稿这一步在本机能不能跑通。
//
// 用法：
//   dart run tool/web_probe.dart <关键词> [--k 5] [--fetch] [--collect <目录>]
//
// 只读：--collect 时把组好的草稿写到临时目录，不碰日记库与用户目录。
// 退出码：0 至少有一条结果；1 一条都没有（多半是网络/代理问题）。
import 'dart:io';

import 'package:mdiary/agent/research.dart';
import 'package:mdiary/rag/web_tools.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> args) async {
  final positional = <String>[];
  var k = 5;
  var fetch = false;
  String? collectTo;
  for (var i = 0; i < args.length; i++) {
    switch (args[i]) {
      case '--k':
        k = i + 1 < args.length ? int.tryParse(args[++i]) ?? 5 : 5;
      case '--fetch':
        fetch = true;
      case '--collect':
        collectTo = i + 1 < args.length ? args[++i] : '';
      case '--help':
      case '-h':
        stdout.writeln(_usage);
        return;
      default:
        positional.add(args[i]);
    }
  }
  final query = positional.join(' ').trim();
  if (query.isEmpty) {
    stderr.writeln(_usage);
    exitCode = 1;
    return;
  }

  stdout.writeln('搜索：$query（k=$k）');
  List<WebSearchHit> hits;
  try {
    hits = await searchWeb(query, k: k);
  } on WebUnavailable catch (error) {
    stderr.writeln('失败：${error.message}');
    exitCode = 1;
    return;
  }
  stdout.writeln('拿到 ${hits.length} 条：');
  for (final hit in hits) {
    stdout.writeln('  - ${hit.title}');
    stdout.writeln('    ${hit.url}');
  }
  if (hits.isEmpty) {
    exitCode = 1;
    return;
  }

  if (fetch) {
    final first = hits.first;
    stdout.writeln('\n抓正文：${first.url}');
    try {
      final text = await fetchWebText(first.url, maxChars: 2000);
      stdout.writeln('  ${text.length} 字；开头：');
      stdout.writeln('  ${text.replaceAll('\n', ' ').substring(0, text.length.clamp(0, 160))}');
    } on Object catch (error) {
      stdout.writeln('  抓取失败：$error（走摘要兜底）');
    }
  }

  if (collectTo != null && collectTo.isNotEmpty) {
    final service = ResearchService();
    stdout.writeln('\n组稿到：$collectTo');
    final drafts = await service.collect(query, k: k);
    final files = await service.write(drafts, collectTo);
    for (final file in files) {
      final size = File(file).lengthSync();
      stdout.writeln('  ${p.basename(file)}（$size bytes）');
    }
    stdout.writeln('共 ${files.length} 篇');
  }
}

const String _usage = '''
联网自检

  dart run tool/web_probe.dart <关键词> [--k 5] [--fetch] [--collect <目录>]

  --k <n>        取几条，默认 5
  --fetch        抓第一条的正文，确认正文抽取可用
  --collect <dir>  走完整「找资料」组稿并写到该目录（建议临时目录）
''';
