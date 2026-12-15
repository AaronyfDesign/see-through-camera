# See Through Camera — macOS App & Nikon NX Studio Export Integration

<p align="left">
  <img src="icon.svg" alt="See Through Camera Logo" width="128" height="128">
</p>

Standalone universal macOS app (`arm64` + `x86_64`) that bundles `cardgen`, fonts, and all camera body profiles, and registers directly into **Nikon NX Studio**'s **Open With / Other Application（「打开方式 / 其他应用」）** export workflow.

## How NX Studio integration works

Nikon NX Studio does not expose a public third-party export plugin SDK; its official external-tool extension point is **File → Open With（「文件 → 打开方式」）** / toolbar **Other Application（「其他应用」）**.

1. Select one or more photos in Nikon NX Studio and trigger **Open With → See Through Camera**.
2. NX Studio converts the selected photo(s) using your chosen format (**JPEG**, **TIFF 8-bit / 16-bit**, **HEIF**, or **Original NEF**) while preserving EXIF metadata, and hands the file paths to `See Through Camera.app`.
3. `See Through Camera.app` automatically reads EXIF (camera body, lens, focal length, shutter, aperture, ISO) via `cardgen` / macOS ImageIO and exports the back-screen watermark card (`<name>-card.jpg`) with zero manual typing.
4. Background treatment (`柔和 / 径向 / 纯色`), body scale (`1.00× – 1.50×`), and output location (`与照片同目录` or `~/Pictures/See Through Camera`) can be adjusted in the bottom dock and re-rendered with one click.

## Build, install & register

```bash
# Build universal app into dist/See Through Camera.app, install to /Applications,
# and register into Nikon NX Studio's Open With list (quit NX Studio first):
./nx-studio/build_app.sh --install
```

Build only (without installing):

```bash
./nx-studio/build_app.sh
```

Register an already-installed app into NX Studio:

```bash
./nx-studio/register_nx.sh "/Applications/See Through Camera.app"
```

> **Note:** Nikon NX Studio caches `ApplicationList` in memory and flushes it back to `com.nikon.NkFramework.NX Studio` when quitting. Always quit NX Studio before registering (both `register_nx.sh` and the in-app **「注册到 NX Studio」** button guard against this automatically).

## Headless verification

```bash
STC_HEADLESS=1 "/Applications/See Through Camera.app/Contents/MacOS/see-through-camera" \
  path/to/photo.JPG path/to/export.tif path/to/raw.NEF
```

## Files

- `main.m` — Native AppKit app (receives files via `openURLs:`, `openFiles:`, `argv`, drag & drop, `⌘O`; ImageIO EXIF extraction + non-JPEG transcoding; `cardgen` queue; NX Studio plist registration)
- `Info.plist` — Bundle metadata and declared image/RAW document types (`NEF`, `NRW`, `TIFF`, `JPEG`, `HEIC`, `PNG`)
- `icon.svg` / `AppIcon.icns` — Minimalist see-through camera app logo
- `build_app.sh` — Universal (`arm64` + `x86_64`) build, bundle assembly, and ad-hoc codesign script
- `register_nx.sh` — Registers the app in `com.nikon.NkFramework.NX Studio` (`Application/ApplicationList` + matching `ConversionFormat` slot)
