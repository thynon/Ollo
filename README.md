# Ollo

原生 macOS 刘海灵动岛应用，基于 Swift 与 SwiftUI 构建。

## 核心功能

- **灵动岛外壳与交互**：自适应 MacBook 内置屏幕刘海安全区（基于 `NSScreen.safeAreaInsets` 与辅助区域），支持悬停弹跳、点击展开与底部悬浮功能胶囊切换，不拦截菜单栏及其他应用点击。
- **主页（音乐 + 待办）**：实时显示正在播放的曲目、专辑封面、播放进度与频谱动画，右侧集成轻量化每日待办清单。
- **独立日历**：接入 macOS 系统日历（EventKit），左侧显示当前选中日期、周数、当日日程与即将到来的活动，支持面板内快速新建活动；右侧提供带事件圆点标记的月历网格。
- **文件托盘**：支持拖放暂存文件、隔空投送（AirDrop）、快捷格式转换与历史记录。
- **桌面拉杆倒计时**：可拖拽拉杆启动的极简倒计时胶囊，支持吸附屏幕边缘。
- **Agent 实时追踪与岛内审批**：已适配 **20 个主流 AI Coding Agent / 客户端**，实时展示会话状态、工具执行进度，并在支持同步审批的平台提供岛内「允许 / 拒绝」：
  - Antigravity、Codex、Claude（Claude Code + Claude Desktop Chat）、Cursor、Windsurf、Gemini CLI、OpenCode
  - Grok Build、OpenClaw、Hermes、Pi、Oh My Pi、MiniMax Code、Kimi Code、DeepSeek Harness、GitHub Copilot CLI、WorkBuddy（国际版 / 国内版）、CodeBuddy CLI、ZCode、Qoder CLI（国际版 / 国内版）

## 系统要求

- macOS 14.6 (Sonoma) 及以上
- Xcode 16+（源码构建）

## 构建与运行

```sh
# 运行全部单元测试
xcodebuild -project Ollo.xcodeproj -scheme Ollo -configuration Debug -destination 'platform=macOS' test

# 构建 Release 版本
xcodebuild -project Ollo.xcodeproj -scheme Ollo -configuration Release -destination 'platform=macOS' build
```

也可以直接用 Xcode 打开 `Ollo.xcodeproj`，选择 **Ollo** scheme 运行。

> 提示：如需使用 Agent 桌面窗口追踪、音频频谱或系统日历功能，可在应用内「设置 → 权限」中按需授予辅助功能、屏幕/系统音频录制与日历权限。
