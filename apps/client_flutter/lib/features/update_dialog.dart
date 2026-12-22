import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/app_info.dart';
import '../core/formatters.dart';
import '../core/updater.dart';
import '../state/app_scope.dart';

/// 启动时静默检查更新（24 小时内只查一次；网络失败静默忽略）。
Future<void> maybeAutoCheckUpdate(BuildContext context) async {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return;
  // macOS/Linux 暂不支持应用内自更新：不自动检查，避免把 Windows 包当更新弹出来。
  if (!supportsInPlaceUpdate()) return;
  final state = AppScope.of(context);
  const key = 'update_last_check';
  final now = DateTime.now().millisecondsSinceEpoch;
  final last = state.metaRepo.getInt(key) ?? 0;
  if (now - last < const Duration(hours: 24).inMilliseconds) return;
  state.metaRepo.set(key, '$now');
  UpdateInfo? info;
  try {
    info = await fetchLatestUpdate();
  } on Object {
    return;
  }
  if (info == null || !context.mounted) return;
  unawaited(showUpdateDialog(context, info: info));
}

/// 设置页手动「检查更新」：返回一句结果提示给 SnackBar；有更新时直接弹更新对话框。
Future<String> checkForUpdatesInteractive(BuildContext context) async {
  if (!supportsInPlaceUpdate()) {
    return '当前平台暂不支持应用内更新，请到 GitHub Releases 页面手动下载。';
  }
  UpdateInfo? info;
  try {
    info = await fetchLatestUpdate();
  } on UpdateException catch (error) {
    return error.message;
  } on Object catch (error) {
    return '检查更新失败：$error';
  }
  if (info == null) return '已是最新版本（$appVersionLabel）';
  if (!context.mounted) return '发现新版本 ${info.tag}';
  unawaited(showUpdateDialog(context, info: info));
  return '发现新版本 ${info.tag}';
}

/// 新版本对话框：展示更新说明，一键下载并覆盖重启。
Future<void> showUpdateDialog(
  BuildContext context, {
  required UpdateInfo info,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => _UpdateDialog(info: info),
  );
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.info});

  final UpdateInfo info;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _downloading = false;
  int _received = 0;
  int _total = 0;
  String? _error;

  UpdateInfo get info => widget.info;

  bool get _canInstallInPlace =>
      supportsInPlaceUpdate() &&
      !Platform.environment.containsKey('FLUTTER_TEST');

  Future<void> _downloadAndInstall() async {
    final state = AppScope.of(context);
    setState(() {
      _downloading = true;
      _received = 0;
      _total = info.sizeBytes;
      _error = null;
    });
    try {
      final zip = await downloadUpdateZip(
        info,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            _total = total > 0 ? total : info.sizeBytes;
          });
        },
      );
      if (!mounted) return;
      // 覆盖安装前先把草稿和历史快照强制落库，避免退出丢最后几秒的输入。
      await state.flushNow(forceSnapshot: true);
      final exe = Platform.resolvedExecutable;
      final installDir = p.dirname(exe);
      await launchUpdateInstall(
        zipFile: zip,
        installDir: installDir,
        exePath: exe,
        pid: pid,
      );
      exit(0);
    } on UpdateException catch (error) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = error.message;
      });
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = '更新失败：$error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final progress = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
    return AlertDialog(
      title: Text('发现新版本 ${info.tag}'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '当前版本 $appVersionLabel · 安装包 ${formatBytes(info.sizeBytes)}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (info.notes.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: SelectableText(
                    info.notes,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ),
            ],
            if (_downloading) ...<Widget>[
              const SizedBox(height: 14),
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 6),
              Text(
                _total > 0
                    ? '下载中 ${formatBytes(_received)} / ${formatBytes(_total)}'
                    : '下载中 ${formatBytes(_received)}',
                style: theme.textTheme.labelSmall,
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
            if (!_canInstallInPlace) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                '当前环境不支持应用内覆盖安装，请到 Releases 页面手动下载。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _downloading ? null : () => Navigator.of(context).pop(),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: (_downloading || !_canInstallInPlace)
              ? null
              : _downloadAndInstall,
          child: Text(_downloading ? '下载中…' : '下载并安装重启'),
        ),
      ],
    );
  }
}