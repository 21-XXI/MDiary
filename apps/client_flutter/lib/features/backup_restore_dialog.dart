import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/formatters.dart';
import '../state/app_state.dart';
import '../state/library_controller.dart';

/// 打开「还原备份」面板。
Future<void> showBackupRestore(
  BuildContext context, {
  required AppState state,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => BackupRestoreDialog(state: state),
  );
}

/// 备份列表 + 还原。
///
/// 只做「把备份覆盖到当前库」：覆盖前自动另存当前库，还原后清空 AI 索引。
class BackupRestoreDialog extends StatefulWidget {
  const BackupRestoreDialog({super.key, required this.state});

  final AppState state;

  @override
  State<BackupRestoreDialog> createState() => _BackupRestoreDialogState();
}

class _BackupRestoreDialogState extends State<BackupRestoreDialog> {
  List<BackupInfo> _infos = const <BackupInfo>[];
  bool _busy = false;
  String? _busyLabel;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _infos = widget.state.listBackupInfos();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final width = math.min(760.0, math.max(420.0, screen.width - 48));
    final height = math.min(560.0, math.max(320.0, screen.height - 80));
    return Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 8, 10),
              child: Row(
                children: <Widget>[
                  Icon(Icons.restore, size: 20, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '还原备份',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '用 backups 里的快照替换当前库',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (width >= 640)
                    TextButton.icon(
                      onPressed: _busy ? null : _backupNow,
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: const Text('立即备份'),
                    )
                  else
                    IconButton(
                      tooltip: '立即备份',
                      onPressed: _busy ? null : _backupNow,
                      icon: const Icon(Icons.save_outlined),
                    ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _busy ? null : () => setState(_load),
                    icon: const Icon(Icons.refresh),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            if (_busy)
              const LinearProgressIndicator(minHeight: 2)
            else
              const Divider(height: 1),
            Expanded(
              child: _infos.isEmpty
                  ? _buildEmpty(theme, scheme)
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: _infos.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) => _buildRow(
                        theme,
                        scheme,
                        _infos[index],
                      ),
                    ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      _busy
                          ? (_busyLabel ?? '处理中…')
                          : '还原前会把当前库另存为 mdiary-before-restore-*.sqlite；'
                                '还原后 AI 索引会清空重建，日报与灵魂档案保留。',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty(ThemeData theme, ColorScheme scheme) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.inventory_2_outlined, size: 44, color: scheme.outline),
            const SizedBox(height: 12),
            Text('还没有备份', style: theme.textTheme.titleSmall),
            const SizedBox(height: 6),
            Text(
              '每天首次启动会自动备份一份，也可以现在手动生成。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _busy ? null : _backupNow,
              icon: const Icon(Icons.save_outlined, size: 18),
              label: const Text('立即备份'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRow(ThemeData theme, ColorScheme scheme, BackupInfo info) {
    final unreadable = !info.readable;
    return ListTile(
      isThreeLine: true,
      leading: Icon(
        info.isBeforeRestore ? Icons.shield_outlined : Icons.archive_outlined,
        color: info.isBeforeRestore ? scheme.tertiary : scheme.primary,
      ),
      title: Row(
        children: <Widget>[
          Flexible(
            child: Text(
              formatDateTime(info.modifiedAt),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (info.isBeforeRestore) ...<Widget>[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: scheme.tertiaryContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '还原前自动备份',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onTertiaryContainer,
                ),
              ),
            ),
          ],
        ],
      ),
      subtitle: Text(
        unreadable
            ? '无法读取这个文件（可能损坏或不是 MDiary 库）'
            : '${info.entries} 篇 · ${formatBytes(info.sizeBytes)} · '
                  'schema v${info.schemaVersion} · ${p.basename(info.name)}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.labelSmall?.copyWith(
          color: unreadable ? scheme.error : scheme.onSurfaceVariant,
        ),
      ),
      trailing: FilledButton.tonal(
        onPressed: _busy || unreadable ? null : () => _restore(info),
        child: const Text('还原'),
      ),
    );
  }

  Future<void> _backupNow() async {
    final messenger = ScaffoldMessenger.of(context);
    setState(() {
      _busy = true;
      _busyLabel = '正在备份当前库…';
    });
    try {
      final path = await widget.state.backupDatabase();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyLabel = null;
        _load();
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '已备份：${p.basename(path)}（${formatBytes(File(path).lengthSync())}）',
          ),
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyLabel = null;
      });
      messenger.showSnackBar(SnackBar(content: Text('备份失败：$error')));
    }
  }

  Future<void> _restore(BackupInfo info) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('用这份备份覆盖当前库？'),
        content: Text(
          '备份时间：${formatDateTime(info.modifiedAt)}\n'
          '备份里有 ${info.entries} 篇日记。\n\n'
          '当前库会先自动另存一份（mdiary-before-restore），'
          '还原后又想退回时，可以从列表里选那份「还原前自动备份」。\n'
          'AI 索引会清空重建，日报和灵魂档案保留但可能基于旧内容。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('覆盖并还原'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _busyLabel = '正在还原，界面会短暂卡住…';
    });
    try {
      final result = await widget.state.restoreBackup(info.path);
      if (!mounted) return;
      navigator.pop();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '已还原到 ${formatDateTime(info.modifiedAt)} 的备份（${result.entries} 篇）；'
            '还原前的库已存为 ${p.basename(result.safetyBackup)}',
          ),
          duration: const Duration(seconds: 6),
        ),
      );
    } on Object catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyLabel = null;
      });
      messenger.showSnackBar(
        SnackBar(
          content: Text('$error'),
          duration: const Duration(seconds: 8),
        ),
      );
    }
  }
}