import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'skill_manifest.dart';

/// 一条草稿：脚本或提示词技能产出的内容，确认后才入库。
class SkillDraft {
  const SkillDraft({required this.title, required this.body, this.date});

  final String title;
  final String body;
  final DateTime? date;

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    'body': body,
    if (date != null) 'date': date!.toIso8601String(),
  };
}

/// 执行前给用户看的确认信息：命令、目录、数据、写入、联网。
class SkillConfirmRequest {
  const SkillConfirmRequest({
    required this.skill,
    required this.params,
    required this.argv,
    required this.cwd,
    required this.dataLabels,
    required this.writesDraft,
    required this.network,
    this.modelLabel = '',
  });

  final SkillManifest skill;
  final Map<String, Object?> params;
  final List<String> argv;
  final String cwd;
  final List<String> dataLabels;
  final bool writesDraft;
  final bool network;

  /// 提示词技能本次使用的模型（如「云端 · DeepSeek」）；脚本为空。
  final String modelLabel;

  String get commandLine => argv.join(' ');
}

typedef SkillConfirm = Future<SkillConfirmReply> Function(
  SkillConfirmRequest request,
);

/// 确认结果：是否执行 + 是否记住授权（仅脚本技能有意义）。
class SkillConfirmReply {
  const SkillConfirmReply({required this.approved, this.remember = false});

  final bool approved;
  final bool remember;
}

class SkillRunResult {
  const SkillRunResult({
    required this.ok,
    required this.message,
    this.output = '',
    this.drafts = const <SkillDraft>[],
    this.exitCode,
    this.durationMs = 0,
    this.argv = const <String>[],
  });

  final bool ok;
  final String message;
  final String output;
  final List<SkillDraft> drafts;
  final int? exitCode;
  final int durationMs;
  final List<String> argv;
}

class SkillException implements Exception {
  const SkillException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 脚本技能：argv 直传、cwd 限制在技能目录内、超时杀进程树。
Future<SkillRunResult> runScriptSkill({
  required SkillManifest skill,
  required Map<String, Object?> params,
  required String draftDir,
  required bool allowNetwork,
}) async {
  if (!allowNetwork && skill.network) {
    throw const SkillException('该技能声明了联网，但「允许技能联网」没开');
  }
  final cwd = p.normalize(p.join(skill.dirPath, skill.cwd));
  if (!p.equals(cwd, skill.dirPath) && !p.isWithin(skill.dirPath, cwd)) {
    throw const SkillException('cwd 越出了技能目录');
  }
  final argv = <String>[...skill.command];
  if (argv.isEmpty) throw const SkillException('command 为空');
  final executable = argv.first;
  if (p.isAbsolute(executable)) {
    if (!File(executable).existsSync()) {
      throw SkillException('找不到可执行文件：$executable');
    }
  } else {
    final local = File(p.join(cwd, executable));
    if (local.existsSync()) {
      argv[0] = local.path;
    }
  }
  Directory(draftDir).createSync(recursive: true);
  final environment = <String, String>{
    'MDIARY_SKILL_ID': skill.id,
    'MDIARY_SKILL_DIR': skill.dirPath,
    'MDIARY_DRAFT_DIR': draftDir,
    for (final entry in params.entries)
      'MDIARY_PARAM_${entry.key.toUpperCase()}': entry.value is List
          ? (entry.value! as List).join(',')
          : '${entry.value ?? ''}',
  };
  final stopwatch = Stopwatch()..start();
  Process process;
  try {
    process = await Process.start(
      argv.first,
      argv.sublist(1),
      workingDirectory: cwd,
      environment: environment,
      includeParentEnvironment: true,
      runInShell: false,
    );
  } on Object catch (error) {
    throw SkillException('启动失败：$error');
  }
  try {
    process.stdin.write(jsonEncode(params));
    await process.stdin.close();
  } on Object {
    // 不读 stdin 的脚本会提前关闭管道，忽略。
  }
  final stdoutBuffer = StringBuffer();
  final stderrBuffer = StringBuffer();
  final outDone = process.stdout.transform(utf8.decoder).listen((chunk) {
    if (stdoutBuffer.length < 20000) stdoutBuffer.write(chunk);
  }).asFuture<void>();
  final errDone = process.stderr.transform(utf8.decoder).listen((chunk) {
    if (stderrBuffer.length < 8000) stderrBuffer.write(chunk);
  }).asFuture<void>();

  var timedOut = false;
  final exitCode = await process.exitCode.timeout(
    Duration(milliseconds: skill.timeoutMs),
    onTimeout: () {
      timedOut = true;
      process.kill();
      return -1;
    },
  );
  try {
    await Future.wait(<Future<void>>[outDone, errDone]);
  } on Object {
    // 输出管道提前关闭不影响退出码判断。
  }
  stopwatch.stop();
  final drafts = _readDrafts(draftDir);
  final stderrText = stderrBuffer.toString().trim();
  if (timedOut) {
    return SkillRunResult(
      ok: false,
      message: '执行超时（${skill.timeoutMs ~/ 1000} 秒），进程已结束',
      drafts: drafts,
      exitCode: exitCode,
      durationMs: stopwatch.elapsedMilliseconds,
      argv: argv,
    );
  }
  if (exitCode != 0) {
    return SkillRunResult(
      ok: false,
      message: stderrText.isEmpty
          ? '脚本退出码 $exitCode'
          : '脚本退出码 $exitCode：${stderrText.substring(0, stderrText.length.clamp(0, 600))}',
      drafts: drafts,
      exitCode: exitCode,
      durationMs: stopwatch.elapsedMilliseconds,
      argv: argv,
    );
  }
  return SkillRunResult(
    ok: true,
    message: drafts.isEmpty ? '执行完成，没有产出草稿' : '执行完成，产出 ${drafts.length} 条草稿',
    output: stdoutBuffer.toString().trim(),
    drafts: drafts,
    exitCode: exitCode,
    durationMs: stopwatch.elapsedMilliseconds,
    argv: argv,
  );
}

List<SkillDraft> _readDrafts(String draftDir) {
  final dir = Directory(draftDir);
  if (!dir.existsSync()) return const <SkillDraft>[];
  final files =
      dir
          .listSync()
          .whereType<File>()
          .where((file) => file.path.toLowerCase().endsWith('.md'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  final drafts = <SkillDraft>[];
  for (final file in files.take(200)) {
    final raw = file.readAsStringSync().replaceFirst('\uFEFF', '').trim();
    if (raw.isEmpty) continue;
    var title = p.basenameWithoutExtension(file.path);
    var body = raw;
    final heading = RegExp(r'^#\s+(.+)$', multiLine: true).firstMatch(raw);
    if (heading != null) {
      title = heading.group(1)!.trim();
      body = raw.replaceFirst(heading.group(0)!, '').trim();
    }
    drafts.add(SkillDraft(title: title, body: body));
  }
  return drafts;
}

/// 把提示词技能的输出变成一条草稿。
SkillDraft draftFromText(String title, String text) {
  var body = text.trim();
  var resolvedTitle = title;
  final heading = RegExp(r'^#\s+(.+)$', multiLine: true).firstMatch(body);
  if (heading != null) {
    resolvedTitle = heading.group(1)!.trim();
    body = body.replaceFirst(heading.group(0)!, '').trim();
  }
  return SkillDraft(title: resolvedTitle, body: body);
}

/// 填充 `{{param}}`：未填的保留原样，方便在结果里看出缺了什么。
String fillSkillTemplate(String template, Map<String, Object?> params) {
  var text = template.replaceAllMapped(
    RegExp(r'\{\{#if\s+([A-Za-z0-9_]+)\s*\}\}([\s\S]*?)\{\{/if\}\}'),
    (match) {
      final value = params[match.group(1)];
      final on =
          value == true ||
          (value is num && value != 0) ||
          (value is String && value.trim().isNotEmpty) ||
          (value is List && value.isNotEmpty);
      return on ? match.group(2)!.trim() : '';
    },
  );
  for (final entry in params.entries) {
    final value = entry.value is List
        ? (entry.value! as List).join('、')
        : '${entry.value ?? ''}';
    text = text.replaceAll('{{${entry.key}}}', value);
  }
  return text;
}
