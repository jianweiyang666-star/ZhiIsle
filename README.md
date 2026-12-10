# 智屿（ZhiIsle）

一款纯原生 **macOS** 极简刘海栏 AI 助手状态岛，以 **日常 4 态手冲咖啡** 与 **「小智」7 组 4 帧专属手绘彩蛋动效（共 32 张精灵图）** 为核心，零多余皮肤与视觉负担，无缝融入 Mac 刘海与屏幕顶部边缘。

## ✨ 核心特性

- **日常 4 态手冲咖啡（零打扰常驻）**
  - **空闲（`idle`）**：低对比度静置线框咖啡杯，安静不抢视线
  - **进行中（`working`）**：暖琥珀咖啡液面轻晃 + 缓缓升起的三缕手冲热气
  - **待处理（`attention`）**：杯身轻巧微颤 + 杯口呼吸珊瑚红提示点
  - **已完成（`done`）**：暖金满杯香气 + 柔和金翠星芒
- **小智隐藏彩蛋（框内偶发 / 点击召唤，绝不往下掉出刘海）**
  - **点一下咖啡杯**：原地弹性淡入「小智」互动，按 **慢品美式 → 推眼镜亮灯泡 → 亲手手冲咖啡 → 专注敲代码 → 戴耳机听歌 → 伸大懒腰 → 犯困打盹惊醒** 7 组 4 帧小剧场轮播，并弹出专属短句
  - **偶发客串**：每隔约 48 秒（或任务刚进入待处理 / 已完成时），小智会在刘海左框原位悄悄露脸（按空闲 / 进行中 / 待处理 / 已完成智能切换对应动作），随即温柔淡回手冲咖啡，全程不遮挡浏览器标签栏与工作区
- **全平台 AI Agent 状态监控**：支持 Antigravity、Codex、Claude Code、WorkBuddy、Cursor、千问办公、OpenCode、Cline / Roo，红/黄/绿三色红绿灯实时同步，并按各模型公司官方 Logo 配色与迷你矢量图标直观区分各平台 Token 用量。
- **ESP32-S3 桌面副屏联动**：内置 Wi-Fi Bonjour（1 对 1 4 位配对码防串屏）+ USB 串口直连桥接，配套 `esp32/` 横屏 `320×240` 左右分栏硬件固件，实时同步红绿灯状态、小智角色与各平台 Token 额度看板。
- **苹果深空灰极简毛玻璃体验**：展开面板仅保留小智、状态标题与清爽任务列表，平台筛选、本地 Token 统计、推送通知、Claude Hook、权限与停靠设置统一收进右上角 `···` 轻菜单及菜单栏；去掉多余旋转光环与拖尾特效，保留干净克制的 120Hz 原生流畅动效。

## 🛠 本地编译与运行

需要 macOS 14.0+ 与 Swift 5.9+（Xcode 或 Command Line Tools）：

```bash
./scripts/build_app.sh
open build/ZhiIsle.app
```

生成专属视觉预览图（可选）：

```bash
build/ZhiIsle.app/Contents/MacOS/ZhiIsle --snapshot-preview /tmp/zhiisle_preview
```

## 📁 目录结构

- `Sources/AITrafficLightCore/`：AI Agent 状态监控、Token 统计与推送服务
- `Sources/AITrafficLightApp/`：SwiftUI / AppKit 极简状态岛、4 态手冲咖啡与小智 7 组 4 帧渲染引擎
- `Sources/AITrafficLightApp/Resources/`：32 张 `xiaozhi_*.png` 专属精灵图（256×256 RGBA）
- `esp32/`：ESP32-S3-CAM（ST7789 `320×240` 横屏）桌面副屏固件、中文字库与一键刷机脚本
- `scripts/build_app.sh`：一键编译、打包并签名 `build/ZhiIsle.app`
