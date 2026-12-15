#!/usr/bin/env bash
# Install See Through Camera.app to /Applications and register it in Nikon NX Studio.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_APP="$DIR/See Through Camera.app"
DEST_APP="/Applications/See Through Camera.app"

if [[ ! -d "$SRC_APP" ]]; then
  echo "error: See Through Camera.app not found next to install.sh ($DIR)" >&2
  exit 1
fi

echo "[1/3] Installing to $DEST_APP..."
ditto "$SRC_APP" "$DEST_APP"

echo "[2/3] Clearing macOS Gatekeeper quarantine attribute..."
/usr/bin/xattr -dr com.apple.quarantine "$DEST_APP" 2>/dev/null || true
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST_APP" >/dev/null 2>&1 || true

echo "[3/3] Registering in Nikon NX Studio (打开方式 / 其他应用)..."
if [[ -f "$DIR/register_nx.sh" ]]; then
  bash "$DIR/register_nx.sh" "$DEST_APP"
else
  "$DEST_APP/Contents/MacOS/see-through-camera" --register-nx
fi

echo ""
echo "Done! Open Nikon NX Studio, select photo(s), and choose:"
echo "  文件 → 打开方式 → See Through Camera  (or toolbar「其他应用」)"
