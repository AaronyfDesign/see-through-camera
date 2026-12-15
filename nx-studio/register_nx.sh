#!/usr/bin/env bash
# Register See Through Camera.app in Nikon NX Studio ("打开方式 / 其他应用").
#
# Usage:
#   ./nx-studio/register_nx.sh [path/to/See Through Camera.app] [--force]
set -euo pipefail

APP_PATH="/Applications/See Through Camera.app"
FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    *) APP_PATH="$arg" ;;
  esac
done

if [[ ! -d "$APP_PATH" ]]; then
  echo "error: app bundle not found: $APP_PATH" >&2
  exit 1
fi
APP_PATH="$(cd "$(dirname "$APP_PATH")" && pwd)/$(basename "$APP_PATH")"

if pgrep -x "NX Studio" >/dev/null 2>&1 && [[ "$FORCE" -ne 1 ]]; then
  echo "error: Nikon NX Studio is currently running." >&2
  echo "NX Studio overwrites ApplicationList on exit; quit NX Studio first, then re-run this script (or pass --force)." >&2
  exit 1
fi

python3 - "$APP_PATH" <<'PY'
import plistlib, struct, subprocess, sys

app_path = sys.argv[1]
domain = "com.nikon.NkFramework.NX Studio"

res = subprocess.run(["defaults", "export", domain, "-"], capture_output=True)
data = plistlib.loads(res.stdout) if res.returncode == 0 and res.stdout else {}
app_dict = data.get("Application")
if not isinstance(app_dict, dict):
    app_dict = {}

raw_list = app_dict.get("ApplicationList", b"")
old_lines = raw_list.decode("utf-8", errors="ignore").split("\n") if isinstance(raw_list, (bytes, bytearray)) else []

raw_fmt = app_dict.get("ConversionFormat", b"")
old_fmts = list(struct.unpack("<10I", raw_fmt[:40])) if isinstance(raw_fmt, (bytes, bytearray)) and len(raw_fmt) >= 40 else [0] * 10

entries = []
new_fmts = [0] * 10
for i, line in enumerate(old_lines[:10]):
    if not line:
        continue
    if line == app_path or line.endswith("/See Through Camera.app"):
        continue
    if len(entries) < 9:
        new_fmts[len(entries)] = old_fmts[i]
        entries.append(line)

new_fmts[len(entries)] = 0
entries.append(app_path)
while len(entries) < 10:
    entries.append("")

app_dict["ApplicationList"] = "\n".join(entries).encode("utf-8")
app_dict["ConversionFormat"] = struct.pack("<10I", *new_fmts)
data["Application"] = app_dict

blob = plistlib.dumps(data, fmt=plistlib.FMT_BINARY)
imp = subprocess.run(["defaults", "import", domain, "-"], input=blob)
sys.exit(imp.returncode)
PY

echo "Registered in Nikon NX Studio: $APP_PATH"
