# 小智灵动岛（XiaoZhiNotchIsland）

一款纯原生 **macOS** 灵动岛桌面 AI 助手监控应用，专为 **「小智」专属手绘 12 帧桌宠动效** 打造，零多余皮肤与界面负担，无缝融合 Mac 刘海与顶部屏幕边缘。

## ✨ 核心特性

- **唯一专属桌宠 · 小智（12 帧手绘 Q 版动效）**
  - **空闲（`idle`）**：摘掉眼镜、盖着米色被子呼呼补觉 `zZz`
  - **进行中（`working`）**：端着笔记本配手冲咖啡专注敲代码；定时跃出左框绕岛 **4 帧流畅奔跑 + 4 帧欢呼跳舞**（左框留有冒热气的手冲咖啡杯徽章）
  - **待处理（`attention`）**：秒速归位推眼镜托腮思考、头顶亮起灵感灯泡并弹出醒目提醒
  - **已完成（`done`）**：举起热咖啡比耶庆祝，配合暖金与银霜星芒光环
  - **互动反馈**：点击小智即可戳一戳触发随机互动台词与跳跃欢呼
- **全平台 AI Agent 状态监控**：支持 Antigravity、Codex、Claude Code、WorkBuddy、Cursor、千问办公、OpenCode、Cline / Roo，红/黄/绿三色红绿灯实时同步。
- **苹果深空灰极简毛玻璃体验**：展开面板仅保留小智、状态标题与清爽任务列表，平台筛选、本地 Token 统计、推送通知、Claude Hook、权限与停靠设置统一收进右上角 `···` 轻菜单及菜单栏；去掉多余旋转光环与拖尾特效，保留干净克制的 120Hz 原生流畅动效。

## 🛠 本地编译与运行

需要 macOS 14.0+ 与 Swift 5.9+（Xcode 或 Command Line Tools）：

```bash
./scripts/build_app.sh
open build/XiaoZhiNotchIsland.app
```

生成专属视觉预览图（可选）：

```bash
build/XiaoZhiNotchIsland.app/Contents/MacOS/XiaoZhiNotchIsland --snapshot-preview /tmp/xiaozhi_preview
```

## 📁 目录结构

- `Sources/AITrafficLightCore/`：AI Agent 状态监控、Token 统计与推送服务
- `Sources/AITrafficLightApp/`：SwiftUI / AppKit 灵动岛窗口、小智 12 帧渲染与绕岛巡游引擎
- `Sources/AITrafficLightApp/Resources/`：12 张 `xiaozhi_*.png` 专属精灵图（256×256 RGBA）
- `scripts/build_app.sh`：一键编译、打包并签名 `build/XiaoZhiNotchIsland.app`
