# 2026-12-22 Linux libsecret/gnome-keyring 实测与 keyring 未解锁卡死修复（§11 多端移植 · Linux 站）

## 范围

- `lib/core/secret_store.dart`：
  - 新增 `SecretStore.storageTimeout`（默认 3s，非 const，测试可调短）；
  - `init({storage, timeout, linuxProbe, isLinux})`：Linux 下先调 `_linuxSecretServiceReady()`
    （`gdbus call org.freedesktop.DBus.GetNameOwner org.freedesktop.secrets`，2s 超时）——
    总线没有属主就直接降级为内存后端（`_storage=null; _secureReady=false`），**不调用插件**；
    有属主再 `readAll().timeout(...)` 装载 `mdiary.secret.` 前缀条目；
  - `protect` 写入加 `storageTimeout` 超时；`release` 改为拿 `_storage` 后 `delete(...).timeout(...)`
    并 try/catch（超时被吞，不影响内存缓存移除）。
- 新增 `test/secret_store_timeout_test.dart`（平台中立，5 测，`_FakeStorage` 覆盖 readAll/write/delete）：
  正常只装前缀；Linux 预检 false → 降级且不碰 readAll；预检 true → 正常装载；
  readAll 挂死 → init 按超时（50ms）降级、protect 走内存往返；write 卡死 → protect 抛
  `TimeoutException`、release 超时被吞。
- 新增 `integration_test/secret_store_linux_test.dart`（Linux 真机跨进程往返，跑两次）与
  `integration_test/secret_store_linux_degrade_test.dart`（keyring 未运行 → 预检降级 2 测）；
  `pubspec.yaml` dev_dependencies 加 `integration_test: sdk: flutter`。
- 文档：`docs/development.md` Linux 小节新增「Linux API Key 存储」段（WSL 手动起 keyring、
  预检降级行为、集成测试跑法）；`docs/architecture.md` §7 API Key 加密行更新；
  `docs/project.md` §11.6 / §12.3（libsecret 已过，剩余 llama 引擎）。

## 实测记录（Arch WSL，dev 用户，2026-12-22）

- 会话总线 `unix:path=/run/user/1000/bus`，`systemctl --user` running；初始 `~/.local/share/keyrings` 空。
- 健康态启动方式（无桌面登录管理器）：`echo -n "<密码>" | gnome-keyring-daemon --daemonize --unlock --components=secrets`
  → 生成 `login.keyring`、`user.keystore`；`secret-tool` 往返 OK。
- 插件落盘形态（`flutter_secure_storage_linux 3.0.3`）：全部键存成一个 keyring 条目，
  label `com.mdiary.mdiary/FlutterSecureStorage`、attribute `account=com.mdiary.mdiary.secureStorage`，
  secret 是 JSON `{"mdiary.secret.<uuid>":"<明文>"}`；release 后变 `{}`。
- 健康 keyring：`secret_store_linux_test.dart` phase1 写入 → phase2 新进程读回+释放，均通过；
  `secret-tool search --all account com.mdiary.mdiary.secureStorage` 可见明文→空。
- **发现的 bug**：keyring 锁着 / daemon 没跑但 `login.keyring` 存在时，libsecret 调用触发
  D-Bus 自动拉起 `/usr/bin/gnome-keyring-daemon --start --foreground --components=secrets`
  并卡在解锁，`init()` 的 `readAll()` 永不返回（实测挂 8 分钟+）；该阻塞会连整个 Dart 事件
  循环一起冻住——4s Timer、`Future.delayed`、`.timeout(3s)` 全不触发。
- 修复后验证（Arch）：
  - `flutter test --concurrency=1 test/secret_store_timeout_test.dart` 5/5 通过；
  - 停掉 keyring 后跑 `secret_store_linux_degrade_test.dart -d linux`：2/2 通过，rc=0，wall=11s，
    marker `secure=false / init_elapsed_ms=69 / back=sk-memory-only / after_release=null`，
    `pgrep -f gnome-keyring-daemon` 无残留（未触发激活）；
  - 重新解锁 daemon 后重跑 `secret_store_linux_test.dart` 两阶段均通过，ref 文件已清。
- Windows：`flutter pub get`、`flutter analyze` 无问题；`verify.ps1 -Local` 645 测试通过（bump 后复跑）。

## 风险

- 若运行中途 keyring 被锁/被杀，写入路径调用 libsecret 仍可能卡住平台线程（Dart `.timeout`
  救不了同步阻塞的 FFI 调用）；正常场景已由启动预检避开，已知限制记入文档。
- 预检依赖 `gdbus`（glib2，GTK 应用必有）与 D-Bus 会话总线；无总线/MDIARY_HOME 之类环境
  预检失败即降级，行为与「没有 keyring」一致，不报错。
- `integration_test` 作为 dev 依赖只增不减：Windows 侧多一层 pub 解析，不影响产物与运行。
- 旧 `dpapi:`/`b64:` 只读兼容逻辑未动。

## 回滚方式

- `git revert <本提交>` + 删除 `integration_test/` 目录：回到仅靠 libsecret 直接调用、无预检
  无超时的版本（WSL 下 keyring 未启动会卡死，仅建议在真 Linux 桌面使用）。