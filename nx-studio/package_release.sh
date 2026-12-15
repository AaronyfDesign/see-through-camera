#!/usr/bin/env bash
# Package universal macOS release archive for See Through Camera (NX Studio app).
#
# Usage:
#   ./nx-studio/package_release.sh [version]   # default: v0.1.0
set -euo pipefail

VER="${1:-v0.1.0}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DIST="$ROOT/dist"
PKG_NAME="See-Through-Camera-${VER}-macos-universal"
ZIP_PATH="$DIST/${PKG_NAME}.zip"
SHA_PATH="$DIST/SHA256SUMS.txt"

bash "$SCRIPT_DIR/build_app.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

STAGE="$TMP/$PKG_NAME"
mkdir -p "$STAGE"
ditto "$DIST/See Through Camera.app" "$STAGE/See Through Camera.app"
cp "$SCRIPT_DIR/install.sh" "$STAGE/install.sh"
cp "$SCRIPT_DIR/register_nx.sh" "$STAGE/register_nx.sh"
chmod +x "$STAGE/install.sh" "$STAGE/register_nx.sh"

cat > "$STAGE/使用说明.md" <<'EOF'
# See Through Camera — 尼康工坊（NX Studio）回屏卡导出应用

## 安装与注册（推荐一键脚本）

1. **先完全退出尼康工坊（NX Studio）**（NX Studio 退出时会用内存中的旧列表覆盖偏好设置）。
2. 解压本压缩包后，在终端进入解压目录并运行：

```bash
./install.sh
```

脚本会自动完成：
- 将 `See Through Camera.app` 安装到 `/Applications/`；
- 清除 macOS Gatekeeper 下载隔离标记（避免未公证应用被系统拦截）；
- 将应用注册到尼康工坊的「打开方式 / 其他应用」列表。

## 手动安装（不用脚本）

1. 将 `See Through Camera.app` 拖入 `/Applications/`。
2. 如首次双击提示「无法验证开发者」或「已损坏」，在终端执行：
   ```bash
   xattr -dr com.apple.quarantine "/Applications/See Through Camera.app"
   ```
3. 打开应用点击右上角「注册到 NX Studio」，或在尼康工坊内点击「文件 → 打开方式 → 注册…」手动添加 `/Applications/See Through Camera.app`。

## 使用方式

1. 打开尼康工坊（NX Studio），选中一张或多张照片（支持 JPEG、8/16 位 TIFF、HEIF 及尼康 NEF）。
2. 点击顶部菜单「文件 → 打开方式 → See Through Camera」或工具栏「其他应用」。
3. 在弹出的转换格式对话框中点击「好」（默认 JPEG 即可完整保留 EXIF）。
4. `See Through Camera` 自动拉起，读取 EXIF 机型/镜头/焦距/光圈/快门/ISO，生成 `<原文件名>-card.jpg` 回屏水印卡。
5. 底部控制栏可切换背景风格（柔和 / 径向 / 纯色）、机身缩放（1.00×–1.50×）与输出目录，并支持「重新生成」。
EOF

mkdir -p "$DIST"
rm -f "$ZIP_PATH" "$SHA_PATH"
ditto -c -k --sequesterRsrc --keepParent "$STAGE" "$ZIP_PATH"
(cd "$DIST" && shasum -a 256 "$(basename "$ZIP_PATH")" > "$SHA_PATH")

echo "Packaged: $ZIP_PATH"
cat "$SHA_PATH"
ls -lh "$ZIP_PATH"
