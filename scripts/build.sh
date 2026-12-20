#!/bin/bash
# Builds Capture.app on macOS without an Xcode project.
# Usage: scripts/build.sh   (env: VERSION, BUILD_NUMBER, ARCH)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
ARCH="${ARCH:-x86_64}"
LIBRAW_VERSION="0.21.4"
MIN_MACOS="12.0"

BUILD="$ROOT/build"
DIST="$ROOT/dist"
LIBRAW="$BUILD/LibRaw-$LIBRAW_VERSION-$ARCH"
mkdir -p "$BUILD" "$DIST"

echo "==> LibRaw $LIBRAW_VERSION ($ARCH)"
if [ ! -f "$LIBRAW/lib/libraw_r.a" ]; then
  rm -rf "$LIBRAW"
  git clone --quiet --depth 1 --branch "$LIBRAW_VERSION" https://github.com/LibRaw/LibRaw.git "$LIBRAW"
  make -C "$LIBRAW" -f Makefile.dist -j"$(sysctl -n hw.ncpu)" lib/libraw_r.a \
    CC=clang CXX=clang++ \
    CFLAGS="-O3 -I. -w -DUSE_ZLIB -arch $ARCH -mmacosx-version-min=$MIN_MACOS" > "$BUILD/libraw.log" 2>&1 \
    || { tail -50 "$BUILD/libraw.log"; exit 1; }
else
  echo "    (cached)"
fi

echo "==> Swift"
APP="$DIST/Capture.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc --version
xcrun swiftc -O -whole-module-optimization \
  -target "$ARCH-apple-macos$MIN_MACOS" \
  -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -module-name Capture \
  -import-objc-header "$ROOT/Support/Capture-Bridging-Header.h" \
  -I "$LIBRAW" \
  -L "$LIBRAW/lib" -lraw_r -lc++ -lz \
  -o "$APP/Contents/MacOS/Capture" \
  "$ROOT"/Sources/Capture/*.swift

echo "==> Bundle"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" "$ROOT/Support/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ROOT/Support/AppIcon.png" --out "$ICONSET/icon_${s}x${s}.png" > /dev/null
  d=$((s * 2))
  sips -z $d $d "$ROOT/Support/AppIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" > /dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/Support/LensProfiles.json" "$APP/Contents/Resources/LensProfiles.json"
# Offline AI models for automatic masks (compiled for Core ML).
for m in "$ROOT"/Models/*.mlpackage; do
  [ -e "$m" ] && xcrun coremlcompiler compile "$m" "$APP/Contents/Resources/" > /dev/null
done

# Ad-hoc signature so macOS accepts the app after "Open" from the context menu.
codesign --force --deep --sign - "$APP"

(cd "$DIST" && rm -f Capture.zip && ditto -c -k --keepParent Capture.app Capture.zip)
echo "==> Done: $DIST/Capture.zip"
