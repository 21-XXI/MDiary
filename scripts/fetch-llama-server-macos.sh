#!/usr/bin/env bash
# 下载内置 llama.cpp 引擎（llama-server，macOS arm64），预编译版自带 Metal
#
# 用法（在 Mac 上执行；Linux/WSL 也能跑下载解压检查布局，二进制无法执行只会警告）：
#   bash scripts/fetch-llama-server-macos.sh              # 下载最新版到 <仓库>/dist/llama-macos
#   bash scripts/fetch-llama-server-macos.sh --release b13590
#   bash scripts/fetch-llama-server-macos.sh --dest "$HOME/Library/Application Support/MDiary/llama"
#
# 说明：
#   - llama.cpp 目前只发布 arm64（Apple Silicon）的 macOS 资产：
#     llama-b<TAG>-bin-macos-arm64.tar.gz，Metal 支持编在 llama-server 内，不需要单独的后端目录。
#     Intel Mac 没有官方 x64 资产（可自行编译后放进 bin/cpu/，应用会按 Metal → CPU 顺序找）。
#   - 与 lib/rag/llama_engine.dart 的 findBinary 一致：应用找 bin/metal/llama-server 与 bin/cpu/llama-server。
#
# 产物（默认 <仓库>/dist/llama-macos）：
#   llama/bin/metal/llama-server（及同目录 *.dylib、LICENSE 等）
# 模型不随包：首次在应用里使用 AI 时按需下载到 <应用数据目录>/llama/models/
#   （macOS 默认 ~/Library/Application Support/MDiary/llama/models）。
set -euo pipefail

DEST=""
RELEASE="latest"

usage() { sed -n '2,20p' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --dest) DEST="${2:-}"; shift 2 ;;
    --release) RELEASE="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1（--help 看用法）" >&2; exit 2 ;;
  esac
done
if [ "$RELEASE" != latest ] && ! printf '%s' "$RELEASE" | grep -qE '^b[0-9]+$'; then
  echo "--release 只接受 latest 或 b<数字>（如 b13590）" >&2; exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -n "$DEST" ] || DEST="$SCRIPT_DIR/../dist/llama-macos"
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"

echo "目标平台：macOS arm64（Apple Silicon，Metal 内置于 llama-server）"

# ───────────────────────── 发布信息 ─────────────────────────

# llama.cpp 的二进制发布都是 prerelease（bXXXX），/releases/latest 拿不到；
# 取最近发布里第一个带 macOS arm64 资产的。
GH_API='https://api.github.com/repos/ggml-org/llama.cpp'
if [ "$RELEASE" = latest ]; then
  echo "查询最新 llama.cpp 发布…"
  json="$(curl -fsSL --connect-timeout 20 -m 60 -H 'User-Agent: mdiary-fetch' \
    "$GH_API/releases?per_page=15")"
  TAG="$(printf '%s' "$json" \
    | grep -oE 'https://github\.com/ggml-org/llama\.cpp/releases/download/b[0-9]+/llama-b[0-9]+-bin-macos-arm64\.tar\.gz' \
    | head -1 | sed -E 's#.*/download/([^/]+)/.*#\1#')"
  if [ -z "$TAG" ]; then
    echo "最近 15 个发布里都没有 macOS arm64 二进制资产（api.github.com 不通？可加 --release b<数字> 指定版本）" >&2
    exit 1
  fi
else
  TAG="$RELEASE"
fi
echo "版本：$TAG"

# ───────────────────────── 下载与解压 ─────────────────────────

CACHE="${TMPDIR:-/tmp}/mdiary-llama-dl"
mkdir -p "$CACHE"
# 国内直连 GitHub 常被断流：直连失败自动换加速镜像
MIRRORS=('' 'https://gh-proxy.com/' 'https://ghfast.top/' 'https://ghproxy.net/')

fetch_url() { # <github url> <outfile>
  local url="$1" out="$2" m full
  if [ -s "$out" ]; then echo "  使用已缓存的 $(basename "$out")"; return 0; fi
  for m in "${MIRRORS[@]}"; do
    full="${m}${url}"
    echo "  下载 $(basename "$out")（$([ -n "$m" ] && echo "$m" || echo '直连')）…"
    if curl -fL --connect-timeout 20 --retry 2 --retry-delay 2 -o "$out.tmp" "$full"; then
      mv "$out.tmp" "$out"
      return 0
    fi
    rm -f "$out.tmp"
    echo "    失败，换下一个源…"
  done
  echo "下载 $(basename "$out") 失败：直连与镜像都不通" >&2
  return 1
}

# 注意：macOS 自带 BSD find 不支持 -printf / -perm -u+x，这里只用 -exec dirname 与白名单拷贝
extract_tar() { # <tar.gz> <outDir>
  local tar="$1" out="$2" tmp dir f name
  tmp="$(mktemp -d)"
  if ! tar -xzf "$tar" -C "$tmp"; then rm -rf "$tmp"; return 1; fi
  # 有的包顶层套一层目录：找到 llama-server 所在层再平铺
  dir="$(find "$tmp" -maxdepth 4 -type f -name llama-server -exec dirname {} \; 2>/dev/null | head -1)"
  if [ -z "$dir" ]; then rm -rf "$tmp"; return 1; fi
  mkdir -p "$out"
  # 白名单只留 llama-server、同目录动态库与 LICENSE/README 文本，其余 CLI 工具一并裁掉省体积
  for f in "$dir"/*; do
    [ -f "$f" ] || continue
    name="$(basename "$f")"
    case "$name" in
      llama-server|*.dylib|*.so|*.so.*|LICENSE*|README*) cp -a "$f" "$out/$name" ;;
    esac
  done
  rm -rf "$tmp"
}

outDir="$DEST/bin/metal"
if [ -x "$outDir/llama-server" ]; then
  echo "[metal] 已存在，跳过（删除 $outDir 可重下）"
else
  asset="llama-$TAG-bin-macos-arm64.tar.gz"
  url="https://github.com/ggml-org/llama.cpp/releases/download/$TAG/$asset"
  echo "[metal] 准备 $asset"
  fetch_url "$url" "$CACHE/$asset"
  if ! extract_tar "$CACHE/$asset" "$outDir"; then
    echo "[metal] 解压后没有 llama-server：$asset" >&2
    exit 1
  fi
  chmod +x "$outDir/llama-server"
  if [ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ]; then
    xattr -dr com.apple.quarantine "$outDir" 2>/dev/null || true
    if ! "$outDir/llama-server" --version >/dev/null 2>&1; then
      echo "  警告：$outDir/llama-server 在本机跑不起来，应用里会自动降级到 CPU"
    fi
  else
    echo "  提示：当前不是 arm64 macOS，跳过运行自检（文件已解压，拷到 Apple Silicon Mac 上再验证）"
  fi
  echo "[metal] 就绪 → $outDir"
fi

echo ''
echo "完成。目录：$DEST"
case "$DEST" in
  */dist/llama-macos)
    echo '使用：重跑到 --dest "$HOME/Library/Application Support/MDiary/llama"，或把该目录整个拷到 ~/Library/Application Support/MDiary/llama（应用会自动找）。'
    ;;
  *)
    echo '使用：把该目录放到 ~/Library/Application Support/MDiary/llama（应用会自动找）。'
    ;;
esac
echo '模型不随包：首次在 设置 → 模型 用内置引擎时会自动下载到 <应用数据目录>/llama/models/。'