#!/usr/bin/env bash
# MDiary Android 出包：构建 Release APK（默认同时出 AAB）→ 校验签名/版本 → dist/ + SHA256
#
# 用法（在带 Flutter + Android SDK 的 Linux / WSL Arch / macOS 中执行）：
#   bash scripts/package_android.sh                    # 构建 release APK + AAB 并出包
#   bash scripts/package_android.sh --no-aab           # 只出 release APK（更快）
#   bash scripts/package_android.sh --skip-build       # 跳过 flutter build（复用已有产物）
#   bash scripts/package_android.sh --skip-pub-get     # 跳过 flutter pub get
#   bash scripts/package_android.sh --require-signing  # 必须配置正式签名，缺 key.properties 直接退出
#
# 前置：
#   - flutter 在 PATH，ANDROID_HOME 或 ANDROID_SDK_ROOT 指向 Android SDK（build-tools 里有 aapt2 / apksigner）；
#   - 正式签名（可选但上架必需）：在 apps/client_flutter/android/key.properties 填
#       storeFile=/绝对路径/mdiary-release.jks
#       storePassword=...
#       keyAlias=mdiary
#       keyPassword=...
#     该文件与 *.jks 已被 android/.gitignore 忽略，绝不入库。生成密钥示例：
#       keytool -genkeypair -v -keystore ~/mdiary-release.jks -keyalg RSA -keysize 2048 \
#         -validity 10000 -alias mdiary
#     未配置 key.properties 时 release 包回退 debug 签名（仅内部安装测试，不能上架）。
#
# 产物：dist/MDiary-<版本>-android.apk，以及（默认）dist/MDiary-<版本>-android.aab；
# 校验和追加到 dist/SHA256SUMS.txt。真机安装与功能验收见 docs/manual-test-desktop.md。
set -euo pipefail

SKIP_BUILD=0
SKIP_PUBGET=0
MAKE_AAB=1
REQUIRE_SIGNING=0

usage() { awk 'NR>1 && /^#/ {print; next} NR>1 {exit}' "$0"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-build) SKIP_BUILD=1; shift ;;
    --skip-pub-get) SKIP_PUBGET=1; shift ;;
    --no-aab) MAKE_AAB=0; shift ;;
    --require-signing) REQUIRE_SIGNING=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数：$1（--help 看用法）" >&2; exit 2 ;;
  esac
done

for tool in flutter; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "缺少命令：$tool（Flutter 需在 PATH）" >&2
    exit 1
  fi
done

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$REPO/apps/client_flutter"
cd "$APP"

VERSION_LINE="$(grep -m1 '^version:' pubspec.yaml | sed -E 's/^version:[[:space:]]*//')"
VERSION="${VERSION_LINE%%+*}"
BUILD_NUMBER="${VERSION_LINE##*+}"
if [ -z "$VERSION" ]; then
  echo "读不到 pubspec 版本号" >&2
  exit 1
fi
if [ -z "$BUILD_NUMBER" ] || [ "$BUILD_NUMBER" = "$VERSION_LINE" ]; then
  BUILD_NUMBER="?"
fi

KEY_PROPERTIES="$APP/android/key.properties"
has_release_signing() {
  [ -f "$KEY_PROPERTIES" ] &&
    grep -Eq '^storeFile=.+' "$KEY_PROPERTIES" &&
    grep -Eq '^storePassword=.+' "$KEY_PROPERTIES" &&
    grep -Eq '^keyAlias=.+' "$KEY_PROPERTIES" &&
    grep -Eq '^keyPassword=.+' "$KEY_PROPERTIES"
}

SIGNING_KIND="正式签名"
if has_release_signing; then
  echo "==> release 签名：使用 android/key.properties"
else
  if [ "$REQUIRE_SIGNING" -eq 1 ]; then
    echo "缺少有效的 android/key.properties（storeFile/storePassword/keyAlias/keyPassword）；" >&2
    echo "可用 keytool 生成 keystore 后填写（见本脚本头部注释），或去掉 --require-signing 先用 debug 签名出测试包。" >&2
    exit 3
  fi
  SIGNING_KIND="debug 签名（仅内部测试，不能上架）"
  echo "==> 警告：未配置 android/key.properties，release 包回退 ${SIGNING_KIND}"
fi

NAME="MDiary-$VERSION-android"
DIST="$REPO/dist"
OUT_APK="$DIST/$NAME.apk"
OUT_AAB="$DIST/$NAME.aab"
APK="$APP/build/app/outputs/flutter-apk/app-release.apk"
AAB="$APP/build/app/outputs/bundle/release/app-release.aab"
echo "==> 出包 $NAME（版本 $VERSION，build $BUILD_NUMBER，$SIGNING_KIND）"

if [ "$SKIP_BUILD" -eq 0 ]; then
  if [ "$SKIP_PUBGET" -eq 0 ]; then
    echo "==> flutter pub get"
    flutter pub get
  fi
  echo "==> flutter build apk --release"
  # --no-tree-shake-icons 与 Windows/Linux/macOS 打包同理：常量 IconData 未直接写在 Icon() 里会被裁掉。
  flutter build apk --release --no-tree-shake-icons
  if [ "$MAKE_AAB" -eq 1 ]; then
    echo "==> flutter build appbundle --release"
    flutter build appbundle --release --no-tree-shake-icons
  fi
fi

if [ ! -s "$APK" ]; then
  echo "缺少构建产物：$APK" >&2
  exit 1
fi
if [ "$MAKE_AAB" -eq 1 ] && [ ! -s "$AAB" ]; then
  echo "缺少构建产物：$AAB" >&2
  exit 1
fi

# 定位 Android SDK build-tools（取版本最高的一套）
SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
BUILD_TOOLS=""
if [ -n "$SDK_DIR" ] && [ -d "$SDK_DIR/build-tools" ]; then
  BUILD_TOOLS="$(ls -d "$SDK_DIR"/build-tools/* 2>/dev/null | sort -V | tail -1 || true)"
fi
APKSIGNER="${BUILD_TOOLS:+$BUILD_TOOLS/apksigner}"
AAPT2="${BUILD_TOOLS:+$BUILD_TOOLS/aapt2}"

if [ -n "$BUILD_TOOLS" ] && [ -x "$APKSIGNER" ]; then
  echo "==> 校验 APK 签名（$(basename "$APKSIGNER")）"
  "$APKSIGNER" verify --print-certs "$APK" | sed -n '1,6p'
else
  echo "    提示：未找到 ANDROID_HOME/build-tools/*/apksigner，跳过签名证书打印"
fi
if [ -n "$BUILD_TOOLS" ] && [ -x "$AAPT2" ]; then
  echo "==> 校验 APK badging（$(basename "$AAPT2")）"
  "$AAPT2" dump badging "$APK" | grep -E '^(package:|application-label:|uses-permission:)' | head -12
else
  echo "    提示：未找到 ANDROID_HOME/build-tools/*/aapt2，跳过 badging 校验"
fi

sha_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}
size_of() {
  stat -c %s "$1" 2>/dev/null || stat -f %z "$1"
}

mkdir -p "$DIST"
rm -f "$OUT_APK" "$OUT_AAB"
cp -f "$APK" "$OUT_APK"
if [ "$MAKE_AAB" -eq 1 ]; then
  cp -f "$AAB" "$OUT_AAB"
fi

# 校验和追加到 SHA256SUMS.txt（格式对齐 package.ps1 / package_linux.sh / package_macos.sh）
{
  echo ""
  echo "MDiary v$VERSION (Android, $SIGNING_KIND) 校验  $(date '+%Y-%m-%d %H:%M')"
  echo "$(sha_of "$OUT_APK")  $(basename "$OUT_APK")  ($(size_of "$OUT_APK") bytes)"
  if [ "$MAKE_AAB" -eq 1 ]; then
    echo "$(sha_of "$OUT_AAB")  $(basename "$OUT_AAB")  ($(size_of "$OUT_AAB") bytes)"
  fi
} >> "$DIST/SHA256SUMS.txt"

echo "==> 完成"
echo "    $OUT_APK  ($(awk -v s="$(size_of "$OUT_APK")" 'BEGIN{printf "%.1f", s/1048576}') MB)"
echo "    sha256 $(sha_of "$OUT_APK")"
if [ "$MAKE_AAB" -eq 1 ]; then
  echo "    $OUT_AAB  ($(awk -v s="$(size_of "$OUT_AAB")" 'BEGIN{printf "%.1f", s/1048576}') MB)"
  echo "    sha256 $(sha_of "$OUT_AAB")"
fi
if ! has_release_signing; then
  echo "    提示：当前是 debug 签名 release 包；上架前请配置 android/key.properties 并用 --require-signing 重新出包"
fi