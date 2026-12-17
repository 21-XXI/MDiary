# MDiary 出包：构建 Release → 组装发布目录（含内置引擎 CPU/Vulkan 后端）→ zip + SHA256
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\package.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\package.ps1 -SkipBuild
#   powershell -ExecutionPolicy Bypass -File scripts\package.ps1 -WithCuda   # CUDA 并入主包（离线场景）
#
# 前置：dist\llama\bin\{cpu,vulkan} 已就位（scripts\fetch-llama-server.ps1）。
# CUDA 默认不随主包：应用首次使用 AI 时按需下载 GitHub Releases 的增强包
# MDiary-<ver>-llama-cuda-addon.zip（约 915MB，断点续传，失败降级 Vulkan/CPU）；
# 发布时把该增强包上传为 Release 资产即可。-WithCuda 则把 CUDA 并入主包、不再单独出增强包。
# 模型不随包分发，首次使用程序内按需下载。
param(
    [switch]$SkipBuild,
    [switch]$WithCuda,
    [switch]$SkipCudaAddon
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot

# flutter 不在 PATH 时尝试常见安装位置
if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    foreach ($c in @('C:\src\flutter\bin', 'C:\flutter\bin', "$env:USERPROFILE\flutter\bin")) {
        if (Test-Path (Join-Path $c 'flutter.bat')) { $env:PATH = "$c;$env:PATH"; break }
    }
}

$pubspec = Get-Content (Join-Path $repo 'apps\client_flutter\pubspec.yaml') -Raw
$version = [regex]::Match($pubspec, '(?m)^version:\s*([\d.]+)').Groups[1].Value
if (-not $version) { throw '读不到 pubspec 版本号' }
$name = "MDiary-$version-windows-x64"
$dist = Join-Path $repo 'dist'
$pkg = Join-Path $dist $name
Write-Host "==> 出包 $name" -ForegroundColor Cyan

if (-not $SkipBuild) {
    & (Join-Path $PSScriptRoot 'build.ps1')
    if ($LASTEXITCODE -ne 0) { throw '构建失败' }
}
$release = Join-Path $repo 'apps\client_flutter\build\windows\x64\runner\Release'
if (-not (Test-Path (Join-Path $release 'mdiary.exe'))) { throw "缺少构建产物：$release" }

# ── 组装发布目录 ──
if (Test-Path $pkg) { Remove-Item -LiteralPath $pkg -Recurse -Force }
New-Item -ItemType Directory -Force -Path $pkg | Out-Null
Copy-Item "$release\*" -Destination $pkg -Recurse -Force

$llamaSrc = Join-Path $dist 'llama'
$backends = if ($WithCuda) { @('cpu', 'vulkan', 'cuda') } else { @('cpu', 'vulkan') }
foreach ($b in $backends) {
    $src = Join-Path $llamaSrc "bin\$b"
    if (-not (Test-Path (Join-Path $src 'llama-server.exe'))) {
        throw "缺少后端 $b：先运行 scripts\fetch-llama-server.ps1（可用 -FromOllama 零下载组装）"
    }
    $dst = Join-Path $pkg "llama\bin\$b"
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    Copy-Item "$src\*" -Destination $dst -Recurse -Force
}
# 模型目录留空（首次使用按需下载）；不拷 dist\llama\models
New-Item -ItemType Directory -Force -Path (Join-Path $pkg 'llama\models') | Out-Null

@'
MDiary — 内置 AI 引擎版说明
============================
本地 AI 开箱即用，无需安装任何外部软件：
- 后端自动探测：CUDA → Vulkan → CPU（本包带 CPU + Vulkan，GPU 加速开箱即用）
  NVIDIA 显卡的 CUDA 后端首次使用 AI 时自动按需下载（约 915MB，断点续传），
  下载失败或断网时自动降级 Vulkan/CPU，不影响使用
- 模型首次使用自动下载：qwen3-8b 约 4.7 GB（对话/生成）、bge-m3 约 1.1 GB（向量）
  国内自动走 hf-mirror 镜像，支持断点续传；也可手动把 GGUF 放进 llama\models\
- 想用云端大模型：设置 → 模型 里添加 OpenAI 兼容配置并绑定角色即可

数据目录默认在 exe 旁的 MDiaryData\（绿色版，整个文件夹可搬走）。
'@ | Set-Content -LiteralPath (Join-Path $pkg 'README.txt') -Encoding utf8

# ── 主包 zip ──
$zip = Join-Path $dist "$name.zip"
if (Test-Path $zip) { Remove-Item -LiteralPath $zip -Force }
Write-Host '==> 压缩主包…' -ForegroundColor Cyan
Compress-Archive -LiteralPath $pkg -DestinationPath $zip -CompressionLevel Optimal

# ── CUDA 增强包（默认单独出，供应用内按需下载） ──
$addonZip = Join-Path $dist "MDiary-$version-llama-cuda-addon.zip"
if (-not $WithCuda -and -not $SkipCudaAddon) {
    $cudaSrc = Join-Path $llamaSrc 'bin\cuda'
    if (Test-Path (Join-Path $cudaSrc 'llama-server.exe')) {
        $stage = Join-Path ([System.IO.Path]::GetTempPath()) ("mdiary-cuda-" + [guid]::NewGuid().ToString('N'))
        $stageCuda = Join-Path $stage 'llama\bin\cuda'
        New-Item -ItemType Directory -Force -Path $stageCuda | Out-Null
        Copy-Item "$cudaSrc\*" -Destination $stageCuda -Recurse -Force
        if (Test-Path $addonZip) { Remove-Item -LiteralPath $addonZip -Force }
        Write-Host '==> 压缩 CUDA 增强包…' -ForegroundColor Cyan
        Compress-Archive -LiteralPath (Join-Path $stage 'llama') -DestinationPath $addonZip -CompressionLevel Optimal
        Remove-Item -LiteralPath $stage -Recurse -Force
    } else {
        Write-Warning '没有 CUDA 后端，跳过增强包'
    }
}

# ── 校验和（追加到 SHA256SUMS.txt） ──
$sums = Join-Path $dist 'SHA256SUMS.txt'
$lines = @('', "MDiary v$version (Windows x64) 校验  $(Get-Date -Format 'yyyy-MM-dd HH:mm')")
foreach ($f in @($zip, $addonZip)) {
    if (Test-Path $f) {
        $h = (Get-FileHash -LiteralPath $f -Algorithm SHA256).Hash.ToLower()
        $size = (Get-Item $f).Length
        $lines += "$h  $(Split-Path -Leaf $f)  ($size bytes)"
    }
}
Add-Content -LiteralPath $sums -Value ($lines -join "`r`n") -Encoding utf8

Write-Host '==> 完成' -ForegroundColor Green
foreach ($f in @($zip, $addonZip)) {
    if (Test-Path $f) { Write-Host ('    {0}  {1:N1} MB' -f $f, ((Get-Item $f).Length / 1MB)) }
}
Write-Host "    发布目录: $pkg"