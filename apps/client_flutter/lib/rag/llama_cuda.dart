import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/updater.dart' show kUpdateRepo;
import 'llama_models.dart';

/// CUDA 后端增强包未找到/下载失败。消息面向用户，说明下一步。
class CudaAddonUnavailable implements Exception {
  const CudaAddonUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一个可下载的 CUDA 后端增强包（GitHub Releases asset）。
class CudaAddonInfo {
  const CudaAddonInfo({
    required this.url,
    required this.name,
    required this.sizeBytes,
  });

  final String url;
  final String name;
  final int sizeBytes;

  String get sizeLabel =>
      sizeBytes <= 0 ? '' : '${(sizeBytes / (1 << 20)).toStringAsFixed(0)} MB';
}

/// 从 GitHub Releases latest 的 assets 里挑 CUDA 增强包：`*-llama-cuda-addon.zip`。
/// 主包（`*-windows-x64.zip`）不会命中，自动更新不受影响。
CudaAddonInfo? pickCudaAddonAsset(Map<String, dynamic> releaseJson) {
  final assets = (releaseJson['assets'] as List<Object?>? ?? const <Object?>[])
      .whereType<Map<String, Object?>>();
  for (final asset in assets) {
    final name = (asset['name'] as String? ?? '').trim();
    if (!name.toLowerCase().endsWith('-llama-cuda-addon.zip')) continue;
    final url = (asset['browser_download_url'] as String? ?? '').trim();
    if (url.isEmpty) continue;
    return CudaAddonInfo(
      url: url,
      name: name,
      sizeBytes: (asset['size'] as num?)?.toInt() ?? 0,
    );
  }
  return null;
}

/// CUDA 后端按需下载：与模型同款断点续传（.part + Range），下载后解压到
/// llama 根目录（zip 内是 `llama/bin/cuda/…`）。
///
/// 下载源：GitHub Releases latest 的 `*-llama-cuda-addon.zip` 资产；
/// 可用环境变量 `MDIARY_CUDA_ADDON_URL` 覆盖（内网镜像/测试用）。
class CudaBackendDownloader {
  CudaBackendDownloader({
    this.repo = kUpdateRepo,
    this.urlOverride,
    void Function(String line)? log,
    this.stallTimeout = const Duration(seconds: 90),
  }) : _log = log ?? _silent;

  final String repo;

  /// 直接指定增强包地址（测试/内网镜像）；null 时读环境变量或 GitHub API。
  final String? urlOverride;
  final Duration stallTimeout;
  final void Function(String line) _log;

  static const String _overrideEnv = 'MDIARY_CUDA_ADDON_URL';

  /// 解析增强包资产。地址覆盖时直接返回（大小未知 = 0，不校验）。
  Future<CudaAddonInfo> resolveAddon({HttpClient? httpClient}) async {
    final override =
        (urlOverride ?? Platform.environment[_overrideEnv])?.trim() ?? '';
    if (override.isNotEmpty) {
      return CudaAddonInfo(
        url: override,
        name: p.basename(Uri.parse(override).path),
        sizeBytes: 0,
      );
    }
    final client = httpClient ?? HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      final request = await client.getUrl(
        Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
      );
      request.headers.set('User-Agent', 'MDiary');
      request.headers.set('Accept', 'application/vnd.github+json');
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      if (response.statusCode != 200) {
        throw CudaAddonUnavailable('查询发布资产失败（HTTP ${response.statusCode}）');
      }
      final decoded = jsonDecode(text);
      final info = decoded is Map<String, dynamic>
          ? pickCudaAddonAsset(decoded)
          : null;
      if (info == null) {
        throw const CudaAddonUnavailable(
          '当前 Release 没有 CUDA 增强包资产（*-llama-cuda-addon.zip）',
        );
      }
      return info;
    } on CudaAddonUnavailable {
      rethrow;
    } on Object catch (error) {
      throw CudaAddonUnavailable('连不上更新服务器：$error');
    } finally {
      if (httpClient == null) client.close(force: true);
    }
  }

  /// 下载并安装 CUDA 后端到 `llamaRoot/bin/cuda/`。
  ///
  /// 支持断点续传（`.part` 保留）；zip 大小与 Release 资产一致才解压。
  Future<void> downloadAndInstall(
    String llamaRoot, {
    HttpClient? httpClient,
  }) async {
    final info = await resolveAddon(httpClient: httpClient);
    Directory(llamaRoot).createSync(recursive: true);
    final zip = File(p.join(llamaRoot, 'cuda-addon.zip'));
    final part = File('${zip.path}.part');
    // 旧 .part 比资产还大（资产更新过）：丢弃重下。
    if (part.existsSync() &&
        info.sizeBytes > 0 &&
        part.lengthSync() > info.sizeBytes) {
      part.deleteSync();
    }
    _log(
      'llama-cuda: 下载 ${info.name}'
      '${info.sizeLabel.isEmpty ? '' : '（约 ${info.sizeLabel}）'}…',
    );
    final received = await downloadResumableFrom(
      url: info.url,
      part: part,
      expectedBytes: info.sizeBytes,
      stallTimeout: stallTimeout,
      logScope: 'llama-cuda',
      label: info.name,
      log: _log,
    );
    if (info.sizeBytes > 0 && received != info.sizeBytes) {
      throw CudaAddonUnavailable(
        '大小不符（$received ≠ ${info.sizeBytes}），已保留 .part 可续传',
      );
    }
    if (zip.existsSync()) zip.deleteSync();
    part.renameSync(zip.path);
    try {
      final tar = await Process.run('tar.exe', <String>[
        '-xf',
        zip.path,
        '-C',
        p.dirname(llamaRoot),
      ], runInShell: false);
      if (tar.exitCode != 0) {
        throw CudaAddonUnavailable(
          '解压失败（tar exit ${tar.exitCode}）：${'${tar.stderr}'.trim()}',
        );
      }
    } on CudaAddonUnavailable {
      rethrow;
    } on Object catch (error) {
      throw CudaAddonUnavailable('解压失败：$error');
    } finally {
      if (zip.existsSync()) zip.deleteSync();
    }
    final binary = p.join(
      llamaRoot,
      'bin',
      'cuda',
      Platform.isWindows ? 'llama-server.exe' : 'llama-server',
    );
    if (!File(binary).existsSync()) {
      throw CudaAddonUnavailable('解压后没有找到 $binary');
    }
    _log('llama-cuda: CUDA 后端已就绪（$binary）');
  }

  static void _silent(String line) {}
}
