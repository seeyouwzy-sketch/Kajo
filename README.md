# Kajo

**简体中文** · [English](README.en.md)

把多个 AI Agent 的会话放在 Mac 屏幕边缘。谁还在跑、谁已经回复、谁在等你确认，一眼就能看到。

<p align="center">
  <img src="media/edge-glow.webp" width="536" alt="绿光从屏幕边缘亮起，转为蓝光后悬浮显示会话">
</p>

<p align="center"><strong>Cover Flow</strong></p>

<p align="center">
  <img src="media/card-flow.webp" width="536" alt="Cover Flow">
</p>

<p align="center"><strong>标记会话，搜索「发布清单」，查看 Kajo 项目</strong></p>

<p align="center">
  <img src="media/session-tools.webp" width="536" alt="标记会话，搜索「发布清单」，查看 Kajo 项目">
</p>

<p align="center"><a href="https://kajo.leonlink.top/edge/kajo.mp4">▶ 观看完整录屏 · 模拟会话</a></p>

仓库提供 Swift 核心代码，使用普通会话列表和「展开正文」按钮。下表记录[完整 macOS 桌面版](https://kajo.leonlink.top/)的实测表现，包含悬停阅读。公开版不含专有动效实现。

## 桌面版能力实测

**2026 年 12 月 31 日 · macOS**　Codex、WorkBuddy 和 **Kimi Code** 已验证可跳回指定会话。原端查看后自动清蓝有四端通过。Kimi Code 取代原 Kimi 客户端，支持桌面端和 CLI。

① 官方 Hook 或插件事件　② 官方公开只读接口　③ 经结构校验的本机数据库、索引或日志。组合表示多层补齐，① 存档表示 Kajo 保存并回读的官方事件。

本轮用 Computer Use 操作 Kimi Code 1.9.0。账号套餐限制了线上模型，改用本机隔离的测试模型驱动官方客户端。两条桌面会话共 11 轮，正常结束 9 轮、失败 1 轮、主动中断 1 轮。另测 CLI 2.12.0 一轮。其他客户端沿用 12 月 30 日的日常验收和 31 日的介入复测。

各 Agent 独立刷新。同一字段优先使用官方事件，再由只读接口和本机记录补缺。若同轮新证据确认仍待审批，列表可显示更准确的状态。补充查询失败时，保留已确认的结果和未读，下一次正常再查。

### 从发出提问到展开回复

| 客户端 | 收到提问 | 运行变绿 | 完成变蓝 | 蓝卡正文 | 悬停读到末尾 |
| --- | --- | --- | --- | --- | --- |
| Codex | ① | ① | ①＋② | 203 字 ① | 通过 ①＋② |
| Antigravity | ① | ① | ①＋③ | 422 字 ①＋③ | 通过 ①＋③ |
| Grok Build | ① | ① | ① | 450 字 ① | 通过 ①＋③ |
| MiniMax Code | ① | ① | ① | 441 字 ① | 通过 ①＋③ |
| TRAE CN | ① 存档 | ① 存档 | ① 存档 | 398 字 ① 存档 | 通过 ① 存档 |
| WorkBuddy | ① | ① | ①＋③ | 423 字 ① | 通过 ①＋③ |
| ZCode | ① | ① | ①＋③ | 348 字 ①＋③ | 通过 ①＋③ |
| Kimi Code | ①＋③ | ①＋③ | ①＋③ | 4,000 字 ①＋③ | 6,684 字 ①＋③ |

Kimi Code 的完成卡保留末尾 4,000 字，展开时按同一轮次从历史补齐 6,684 字，已核对结束标记。两次长文测试中，客户端都在结束前约 1 毫秒才写入正文。运行状态可见，逐字输出未获验证。

### 跳转与已读同步

| 客户端 | 点击卡片的落点 | 点击后消蓝 | 原 App 查看后自动消蓝 |
| --- | --- | --- | --- |
| Codex | **目标会话**，链接＋② 核对 | 是 | 是 ② |
| Antigravity | 仅激活应用 | 否 | 是 ①＋③，完成时间与查看时间相符 |
| Grok Build | 仅激活应用，未验证本地会话链接 | 否 | 否，当前格式缺逐轮回执 |
| MiniMax Code | 仅激活应用 | 否 | 否，读取状态未知 |
| TRAE CN | 仅激活应用 | 否 | 否，事件未报告查看动作 |
| WorkBuddy | **目标会话**，③ 核验任务链接 | 是 | 是 ③ |
| ZCode | ③ 工作区打开确认，未批准 | 否 | 是 ③ |
| Kimi Code | **目标会话**，③ 校验并打开官方会话链接 | 是 | 未证实，原端缺少可核对的逐轮回执 |

“点击后消蓝”只统计返回指定会话后在 Kajo 确认本轮回复。公开核心版可手动标为已读，打开应用或工作区不会生成精确跳转回执。新回复可再次提醒。Kajo 不向原客户端写回已读。

### 审批、提问与恢复

| 客户端 | 命令审批 | 文件审批 | 阻塞提问 | 异步提问 | 处理后恢复 | 拒绝后更新 |
|---|---|---|---|---|---|---|
| Codex | 未触发 | 未触发 | 未独立触发 | 通过②或③ | 仅确认完成 | 未触发 |
| Antigravity | 通过③ | 通过③ | 通过③ | 未证实 | 回绿并完成③ | 通过③ |
| Grok Build | 未触发 | 未触发 | ③未检出 | 未证实 | 状态未知 | 未触发 |
| MiniMax Code | 未触发 | **漏报③** | 通过③ | 只识别待答 | 通过③ | 后续未检出 |
| TRAE CN | 未触发 | 未触发 | 通过① 存档 | 未证实 | 通过① 存档 | 未触发 |
| TRAE 国际版 | 未实测 | 未实测 | 未实测 | 未实测 | 未实测 | 未实测 |
| WorkBuddy | 未触发 | 未触发 | 通过③ | 未证实 | 通过③ | 未触发 |
| ZCode | **漏报③** | **漏报③** | 通过③ | 未证实 | 后续审批漏报 | 通过③ |
| **Kimi Code** | **通过①＋③** | **通过①＋③** | **通过③** | **未证实** | **回绿并完成①＋③** | **通过①＋③** |

“未触发”表示原端没有出现对应交互，“未证实”表示证据不足，“漏报”表示原端等待时被测路径未正确提醒。审批仍在原客户端处理。

<details>
<summary><strong>Kimi Code · 各场景的数据来源</strong></summary>

| 场景 | 接入层 | 验收与边界 |
|---|---|---|
| 发现与冷启动 | ③ | 仅扫描 `~/.kimi-code/sessions` 或绝对路径 `KIMI_CODE_HOME` 下的 sessions。按会话 ID 去重，读取主代理，区分桌面与 CLI。冷启动不把历史完成批量染蓝 |
| 标题、项目、归档 | ③ | `state.json` 的会话身份与桌面可见性、`projects.json` 的已命名 managed 项目。实测改名覆盖旧 Stop 标题，归档后列表无卡、历史无结果、旧链接校验失败 |
| 提交与绿色运行 | ①＋③ | 11 次 UserPromptSubmit 和 11 次 TurnStarted。提交内容可为数组，开轮以 turn_id 绑定。排队不会提前开轮，追加输入依赖本轮日志 |
| 生成中正文 | ③ | 支持公开 content.part 和步骤分段。两次 6,684 字回复分别生成 16.42 和 16.38 秒，各仅有一条正文事件，均早于结束 1 毫秒。未观察到逐字同步 |
| 工具与审批 | ①＋③ | PermissionRequest / PermissionResult 按审批 id 配对。③ interaction.request / resolved 核对请求。命令和文件均观察到绿→黄→绿→蓝。工作区内新建文件有直接写入的样本 |
| 拒绝与恢复 | ①＋③ | 第 2 次命令审批点拒绝，结果 rejected，文件未生成。工具失败后继续输出并完成，未误报整轮失败 |
| 阻塞提问 | ③，恢复有① | 2 次 AskUserQuestion。请求与响应靠 interaction 记录配对，未收到对应的 PermissionRequest。一次作答，一次放弃，均回绿并完成 |
| 异步提问 | 未证实 | 最小化问题并切换会话，约 120 秒后仍待回答。没有看到未答时同轮继续推进。卡片内答题和审批未接入 |
| 完成与未读 | ①＋③＋Kajo | 9 次正常 Stop。前一轮本地确认后，同一会话新一轮完成重新变蓝。悬停和滚动不消蓝。原端查看无经过验证的逐轮回执 |
| 失败与中断 | ①＋③ | HTTP 400 触发 StopFailure 和 failed。无 turn_id 的失败 Hook 只唤醒，③确认失败。手动中断触发 Interrupt 和 cancelled，进入最近，保留已输出部分 |
| 阅读器与搜索 | ①＋③ | ①与③统一保留尾部。长文复测从 4,000 字卡片补齐 6,684 字，AppKit 阅读器滚到底，命中结束标记。另查到同会话早期和末轮回复 |
| 精确跳转 | ③ 校验＋官方会话链接 | `kimi-code://sessions/<id>` 指定 Kimi Code 处理。不同会话间及新建页返回均核对到完整目标 ID。等待中不生成已读回执，完成卡跳转成功产生本地回执。CLI 和只有 Hook 的卡片没有此入口 |
| ACP 与 KAP | ② 有限制 | ACP 握手成功，Kajo 的只读沙箱中 session/list 返回错误；独立测试环境返回 0 条。KAP 本机服务需要令牌，未接入。在隔离环境调用 `kimi session list --all --json` 能列摘要，不作为生产轮询路径 |

[官方 Hooks](https://www.kimi.com/code/docs/en/kimi-code-cli/customization/hooks.html) · [ACP 列表范围](https://moonshotai.github.io/kimi-code/en/reference/kimi-acp.html) · [KAP 接口](https://github.com/MoonshotAI/kimi-code/blob/main/packages/kap-server/docs/kap.md) · [官方会话链接](https://github.com/MoonshotAI/kimi-code/blob/main/apps/desktop/src/main/app/deep-link.ts)

</details>

<details>
<summary><strong>全部 Agent · 桌面端、CLI 与三级接入</strong></summary>

| 客户端 | ① 官方事件 | ② 官方只读接口 | ③ 本机补充与搜索 | 原生命名项目 |
|---|---|---|---|---|
| Codex 桌面 / CLI | 提交、审批、工具、停止 | App Server 列表、轮次、请求、正文、已读、项目 | 状态库、历史库、输入队列、逐轮日志 | 有 |
| Antigravity 桌面 / IDE / CLI | 输入、调用、工具、停止原因 | ACP 限 CLI 列表 | SQLite 步骤与工具日志、历史、已读 | 无可靠映射 |
| Grok Build 桌面 | 提交、答复、停止 | 未接入 | 会话索引、主对话日志、迁移记录 | 未核实 |
| Grok Build CLI | 提交、通知、工具、停止、失败 | ACP 列表，历史验收仅回放 | session/update、历史日志 | 未核实 |
| MiniMax Code 桌面 | 扩展通知、提问、工具、完成 | 未接入 | 任务库、问卷、主会话正文、可用已读字段 | 有 |
| MiniMax CLI | 命令 Hook | ACP，既有查询未通过 | 日志、正文和失败信息 | 未单独核实 |
| TRAE CN / 国际版 | 提交、通知、工具、停止 | 未接入 | 只搜已保存的事件片段①存，不直读 IDE 库 | 无可靠映射 |
| WorkBuddy | 提交、工具、停止、失败 | 未接入 | 任务库、会话日志、已读与会话链接 | 无可靠映射 |
| ZCode | 提交、权限、工具、停止 | 未接入 | 任务索引、会话库、未读、历史 | 有 |
| **Kimi Code 桌面** | **命令 Hook，实收 11 种事件** | **KAP 未接入** | **主会话 Wire、状态与项目 JSON** | **有** |
| Kimi Code CLI | 命令 Hook，已跑通提交到完成 | ACP 只读查询未通过 | 同一 Code 根下的 CLI 主会话 | 须有明确项目绑定 |

项目归属只采用明确绑定。KETTU 与 Orca 也能提供项目关联。普通目录不会自动归为项目。表中注明受限或未核实的接口不计作已通过。

</details>

### 等待与失败提醒

| 客户端 | 绿 → 黄 | 绿 → 红 | 同轮蓝 → 黄 | 同轮蓝 → 红 |
| --- | --- | --- | --- | --- |
| Codex | 通过 ① | 通过 ①＋② | 通过 ① | 通过 ①＋② |
| Antigravity | 通过 ①＋③ | 通过 ① | 通过 ①＋③ | 保蓝 ①，未确认同一轮次 |
| Grok Build | 无输入 | 通过 ① | 无输入 | 通过 ① |
| MiniMax Code | 通过 ①＋③ | 通过 ① | 通过 ①＋③ | 通过 ① |
| TRAE CN | 通过 ① | 通过 ① 存档 | 保蓝 ① | 通过 ① 存档 |
| WorkBuddy | 通过 ① | 通过 ① | 通过 ① | 通过 ① |
| ZCode | 通过 ① | 通过 ①＋③ | 保蓝 ① | 通过 ①＋③ |
| Kimi Code | 通过 ①＋③ | 失败终态 ③ | 通过 ① | 通过 ① |

同轮更正要求能够确认轮次。保蓝表示证据不足，无输入表示没有可验证的事件。该表为隔离回放，Kimi Code 的运行转黄和失败终态另有本轮客户端验证。失败请求仅持续 38 毫秒，未捕获单独的绿色帧。

<details>
<summary>更多样本 · 展开正文长度和另外 4 种客户端回放</summary>

| 客户端 | 卡片快照 → 展开正文（字） |
| --- | --- |
| Codex | 4,000 → 8,322 |
| Antigravity | 2,000 → 2,141 |
| Grok Build | 462 → 462 |
| MiniMax Code | 4,000 → 13,433 |
| TRAE CN | 398 → 398 |
| WorkBuddy | 1,715 → 1,982 |
| ZCode | 1,835 → 1,835 |
| Kimi Code | 4,000 → 6,684 |

以上字数含换行。TRAE CN 依赖已保存的事件，新事件最多保留 32,768 字，旧片段没有独立全文接口可补取。

| 仅回放 | 绿 → 蓝 | 绿 → 黄 | 绿 → 红 | 同轮蓝 → 黄 | 同轮蓝 → 红 |
| --- | --- | --- | --- | --- | --- |
| Kimi Code CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| Grok CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| MiniMax CLI | ✓ | ✓ | 无输入 | 保蓝 | 无输入 |
| TRAE 国际版 | ✓ | ✓ | 无输入 | 保蓝 | 无输入 |

这 4 行是颜色转换回放。Kimi Code CLI 另有一轮独立的本地测试模型收发验证。

</details>

---

在 Apple Silicon Mac 上使用 macOS 14 或更高版本及 Xcode 命令行工具。在仓库根目录用 zsh 编译核心版。

```zsh
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -whole-module-optimization src/**/*.swift -o KajoCore
```

运行 [`./scripts/check-priority.sh`](scripts/check-priority.sh) 可复测查询隔离、自动重试、同轮增强和并行刷新。脚本使用合成数据和临时 SQLite，不读取真实会话。

[MIT + NO CLAUDE 1.0](LICENSE) · [Agent Visor](Agent-Visor-LICENSE.txt)
