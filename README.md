# AV Pocket

**单一 Flutter 代码库**构建 **Windows 桌面影音管理 + 内嵌局域网服务 EXE** 与 **Android 手机端 APK**，内置 `libmpv` 全格式解码内核，零 Python、零 HTML 依赖。

> **隐私提示**：本仓库仅包含源码与 CI 构建配置，**不包含任何个人媒体文件、目录索引、观看记录、配对令牌或编译产物**。

## 架构亮点（v1.1.0）

- **PC 端一体化 EXE（`av_pocket.exe`）**：
  - 全新桌面端设计：可折叠左侧边栏 + 嵌入多级目录树 + 响应式多列自适应网格 + 右键资源管理器定位菜单。
  - **全部视频墙**：按格式（MP4/AVI/MOV/MKV/其他）、观看状态（未看/已看/有断点）筛选，支持**多选批量管理**（稍后再看/收藏/标已看/移入回收站）。
  - **图集相册视图**、**观看历史/继续观看/随便看看**、**收藏与稍后再看**。
  - **内置纯 Dart 局域网服务**（HTTP `0.0.0.0:8765` + UDP `8766` 自动发现），彻底替代 Python 脚本与静态 HTML；在「手机互联」页内直接展示 **配对二维码**、**APK 下载二维码**、6 位 PIN 管理、已配对设备吊销与一键 Windows 防火墙配置。
  - **实时磁盘扫描器**（Isolate 异步扫描，动态生成分类分组，自动识别封面与 3×3 画廊）+ Win32 `SHFileOperationW` 静默回收站。
  - 桌面端直接读取本地文件播放，支持键盘快捷键（`Space` 播放/暂停、`←/→` 快进退、`Shift+←/→` 30s、`↑/↓` 滚轮调音量、`M` 静音、`F` 全屏、`[/]` 倍速、`N/P` 切集、`Delete` 删除、`Esc` 退出）及鼠标悬停预览模糊封面。
  - **系统托盘常驻**：关闭窗口默认最小化到托盘（设置里可关闭）；托盘图标随局域网服务启停切换明暗，悬停显示服务地址、已配对设备与正在播放内容；右键菜单支持显示主窗口、暂停/继续播放、手机互联、重新扫描、启停局域网服务、设置、检查更新与退出；首次隐藏有气泡提示，隐藏期间发现更新/扫描失败会发气泡；重复启动会唤醒已有窗口（单实例），Windows 注销/关机正常退出。
- **Android 客户端 APK（`AV_Pocket.apk`）**：
  - 与 Windows EXE 共享 ~90% 源码（模型、状态、播放器、图片查看器、搜索、历史、收藏、检查更新）。
  - 局域网 UDP 自动发现 / 扫码配对 / 手动连接；全手势 `libmpv` 播放器；边看边删；`.nomedia` 私有缓存；双通道应用内检查更新（GitHub Releases + 局域网 PC `/api/app/version`）。
- **向后兼容数据格式**：自动读取并维护 `_工具/view_history.json`、`favorites.json`、`mobile_auth.json`，原有观看记录与已配对手机无缝衔接。

## 目录结构

```text
.
├── lib/
│   ├── server/              # Windows 内嵌纯 Dart 局域网服务、磁盘扫描、缩略图、Win32 回收站
│   ├── screens/             # 共享 UI + 桌面外壳 (desktop_shell / all_videos_tab / lan_host_tab)
│   ├── services/            # API 客户端、UDP 发现、私有缓存、双通道更新检查
│   ├── widgets/             # 模糊封面、目录树、纯 Dart 二维码绘制、更新弹窗
│   ├── models/ & utils/     # 共享数据模型与自然排序工具
│   └── state/app_state.dart # 自动识别 Windows 宿主 / Android 客户端
├── windows/                 # Windows 原生壳（全屏 / Explorer / 外置打开 MethodChannel）
├── android/                 # Android 原生壳（亮度 / 音量 / FileProvider 安装 APK / 组播锁）
├── test/                    # 单元测试
└── .github/workflows/
    └── release.yml          # Tag 触发自动构建 Android APK + Windows Portable ZIP
```

## 快速构建

```bash
flutter pub get
flutter analyze
flutter test

# Windows 桌面 EXE（输出至 build/windows/x64/runner/Release/）
flutter build windows --release

# Android APK（输出至 build/app/outputs/flutter-apk/app-release.apk）
flutter build apk --release
```

## 发布新版本

1. 修改 `pubspec.yaml` 中 `version: X.Y.Z+N`。
2. 提交并推送 `v*` Tag：
   ```bash
   git tag -a vX.Y.Z -m "AV Pocket vX.Y.Z"
   git push origin main --tags
   ```
3. GitHub Actions 自动构建并发布 **Android APK** 与 **Windows Portable ZIP** 到 GitHub Releases，客户端「设置 → 检查更新」即可自动收到提示。

> 可选：在 GitHub Secrets 中配置 `KEYSTORE_BASE64`、`KEYSTORE_PASSWORD`、`KEY_ALIAS`、`KEY_PASSWORD` 启用固定正式签名，支持 Android 免卸载覆盖升级。
