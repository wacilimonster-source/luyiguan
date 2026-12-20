# AV Pocket

局域网私有媒体库 Android 客户端（Flutter + `libmpv`）及配套 Windows PC 服务端脚本。

> **隐私提示**：本仓库仅包含客户端源码、PC 服务端脚本与 CI 构建配置，**不包含任何个人媒体文件、目录索引、观看记录或配对令牌**。

## 核心特性

- **全格式零转码直连播放**：内置 `libmpv`（`media_kit`），默认开启 MediaCodec 硬解并在古老编码（AVI/WMV/MOV/MKV 等）下自动软解回落，支持 HTTP Range 字节流秒开与大文件拖动。
- **单手手势播放器**：左滑窗内亮度 / 右滑媒体音量 / 横滑预览进度 / 双击快进退或暂停 / 长按临时 2x·3x 倍速 / 双指无级缩放拖动 / 智能横竖屏与锁屏 / 选集抽屉 / 实时流信息 / 外部播放器兜底。
- **双端互通**：与 PC 端 `avhelper.py` 实时共享目录索引（Gzip + ETag + 304）、观看记录、断点续播（3s 记已看、10s 同步进度、≥95% 自动清除断点）、收藏与「稍后再看」。
- **完整目录导航与整理**：9 个分组标签、左滑多级目录树抽屉、合集面包屑、视频优先子目录跳转 Chips、全局毫秒级搜索、文件/文件夹重命名与回收站删除（含播放器内「边看边删」及设置页「只读保护模式」）。
- **高质量图片与图集浏览**：支持 JPG/PNG/GIF 动图/WebP/BMP/HEIC（服务端自动转换缩放缓存）、幻灯片播放、缩略图胶片条、预览图集与 3×3 预览画廊。
- **隐私保护**：默认高斯模糊封面（长按单张临时清晰预览）、应用私有缓存目录并自动写入 `.nomedia`（不污染系统相册）。
- **双通道应用内检查更新**：同时检测 **GitHub Releases**（`wacilimonster-source/luyiguan`）与 **局域网 PC 服务端**（`GET /api/app/version`），支持启动静默检查（12h 节流）、忽略指定版本、应用内下载进度条及 `FileProvider` 拉起系统安装。

## 目录结构

```text
.
├── lib/                     # Flutter 客户端源码
├── android/                 # Android 原生壳与 MethodChannel（亮度/音量/APK安装/组播锁）
├── test/                    # 单元测试
├── server/
│   ├── avhelper.py          # Windows PC 局域网服务端（HTTP 8765 + UDP 发现 8766）
│   ├── qr_svg.py            # 零依赖纯 Python 二维码 SVG 生成器
│   ├── 启动助手.bat          # Windows 一键启动脚本
│   └── 配置局域网防火墙.bat   # 专用网络防火墙放通脚本
└── .github/workflows/
    └── release.yml          # Tag 触发自动构建并发布 GitHub Release APK
```

## 快速开始

### 1. PC 服务端部署
将 `server/` 中的脚本放置到你的媒体库目录（如 `F:\AV\_工具\`，其中 `启动助手.bat` 放在上一级 `F:\AV\`）：
1. 确保已安装 Python 3.10+、`ffmpeg`（推荐安装 `Pillow` 以加速图片缩略图生成）。
2. 双击 `启动助手.bat` 启动服务（默认监听 `0.0.0.0:8765` 与 UDP `8766`）。
3. 若手机无法连接，右键管理员运行 `配置局域网防火墙.bat`（仅对专用网络放通）。
4. 在电脑浏览器访问 `http://127.0.0.1:8765/pair` 查看 6 位 PIN 与配对二维码。

> 如需启用局域网 App 更新推送，可将打包好的 `AV_Pocket.apk` 放到 `_工具/AV_Pocket.apk`，并在同目录放置 `app_version.json`：
> ```json
> {
>   "version": "1.0.0",
>   "build": 1,
>   "notes": "更新说明"
> }
> ```

### 2. Android 客户端构建
```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

### 3. 发布新版本（自动触发 App 内检查更新）
1. 在 `pubspec.yaml` 中递增 `version: X.Y.Z+N`。
2. 提交并推送版本 Tag：
   ```bash
   git tag -a vX.Y.Z -m "AV Pocket vX.Y.Z"
   git push origin main --tags
   ```
3. GitHub Actions（`.github/workflows/release.yml`）会自动构建 APK 并发布到 GitHub Releases；手机 App 内「设置 → 检查更新」即可检测到并下载安装。

#### 可选：固定正式签名密钥（推荐）
为了支持 Android 覆盖升级而无需卸载重装，可在 GitHub 仓库 Secrets 中配置：
- `KEYSTORE_BASE64`（`.jks` 文件的 Base64）
- `KEYSTORE_PASSWORD`
- `KEY_ALIAS`
- `KEY_PASSWORD`

未配置时自动回退使用 `debug` 签名（也可在本地放置 `android/key.properties` 签名）。
