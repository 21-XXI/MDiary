# 2026-12-21 secret_store 换 flutter_secure_storage（平台抽象层 1/4）

## 范围

- `lib/core/secret_store.dart`：重写为 flutter_secure_storage 后端 + 旧格式只读兼容。
- `lib/state/model_settings.dart`：启动迁移旧密文；upsert/remove 释放旧密钥。
- `lib/features/settings_page.dart`：模型对话框保存按钮改异步，Key 写入失败有提示。
- `lib/main.dart`：启动时 `SecretStore.init()`（先于 AppState）。
- `pubspec.yaml`：新增 `flutter_secure_storage: ^11.2.0`；ffi 注释改为「旧密文只读」。
- 测试：cloud_test 更新 + 新增 3 例（b64 兼容 / release / 控制器迁移落盘）。

## 改动

1. **存储形态**：明文密钥存平台安全存储（Windows DPAPI / macOS·iOS Keychain /
   Linux libsecret / Android Keystore），`models.json` 只存 `fss:<uuid>` 引用。
   消除此前「非 Windows 明文 base64 回落」的安全隐患。
2. **API 形态**：`unprotect` 保持同步（内存缓存，`init()` 启动装载），
   `ModelRuntime`/各同步 getter 零改动；`protect` 改异步——必须等平台写入成功
   才返回引用，失败抛出由 UI 提示，绝不静默丢 Key。
3. **旧格式兼容**：`dpapi:`（自写 ffi，带 "MDIA" 熵）与 `b64:` 只读可解；
   `ModelSettingsController` 构造时异步把存量旧密文迁移为 `fss:` 并落盘，
   解不开的（换机/换用户）原样保留下次再试。
4. **密钥卫生**：更换 Key / 删除模型配置时 `release()` 删除平台存储中的旧密钥。
5. **降级语义**：安全存储初始化失败不挡启动，退化为纯内存（Key 仅本次会话有效，
   重启重填），日志留痕；不再做任何明文落盘。

## 发现的问题

- **flutter_secure_storage Windows 插件需要 VS「C++ ATL」组件**（atlstr.h），
  本机 Build Tools 缺失导致首编失败；已静默安装
  `Microsoft.VisualStudio.Component.VC.ATL`（VS 官方组件，增量安装）。
  Linux 站需要 libsecret-1-dev / gnome-keyring，届时在 Linux 打包文档登记。
- **实机冒烟被单实例互斥挡住**：用户已安装的 MDiary 正在运行
  （`Global\MDiary.SingleInstance`），隔离目录 headless 进程被守卫直接退出。
  未动运行中实例；真实安全存储往返冒烟留到发布门槛（或关闭实例后补跑）。

## 风险与遗留

- 真实平台存储的读写往返未在实机验证（单测走内存后端）；插件为 Dart FFI 实现，
  无额外 DLL，Release 构建已通过，风险低。发布冒烟需覆盖：填 Key → 重启 → Key 仍在。
- 绿色版语义不变：密钥本就绑定 Windows 用户（DPAPI），拷文件夹搬家后 Key 需重填，
  与旧行为一致。
- 旧 `dpapi:` 密文在本机永远可解（ffi 只读路径保留）；跨机迁移仍解不开，属预期。
- `settings.json` 旧云端字段的 Key 经 `ModelRegistry.migration` 进入模型配置后
  同样被迁移覆盖。

## 验证数据（2026-12-21）

- `flutter analyze`：0 issue（8.3s）。
- `flutter test`：**634 全过**（631 + 新增 3：b64 只读兼容 / release 失效 / 迁移落盘）。
- `flutter build windows --release`：成功（装 ATL 后 22.1s）。
- `verify.ps1 -Local`：见提交正文。

## 回滚方式

- `git revert <本提交>`：回到自写 DPAPI（ffi）实现；已迁移为 `fss:` 的密文将解不开，
  需在设置里重填 Key（旧 `dpapi:` 存量不受影响）。