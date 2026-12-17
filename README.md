# Jiyi-Box（迹忆·磁匣）

面向个人与小圈子的开源全平台磁力解析、媒体播放、私有 NAS 文件空间与圈子/外链分享工具（Rust + Flutter，当前聚焦 **Windows & Android + NAS 自托管服务端**）。

> 本项目为独立仓库，与《迹忆》主工程完全隔离；服务端支持通过 `JIYI_AUTH_URL` 与《迹忆》共享同一套账号与邀请码生态（登录 / 邀请注册 / 会话鉴权）。

## 核心能力

- **磁力链接解析与按需下载**
  - 支持标准 `magnet:?xt=urn:btih:...`、带杂讯文本、大小写混合、`thunder://` 迅雷包装链接以及 40 位 Hex / 32 位 Base32 裸 InfoHash。
  - 元数据解析自动竞速（公共种子缓存 SHA-1 校验 + Panic 隔离 P2P 解析），先浏览文件树与体积，再按需勾选下载到本地或提交到 **NAS 后台离线下载**。
- **内置音视频播放器与图文预览**
  - 本地文件、磁力边下边播与 NAS 在线流均支持内置 `libmpv`（`media_kit`）沉浸式播放：支持倍速、多音轨、同目录 `.srt/.ass/.vtt` 外挂字幕自动匹配、横屏全屏手势（进度 / 亮度 / 音量 / 双击 / 长按 2x 倍速）。
  - 内置本地与 NAS 目录浏览器、图片缩放画廊、大文本分段阅读器，并支持调用系统应用打开、定位与分享。
- **小圈子动态与公开 H5 分享（`/s/{id}`）**
  - 从 NAS 空间或本地文件（自动上传后）一键创建分享，支持 3 种范围：`circle`（仅小圈子成员可见）、`link`（仅外链浏览器可见）、`both`（圈子 + 外链）。
  - 支持访问提取码（常量时间校验 + 按真实来源 IP 防爆破限流）、有效期设置、随时撤回、「仅在线预览 / 允许下载保存」开关、附带原磁力链接以及圈内一键转存到 NAS（`uploads/圈子保存/...`）。
  - 服务端内置零依赖单页 H5（`/s/{id}`），外部好友无需安装 App 即可在浏览器中输入提取码在线观看视频/听音频/浏览相册/分段读文本或下载保存。
  - 管理员可在客户端「小圈子」页面直接生成《迹忆》小圈子邀请码，新成员注册后同时打通《迹忆》与《迹忆磁匣》。
- **批量管理体验**
  - 在「磁力任务」「本地文件」「NAS 空间」均支持按钮或长按进入多选模式，一键批量暂停/继续、批量删除、批量上传到 NAS 或批量创建分享。
- **NAS 三分区空间与本地文件上传（默认不公开）**
  - 单个轻量 Rust 二进制（`jiyi-box-server`）或 Docker Compose 部署，默认监听 `8790` 端口。
  - NAS 空间清晰划分为三大虚拟分区：
    - **我的私密文件（`private/`，默认上传位置、严格不公开）**：按登录账号物理隔离在 `<data_dir>/private/u_<account_id>/`，包括管理员在内的其他成员均无法列目录、播放或下载；仅在本人主动对单个文件或目录点击「分享到小圈子 / 生成外链」时按分享规则定点放行。
    - **公共共享区（`uploads/`）**：圈内成员共享浏览区与圈子转存区（普通成员仅可删除自己上传/转存的文件）。
    - **离线下载（`downloads/`）**：NAS 后台磁力/qBittorrent 离线下载目录。
  - 支持直接上传本地图片、视频、音频、文档等任意文件（Android 支持快捷筛选相册图片/视频与任意文件，Windows 支持文件与整文件夹递归上传），走 **4 MiB 分片断点上传**（含服务端全分片完整度校验、超时未完成会话与孤儿 `.part` 文件启动及定时自动清理）。
  - 支持对接 **qBittorrent 强力内核**（MSE 协议加密 + 全功能 TCP/uTP + IPv6 + 按需顺序下载边下边播），未配置 `QBIT_URL` 时自动回退为内置 Rust `librqbit` 引擎。

## 目录结构

```text
jiyi-box/
├── rust/
│   ├── Cargo.toml                # Cargo Workspace (Edition 2024)
│   └── crates/
│       ├── core/                 # 磁力解析、下载调度与 HTTP Range 流服务 (librqbit + axum)
│       ├── ffi/                  # 极简 C ABI 动态库 (Windows DLL / Android SO + Android TLS JNI)
│       └── server/               # 独立 NAS 服务端 (SQLite + 分片上传校验 + qBit/内置双核 + 圈子/H5分享 + 迹忆 SSO)
├── app/                          # Flutter 客户端 (Windows + Android)
│   └── lib/
│       ├── core/                 # FFI 桥接、HTTP API 客户端、模型与系统文件调用
│       └── features/
│           ├── magnet/           # 磁力任务首页、元数据勾选与任务详情（含独立 widgets/ 子模块）
│           ├── files/            # 本地文件浏览与批量管理（含独立 widgets/ 子模块）
│           ├── nas/              # NAS 登录、目录浏览、分片上传下载（含独立 widgets/ 子模块）
│           ├── circle/           # 小圈子动态流、创建分享、分享详情与邀请码
│           └── preview/          # libmpv 音视频播放器、图片画廊、大文本预览（含独立 widgets/ 子模块）
├── deploy/                       # Docker Compose 部署清单 (Dockerfile, compose.yaml, .env.example, qBit 初始化脚本)
└── scripts/                      # Windows/Android 构建、本地启动与飞牛OS 免 BuildKit 打包脚本
```

## 快速启动 NAS 服务端（联通《迹忆》账号）

### 方式 A：在 Windows 本机直接启动测试（最快，立即联动《迹忆》）

```powershell
# 指向你飞牛OS 虚拟机或局域网上的《迹忆》服务地址
.\scripts\run_nas_server.ps1 -JiyiUrl "http://192.168.31.98:8788" -Port 8790
```

启动后在 Windows 或 Android 端「NAS 空间」填入本机局域网地址（例如 `http://192.168.31.x:8790`），点击「检测服务」即可直接用《迹忆》账号登录。

### 方式 B：在 Linux / 飞牛OS 通过标准 Docker Compose 部署

1. 将本仓库 `jiyi-box` 拷贝到目标机器（例如 `/vol1/1000/docker/jiyi-box`）。
2. 在 `deploy/` 目录复制环境变量并启动：

```bash
cd deploy
cp .env.example .env
# 按需编辑 .env 中的 JIYI_AUTH_URL、QBIT_PASSWORD 等配置
docker compose up -d --build
```

### 方式 C：飞牛OS（fnOS）免 BuildKit 一键打包部署（规避 `docker.fnnas.com` 401 问题）

如果飞牛OS 上的 Docker Compose 在执行 `build:` 时遇到镜像拉取 401 报错，可在 Windows 本机运行打包脚本生成纯 `image:` 部署包：

```powershell
.\scripts\pack_fnos_deploy.ps1 -JiyiUrl "http://192.168.31.98:8788" -BoxPort 8790 -QbitPort 8085
```

该脚本会生成 `fnos-deploy/` 目录及 Linux 兼容正斜杠路径的 `fnos-deploy.zip`：
1. 将 `fnos-deploy.zip` 上传并解压到飞牛OS 目录（如 `/vol1/1000/docker/jiyi-box`）。
2. 在该目录启动 `docker compose up -d`（首次启动会在容器内自动通过 RsProxy 镜像编译一次并缓存至 `/data/bin/jiyi-box-server`，后续重启秒级就绪）。

启动后会运行：
- **磁匣 NAS 服务端**：`http://<NAS_IP>:8790`（客户端「NAS 空间」填写此地址，**注意不是《迹忆》的 `8788`**）。
- **qBittorrent 强力内核**：容器内通信地址 `http://qbittorrent:8085`（默认开启密码鉴权与 CSRF 防护，宿主机 WebUI 端口默认仅绑定 `127.0.0.1:8085`；如需局域网浏览器直连 qBit WebUI，请在 `.env` 中将 `QBIT_WEBUI_BIND` 改为 `0.0.0.0` 并修改默认密码）。

## 服务端环境变量与安全说明

| 环境变量 / CLI 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `JIYI_BOX_HOST` / `--host` | `0.0.0.0` | 监听地址 |
| `JIYI_BOX_PORT` / `--port` | `8790` | 监听端口 |
| `JIYI_BOX_DATA_DIR` / `--data-dir` | `./jiyi_box_nas_data` | 数据根目录（存放 `private/`、`downloads/`、`uploads/`、`tmp_uploads/`、`state/`、`jiyi_box.sqlite`） |
| `JIYI_AUTH_URL` / `--jiyi-url` | 空 | 《迹忆》主服务地址；留空时运行在独立令牌模式 |
| `JIYI_BOX_TOKEN` / `--token` | 自动随机生成 | 独立管理令牌（保存在 `data_dir/access_token.txt`） |
| `QBIT_URL` / `--qbit-url` | 空 | qBittorrent Web API v2 地址；留空回退为内置 `librqbit` |
| `QBIT_USERNAME` / `QBIT_PASSWORD` | `admin` / 空 | qBittorrent WebUI 鉴权凭据 |
| `QBIT_DOWNLOAD_PATH` | 空 | qBittorrent 容器内下载目录映射路径（如 `/downloads`） |
| `JIYI_BOX_TRUST_PROXY_HEADERS` / `--trust-proxy` | `0`（关闭） | 仅在挂接可信反向代理（Nginx / Caddy / Cloudflare Tunnel）时设为 `1`，否则按真实 TCP 来源 IP 限流，防止伪造 `X-Forwarded-For` 绕过提取码防爆破 |
| `JIYI_BOX_UPLOAD_TTL_SECS` / `--upload-ttl-secs` | `86400` | 未完成分片上传会话及孤儿 `.part` 文件的自动过期清理时长（秒）；服务启动时立即清理一次，并每 30 分钟后台巡检清理 |

## 快速构建客户端

```powershell
# 1. 一键编译 Rust Windows DLL + 打包 Flutter Windows Release
.\scripts\build_windows.ps1

# 2. 一键编译 Rust Android arm64-v8a SO + 打包 Android Release APK
.\scripts\build_android.ps1

# 若仅修改了 Dart/Flutter 代码，可加 -SkipRust 跳过 Rust 重编译
.\scripts\build_windows.ps1 -SkipRust
.\scripts\build_android.ps1 -SkipRust
```

> 构建脚本会自动检测含中文的工作区路径，在 Windows 下通过临时 `subst` ASCII 盘符绕过 Flutter MSBuild / Android NDK `ld.lld` 的非 ASCII 路径兼容问题。

## 运行测试

```powershell
# Rust 全工作区测试（本地磁力 E2E + NAS 分片完整度/孤儿清理/权限隔离/防爆破限流/迹忆 SSO/qBit/圈子 H5 E2E）
cd rust
cargo test

# Flutter 静态分析与单元测试
cd ..\app
flutter analyze
flutter test
```
