import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'app_info.dart';

/// 发布仓库（GitHub Releases）：发版时把 `MDiary-<版本>-windows-x64.zip` 传到 Releases，
/// 应用启动和设置页「检查更新」就能看到新版本。
const String kUpdateRepo = '21-XXI/MDiary';

/// 当前平台是否支持应用内「下载 zip → 覆盖重启」自更新。
///
/// 只支持 Windows 绿色版（解压覆盖脚本走 PowerShell，资产是 `*-windows-x64.zip`）；
/// macOS / Linux 目前没有对应发布资产，启动静默检查和设置页「检查更新」都不显示，
/// 免得把 Windows 包当成更新弹给用户。判断走 [defaultTargetPlatform]，单测可切平台验证。
bool supportsInPlaceUpdate({TargetPlatform? platform}) =>
    (platform ?? defaultTargetPlatform) == TargetPlatform.windows;

/// 检查 / 下载 / 安装更新时的可读错误。
class UpdateException implements Exception {
  const UpdateException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一个可安装的新版本（来自 GitHub Releases latest）。
class UpdateInfo {
  const UpdateInfo({
    required this.version,
    required this.tag,
    required this.notes,
    required this.downloadUrl,
    required this.assetName,
    required this.sizeBytes,
    this.sha256,
  });

  /// 去掉前缀 v 的版本号，如 `2.17.0`。
  final String version;

  /// Release 的 tag，如 `v2.17.0`。
  final String tag;

  /// Release 说明正文（Markdown 原文）。
  final String notes;

  final String downloadUrl;
  final String assetName;
  final int sizeBytes;

  /// 发布包 sha256（GitHub 新版 API 会给 `digest: "sha256:..."`；没有则为 null 不校验）。
  final String? sha256;
}

/// 比较两个版本号（取数字段逐段比，缺的段按 0；`2.17.0` > `2.16.2`）。
int compareVersions(String a, String b) {
  final pa = _versionParts(a);
  final pb = _versionParts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x < y ? -1 : 1;
  }
  return 0;
}

List<int> _versionParts(String raw) {
  final cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
  final core = cleaned.split(RegExp(r'[-+]')).first;
  if (core.isEmpty) return const <int>[];
  return core.split('.').map((s) => int.tryParse(s) ?? 0).toList();
}

/// 解析 GitHub Releases latest 响应：比当前版本新则返回 [UpdateInfo]，否则 null。
///
/// 规则：
/// - tag 带 `-`（预发布，如 `v2.17.0-beta.1`）一律跳过；
/// - 优先选文件名含 `windows`/`win` 的 `.zip` 资产，没有则取第一个 `.zip`；
/// - 没有可用 zip 资产时返回 null（空 Release 不算可更新）。
UpdateInfo? parseLatestRelease(
  Map<String, dynamic> json, {
  String currentVersion = appVersion,
}) {
  final tag = (json['tag_name'] as String? ?? '').trim();
  if (tag.isEmpty) return null;
  final version = tag.replaceFirst(RegExp(r'^[vV]'), '').split('+').first;
  if (version.contains('-')) return null;
  if (compareVersions(version, currentVersion) <= 0) return null;
  final assets = (json['assets'] as List<Object?>? ?? const <Object?>[])
      .whereType<Map<String, Object?>>();
  Map<String, Object?>? picked;
  for (final asset in assets) {
    final name = (asset['name'] as String? ?? '').toLowerCase();
    if (!name.endsWith('.zip')) continue;
    if (name.contains('windows') || name.contains('win')) {
      picked = asset;
      break;
    }
    picked ??= asset;
  }
  if (picked == null) return null;
  final url = picked['browser_download_url'] as String? ?? '';
  if (url.isEmpty) return null;
  final digest = picked['digest'] as String? ?? '';
  final sha = digest.startsWith('sha256:') ? digest.substring(7) : null;
  return UpdateInfo(
    version: version,
    tag: tag,
    notes: (json['body'] as String? ?? '').trim(),
    downloadUrl: url,
    assetName: picked['name'] as String? ?? 'MDiary-update.zip',
    sizeBytes: (picked['size'] as num?)?.toInt() ?? 0,
    sha256: sha,
  );
}

/// 请求 GitHub Releases 最新正式版；没有更新返回 null。
Future<UpdateInfo?> fetchLatestUpdate({
  String repo = kUpdateRepo,
  String currentVersion = appVersion,
  HttpClient? httpClient,
}) async {
  final client = httpClient ?? HttpClient();
  client.connectionTimeout = const Duration(seconds: 10);
  try {
    final request = await client.getUrl(
      Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
    );
    request.headers.set('User-Agent', 'MDiary/$currentVersion');
    request.headers.set('Accept', 'application/vnd.github+json');
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode == 404) {
      throw const UpdateException('仓库还没有发布 Release');
    }
    if (response.statusCode == 403) {
      throw const UpdateException('GitHub 接口限流，稍后再试');
    }
    if (response.statusCode != 200) {
      throw UpdateException('检查更新失败（HTTP ${response.statusCode}）');
    }
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) return null;
    return parseLatestRelease(decoded, currentVersion: currentVersion);
  } on UpdateException {
    rethrow;
  } on SocketException catch (error) {
    throw UpdateException('连不上更新服务器：${error.message}');
  } on HttpException catch (error) {
    throw UpdateException('检查更新失败：${error.message}');
  } finally {
    if (httpClient == null) client.close(force: true);
  }
}

/// 下载更新包到缓存目录，校验过 sha256（发布带 digest 时）才返回文件。
Future<File> downloadUpdateZip(
  UpdateInfo info, {
  Directory? cacheDir,
  void Function(int received, int total)? onProgress,
  HttpClient? httpClient,
}) async {
  final dir = cacheDir ??
      Directory(p.join(Directory.systemTemp.path, 'mdiary_update'));
  await dir.create(recursive: true);
  final safeName = info.assetName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  final target = File(p.join(dir.path, safeName));
  final partial = File('${target.path}.part');

  final client = httpClient ?? HttpClient();
  client.connectionTimeout = const Duration(seconds: 15);
  try {
    final request = await client.getUrl(Uri.parse(info.downloadUrl));
    request.headers.set('User-Agent', 'MDiary/${info.version}');
    final response = await request.close();
    if (response.statusCode != 200) {
      throw UpdateException('下载更新包失败（HTTP ${response.statusCode}）');
    }
    final total = response.contentLength > 0
        ? response.contentLength
        : info.sizeBytes;
    final sink = partial.openWrite();
    var received = 0;
    try {
      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        onProgress?.call(received, total);
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (info.sha256 != null) {
      final actual = await sha256.bind(partial.openRead()).first;
      if (actual.toString().toLowerCase() != info.sha256!.toLowerCase()) {
        try {
          await partial.delete();
        } on Object catch (_) {}
        throw const UpdateException('更新包校验失败（sha256 不一致），已丢弃');
      }
    }
    if (target.existsSync()) await target.delete();
    await partial.rename(target.path);
    return target;
  } on UpdateException {
    rethrow;
  } on SocketException catch (error) {
    throw UpdateException('下载失败：${error.message}');
  } on HttpException catch (error) {
    throw UpdateException('下载失败：${error.message}');
  } finally {
    if (httpClient == null) client.close(force: true);
  }
}

/// 生成「退出 → 解压覆盖 → 重启」的 PowerShell 脚本（纯函数，方便测试）。
///
/// 发布 zip 顶层带一个 `MDiary-<版本>-windows-x64/` 目录：脚本解到临时目录后
/// 把里面那层目录的内容覆盖到安装目录，不碰安装目录里原有的 `MDiaryData` 等用户数据。
String buildInstallScript({
  required String zipPath,
  required String installDir,
  required String exePath,
  required int pid,
}) {
  String q(String value) => "'${value.replaceAll("'", "''")}'";
  return '''
\$ErrorActionPreference = 'Stop'
try { Wait-Process -Id $pid -Timeout 30 -ErrorAction SilentlyContinue } catch {}
Start-Sleep -Milliseconds 600
\$tmp = Join-Path \$env:TEMP ('mdiary_unpack_' + [Guid]::NewGuid().ToString('N'))
Expand-Archive -LiteralPath ${q(zipPath)} -DestinationPath \$tmp -Force
\$src = \$tmp
\$dirs = @(Get-ChildItem -LiteralPath \$tmp -Directory)
if (\$dirs.Count -eq 1) { \$src = \$dirs[0].FullName }
Copy-Item -Path (Join-Path \$src '*') -Destination ${q(installDir)} -Recurse -Force
Remove-Item -LiteralPath \$tmp -Recurse -Force -ErrorAction SilentlyContinue
Start-Process -FilePath ${q(exePath)}
''';
}

/// 启动替换脚本；调用方随后应立即退出应用（脚本会等本进程结束再覆盖文件）。
Future<void> launchUpdateInstall({
  required File zipFile,
  required String installDir,
  required String exePath,
  required int pid,
}) async {
  final scriptPath = p.join(
    Directory.systemTemp.path,
    'mdiary_update_${DateTime.now().millisecondsSinceEpoch}.ps1',
  );
  final script = buildInstallScript(
    zipPath: zipFile.absolute.path,
    installDir: installDir,
    exePath: exePath,
    pid: pid,
  );
  // 带 BOM 的 UTF-8：Windows PowerShell 5.1 读无 BOM 文件会把中文路径读乱。
  await File(scriptPath).writeAsBytes(<int>[
    0xEF, 0xBB, 0xBF,
    ...utf8.encode(script),
  ]);
  await Process.start(
    'powershell',
    <String>[
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-WindowStyle',
      'Hidden',
      '-File',
      scriptPath,
    ],
    mode: ProcessStartMode.detached,
  );
}