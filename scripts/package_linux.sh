#!/usr/bin/env bash
# MDiary Linux 出包：构建 Release → 组装 AppDir → AppImage + SHA256
#
# 用法（在 WSL Arch 或任意带 Flutter 的 Linux 中执行，路径随意）：
#   bash scripts/package_linux.sh             # 构建 + 出 AppImage
#   bash scripts/package_linux.sh --skip-build
#   bash scripts/package_linux.sh --skip-pub-get
#   bash scripts/package_linux.sh --smoke     # 出包后顺手在 WSLg/X11 下试跑 10 秒
#   bash scripts/package_linux.sh --no-llama  # 不随包内置 llama 引擎（默认有就带）
#
# 前置：
#   - flutter 在 PATH（WSL Arch：~/flutter/bin）；
#   - appimagetool：取 $APPIMAGETOOL，或 ~/tools/appimagetool-x86_64.AppImage，
#     或 PATH 里的 appimagetool。找不到时提示下载地址：
#     https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage
#   - runtime-x86_64（可选，推荐）：放 ~/tools/runtime-x86_64 或设 $APPIMAGE_RUNTIME，
#     避免 appimagetool 现场联网去 GitHub 拉：
#     https://github.com/AppImage/type2-runtime/releases/download/continuous/runtime-x86_64
#   - 内置 llama 引擎：dist/llama-linux/bin/{cpu,vulkan}/llama-server（scripts/fetch-llama-server.sh
#     下载）存在就整份拷进 AppImage 的 usr/mdiary/llama/（只读 mount 里可执行）；也可用
#     $MDIARY_LLAMA_DIR 指定别的目录。模型不随包（落用户数据目录，见下）。
#
# 产物：dist/MDiary-<版本>-linux-x64.AppImage，校验和追加到 dist/SHA256SUMS.txt。
# 数据目录：AppImage 内程序目录只读，AppPaths 自动回落到 $XDG_DATA_HOME/MDiary
# （默认 ~/.local/share/MDiary）；也可用 MDIARY_HOME 显式指定。内置引擎的模型/下载
# 固定落 <应用数据目录>/llama（AppImage 只读 mount 写不进去）。
set -euo pipefail

SKIP_BUILD=0
SKIP_PUBGET=0
SMOKE=0
WITH_LLAMA=1
for arg in "$@"; do
  case "$arg" in
    --skip-build) SKIP_BUILD=1 ;;
    --skip-pub-get) SKIP_PUBGET=1 ;;
    --smoke) SMOKE=1 ;;
    --no-llama) WITH_LLAMA=0 ;;
    -h|--help) sed -n '2,29p' "$0"; exit 0 ;;
    *) echo "未知参数：$arg" >&2; exit 2 ;;
  esac
done

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$REPO/apps/client_flutter"
cd "$APP"

VERSION="$(grep -m1 '^version:' pubspec.yaml | sed -E 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/')"
if [ -z "$VERSION" ]; then echo "读不到 pubspec 版本号" >&2; exit 1; fi

NAME="MDiary-$VERSION-linux-x64"
DIST="$REPO/dist"
OUT="$DIST/$NAME.AppImage"
APPDIR="$APP/build/appimage/MDiary.AppDir"
echo "==> 出包 $NAME"

if [ "$SKIP_BUILD" -eq 0 ]; then
  if [ "$SKIP_PUBGET" -eq 0 ]; then
    echo "==> flutter pub get"
    flutter pub get
  fi
  echo "==> flutter build linux --release"
  # --no-tree-shake-icons 与 Windows build.ps1 同理：常量 IconData 未直接写在 Icon() 里会被裁掉，
  # release 下变成看不见的按钮（debug/测试正常）。
  flutter build linux --release --no-tree-shake-icons
fi

BUNDLE="$APP/build/linux/x64/release/bundle"
if [ ! -x "$BUNDLE/mdiary" ]; then
  echo "缺少构建产物：$BUNDLE/mdiary" >&2; exit 1
fi

# ── 组装 AppDir ──
rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/mdiary" "$APPDIR/usr/share/applications" \
         "$APPDIR/usr/share/icons/hicolor/256x256/apps"
cp -a "$BUNDLE/." "$APPDIR/usr/mdiary/"

# ── 内置 llama 引擎（有就随包；只读 mount 里照样可执行，模型不随包）──
LLAMA_SRC="${MDIARY_LLAMA_DIR:-$REPO/dist/llama-linux}"
if [ "$WITH_LLAMA" -eq 1 ]; then
  llama_found=0
  for b in cpu vulkan; do
    if [ -x "$LLAMA_SRC/bin/$b/llama-server" ]; then
      mkdir -p "$APPDIR/usr/mdiary/llama/bin/$b"
      cp -a "$LLAMA_SRC/bin/$b/." "$APPDIR/usr/mdiary/llama/bin/$b/"
      llama_found=1
      echo "    随包 llama 后端：$b"
    fi
  done
  if [ "$llama_found" -eq 0 ]; then
    echo "    提示：未找到 $LLAMA_SRC/bin/{cpu,vulkan}/llama-server，AppImage 不带内置引擎（先跑 scripts/fetch-llama-server.sh；或 --no-llama 跳过）"
  fi
fi

cat > "$APPDIR/AppRun" <<'EOF'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
exec "$HERE/usr/mdiary/mdiary" "$@"
EOF
chmod +x "$APPDIR/AppRun"

ICON_SRC="$APP/linux/runner/resources/app_icon.png"
if [ ! -f "$ICON_SRC" ]; then echo "缺少图标：$ICON_SRC" >&2; exit 1; fi
cp -f "$ICON_SRC" "$APPDIR/mdiary.png"
cp -f "$ICON_SRC" "$APPDIR/usr/share/icons/hicolor/256x256/apps/mdiary.png"

cat > "$APPDIR/mdiary.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=MDiary
Comment=Markdown 日记与知识库
Exec=mdiary
Icon=mdiary
Terminal=false
Categories=Office;
StartupWMClass=com.mdiary.mdiary
EOF
cp -f "$APPDIR/mdiary.desktop" "$APPDIR/usr/share/applications/mdiary.desktop"

# ── 找 appimagetool ──
TOOL="${APPIMAGETOOL:-}"
if [ -z "$TOOL" ]; then
  for c in "$HOME/tools/appimagetool-x86_64.AppImage" "$(command -v appimagetool || true)"; do
    if [ -n "$c" ] && [ -x "$c" ]; then TOOL="$c"; break; fi
  done
fi
if [ -z "$TOOL" ]; then
  echo "找不到 appimagetool（\$APPIMAGETOOL / ~/tools/ / PATH 均无）" >&2
  echo "下载：curl -L -o ~/tools/appimagetool-x86_64.AppImage https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage" >&2
  exit 1
fi

# 无 FUSE 环境时用解包方式运行 appimagetool 自身
RUN_TOOL=("$TOOL")
if ! "$TOOL" --version >/dev/null 2>&1; then
  RUN_TOOL=("$TOOL" --appimage-extract-and-run)
fi

# runtime：appimagetool 默认会现场去 GitHub 下 runtime-x86_64（国内常被拦），
# 预先放到 ~/tools/runtime-x86_64 或 $APPIMAGE_RUNTIME 就离线用它。
RUNTIME="${APPIMAGE_RUNTIME:-$HOME/tools/runtime-x86_64}"
EXTRA=()
if [ -f "$RUNTIME" ]; then EXTRA=(--runtime-file "$RUNTIME"); fi

mkdir -p "$DIST"
rm -f "$OUT"
echo "==> 打包 AppImage"
ARCH=x86_64 "${RUN_TOOL[@]}" "${EXTRA[@]}" "$APPDIR" "$OUT"
if [ ! -s "$OUT" ]; then echo "AppImage 未生成：$OUT" >&2; exit 1; fi
chmod +x "$OUT"

# ── 校验和（追加到 SHA256SUMS.txt，格式对齐 package.ps1） ──
SHA="$(sha256sum "$OUT" | awk '{print $1}')"
SIZE="$(stat -c %s "$OUT")"
{
  echo ""
  echo "MDiary v$VERSION (Linux x64) 校验  $(date '+%Y-%m-%d %H:%M')"
  echo "$SHA  $(basename "$OUT")  ($SIZE bytes)"
} >> "$DIST/SHA256SUMS.txt"

echo "==> 完成"
echo "    $OUT  ($(awk -v s="$SIZE" 'BEGIN{printf "%.1f", s/1048576}') MB)"
echo "    sha256 $SHA"

if [ "$SMOKE" -eq 1 ]; then
  echo "==> 试跑 10 秒（WSLg/X11）"
  set +e
  timeout 10 "$OUT" >/tmp/mdiary_appimage_smoke.log 2>&1
  rc=$?
  set -e
  if [ "$rc" -eq 124 ]; then
    echo "    进程存活 10 秒，正常（timeout 终止）"
  else
    echo "    试跑退出码 $rc，日志：" >&2
    head -20 /tmp/mdiary_appimage_smoke.log >&2
    exit 1
  fi
  head -3 /tmp/mdiary_appimage_smoke.log || true
fi