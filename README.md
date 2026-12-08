# 小智灵动岛（XiaoZhiNotchIsland）

一款纯原生 **macOS** 灵动岛桌面 AI 助手监控应用，专为 **「小智」专属手绘 12 帧桌宠动效** 打造，零多余皮肤与界面负担，无缝融合 Mac 刘海与顶部屏幕边缘。

## ✨ 核心特性

- **日常 4 态手冲咖啡（零打扰常驻）**
  - **空闲（`idle`）**：低对比度静置线框咖啡杯，安静不抢视线
  - **进行中（`working`）**：暖琥珀咖啡液面轻晃 + 缓缓升起的三缕手冲热气
  - **待处理（`attention`）**：杯身轻巧微颤 + 杯口呼吸珊瑚红提示点
  - **已完成（`done`）**：暖金满杯香气 + 柔和金翠星芒
- **小智隐藏彩蛋（框内偶发 / 点击召唤，绝不往下掉出刘海）**
  - **点一下咖啡杯**：原地弹性淡入「小智」互动（空闲盖被补觉 / 进行中端电脑 / 待处理推眼镜亮灯泡 / 已完成举咖啡比耶），连续点击还会切换欢呼动作并弹出暖心短句
  - **偶发客串**：每隔约 48 秒（或任务刚进入待处理 / 已完成时），小智会在刘海左框原位悄悄露脸或框内横向轻跑几秒，随即温柔淡回手冲咖啡，全程不遮挡浏览器标签栏与工作区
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
