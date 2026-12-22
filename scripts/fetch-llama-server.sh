#!/usr/bin/env bash
# 下载内置 llama.cpp 引擎（llama-server，Linux x64），自动探测本机该用 Vulkan / CPU 版
#
# 用法（在 WSL Arch 或任意 Linux 中执行，路径随意）：
#   bash scripts/fetch-llama-server.sh                    # 自动探测，只下优先级最高的后端
#   bash scripts/fetch-llama-server.sh --backend cpu
#   bash scripts/fetch-llama-server.sh --all              # 探测到的全下（运行时可逐级降级）
#   bash scripts/fetch-llama-server.sh --dest ~/.local/share/MDiary/llama
#   bash scripts/fetch-llama-server.sh --release b13145
#
# 探测规则（与 lib/rag/llama_engine.dart 一致）：
#   /usr/lib/x86_64-linux-gnu、/usr/lib64、/usr/lib 任一有 libvulkan.so.1 → Vulkan
#   CPU 永远兜底
#   （Linux 版不提供 CUDA 增强包；NVIDIA 显卡走 Vulkan 即可，Vulkan 起不来自动降级 CPU。）
#
# 产物（默认 <仓库>/dist/llama-linux；package_linux.sh 会自动打进 AppImage 的 usr/mdiary/llama）：
#   llama/bin/<backend>/llama-server（及同目录 .so）
# 模型不随包：首次在应用里使用 AI 时按需下载到 <应用数据目录>/llama/models/
#   （Linux 默认 ~/.local/share/MDiary/llama/models）；也可 --dest 指到该目录。
set -euo pipefail

BACKEND=auto
ALL=0
DEST=""
RELEASE=latest

usage() { sed -n '2,22p' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --backend) BACKEND="${2:-}"; shift 2 ;;
    --all) ALL=1; shift ;;
    --dest) DEST="${2:-}"; shift 2 ;;
    --release) RELEASE="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1（--help 看用法）" >&2; exit 2 ;;
  esac
done
case "$BACKEND" in
  auto|cpu|vulkan) ;;
  *) echo "--backend 只支持 auto / cpu / vulkan（Linux 版不提供 CUDA 后端，NVIDIA 显卡用 vulkan）" >&2; exit 2 ;;
esac
if [ "$RELEASE" != latest ] && ! printf '%s' "$RELEASE" | grep -qE '^b[0-9]+$'; then
  echo "--release 只接受 latest 或 b<数字>（如 b13145）" >&2; exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -n "$DEST" ] || DEST="$SCRIPT_DIR/../dist/llama-linux"
mkdir -p "$DEST"
DEST="$(cd "$DEST" && pwd)"

# ───────────────────────── 硬件探测 ─────────────────────────

order=()
for d in /usr/lib/x86_64-linux-gnu /usr/lib64 /usr/lib; do
  if [ -f "$d/libvulkan.so.1" ]; then order+=(vulkan); break; fi
done
order+=(cpu)
echo "硬件探测：可用后端优先级 = ${order[*]}"

if [ "$BACKEND" != auto ]; then
  targets=("$BACKEND")
elif [ "$ALL" -eq 1 ]; then
  targets=("${order[@]}")
else
  targets=("${order[0]}")
fi

# ───────────────────────── 发布信息 ─────────────────────────

# llama.cpp 的二进制发布都是 prerelease（bXXXX），/releases/latest 拿不到；
# 取最近发布里第一个带 Linux x64 CPU 资产的。
GH_API='https://api.github.com/repos/ggml-org/llama.cpp'
if [ "$RELEASE" = latest ]; then
  echo "查询最新 llama.cpp 发布…"
  json="$(curl -fsSL --connect-timeout 20 -m 60 -H 'User-Agent: mdiary-fetch' \
    "$GH_API/releases?per_page=15")"
  TAG="$(printf '%s' "$json" \
    | grep -oE 'https://github\.com/ggml-org/llama\.cpp/releases/download/b[0-9]+/llama-b[0-9]+-bin-ubuntu-x64\.tar\.gz' \
    | head -1 | sed -E 's#.*/download/([^/]+)/.*#\1#')"
  if [ -z "$TAG" ]; then
    echo "最近 15 个发布里都没有 Linux x64 二进制资产（api.github.com 不通？可加 --release b<数字> 指定版本）" >&2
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

extract_tar() { # <tar.gz> <outDir>
  local tar="$1" out="$2" tmp dir
  tmp="$(mktemp -d)"
  if ! tar -xzf "$tar" -C "$tmp"; then rm -rf "$tmp"; return 1; fi
  # 有的包顶层套一层目录：找到 llama-server 所在层再平铺
  dir="$(find "$tmp" -maxdepth 4 -type f -name llama-server -printf '%h\n' 2>/dev/null | head -1)"
  if [ -z "$dir" ]; then rm -rf "$tmp"; return 1; fi
  mkdir -p "$out"
  cp -a "$dir/." "$out/"
  # 只留 llama-server + 同目录共享库（LICENSE 等文本保留）：其余 CLI 工具一并裁掉，省 AppImage 体积
  find "$out" -maxdepth 1 -type f -perm -u+x ! -name llama-server ! -name '*.so*' -delete
  rm -rf "$tmp"
}

for b in "${targets[@]}"; do
  outDir="$DEST/bin/$b"
  if [ -x "$outDir/llama-server" ]; then
    echo "[$b] 已存在，跳过（删除 $outDir 可重下）"
    continue
  fi
  case "$b" in
    vulkan) asset="llama-$TAG-bin-ubuntu-vulkan-x64.tar.gz" ;;
    cpu)    asset="llama-$TAG-bin-ubuntu-x64.tar.gz" ;;
  esac
  url="https://github.com/ggml-org/llama.cpp/releases/download/$TAG/$asset"
  echo "[$b] 准备 $asset"
  fetch_url "$url" "$CACHE/$asset"
  if ! extract_tar "$CACHE/$asset" "$outDir"; then
    echo "[$b] 解压后没有 llama-server：$asset" >&2
    exit 1
  fi
  chmod +x "$outDir/llama-server"
  if ! "$outDir/llama-server" --version >/dev/null 2>&1; then
    echo "  警告：$outDir/llama-server 在本机跑不起来（glibc 过旧或缺共享库？），应用里会自动降级到其它后端"
  fi
  echo "[$b] 就绪 → $outDir"
done

echo ''
echo "完成。目录：$DEST"
case "$DEST" in
  */dist/llama-linux)
    echo '出包：bash scripts/package_linux.sh（默认自动把 dist/llama-linux/bin 打进 AppImage 的 usr/mdiary/llama/）。'
    ;;
  *)
    echo "使用：把该目录设为 MDIARY_LLAMA_HOME，或把整个目录放到 ~/.local/share/MDiary/llama（应用会自动找）。"
    ;;
esac
echo '模型不随包：首次在 设置 → 模型 用内置引擎时会自动下载到 <应用数据目录>/llama/models/。'