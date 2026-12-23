import 'dart:async';

import 'package:flutter/material.dart';

import '../core/platform_keys.dart';
import '../state/app_scope.dart';
import '../state/app_state.dart';

/// 应用锁门锁（§11.4）：启动或从后台切回时先解锁，再进入首页。
///
/// - 移动端：local_auth 生物识别 / 设备锁屏凭据（biometricOnly=false 可回退 PIN/图案/密码）；
/// - 桌面端：密码（加盐哈希存 app_meta，校验通过才放行）。
/// 仅门锁，不加密数据库文件（SQLCipher 留 v1.1）。
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child});

  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> with WidgetsBindingObserver {
  AppState? _state;
  final TextEditingController _passwordController = TextEditingController();
  bool _locked = false;
  bool _authenticating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = AppScope.of(context);
    if (identical(_state, state)) return;
    _state?.removeListener(_onStateChanged);
    _state = state;
    state.addListener(_onStateChanged);
    _locked = state.appLockEnabled;
    if (_locked && isMobilePlatform()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_tryBiometric());
      });
    }
  }

  void _onStateChanged() {
    final state = _state;
    if (state == null) return;
    // 在设置页关掉门锁时立即放行（此时不会处于锁定态，除非被别处禁用）。
    if (!state.appLockEnabled && _locked && mounted) {
      setState(() => _locked = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (_state?.appLockEnabled ?? false) {
        setState(() {
          _locked = true;
          _error = null;
          _passwordController.clear();
        });
      }
    } else if (state == AppLifecycleState.resumed &&
        _locked &&
        isMobilePlatform() &&
        !_authenticating) {
      unawaited(_tryBiometric());
    }
  }

  Future<void> _tryBiometric() async {
    final state = _state;
    if (state == null || _authenticating || !mounted) return;
    setState(() {
      _authenticating = true;
      _error = null;
    });
    final ok = await state.authenticateAppLockBiometric();
    if (!mounted) return;
    setState(() {
      _authenticating = false;
      if (ok) {
        _locked = false;
      } else {
        _error = '验证未通过或已取消，可重试';
      }
    });
  }

  void _submitPassword() {
    final state = _state;
    if (state == null) return;
    if (state.verifyAppLockPassword(_passwordController.text)) {
      _passwordController.clear();
      setState(() {
        _locked = false;
        _error = null;
      });
    } else {
      setState(() => _error = '密码不正确，请重试');
    }
  }

  @override
  void dispose() {
    _state?.removeListener(_onStateChanged);
    WidgetsBinding.instance.removeObserver(this);
    _passwordController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_locked) return widget.child;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final mobile = isMobilePlatform();
    return Scaffold(
      key: const Key('app-lock-screen'),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(Icons.lock_outline, size: 56, color: scheme.primary),
                  const SizedBox(height: 14),
                  Text('MDiary 已锁定', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 6),
                  Text(
                    mobile ? '使用指纹、面容或设备锁屏密码解锁' : '请输入应用锁密码解锁',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 20),
                  if (mobile)
                    FilledButton.icon(
                      key: const Key('app-lock-biometric'),
                      onPressed: _authenticating ? null : _tryBiometric,
                      icon: const Icon(Icons.fingerprint),
                      label: Text(_authenticating ? '验证中…' : '解锁'),
                    )
                  else ...<Widget>[
                    TextField(
                      key: const Key('app-lock-password'),
                      controller: _passwordController,
                      autofocus: true,
                      obscureText: true,
                      onSubmitted: (_) => _submitPassword(),
                      decoration: const InputDecoration(
                        labelText: '应用锁密码',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        key: const Key('app-lock-unlock'),
                        onPressed: _submitPassword,
                        child: const Text('解锁'),
                      ),
                    ),
                  ],
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      key: const Key('app-lock-error'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
