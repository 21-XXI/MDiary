#!/usr/bin/env bash
# MDiary macOS 出包：构建 Release → 放入内置 llama 引擎 → 重签名 → zip + dmg + SHA256
#
# 用法（只在带 Xcode 的 macOS 上执行；Linux/Windows 只能做 bash -n 语法检查）：
#   bash scripts/package_macos.sh                    # 构建 + 出 dist/MDiary-<版本>-macos-<架构>.zip 与 .dmg
#   bash scripts/package_macos.sh --skip-build       # 跳过 flutter build（复用已有 .app）
#   bash scripts/package_macos.sh --skip-pub-get
#   bash scripts/package_macos.sh --no-llama         # 不随包内置 llama 引擎（默认有就带）
#   bash scripts/package_macos.sh --llama-dir DIR    # 指定 llama 目录（默认 <仓库>/dist/llama-macos）
#   bash scripts/package_macos.sh --no-dmg           # 只出 zip
#   bash scripts/package_macos.sh --sign "-"         # 默认 ad-hoc 签名；传 Developer ID 走 hardened runtime + 时间戳
#
# 前置：
#   - 带 Xcode 的 macOS（Apple Silicon / Intel 均可，内置 llama 目前只有 arm64 预编译包）；
#   - flutter 在 PATH；首次构建前 `flutter pub get` 会自动跑；
#   - 内置 llama：先运行 scripts/fetch-llama-server-macos.sh（默认落 <仓库>/dist/llama-macos，含
#     bin/metal/llama-server 与 *.dylib），存在就拷进 MDiary.app/Contents/MacOS/llama/（与
#     lib/rag/llama_engine.dart 的 resolveLlamaPaths 约定一致：macOS 先找 <exeDir>/llama）。
#     模型不随包：首次用 AI 时下载到 ~/Library/Application Support/MDiary/llama/models/。
#   - 签名：默认 CODE_SIGN_IDENTITY="-"（ad-hoc，无需证书，本机可跑；别人机器要右键打开或去隔离）。
#     用 Developer ID 导出请设 MDIARY_SIGN_IDENTITY 或 --sign "Developer ID Application: 你的名字 (TEAMID)"，
#     脚本会带 --options runtime --timestamp；随后手动公证：
#       xcrun notarytool submit <dmg> --keychain-profile <profile> --wait
#       xcrun stapler staple <dmg>
#
# 产物：dist/MDiary-<版本>-macos-<架构>.zip（ditto 保留符号链接与签名）与 .dmg（拖入 Applications 安装），
# 校验和追加到 dist/SHA256SUMS.txt。
# 数据目录：macOS 回落到 ~/Library/Application Support/MDiary；可用 MDIARY_HOME 显式指定。
set -euo pipefail

SKIP_BUILD=0
SKIP_PUBGET=0
WITH_LLAMA=1
MAKE_DMG=1
LLAMA_SRC=""
SIGN_ID="${MDIARY_SIGN_IDENTITY:--}"
SIGN_EXPLICIT=0

usage() { awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-build) SKIP_BUILD=1; shift ;;
    --skip-pub-get) SKIP_PUBGET=1; shift ;;
    --no-llama) WITH_LLAMA=0; shift ;;
    --llama-dir) LLAMA_SRC="${2:-}"; shift 2 ;;
    --no-dmg) MAKE_DMG=0; shift ;;
    --sign) SIGN_ID="${2:-}"; SIGN_EXPLICIT=1; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1（--help 看用法）" >&2; exit 2 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "package_macos.sh 只能在 macOS 上运行（当前：$(uname -s)；非 Mac 只能 bash -n 检查语法）" >&2
  exit 1
fi
for tool in flutter ditto codesign hdiutil shasum; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "缺少命令：$tool（flutter 需在 PATH；其余随 Xcode/系统自带）" >&2
    exit 1
  fi
done

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$REPO/apps/client_flutter"
cd "$APP"

VERSION="$(grep -m1 '^version:' pubspec.yaml | sed -E 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/')"
if [ -z "$VERSION" ]; then echo "读不到 pubspec 版本号" >&2; exit 1; fi

case "$(uname -m)" in
  arm64) ARCH_NAME="arm64" ;;
  x86_64) ARCH_NAME="x64" ;;
  *) ARCH_NAME="$(uname -m)" ;;
esac

NAME="MDiary-$VERSION-macos-$ARCH_NAME"
DIST="$REPO/dist"
OUT_ZIP="$DIST/$NAME.zip"
OUT_DMG="$DIST/$NAME.dmg"
STAGE="$APP/build/macos/package/$NAME"
echo "==> 出包 $NAME"

if [ "$SKIP_BUILD" -eq 0 ]; then
  if [ "$SKIP_PUBGET" -eq 0 ]; then
    echo "==> flutter pub get"
    flutter pub get
  fi
  echo "==> flutter build macos --release"
  # --no-tree-shake-icons 与 Windows/Linux 构建同理：常量 IconData 未直接写在 Icon() 里会被裁掉，
  # release 下变成看不见的按钮（debug/测试正常）。
  flutter build macos --release --no-tree-shake-icons
fi

RELEASE_DIR="$APP/build/macos/Build/Products/Release"
BUNDLE="$RELEASE_DIR/MDiary.app"
if [ ! -x "$BUNDLE/Contents/MacOS/MDiary" ]; then
  echo "缺少构建产物：$BUNDLE/Contents/MacOS/MDiary" >&2
  exit 1
fi

# ── 组装产物目录（ditto 保留符号链接、权限与已有签名）──
rm -rf "$STAGE"
mkdir -p "$STAGE"
ditto "$BUNDLE" "$STAGE/MDiary.app"
STAGED="$STAGE/MDiary.app"
# 清掉隔离属性：下载的 dmg/zip 解压后残留 com.apple.quarantine 会拦未公证 App
xattr -dr com.apple.quarantine "$STAGED" 2>/dev/null || true

# ── 内置 llama 引擎（有就随包；放 Contents/MacOS/llama/，resolveLlamaPaths 先找这里）──
llama_found=0
if [ "$WITH_LLAMA" -eq 1 ]; then
  [ -n "$LLAMA_SRC" ] || LLAMA_SRC="$REPO/dist/llama-macos"
  for b in metal cpu; do
    if [ -x "$LLAMA_SRC/bin/$b/llama-server" ]; then
      mkdir -p "$STAGED/Contents/MacOS/llama/bin/$b"
      ditto "$LLAMA_SRC/bin/$b" "$STAGED/Contents/MacOS/llama/bin/$b"
      xattr -dr com.apple.quarantine "$STAGED/Contents/MacOS/llama" 2>/dev/null || true
      llama_found=1
      echo "    随包 llama 后端：$b"
    fi
  done
  if [ "$llama_found" -eq 0 ]; then
    echo "    提示：未找到 $LLAMA_SRC/bin/{metal,cpu}/llama-server，产物不带内置引擎（先跑 scripts/fetch-llama-server-macos.sh；或 --no-llama 跳过）"
  fi
fi

# ── 重签名（往包内加了 llama 或改了文件，原签名失效；默认 ad-hoc 重新签）──
# 提示：--deep 会连带重签 FlutterMacOS.framework / App.framework 与插件；个人自用足够。
# 若用 Developer ID 对外分发，建议后续按 Xcode/公证流程核对嵌套组件签名。
if [ "$SIGN_ID" = "-" ]; then
  sign_flags=(--force --deep --sign -)
else
  sign_flags=(--force --deep --options runtime --timestamp --sign "$SIGN_ID")
fi
echo "==> codesign（${SIGN_ID}）"
codesign "${sign_flags[@]}" "$STAGED"
if [ "$SIGN_EXPLICIT" -eq 1 ]; then
  codesign --verify --deep --strict --verbose=2 "$STAGED"
fi

mkdir -p "$DIST"
rm -f "$OUT_ZIP" "$OUT_DMG"

# ── zip：ditto -c -k 保留符号链接与代码签名 ──
echo "==> 打包 zip"
ditto -c -k --sequesterRsrc --keepParent "$STAGED" "$OUT_ZIP"
if [ ! -s "$OUT_ZIP" ]; then echo "zip 未生成：$OUT_ZIP" >&2; exit 1; fi

# ── dmg：拖入 Applications 安装 ──
if [ "$MAKE_DMG" -eq 1 ]; then
  echo "==> 打包 dmg"
  DMG_STAGE="$STAGE/dmg"
  mkdir -p "$DMG_STAGE"
  ditto "$STAGED" "$DMG_STAGE/MDiary.app"
  ln -s /Applications "$DMG_STAGE/Applications"
  hdiutil create -volname "MDiary $VERSION" -srcfolder "$DMG_STAGE" -ov -format UDZO "$OUT_DMG" >/dev/null
  if [ ! -s "$OUT_DMG" ]; then echo "dmg 未生成：$OUT_DMG" >&2; exit 1; fi
fi

# ── 校验和（追加到 SHA256SUMS.txt，格式对齐 package.ps1 / package_linux.sh）──
sha_of() { shasum -a 256 "$1" | awk '{print $1}'; }
size_of() { stat -f %z "$1"; }
{
  echo ""
  echo "MDiary v$VERSION (macOS $ARCH_NAME) 校验  $(date '+%Y-%m-%d %H:%M')"
  echo "$(sha_of "$OUT_ZIP")  $(basename "$OUT_ZIP")  ($(size_of "$OUT_ZIP") bytes)"
  if [ "$MAKE_DMG" -eq 1 ]; then
    echo "$(sha_of "$OUT_DMG")  $(basename "$OUT_DMG")  ($(size_of "$OUT_DMG") bytes)"
  fi
} >> "$DIST/SHA256SUMS.txt"

echo "==> 完成"
echo "    $OUT_ZIP  ($(awk -v s="$(size_of "$OUT_ZIP")" 'BEGIN{printf "%.1f", s/1048576}') MB)"
echo "    sha256 $(sha_of "$OUT_ZIP")"
if [ "$MAKE_DMG" -eq 1 ]; then
  echo "    $OUT_DMG  ($(awk -v s="$(size_of "$OUT_DMG")" 'BEGIN{printf "%.1f", s/1048576}') MB)"
  echo "    sha256 $(sha_of "$OUT_DMG")"
fi
if [ "$SIGN_ID" = "-" ]; then
  echo "    提示：ad-hoc 签名只保证本机运行；拷到别的 Mac 需右键打开或执行 xattr -dr com.apple.quarantine /Applications/MDiary.app"
fi