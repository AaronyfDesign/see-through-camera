#!/usr/bin/env bash
# Build universal macOS "See Through Camera.app" for Nikon NX Studio.
#
# Usage:
#   ./nx-studio/build_app.sh              # build into dist/See Through Camera.app
#   ./nx-studio/build_app.sh --install    # also copy to /Applications and register in NX Studio
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${OUT_DIR:-$ROOT/dist}"
APP="$OUT_DIR/See Through Camera.app"
INSTALL=0
for arg in "$@"; do
  case "$arg" in
    --install) INSTALL=1 ;;
    *) echo "usage: $0 [--install]" >&2; exit 2 ;;
  esac
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "[1/5] Building universal cardgen (arm64 + x86_64)..."
CARDGEN_C="$ROOT/cli/native/cardgen.c"
CARDGEN_INC="$ROOT/cli/native/vendor"
cc -O2 -arch arm64  -I"$CARDGEN_INC" "$CARDGEN_C" -lm -o "$TMP/cardgen-arm64"
cc -O2 -arch x86_64 -I"$CARDGEN_INC" "$CARDGEN_C" -lm -o "$TMP/cardgen-x86_64"
lipo -create "$TMP/cardgen-arm64" "$TMP/cardgen-x86_64" -output "$TMP/cardgen"

echo "[2/5] Building universal See Through Camera binary (arm64 + x86_64)..."
OBJC_FLAGS=(-O2 -fobjc-arc -Wall -Wextra -framework Cocoa -framework ImageIO -framework UniformTypeIdentifiers -framework CoreText)
clang -arch arm64  "${OBJC_FLAGS[@]}" "$SCRIPT_DIR/main.m" -o "$TMP/app-arm64"
clang -arch x86_64 "${OBJC_FLAGS[@]}" "$SCRIPT_DIR/main.m" -o "$TMP/app-x86_64"
lipo -create "$TMP/app-arm64" "$TMP/app-x86_64" -output "$TMP/see-through-camera"

echo "[3/5] Preparing AppIcon.icns..."
ICNS="$SCRIPT_DIR/AppIcon.icns"
if [[ ! -f "$ICNS" ]]; then
  mkdir -p "$TMP/AppIcon.iconset"
  qlmanage -t -s 1024 -o "$TMP" "$SCRIPT_DIR/icon.svg" >/dev/null
  SRC="$TMP/icon.svg.png"
  sips -z 16 16     "$SRC" --out "$TMP/AppIcon.iconset/icon_16x16.png" >/dev/null
  sips -z 32 32     "$SRC" --out "$TMP/AppIcon.iconset/icon_16x16@2x.png" >/dev/null
  sips -z 32 32     "$SRC" --out "$TMP/AppIcon.iconset/icon_32x32.png" >/dev/null
  sips -z 64 64     "$SRC" --out "$TMP/AppIcon.iconset/icon_32x32@2x.png" >/dev/null
  sips -z 128 128   "$SRC" --out "$TMP/AppIcon.iconset/icon_128x128.png" >/dev/null
  sips -z 256 256   "$SRC" --out "$TMP/AppIcon.iconset/icon_128x128@2x.png" >/dev/null
  sips -z 256 256   "$SRC" --out "$TMP/AppIcon.iconset/icon_256x256.png" >/dev/null
  sips -z 512 512   "$SRC" --out "$TMP/AppIcon.iconset/icon_256x256@2x.png" >/dev/null
  sips -z 512 512   "$SRC" --out "$TMP/AppIcon.iconset/icon_512x512.png" >/dev/null
  cp "$SRC" "$TMP/AppIcon.iconset/icon_512x512@2x.png"
  iconutil -c icns "$TMP/AppIcon.iconset" -o "$ICNS"
fi

echo "[4/5] Assembling app bundle: $APP"
mkdir -p "$OUT_DIR"
if [[ -d "$APP" ]]; then
  rm -rf "$APP"
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/bin" "$APP/Contents/Resources/fonts" "$APP/Contents/Resources/body_profiles"

cp "$SCRIPT_DIR/Info.plist" "$APP/Contents/Info.plist"
cp "$TMP/see-through-camera" "$APP/Contents/MacOS/see-through-camera"
cp "$TMP/cardgen" "$APP/Contents/Resources/bin/cardgen"
chmod +x "$APP/Contents/MacOS/see-through-camera" "$APP/Contents/Resources/bin/cardgen"
cp "$ICNS" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/cli/native/fonts/"*.ttf "$APP/Contents/Resources/fonts/"

# Copy body profiles (only runtime assets: profile.json and body*.png)
for d in "$ROOT/body_profiles"/*/; do
  name="$(basename "$d")"
  mkdir -p "$APP/Contents/Resources/body_profiles/$name"
  cp "$d/profile.json" "$APP/Contents/Resources/body_profiles/$name/"
  for png in "$d"/body*.png; do
    [[ -f "$png" ]] && cp "$png" "$APP/Contents/Resources/body_profiles/$name/"
  done
done

echo "[5/5] Ad-hoc codesigning bundle..."
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "Built: $APP"
ls -lh "$APP/Contents/MacOS/see-through-camera" "$APP/Contents/Resources/bin/cardgen"

if [[ "$INSTALL" -eq 1 ]]; then
  DEST="/Applications/See Through Camera.app"
  echo "Installing to $DEST..."
  if [[ -d "$DEST" ]]; then
    rm -rf "$DEST"
  fi
  ditto "$APP" "$DEST"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST" >/dev/null 2>&1 || true
  bash "$SCRIPT_DIR/register_nx.sh" "$DEST"
fi
