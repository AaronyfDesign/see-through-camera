[English](README.md) | 中文

# see-through-camera

把照片装回它被拍下的地方 —— 合成进尼康机身的背面 LCD，下方居中渲染 EXIF 拍摄参数（焦距 · 快门 · 光圈 · ISO）。一个单一功能、纯客户端的「机身回屏卡」生成器。

![示例](docs/sample-card.jpg)

## 特性

- **回屏卡片** —— 照片嵌入机身背屏，直角嵌入，原照片模糊后作背景
- **横竖自适应** —— 竖幅出竖幅、横幅出横幅；竖拍时机身同步立起（手柄朝上）
- **EXIF 驱动** —— 机型、镜头、焦距、快门、光圈、ISO 全部从照片自动读取，无需手填
- **机身 Profile 体系** —— 每台机身一个目录：官方产品图 PNG + 标定好的 LCD 屏幕四点坐标
- **两种使用方式** —— 现有 Python CLI；GitHub Pages 纯浏览器 Canvas 版（照片不出本地）

## 仓库结构

```
body_profiles/<body>/   body.png（官方产品图）+ profile.json（LCD 四点坐标、别名）
cli/                    Python CLI（Pillow）+ 原生 C 渲染引擎（cardgen）
nx-studio/              macOS 原生应用与尼康工坊（NX Studio）「打开方式」导出集成
web/                    GitHub Pages 前端（Canvas）
docs/                   示例与标定记录
```

## CLI 用法

```bash
pip install pillow
python3 cli/watermark.py path/to/DSC_xxxx.JPG [--body z63]
```

机身根据照片 EXIF 机型字段自动匹配，`--body` 可强制指定；输出保存在 `output/` 目录。可选 `--bg soft|radial|solid` 选择背景处理方式（柔和虚化——默认、径向模糊——机身后面保持清晰边缘渐强虚化、纯色填充——照片平均色平铺）。

## macOS 应用与尼康工坊（NX Studio）导出

构建通用架构 macOS 应用（`See Through Camera.app`）并自动注册到尼康工坊的「文件 → 打开方式 / 其他应用」菜单：

```bash
./nx-studio/build_app.sh --install
```

自动读取 JPEG、8/16 位 TIFF、HEIF 与尼康 NEF 的 EXIF 信息并导出机型回屏水印卡。详见 [nx-studio/README.md](nx-studio/README.md)。

## 进度

`body_profiles/` 下的每台机身均附带 `body.png` 与校准过的 LCD 四点
`profile.json`。下表由 `scripts/gen_body_list.py` 自动生成，请勿手改
（CI 会在推送时自动刷新）。

<!-- BODY-LIST:START -->
| body | EXIF alias | LCD quad |
| --- | --- | --- |
| a1m2 | `SONY ILCE-1M2`, `ILCE-1M2`, `Sony ILCE-1M2` | ✓ |
| a6400 | `SONY ILCE-6400`, `ILCE-6400`, `Sony ILCE-6400` | ✓ |
| a6700 | `SONY ILCE-6700`, `ILCE-6700`, `Sony ILCE-6700`, `sony ilce-6700` | ✓ |
| a7c2 | `SONY ILCE-7CM2`, `ILCE-7CM2`, `Sony ILCE-7CM2` | ✓ |
| canon5d4 | `Canon EOS 5D Mark IV`, `Canon EOS 5D Mark IV Body` | ✓ |
| canonr5ii | `Canon EOS R5 Mark II`, `Canon EOS R5m2` | ✓ |
| d850 | `NIKON D850` | ✓ |
| gr4 | `GR IV`, `RICOH GR IV` | ✓ |
| lego | — | ✓ |
| x2d | `HASSELBLAD X2D 100C`, `HASSELBLAD X2D`, `X2D 100C`, `X2D`, `X2D2 100C` | ✓ |
| x2d2 | `HASSELBLAD X2D II 100C`, `HASSELBLAD X2D II`, `X2D II 100C`, `X2D II`, `X2D2 100C` | ✓ |
| z30 | `NIKON Z 30`, `NIKON Z30` | ✓ |
| z5 | `NIKON Z 5` | ✓ |
| z502 | `NIKON Z 50_2`, `NIKON Z50II`, `NIKON Z 50II` | ✓ |
| z52 | `NIKON Z 5_2`, `NIKON Z5II`, `NIKON Z 5II` | ✓ |
| z5iic | `NIKON Z 5_2C`, `NIKON Z5_2C`, `NIKON Z5IIC`, `NIKON Z 5IIC` | ✓ |
| z6 | `NIKON Z 6`, `NIKON Z6` | ✓ |
| z62 | `NIKON Z 6_2`, `NIKON Z6II`, `NIKON Z 6II` | ✓ |
| z63 | `NIKON Z6_3`, `NIKON Z 6_3` | ✓ |
| z7 | `NIKON Z 7`, `NIKON Z7` | ✓ |
| z72 | `NIKON Z 7_2`, `NIKON Z7II`, `NIKON Z 7II` | ✓ |
| z8 | `NIKON Z 8` | ✓ |
| z9 | `NIKON Z 9` | ✓ |
| zf | `NIKON Z f`, `NIKON Zf` | ✓ |
| zfc | `NIKON Z fc` | ✓ |
| zr | `NIKON ZR` | ✓ |
| zve10 | `SONY ZV-E10`, `ZV-E10`, `Sony ZV-E10` | ✓ |
<!-- BODY-LIST:END -->

新增机身只需在 `body_profiles/` 下放入 `body.png` + `profile.json`
（LCD 四点 + EXIF 别名），CLI、网页端与这份清单会自动识别。

## 素材与商标说明

机身产品图取自尼康官网产品页，版权归尼康公司所有。Nikon 及相关名称为尼康公司商标。本项目为独立的社区工具，与尼康公司无隶属或合作关系。

## 许可

Apache-2.0
