# Kajo

**简体中文** · [English](README.en.md)

把多个 AI Agent 的会话放在 Mac 屏幕边缘。谁还在跑、谁已经回复、谁在等你确认，一眼就能看到。

<p align="center">
  <img src="docs/media/edge-glow.webp" width="536" alt="绿光从屏幕边缘亮起，转为蓝光后悬浮显示会话">
</p>

<p align="center"><strong>Cover Flow</strong></p>

<p align="center">
  <img src="docs/media/card-flow.webp" width="536" alt="Cover Flow">
</p>

<p align="center"><strong>标记会话，搜索「发布清单」，查看 Kajo 项目</strong></p>

<p align="center">
  <img src="docs/media/session-tools.webp" width="536" alt="标记会话，搜索「发布清单」，查看 Kajo 项目">
</p>

<p align="center"><a href="https://kajo.leonlink.top/edge/kajo.mp4">▶ 观看完整录屏 · 模拟会话</a></p>

## 支持哪些 Agent？

✓ 支持　✗ 不支持　? 未验证　✓* 部分支持

| 桌面客户端 | 运行中 | 完成未读 | 悬停查看回复 | 需要介入 | 失败提醒 | 跳转会话 | 已读同步 | 用量显示 |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Codex | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Antigravity | ✓ | ✓ | ✓ | ✓ | ✓ | ✗ | ✓ | ✓ |
| Grok Build | ✓ | ✓ | ✓ | ? | ✓ | ? | ? | ✗ |
| MiniMax Code | ✓ | ✓ | ✓ | ✓* | ✓ | ✗ | ? | ✓ |
| TRAE CN | ✓ | ✓ | ✓ | ✓ | ✓ | ✗ | ✗ | ✓ |
| WorkBuddy | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✗ |
| ZCode | ✓ | ✓ | ✓ | ✓* | ✓ | ? | ✓ | ✗ |
| Kimi Code | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ? | ✓ |

- **需要介入**包括待审批和待回答。MiniMax Code、ZCode 能提示待回答，但实测漏报了部分审批。失败提醒的验证包含隔离回放。
- **跳转会话**指点击卡片直接回到对应对话。Antigravity、MiniMax Code、TRAE CN 仅唤起应用。Grok Build 实测只唤起应用，ZCode 弹出工作区确认，两者均未验证能否直达会话。
- **已读同步**指在原应用读完回复后，Kajo 自动清除提醒。悬停预览不清除未读。**用量显示**需要客户端提供有效额度数据。

本仓库现已包含 [Kajo 完整 macOS 桌面版源码](src/GlowRailLab/)，包括屏幕边缘光轨、Cover Flow 卡片、悬停阅读和 Token 用量小球。可按[构建步骤](#1-在-mac-上启动)在本机运行。

## 如何使用

### 1. 在 Mac 上启动

需要 Apple Silicon、macOS 14 或更高版本、Xcode 命令行工具和 Homebrew。在终端运行：

```sh
brew install zstd
sh src/GlowRailLab/package.sh
```

打包完成后，终端最后一行会显示 `Kajo.app` 的路径。在 Finder 中按 **⌘⇧G**，粘贴路径并打开应用。

### 2. 接入 Agent

启动后，Kajo 会自动读取本机可用的会话。需要实时事件提醒时，打开菜单栏 **Kajo → Agent 接入 → 一键接入**。这会为检测到的客户端写入事件规则或安装插件，可在同一窗口回退。

### 3. 在屏幕边缘查看会话

- **看状态**　绿环显示运行中的会话数，蓝条表示有未读回复，黄光表示有审批或问题等你处理。
- **看回复**　上下滚动浏览卡片，横滑切换会话，悬停展开回复。预览不会清除未读提醒。
- **移开收起**　鼠标离开卡片、胶囊或 Token 小球等可见区域后，悬浮内容延迟 380 毫秒收起。透明空白处也算离开，期间移回可取消收起。点击固定的面板会保持展开。
- **继续工作**　点击卡片回到对应客户端。点底部时钟可以找回最近的会话。

## 主要能力说明

- **状态提醒**　绿色表示运行中，蓝色表示有未读回复，黄色表示需要审批或回答，红色表示任务失败。各客户端能提供的提醒不同，例如 Grok Build 的回放样本没有可验证的审批事件。
- **跳转与已读**　Codex、WorkBuddy 和 Kimi Code 已验证能打开对应会话。其他客户端在点击后切到前台也可能清除提醒，但无法据此确认打开了哪条会话。手动标为已读只影响 Kajo 里的当前回复。
- **长回复阅读**　悬停展开卡片后可以滚动阅读。TRAE CN 依赖已保存的事件，早期被截断的回复无法补取全文。
- **数据来源**　Kajo 优先使用官方 Hook 或插件事件，再通过公开只读接口、经校验的本地数据库或日志补充信息。各 Agent 独立刷新，查询失败时保留已确认的状态，下次刷新时重试。

桌面端结果来自 2026 年 12 月 30–31 日的 macOS 测试。Kimi Code 使用官方客户端配合本地测试模型，等待和失败场景采用隔离回放。CLI、TRAE 国际版及各项验证范围见[全 Agent 能力总表](docs/Kajo-Agent能力总表.md)和[故障隔离验收](docs/Kajo-三级接入故障隔离验收.md)。

[详细指南](docs/Kajo-详细指南.md) · [MIT + NO CLAUDE 1.0](LICENSE) · [第三方标识](src/GlowRailLab/marks/NOTICE.txt)
