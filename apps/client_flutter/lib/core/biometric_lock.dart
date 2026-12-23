import 'package:local_auth/local_auth.dart';

/// 生物识别解锁回调（单测可注入假实现）。
typedef BiometricCheck = Future<bool> Function();

/// 设备是否具备本地认证能力（生物识别或设备锁屏凭据）。
typedef BiometricAvailability = Future<bool> Function();

/// 调系统生物识别 / 设备锁屏凭据弹窗（local_auth）。
///
/// `biometricOnly: false` 允许在指纹/面容不可用时回退到 PIN/图案/密码，
/// 避免用户删掉指纹后被自己的门锁锁在外面；`persistAcrossBackgrounding`
/// 让验证过程被来电等打断后回到前台还能继续。
Future<bool> authenticateBiometricPrompt() async {
  try {
    final auth = LocalAuthentication();
    return await auth.authenticate(
      localizedReason: '解锁 MDiary 日记',
      biometricOnly: false,
      persistAcrossBackgrounding: true,
    );
  } on Object {
    return false;
  }
}

Future<bool> deviceBiometricAvailable() async {
  try {
    final auth = LocalAuthentication();
    return await auth.isDeviceSupported();
  } on Object {
    return false;
  }
}
