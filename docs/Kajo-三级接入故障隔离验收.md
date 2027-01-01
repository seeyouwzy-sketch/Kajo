# Kajo 三级接入与故障隔离验收

2026 年 12 月 31 日，本机工作区。覆盖 [8 个 Agent 的接入路径](Kajo-Agent能力总表.md)。本轮验证 Kajo 在不同输入和故障下的行为，客户端原生功能的实测范围以能力表为准。

## 用户应该看到什么

**每个字段依次采用 ① 官方 Hook 或插件、② 官方只读接口、③ 经验证的本机库或日志。** 当前层已经给出的同一事实优先。其他层可以提供缺少的字段，也可以凭同一轮的新证据细化状态。账号、可见性、会话和轮次始终要能核对。

| 场景 | 应有表现 |
|---|---|
| Hook 已确认完成，未查到审批 | 保持已完成。已有未读继续保留，不重复播放完成提醒 |
| 后续查到同轮新审批，再遇到查询失败 | 有效时显示待审批。补充查不到时回到已确认的完成。若 Hook 自己已确认待审批，则保留该待审批 |
| 同轮两项请求，先后处理 | 按请求身份分别解除。已解除的旧请求不能靠迟到的记录重新出现 |
| 一项功能需要本机补充才能成立 | 本次缺少该项。搜索保留其他匹配，跳转无法复核时不跳转、不清未读 |
| 表缺列、写锁、损坏或语句中断 | 本次查询按没有结果处理。其他独立查询继续。下一次正常再查，无需手动恢复 |
| 真正的任务失败，或明确归档、被隐藏、账号不匹配 | 保留真实任务失败。确证不可见的会话应移除，旧 Hook 或缓存不能把它补回 |
| 一个 Agent 或项目管理器响应很慢 | 其他来源可先更新，独立有效的 Hook 可先显示。同一来源不重叠，忙时合并为一次补扫 |

查询没有结果不等于已证实会话已删除。内部保留这一区别，避免一次读取失败把有效事件撤掉。菜单和历史搜索不显示数据库警告。用户主动提交后若发送结果不确定，仍要告知实际提交状态，防止误以为已送达。

## 复测方法

在 Apple Silicon Mac 上，从仓库根目录运行。

```sh
./scripts/check-offline.sh
./scripts/check-priority.sh
```

[专项脚本](../scripts/check-priority.sh)也接受场景名。例如只验证慢查询、同轮补充、迟到结果和 Codex 复查。

```sh
./scripts/check-priority.sh lock monitor enhancement storm codex-recheck codex-active codex-preview
```

每组使用独立进程和临时数据。运行时禁止联网、读取真实用户目录及向测试区外写入。测试中使用真实 SQLite、合成的 Hook、模拟 App Server 响应和正式的采集、合并、搜索及显示代码。任一场景失败时脚本返回非零。测试入口只在专项编译时启用。

## 逐轮结果

对照以当轮固定样本为准。第一行使用改造前的工作区副本。其后各行是开发和独立复核时陆续添加的用例，修改前列对应各自复现时的版本。不能把这些修改前分数相加当作同一个旧版本的结果。

| 验收范围 | 修复前通过 | 修复后通过 | 关键检查 |
|---|---:|---:|---|
| 首批 30 组 | 90/146 | 146/146 | 跨库、同库、可选字段、请求身份、未读、历史、归档、重试和并行刷新 |
| `codex-items` | 1/6 | 6/6 | 官方轮次有效但消息分页不可用时，保留状态与回执，只补同轮正文 |
| `codex-recheck` | 3/7 | 7/7 | 第一次成功、复查缺页时，不能把残缺结果当成完整缓存。版本不变也重试 |
| `codex-preflight` | 4/7 | 7/7 | 已确认换轮、结束或消息页不完整时，旧表单不能取得作答资格 |
| `codex-active` | 11/20 | 20/20 | 同轮仍运行时，复查缺页不能让首读的提问、正文和消息身份倒退 |
| `codex-preview` | 24/36 | 36/36 | 首问摘要不能覆盖追加指令。保留最新消息时间，接纳新回复，拒绝把旧进度升为最终回复 |
| **现有 35 组** | 各轮对照见上 | **222/222** | 同一套正式脚本 |

### 独立复验

独立验收 Agent 在默认临时目录和项目内临时目录分别运行正式脚本，两次均为 222/222。原先另外编写的 3 组复查反例也在同一版源码上原样重跑，从 6/10、8/10、6/10 分别恢复到 10/10。它们与正式用例有重叠，单独列示。

| 检查 | 同一版源码的结果 |
|---|---|
| 线程检测器 Thread Sanitizer | 35 组、222 条全部通过，未报告数据竞争 |
| 常规离线脚本及关闭签名的 Xcode Debug 构建 | 分别通过 56 组，输出的通过项一致 |
| 原生双屏界面，模拟会话 | 7 组通过，覆盖项目与最近会话搜索、悬停阅读、问答控件、书签和设置 |

构建保留了 12 条本机静态 zstd 库的最低系统版本链接警告。库按 macOS 26 构建，项目目标为 macOS 14，本轮没有在旧系统实测。

### 按功能定位测试

| 代码 | 可传给专项脚本的场景名 |
|---|---|
| [数据库校验与查询](../src/GlowRailLab/src/Storage/SQLitePolicy.swift) | `storage` `recovery` `corrupt` `suspect` `busy` `interrupt` `lock` |
| [来源读取器](../src/GlowRailLab/src/Providers/) | `optional` `workbuddy` `codex` `zcode` `antigravity` `isolate` `official` |
| [等待、完成和未读](../src/GlowRailLab/src/Sessions/HookSessions.swift) | `enhancement` `parallel-waits` `same-type` `supersede` `short-hook` `receipt` |
| [归档、轮换和跳转](../src/GlowRailLab/PriorityChecks/DataChecks.swift) | `local-archive` `local-missing` `wire-conflict` `zero-wire` `zcode-missing` `join` |
| [轮询和发布](../src/GlowRailLab/src/Sessions/LivePolling.swift)及[历史搜索](../src/GlowRailLab/src/Search/HistorySearch.swift) | `monitor` `storm` `managers` `history` |
| [Codex 轮次选择](../src/GlowRailLab/src/Providers/Codex/CodexAdapter.swift)及[作答校验](../src/GlowRailLab/src/Providers/Codex/CodexAnswer.swift) | `codex-items` `codex-recheck` `codex-preflight` `codex-active` `codex-preview` |

## 验收边界

- 常规离线测试覆盖 15 份 SQLite 结构约定和 113 个缺列样本。Grok 的旧索引缺列与文件移走均有单独验证。已明确的宿主归档继续生效。
- 正常监控每秒调度一次，每个 Agent 使用自己的串行队列。各队列可并行，合并在投递队列有序进行，AppKit 在主线程显示。测试让一个来源停在查询中，验证另一个来源连续两次发布，以及 Kimi Code 的开始和完成都先于慢查询返回。
- 已核实的线程和轮次是 Codex 展示的前提。单独收到无法核实的内部 Hook 不建立卡片。当前轮可见时，提问和回复分别补缺。用于展示的正文不授予作答权限。
- 依赖损坏的同一条 SQL、同一份身份信息或整个不可读文件的结果可能一起缺失。独立来源继续工作。历史搜索仍按当前查询分批处理，不占用常规采集队列。
- 本次不访问真实会话，不向客户端提交回答、审批或修改配置。没有换装、发布或验证其他 macOS 版本。客户端本身是否发出全部事件仍以各自的实测记录为准。
