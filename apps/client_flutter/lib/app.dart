import 'dart:async';

import 'package:flutter/material.dart';

import 'core/platform_keys.dart';
import 'core/share_receiver.dart';
import 'core/theme.dart';
import 'features/app_lock_gate.dart';
import 'features/home_page.dart';
import 'state/app_scope.dart';
import 'state/app_state.dart';

class MDiaryApp extends StatefulWidget {
  const MDiaryApp({super.key, required this.state});

  final AppState state;

  @override
  State<MDiaryApp> createState() => _MDiaryAppState();
}

class _MDiaryAppState extends State<MDiaryApp> {
  @override
  void initState() {
    super.initState();
    // 移动端分享接收（§11.4）：冷启动取一次原生 pending，热启动监听 onShare。
    // 监听挂在 MaterialApp 外层，即使处于应用锁页也不会漏掉分享事件。
    if (isMobilePlatform()) {
      MobileShareChannel.listen(_onShared);
      unawaited(_takeInitialShare());
    }
  }

  Future<void> _takeInitialShare() async {
    final content = await MobileShareChannel.takeInitial();
    if (content != null) _onShared(content);
  }

  void _onShared(SharedContent content) {
    unawaited(_applyShared(content));
  }

  Future<void> _applyShared(SharedContent content) async {
    try {
      final count = await widget.state.importSharedContent(content);
      widget.state.notifyUser(
        count == 0 ? '没有可用的分享内容（文件过大或无法读取）' : '已把 $count 项分享内容追加到今天的日记',
      );
    } on Object catch (error) {
      widget.state.notifyUser('接收分享失败：$error');
    }
  }

  @override
  void dispose() {
    if (isMobilePlatform()) {
      MobileShareChannel.stopListening();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return AppScope(
      state: state,
      child: ListenableBuilder(
        // 只监听外观：输入/保存/搜索等高频 notify 不重建 MaterialApp 整树。
        listenable: state.appearance,
        builder: (context, _) {
          final fontFamily = state.uiFont.isEmpty ? null : state.uiFont;
          return MaterialApp(
            title: 'MDiary',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.light(fontFamily: fontFamily),
            darkTheme: AppTheme.dark(fontFamily: fontFamily),
            themeMode: state.themeMode,
            home: const AppLockGate(child: HomePage()),
          );
        },
      ),
    );
  }
}
