# YesPlayMusic × YetEase Core (Fork)

基于 **[qier222/YesPlayMusic](https://github.com/qier222/YesPlayMusic) v3.1.1 (Flutter)** 界面与 **[Gloridust/YetEaseMusic](https://github.com/Gloridust/YetEaseMusic) (Rust)** 网易云原生协议内核整合的 Windows 桌面定制分支。

## 核心特性

- **原版 YesPlayMusic v3 界面与功能**：唱片架、3D Coverflow、封面取色、EQ / ReplayGain、SMTC 系统媒体控制、托盘后台播放与本地音乐库。
- **内置网易云 Rust 原生内核 (`crates/ncm-ffi`)**：通过 `dart:ffi` 直连 `ncm-api`，支持扫码登录、每日推荐、推荐歌单、排行榜、歌单广场、搜索、评论、红心、音质选择（`标准` / `极高` / `无损 FLAC` / `Hi-Res`）、`...` 菜单实时音质显示与海外 IP 伪装。
- **完整私信 & 网易云「一起听」**：
  - 独立「私信」页面：查看好友会话、未读红点、消息时间戳、发送文本/一起听邀请，点击歌曲卡片直接播放。
  - 兼容网易云「一起听」：创建房间、分享链接加入、私信 `type: 23` 邀请卡片（自动检测房间是否已失效）、同步房间播放列表与进度、心跳保活（含 `488` 结束判定）。
- **Folia 歌词体验 & 官方 Folia 舞台联动**：
  - 主界面内保留 **`Folia · 流光`**、**`Folia · 心象`** 与 **`YesPlayMusic 原版`**，支持全屏纯享、字号缩放、译文开关及时间轴微调。
  - 支持通过官方 **[chthollyphile/folia-major](https://github.com/chthollyphile/folia-major)** 的 Stage Mode 本地 API 一键连接官方 Folia 桌面端（`连接 Folia 舞台 ↗`），将曲目、封面、网易云 `yrc` 逐字歌词与实时时钟推送至官方 Folia 舞台。
- **内置 MCP Server**：支持本地 Streamable HTTP (`127.0.0.1:18888/mcp`) 与 Stdio Bridge，已适配响应式设置页面与当前网易云音源。
- **定制分支说明**：
  - 界面语言精简统一为 **简体中文 / 繁體中文 / English**（含随系统解析）。
  - 已禁用上游自动检查更新，避免覆盖定制分支。

## 版权、音源与非 VIP 限制说明

- **非 VIP / 试听限制**：本客户端仅使用网易云音乐官方公开协议接口，**不会绕过任何付费或版权限制**。未开通网易云 VIP 的账号无法播放 VIP 专享或无版权曲目；部分 VIP 歌曲仅会返回网易云下发的**限时试听片段**（界面会提示「试听版」并在菜单标注），完整版及无损/Hi-Res 音质需自备对应权限的网易云账号。
- **图标声明**：当前替换的网易云红底白音符图标版权归网易云音乐所有，仅作个人自用/学习演示，公开分发二进制包前请自行替换。

## 开源协议与致谢

本项目整体遵循 **[GNU General Public License v3.0](./LICENSE)**（与上游 `qier222/YesPlayMusic` 一致），各组件版权归属详见 [NOTICE](./NOTICE)：

- **[qier222/YesPlayMusic](https://github.com/qier222/YesPlayMusic)**（`app/`）— GNU GPL v3.0
- **[Gloridust/YetEaseMusic](https://github.com/Gloridust/YetEaseMusic)**（`crates/`）— [MIT License](./crates/LICENSE-MIT)
- **[chthollyphile/folia-major](https://github.com/chthollyphile/folia-major)** — 仅在 [folia_window.dart](./app/lib/folia_window.dart) 对接其 Stage Mode HTTP 协议，仓库内不包含其源码。

## 从源码构建（Windows）

### 1. 编译 Rust 原生桥接库 (`ncm_ffi.dll`)

```powershell
cargo build --release -p ncm-ffi
```

### 2. 构建 Windows 桌面端

```powershell
cd app
flutter pub get
flutter build windows --release
```

构建产物位于 `app\build\windows\x64\runner\Release\YesPlayMusic.exe`（CMake 会自动将 `target\release\ncm_ffi.dll` 打包到同级目录）。

## 测试

```powershell
cargo test -p ncm-api -p ncm-ffi
cd app
flutter analyze
flutter test test/pages/now_playing_test.dart test/pages/lyrics_geometry_test.dart test/music/netease_adapt_test.dart
```
