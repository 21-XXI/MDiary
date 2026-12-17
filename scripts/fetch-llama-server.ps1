# 下载内置 llama.cpp 引擎（llama-server），自动探测本机该用 CUDA / Vulkan / CPU 版
#
# 用法：
#   powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1
#   powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1 -Backend vulkan
#   powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1 -All
#   powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1 -ImportFromOllama qwen3:8b,bge-m3
#   powershell -ExecutionPolicy Bypass -File scripts\fetch-llama-server.ps1 -FromOllama -All
#
# -FromOllama：不联网，直接从已装 Ollama 的 lib\ollama 组装后端二进制
# （新版 Ollama 内置 llama-server + CUDA/Vulkan 运行库，拷出来即可独立运行）。
#
# 探测规则（与 lib/rag/llama_engine.dart 一致）：
#   System32\nvcuda.dll 存在 → CUDA（NVIDIA GPU）
#   System32\vulkan-1.dll 存在 → Vulkan（通用 GPU，A/I/N 都可用）
#   CPU 永远兜底
# 默认只下载优先级最高的后端；-All 把探测到的全下（运行时启动失败会逐级降级）。
#
# 目录布局（默认 <仓库>\dist\llama，发布时拷到 exe 旁，或用 MDIARY_LLAMA_HOME 指定）：
#   llama/bin/<backend>/llama-server.exe
#   llama/models/<name>.gguf
param(
    [ValidateSet('auto', 'cuda', 'vulkan', 'cpu')]
    [string]$Backend = 'auto',
    [switch]$All,
    [string]$Dest = '',
    [string[]]$ImportFromOllama = @(),
    [string]$Release = 'latest',
    # CUDA 12.4 兼容性最广（驱动 ≥ 551 即可）；新驱动可改 13.5
    [string]$CudaVersion = '12.4',
    # 不联网：从已装 Ollama 的二进制直接组装（国内下载慢时的捷径）
    [switch]$FromOllama
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if (-not $Dest) { $Dest = Join-Path $PSScriptRoot '..\dist\llama' }
$Dest = [System.IO.Path]::GetFullPath($Dest)
New-Item -ItemType Directory -Force -Path $Dest | Out-Null

# ───────────────────────── 硬件探测 ─────────────────────────

function Get-BackendOrder {
    $order = @()
    $sys32 = Join-Path ($env:SystemRoot ?? 'C:\Windows') 'System32'
    if (Test-Path (Join-Path $sys32 'nvcuda.dll')) { $order += 'cuda' }
    if (Test-Path (Join-Path $sys32 'vulkan-1.dll')) { $order += 'vulkan' }
    $order += 'cpu'
    return $order
}

$order = Get-BackendOrder
Write-Host "硬件探测：可用后端优先级 = $($order -join ' → ')"
if ($order -contains 'cuda') {
    $smi = Join-Path ($env:SystemRoot ?? 'C:\Windows') 'System32\nvidia-smi.exe'
    if (Test-Path $smi) { & $smi --query-gpu=name,memory.total --format=csv,noheader 2>$null | ForEach-Object { Write-Host "  GPU: $_" } }
}

$targets = if ($Backend -ne 'auto') { @($Backend) }
elseif ($All) { $order }
else { @($order[0]) }

# ───────────────────────── 本地组装（-FromOllama，零下载） ─────────────────────────

if ($FromOllama) {
    $lib = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\lib\ollama'
    if ($env:OLLAMA_LIB) { $lib = $env:OLLAMA_LIB }
    if (-not (Test-Path (Join-Path $lib 'llama-server.exe'))) {
        throw "找不到 Ollama 内置的 llama-server：$lib（新版 Ollama 才有；旧版请走下载模式）"
    }
    foreach ($b in $targets) {
        $outDir = Join-Path $Dest "bin\$b"
        if (Test-Path (Join-Path $outDir 'llama-server.exe')) {
            Write-Host "[$b] 已存在，跳过（删除 $outDir 可重做）"
            continue
        }
        New-Item -ItemType Directory -Force -Path $outDir | Out-Null
        # 根目录：llama-server.exe + libllama/ggml 基础库 + CPU 后端
        Get-ChildItem -LiteralPath $lib -File | Copy-Item -Destination $outDir -Force
        $sub = switch ($b) {
            'cuda' { if (Test-Path (Join-Path $lib 'cuda_v12')) { 'cuda_v12' } elseif (Test-Path (Join-Path $lib 'cuda_v13')) { 'cuda_v13' } else { $null } }
            'vulkan' { 'vulkan' }
            'cpu' { $null }
        }
        if ($b -ne 'cpu' -and -not $sub) { Write-Warning "[$b] Ollama 里没有对应运行库目录，跳过"; Remove-Item -LiteralPath $outDir -Recurse -Force; continue }
        if ($sub) { Get-ChildItem -LiteralPath (Join-Path $lib $sub) -File | Copy-Item -Destination $outDir -Force }
        Write-Host "[$b] 从 Ollama 组装完成 → $outDir"
    }
} else {

# ───────────────────────── 下载与解压 ─────────────────────────

# llama.cpp 的二进制发布都是 prerelease（bXXXX），/releases/latest 拿不到；
# 取最近发布里第一个带 Windows 资产的。
$headers = @{ 'User-Agent' = 'mdiary-fetch' }
if ($Release -eq 'latest') {
    $recent = Invoke-RestMethod -Uri 'https://api.github.com/repos/ggml-org/llama.cpp/releases?per_page=10' -Headers $headers -TimeoutSec 30
    $releaseInfo = $recent | Where-Object { $_.assets.name -match 'bin-win-cpu-x64\.zip$' } | Select-Object -First 1
    if (-not $releaseInfo) { throw '最近 10 个发布里都没有 Windows 二进制资产' }
} else {
    $releaseInfo = Invoke-RestMethod -Uri "https://api.github.com/repos/ggml-org/llama.cpp/releases/tags/$Release" -Headers $headers -TimeoutSec 30
}
Write-Host "版本：$($releaseInfo.tag_name)"

function Find-Asset([string]$pattern) {
    return $releaseInfo.assets | Where-Object { $_.name -match $pattern } | Select-Object -First 1
}

function Expand-Flatten([string]$zip, [string]$outDir) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("llama-dl-" + [guid]::NewGuid().ToString('N'))
    Expand-Archive -LiteralPath $zip -DestinationPath $tmp -Force
    # 有的 zip 顶层套一层目录：找到 llama-server.exe / dll 所在层再平铺
    $root = $tmp
    $exe = Get-ChildItem -LiteralPath $tmp -Recurse -Filter '*.dll' | Select-Object -First 1
    $probe = Get-ChildItem -LiteralPath $tmp -Recurse -Filter 'llama-server.exe' | Select-Object -First 1
    if ($probe) { $root = $probe.DirectoryName }
    elseif ($exe) { $root = $exe.DirectoryName }
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null
    Get-ChildItem -LiteralPath $root | Move-Item -Destination $outDir -Force
    Remove-Item -LiteralPath $tmp -Recurse -Force
}

function Fetch-Asset($asset, [string]$outDir) {
    if (-not $asset) { return }
    $zip = Join-Path ([System.IO.Path]::GetTempPath()) $asset.name
    if (-not (Test-Path $zip)) {
        Write-Host "  下载 $($asset.name)（$([math]::Round($asset.size / 1MB, 1)) MB）…"
        # 国内直连 GitHub 常被断流：直连失败自动换加速镜像
        $mirrors = @('', 'https://gh-proxy.com/', 'https://ghfast.top/', 'https://ghproxy.net/')
        $ok = $false
        foreach ($m in $mirrors) {
            $url = if ($m) { $m + $asset.browser_download_url } else { $asset.browser_download_url }
            try {
                Invoke-WebRequest -Uri $url -OutFile $zip -TimeoutSec 1800
                $ok = $true
                break
            } catch {
                if (Test-Path $zip) { Remove-Item -LiteralPath $zip -Force }
                Write-Host "    $(if ($m) { $m } else { '直连' }) 失败，换下一个源…"
            }
        }
        if (-not $ok) { throw "下载 $($asset.name) 失败：直连与镜像都不通" }
    } else {
        Write-Host "  使用已缓存的 $($asset.name)"
    }
    Expand-Flatten $zip $outDir
}

foreach ($b in $targets) {
    $outDir = Join-Path $Dest "bin\$b"
    if (Test-Path (Join-Path $outDir 'llama-server.exe')) {
        Write-Host "[$b] 已存在，跳过（删除 $outDir 可重下）"
        continue
    }
    Write-Host "[$b] 下载中…"
    switch ($b) {
        'cuda' {
            $asset = Find-Asset ('llama-b\d+-bin-win-cuda-' + [regex]::Escape($CudaVersion) + '-x64\.zip$')
            if (-not $asset) { throw "该发布没有 Windows CUDA $CudaVersion 资产" }
            Fetch-Asset $asset $outDir
            # CUDA 运行库（cudart/cublas）单独一个 zip，版本号要跟主包一致
            $cudart = Find-Asset ('cudart-llama-bin-win-cuda-' + [regex]::Escape($CudaVersion) + '-x64\.zip$')
            if ($cudart) { Fetch-Asset $cudart $outDir }
            else { Write-Warning '  没找到配套 cudart 包；若启动报缺 DLL，请安装 CUDA Runtime 或改用 -Backend vulkan' }
        }
        'vulkan' { Fetch-Asset (Find-Asset 'llama-b\d+-bin-win-vulkan-x64\.zip$') $outDir }
        'cpu'    { Fetch-Asset (Find-Asset 'llama-b\d+-bin-win-cpu-x64\.zip$') $outDir }
    }
    if (-not (Test-Path (Join-Path $outDir 'llama-server.exe'))) { throw "[$b] 解压后没有 llama-server.exe" }
    Write-Host "[$b] 就绪 → $outDir"
}

}

# ───────────────────────── 从 Ollama 导入 GGUF ─────────────────────────
# Ollama 的模型 blob 本来就是 GGUF，直接拷出来即可，不用重新下载。

if ($ImportFromOllama.Count -gt 0) {
    # pwsh -File 传参不会拆逗号，这里兼容 "a,b" 写法
    $ImportFromOllama = $ImportFromOllama | ForEach-Object { $_ -split ',' } | Where-Object { $_ }
    $ollamaModels = Join-Path $env:USERPROFILE '.ollama\models'
    if (-not (Test-Path $ollamaModels)) { throw "找不到 Ollama 模型目录：$ollamaModels" }
    $modelsOut = Join-Path $Dest 'models'
    New-Item -ItemType Directory -Force -Path $modelsOut | Out-Null
    foreach ($name in $ImportFromOllama) {
        $parts = $name -split ':'
        $tag = if ($parts.Count -gt 1) { $parts[1] } else { 'latest' }
        $manifest = Join-Path $ollamaModels "manifests\registry.ollama.ai\library\$($parts[0])\$tag"
        if (-not (Test-Path $manifest)) { Write-Warning "没有 $name 的 manifest，跳过（先 ollama pull $name）"; continue }
        $json = Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json
        $layer = $json.layers | Where-Object { $_.mediaType -eq 'application/vnd.ollama.image.model' } | Select-Object -First 1
        if (-not $layer) { Write-Warning "$name 的 manifest 里没有模型层，跳过"; continue }
        $blob = Join-Path $ollamaModels ('blobs\' + ($layer.digest -replace ':', '-'))
        if (-not (Test-Path $blob)) { Write-Warning "$name 的 blob 缺失，跳过"; continue }
        $outName = if ($tag -eq 'latest') { "$($parts[0]).gguf" } else { "$($parts[0])-$tag.gguf" }
        $outFile = Join-Path $modelsOut $outName
        if (Test-Path $outFile) { Write-Host "[$name] 已导入过 → $outFile"; continue }
        Write-Host "[$name] 复制 GGUF（$([math]::Round($layer.size / 1GB, 2)) GB）→ $outFile"
        Copy-Item -LiteralPath $blob -Destination $outFile
    }
}

Write-Host ''
Write-Host "完成。目录：$Dest"
Write-Host '发布：把 llama 文件夹拷到 mdiary.exe 旁边；开发：设置环境变量 MDIARY_LLAMA_HOME 指向它。'
Write-Host '然后在 设置 → 模型 添加「内置引擎」配置，模型名填 llama/models 下的 GGUF 文件名。'