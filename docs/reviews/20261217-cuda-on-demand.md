# 审查记录：CUDA 后端改为按需下载（2026-12-17）

## 范围

- 新增 `lib/rag/llama_cuda.dart`：从 GitHub Releases latest 挑 `*-llama-cuda-addon.zip`
  资产 → 断点续传下载（`.part` + Range，与模型同款）→ `tar.exe` 解压到 llama 根目录 →
  校验 `bin/cuda/llama-server.exe` 就位；环境变量 `MDIARY_CUDA_ADDON_URL` 可覆盖镜像。
- `lib/rag/llama_models.dart`：抽出通用 `downloadResumableFrom`（模型与 CUDA 共用）；
  `LlamaModelDownloader` 行为与日志不变。
- `lib/rag/llama_engine.dart`：`ensure()` 在启动前调用 `_ensureCudaBackend()`——
  检测到 NVIDIA（`nvcuda.dll`）且缺 CUDA 二进制时按需补全，并发去重，失败仅记日志
  并降级 Vulkan/CPU；可注入 `cudaProvisioner` 测试。
- `scripts/package.ps1`：恢复精简默认（CPU + Vulkan，~71MB），CUDA 单独出
  `*-llama-cuda-addon.zip` 作为 Release 资产；`-WithCuda` 仍可全内置（离线场景）。
- 设置页内置引擎说明、README、release-notes、development.md 同步；重出三包。
- 测试：新增 `llama_cuda_test.dart`（资产挑选、下载解压清理）与引擎两条
  （缺 CUDA 先补全再选中 / 补全失败降级不阻断）。

## 原因

用户要求 CUDA 像模型一样按需下载：主包回到 ~71MB，NVIDIA 用户首次使用 AI 时自动拉取
915MB 增强包，非 N 卡用户不再背负体积。

## 风险

- 首次使用 AI 在 N 卡机器上会多一次 915MB 下载（与模型下载同时段，失败自动降级）。
- 依赖 Release 里存在 `*-llama-cuda-addon.zip` 资产；缺资产时降级 Vulkan/CPU（不阻断）。
- 解压依赖 Windows 自带 `tar.exe`（Win10 1803+）。
- 自动更新 `parseLatestRelease` 只选含 windows/win 的 zip 资产，不会被 addon 误选。

## 验证

- `flutter analyze` 0 issue；`flutter test` **629 全绿**（+4 条新用例）。
- package.ps1 重出：zip 71.1 MB / MSI 71.0 MB / cuda-addon 915 MB；
  新 SHA256 写入 dist/SHA256SUMS.txt。
- MSI 沿用 msilib 同一脚本重建并签名（ProductCode 变更）。

## 回滚

`git revert` 本提交恢复随包 CUDA 版本逻辑；重新 `package.ps1 -WithCuda` 即回内嵌形态。