<p align="center"><img src="website/dist/icon.svg" width="80" alt=""></p>
<h1 align="center">Kajo</h1>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-26354A" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple-Silicon-3563AE" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MITNC--1.0-167356" alt="MIT + NO CLAUDE 1.0"></a>
</p>

**简体中文** · [English](README.en.md)

**在 Mac 屏幕边缘，随时看见每个 AI Agent 的工作进度。**

让 Codex 跑测试、让 Kimi Code 整理文档，同时继续写代码。Kajo 把各个客户端的会话放在同一条侧栏里。看到提醒，悬停就能读回复，等你准备好再回到原应用。

🟢 运行中　🔵 完成未读　🟡 等你审批或回答　🔴 任务失败

[支持哪些 Agent](#支持哪些-agent) · [快速开始](#快速开始) · [隐私与权限](#隐私与权限)

<p align="center"><strong>光轨从绿变蓝，提示有新回复</strong></p>

<p align="center"><img src="docs/media/edge-glow.webp" width="536" alt="绿光从屏幕边缘亮起，转为蓝光后悬浮显示会话"></p>

<p align="center"><strong>用 Cover Flow 翻看会话，悬停展开回复</strong></p>

<p align="center"><img src="docs/media/card-flow.webp" width="536" alt="Cover Flow"></p>

<p align="center"><strong>标记会话，搜索「发布清单」，再查看同一项目的其他对话</strong></p>

<p align="center"><img src="docs/media/session-tools.webp" width="536" alt="标记会话，搜索「发布清单」，查看 Kajo 项目"></p>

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

**跳转会话**指直接打开对应对话。**已读同步**指在原应用读完回复后，Kajo 自动清除提醒。用量列表示已有对应的读取功能，实际显示取决于可用的额度数据。

<details>
<summary>查看部分支持、未验证项和测试范围</summary>

- MiniMax Code 和 ZCode 能提示待回答的问题，实测漏报过部分审批。Grok Build 的样本缺少可验证的审批事件。
- Antigravity、MiniMax Code、TRAE CN 点击后仅唤起应用。Grok Build 测试时只唤起应用，ZCode 弹出工作区确认，两者均未验证能否直达会话。
- 桌面端记录来自 2026 年 12 月 30–31 日的 macOS 测试。Kimi Code 使用官方客户端配合本地测试模型。介入和失败提醒的验证包含隔离回放。CLI 和 TRAE 国际版单独列在[完整能力表](docs/Kajo-Agent能力总表.md)中。

</details>

## 日常使用

| 想做什么 | 在 Kajo 里怎么做 |
| --- | --- |
| 快速读完一条长回复 | 悬停展开卡片，滚动阅读。预览和翻页保留未读提醒。 |
| 查看同一个项目的进展 | 点击卡片右上角的项目名，汇总不同 Agent 的会话，也可按 Agent 筛选。只有能确认归属的会话才显示项目入口。 |
| 找回之前的决定 | 点底部时钟，在最近会话里搜索标题、项目名或历史问答。用箭头逐轮查看匹配内容。 |
| 留下重要对话，减少干扰 | 悬停后点书签标记会话，点划线眼睛屏蔽会话。屏蔽不删除原对话，也不会停止任务。 |
| 查看已用额度 | 悬停在用量小球上，查看各来源的已用比例和可用的重置时间。 |
| 换到另一块屏幕 | 拖动胶囊，松手后吸附到最近的屏幕边缘。菜单栏可选择常驻显示器或所有屏幕。 |

## 快速开始

在 Apple Silicon Mac 上使用 macOS 14 或更高版本，先准备好 Xcode 命令行工具和 Homebrew。

```sh
git clone https://github.com/seeyouwzy-sketch/Kajo.git
cd Kajo
brew install zstd
sh src/GlowRailLab/package.sh
```

1. **打开应用。** 复制终端最后一行的 `Kajo.app` 路径，在 Finder 按 **⌘⇧G**，粘贴路径并打开。构建目录里也会生成 `Kajo-Mac.zip`。
2. **查看会话。** 启动后，Kajo 自动查找本机可读取的会话。把鼠标移到屏幕边缘的胶囊上，查看最近的任务。
3. **按需开启实时提醒。** 从菜单栏打开 **Kajo → Agent 接入**，用「…」单独接入，或点「一键接入」。如果显示「已配置」但没收到新事件，检查原客户端的权限提示，刷新插件或新开一条会话。

## 隐私与权限

- **本机读取。** Kajo 读取可用的会话索引、状态库、消息和事件记录。书签、屏蔽和手动已读保存在本机。手动已读只影响 Kajo 里的当前回复。
- **配置变更。** 首次启动不会自动修改其他客户端的配置。主动接入时，Kajo 会备份配置、写入事件规则或安装插件。可逐项回退或选择「全部回退」。如果配置后来被编辑过，回退会保留其他改动。
- **联网范围。** 查询额度时，Kajo 会使用客户端在本机保存的访问令牌向 MiniMax 或 Kimi 的官方接口请求用量。MiniMax 也可使用已配置的官方 API 密钥。打开 Codex CLI 会话时，macOS 可能请求自动化权限，以便定位终端窗口。

## 工作原理

Kajo 优先使用官方 Hook 或插件事件，再通过公开只读接口和经校验的本地数据库或日志补充信息。各 Agent 独立刷新。单次查询失败时，Kajo 保留已确认的状态，下次刷新时重试。可搜索的历史取决于来源，TRAE 仅能搜索已采集的消息片段。

悬停打开的面板按卡片、胶囊和用量小球等可见轮廓判断鼠标位置。离开后 **380 毫秒**内移回可取消收起。点击固定的面板保持展开。

[详细指南](docs/Kajo-详细指南.md) · [项目归属规则](docs/项目归属核对.md) · [故障隔离验收](docs/Kajo-三级接入故障隔离验收.md)

## 开发与验证

[完整 macOS 客户端](src/GlowRailLab/)使用 Swift 和 AppKit。可打开 [Xcode 工程](Kajo.xcodeproj)，或从[应用入口](src/GlowRailLab/src/App/main.swift)跟踪[会话来源](src/GlowRailLab/src/Providers/)、[状态汇总](src/GlowRailLab/src/Sessions/)和[侧栏交互](src/GlowRailLab/src/Sidebar/)。

在仓库根目录运行以下命令。第一条使用临时样本离线编译和自检，第二条专项检查多来源隔离、回退与重试。

```sh
./scripts/check-offline.sh
./scripts/check-priority.sh
```

## 许可证与致谢

Kajo 采用 [MIT + NO CLAUDE 1.0](LICENSE)。部分终端定位逻辑改编自 [Agent Visor](src/GlowRailLab/Agent-Visor-LICENSE.txt)。客户端标识见 [Lobe Icons 来源说明](src/GlowRailLab/marks/NOTICE.txt)及[许可](src/GlowRailLab/marks/LICENSE.txt)。打包时随应用附带 Zstandard 许可。
