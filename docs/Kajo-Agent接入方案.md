# Kajo 的 8 个 Agent 接入方案

当前实现见[能力总表](Kajo-Agent能力总表.md)和[三级接入故障隔离验收](Kajo-三级接入故障隔离验收.md)。[逐项验收](Kajo-三级接入逐项验收.md)和[八来源接入验收](Kajo-八来源接入验收.md)保留当时的实测数据。下表是迁移时的候选清单，共用规则已更新。

核查日期为 2026 年 12 月 30 日。适用于同一台 Mac 上用户已经打开的会话。桌面端和 CLI 分开判定。KETTU、Orca 继续提供项目和协作关系，不计作新的 Agent。

**按字段优先采用 ① 官方 Hook 或插件，缺项再查 ② 官方只读接口，仍缺项再用 ③ 经校验的本地库或日志。** 有效的同轮新证据可以细化状态。例如 Hook 只报告完成，后续确认了待审批，就显示待审批。查不到该补充时，保留 Hook 确认的完成和未读，不把查询失败渲染成任务失败。

## 迁移时的状态与决定

“已接入”指当时 Kajo 源码已使用。“候选”指有厂商依据，尚未完成同一会话的端到端验证。“未确认”仅表示本次没有找到符合要求的公开入口。下表样本来自移除旧适配器后的一次本机检查，用于安排验证顺序，不是市场占有率。

| 来源及样本 | 第一层 · 官方 Hook | 第二层 · 公开接口 | 第三层 · 仍需保留 | 建议 |
|---|---|---|---|---|
| Codex · 266 | 已接入 6 个事件 | 已接入 App Server | 少量旧会话、未覆盖的项目映射、轮次和回执缺口、超出读取预算的历史 | 保持，作为对照 |
| TRAE / TRAE CN · 2 | 已接入 4 组桌面事件，需校准通知语义 | 桌面全量只读接口未确认 | 已采集的事件片段 | 先修正误报并补测两个发行版 |
| Antigravity · 40 | App、IDE、CLI 有官方方案，尚未接入 | ACP 仅覆盖 CLI 可见列表 | 桌面列表、正文、已读与部分会话元数据 | 第一批新增，受益样本最多 |
| MiniMax Code · 14 | 桌面扩展事件和 CLI 命令 Hook 分开接 | ACP 可列会话，SSH app-server 需要独立验证 | 桌面原生已读、项目、主会话正文、CLI 历史 | 第一批新增，先验桌面 |
| Kimi Code | 桌面和 CLI 命令 Hook 已验证 | ACP 受限查询未通过，KAP 需令牌 | Wire、会话状态、项目记录 | [12 月 31 日验收](Kajo-Agent能力总表.md) |
| ZCode · 2 | 官方用户级 Hook 可用，尚未接入 | 本机已有任务只读接口未确认 | 会话、历史、未读、命名项目 | 验证事件与任务 ID 的绑定 |
| Grok Build · 桌面 2、CLI 0 | 两套独立 Hook 配置 | ACP 只用于 CLI | 桌面索引、主对话日志和 CLI 更新日志 | 桌面与 CLI 分项验证 |
| WorkBuddy · 5 | 官方支持 Hook 插件，事件细节待核实 | 开放平台有本地助理消息查询，范围和认证不合适 | 本地任务、未读、历史正文 | 先验证桌面插件，暂保留原读取 |

## 共用规则

### 按功能选择来源

| 功能 | 优先证据 | 缺失时的处理 |
|---|---|---|
| 会话发现、归档、账号 | Hook 提醒刷新，公开列表分页核对身份和可见性 | 只查有明确缺口的旧记录。已有接口明确排除的其他账号、已删除、已归档记录不可从缓存补回 |
| 运行、完成、错误、中断 | 直接使用有会话和轮次身份的正式状态事件。只有提示的事件触发即时查询 | 允许一秒校准。状态缺证据时显示未知，禁止以进程存活或文件更新时间推断完成 |
| 等审批、等回答 | 请求事件和解除事件按请求 ID 配对，同轮多个问题逐题核销 | 无解除事件时查询当前等待状态。审批优先。30 分钟后停止强提醒，不替用户批准 |
| 最新正文、展开阅读和历史 | 只取公开用户消息、助手正文和可见进度，优先已授权的只读事件或分页读 | 只读本轮匹配日志。只展示已经核实的片段，缺失部分静默略过。禁止拼接相邻轮次或把工具结果当正文 |
| 原生已读 | 同一会话的回复位置与版本 | 缺失时保留未知和已有本地回执规则。悬停与翻看历史不写回，不能把 Stop 当已读 |
| 项目与多端合并 | 正式项目 ID 加有效登记，或 KETTU / Orca 的显式绑定 | 普通目录不能建立项目。来源冲突时隐藏项目入口。按提供方、端、账号范围和原生 ID 核对，不能只按标题合并 |
| 跳转与操作 | 可验证的会话链接、目标进程及窗口证据 | 只有应用或工作区入口时说明能力边界。监控不发消息、不改审批、不替用户恢复会话 |

对推送、查询和日志统一做时间与身份检查。乱序或重复事件只能更新相应轮次。新轮已经开始时，旧 Stop、旧回执、旧审批都不得改变新轮状态。Hook 可能丢失、迟到或因其他 Hook 续跑。启动时先读取已有会话，断线恢复后重建快照，旧结果不重放完成提醒。

### 接入、权限和数据格式

1. **配置**。默认不改任何外部配置。在 Kajo「外部配置改动」内单独预览、启用、更新、回退。每个产品按自己的配置格式实现合并，保存原始备份和前后摘要。已有手动编辑时仅移除 Kajo 管理的条目。需用户审核的由原客户端完成。配置已写入、客户端已加载、收到真实事件应分别显示。
2. **Hook**。新接入默认只唤醒相应来源。若官方事件是唯一状态证据，只保留最小必要字段，限定来源、事件名、会话、轮次、请求、时间与状态。禁止存储整个 stdin、工具参数、环境、推理或凭据。按厂商要求静默退出或返回空对象，不输出任何注入、拦截、批准或续跑指令。TRAE 已有的有限正文记录单独处理。
3. **公开接口**。只使用厂商明确支持、能安全查询已有会话的能力。优先连接持有该会话的实例，核对进程归属、账号范围、协议版本、字段、分页与超时。不得读取登录凭据、自动启动有副作用的服务、调用新建/恢复/接管或把记录发往云端。ACP 是客户端与 Agent 的交互协议，必须先确认当前实例声明了列表能力。列出会话不自动授予订阅权限。[ACP 列表协议](https://agentclientprotocol.com/protocol/session-list)
4. **SQLite** 依照 [SQLitePolicy.swift](../src/GlowRailLab/src/Storage/SQLitePolicy.swift)，在同一只读事务里核验表、必需列和已知别名。可选表不兼容只跳过相应查询。必需身份或可见性字段不足时放弃依赖它的结果。查询超时、结构错误和语句中断不影响其他独立查询、连接或 Agent，下次读取自动再试。
5. **日志与导出文件** 按来源检查身份、字段、版本和顺序，跳过无效记录或依赖不可信的会话。末尾半行等下次写完再读。损坏、轮转、暂时空文件与明确归档分开处理。禁止跨轮拼接和用旧快照恢复已失效的等待。
6. **后台采集与界面** 各 Agent 独立刷新，同一来源合并重复触发。Hook 或列表先到先显示。失败仅使相应补充缺失，不显示数据库警告，不要求手动解锁。明确的任务失败、用户主动操作的真实结果与采集失败分开处理。

### 第三层格式检查清单

下表是每种读取路径的最低验收要求，按事件类型分别判断。正式 SQL 列清单以 `SQLiteLayout` 为准。替代字段只接受显式列出的等价项，不能看到一个同名键就默认整条记录可信。

| 来源 | 数据库检查 | 日志、导出文件或内嵌 JSON 的关键约束 |
|---|---|---|
| Codex | 会话、历史、输入队列、全局项目设置 4 份 | `session_meta` 身份与目录中的会话匹配。生命周期记录须区分外层类型与 `payload.type`。按 `turn_id` 隔离，作答同时匹配消息与题号。旧版压缩日志只在明确允许的目录内有界补读 |
| TRAE | 会话来自事件，额度另查本机表 1 份 | 国内版和国际版独立。会话 ID 是非空字符串，通知必须有已知子类型。请求关闭必须能指向原请求。无时间记录只能补标签，不能激活提醒 |
| Antigravity | 步骤、父子关系、元数据共 1 份 | `type` 是字符串，`created_at` 或 `timestamp` 可解析。检查隐藏、归档、父子标志，再按步骤区分用户输入和助手输出。审批需要明确请求证据 |
| MiniMax | 本地运行库 1 份 | 消息对象必须有合法的 `role` 与 `timestamp`。同会话按 `turn_id` 分组。工具结果不得显示为回答。项目、待答题等可选表存在时也必须验列 |
| Kimi Code | 当前走文件 | 仅处理主会话。嵌套事件和消息体的轮次编号必须一致。仅显示助手文本。项目索引现支持 `schema_version=2`，需识别删除列表和 `managed` 类型 |
| ZCode | 会话库、任务索引 2 份 | 消息必须能按会话 ID 关联，片段必须绑定消息 ID。对消息及片段两层校验 JSON、角色、公开性与合成标志。多条主根、远端或已删除项目不绑定 |
| Grok | 桌面旧索引 1 份，宿主记录和 CLI 走文件 | CLI 仅解析支持的 `session/update` 与 `_x.ai/session/update`，核对 `params.sessionId`、`update.sessionUpdate` 和毫秒时间。 |
| WorkBuddy | 本地任务和空间 1 份 | `sessionId` 对应已放行的索引 ID。仅 `message` 的用户或助手角色参与正文。助手只取 `output_text`，过滤内部摘要，未核实的请求不能拼接 |
| KETTU / Orca | 工作流、项目、会话和协作共 4 份 | 只提供绑定。按管理器、原生 ID 和项目根核对。与原生项目冲突时不覆盖。保留仅索引标记，不生成运行、审批或未读 |

**实现顺序**。先把日志预检和故障回放补齐，再逐个引入新 Hook。复用 [HistoryLines](../src/GlowRailLab/src/Search/HistoryLines.swift) 的有界读取、[配置中心](../src/GlowRailLab/src/Settings/ConfigPatchManager.swift) 的备份回退和 [LiveMonitor](../src/GlowRailLab/src/Sessions/LiveMonitor.swift) 的刷新合并。每家保留独立字段解析。新增接入只唤醒对应适配器，避免一个来源的高频工具调用让其他七家反复扫描。

## 分来源实施方案

### 1. Codex

- **已接入**。六个异步事件为 `SessionStart`、`UserPromptSubmit`、`PermissionRequest`、`PostToolUse`、`Stop`、`Interrupt`。事件唤醒刷新，保持独立一秒校准。使用当前账号的 `thread/list`、`thread/read`、`thread/turns/list`、`thread/items/list`。排队回答、项目和部分附属会话能力涉及实验字段，读取失败不能清除未读。[官方 Hooks](https://learn.chatgpt.com/docs/hooks) [App Server](https://learn.chatgpt.com/docs/app-server)
- **保留**。默认服务与桌面服务可能返回不同状态。保留现有服务识别、旧导入记录、旧项目分配、历史和队列读取。保留主动回答的会话、轮次、题目和队列校验，结果不确定不重试。
- **验收**。继续跑 `--check-codex-sources`，比较同轮可见正文、状态、未读、项目、附属会话和独立的纯 API 读取器。不同轮次核对开始时间。见[上一轮迁移验收](Codex-Hooks与App-Server迁移验收.md)。

### 2. TRAE 与 TRAE CN

- **已接入**。[配置中心](../src/GlowRailLab/src/Settings/ConfigPatchManager.swift) 分别管理 `~/.trae/hooks.json` 和 `~/.trae-cn/hooks.json`。当前包含提交、工具完成、停止和通知。优先在国内版补测 `SessionStart` 与 `document_review`、`browser_interaction`，保留 `permission_prompt` 和 `ask_user_question`。国际版按其本机版本另验，不能直接复制国内版结论。[国内版官方字段](https://docs.trae.cn/ide_hook-configuration-reference?lang=zh)
- **发现的差异**。官方国内版把 `idle_prompt` 定义为任务完成。[现有解析器](../src/GlowRailLab/src/Providers/Trae/TraeAdapter.swift) 却将它归入待回答。现有 Kajo 通知规则没有主动订阅这一项，但导入事件仍可能命中。应先区分事件来源，使用同轮终态交叉确认，避免重复完成或清除更新的审批。该项列入改造清单。
- **后备及验收**。未确认桌面历史只读 API。国内版、国际版按独立命名空间校验 `session_id` 和 `hook_event_name`。无明确轮次时按片段检索。核对重复 Stop、通知乱序、无时间戳和两个版本同 ID。TRAE CLI 有独立的 [Hook 配置](https://docs.trae.cn/cli_hooks) 和 [daemon 管理命令](https://docs.trae.cn/cli_command-line-parameters)，不把它们算作桌面端覆盖。

### 3. Antigravity

- **第一层**。App、IDE 与 CLI 可共用 `~/.gemini/config/hooks.json` 的独立命名配置。接入 `SessionStart`、`PreInvocation`、`PostInvocation`、`PostToolUse`、`Stop`。模型请求结束只能表示进度。校验 `conversationId`、`rootConversationId`、`hookEventName`，结合 `terminationReason`、`fullyIdle`、`continuationActive` 区分后台仍在运行、续跑、取消和错误。[Google Hooks](https://antigravity.google/docs/hooks/)
- **第二层**。本机 `agy 1.6.4` 隔离握手声明 ACP 列表能力，未登录调用得到认证要求。Google 明确说明该列表不覆盖 App 和 IDE 的会话。不得为读取而触发旧会话导入、恢复或分叉。[Google ACP 范围](https://antigravity.google/docs/ide/extensions/acp/)
- **第三层**。保留 [会话索引与批注](../src/GlowRailLab/src/Providers/Antigravity/AntigravityAdapter.swift)、[步骤日志](../src/GlowRailLab/src/Providers/Antigravity/AntigravityTurn.swift) 和经预检的元数据表。步骤必须有类型、时间与当前会话边界，用户输入和公开回复分开。内部二进制元数据只解析已知编号及预期类型。缺少判断父子关系的证据时不创建独立子卡。分别验证 App、IDE、CLI，同一事件不得重复登记。

### 4. MiniMax Code

- **桌面端**。先试官方扩展 `turn.start`、`turn.complete`、`tool.call` 和 `tool.result`。用 `sessionId + turnId` 关联，排除带子代理 `agentId` 的任务，按 `completed / aborted / error` 判定结果。扩展仅在本地会话主窗口运行，完成事件的 `answer` 限于插件启动的子代理。需要验证切换会话、窗口收起和后台任务时的事件覆盖，以及是否存在不外传的本机通知方式。[扩展运行范围](https://code.minimax.io/docs/extension/overview) [官方事件](https://code.minimax.io/docs/extension/events)
- **CLI 与第二层**。命令 Hook 独立验证 `UserPromptSubmit`、`PermissionRequest`、`PostToolUse`、`Stop`。失败和取消可能没有正常 Stop。本机 `mcode 0.9.2` 提供 ACP 与 SSH app-server。隔离 ACP 声明可列会话，实际列表要求登录。SSH 服务没有证明可以只读列出现有桌面任务。[命令 Hook](https://github.com/MiniMax-AI/minimax-code/blob/main/docs/hooks.md) [ACP](https://code.minimax.io/docs/cli/integrations)
- **第三层**。保留 [runtime-state.sqlite](../src/GlowRailLab/src/Providers/MiniMax/MiniMaxCatalog.swift) 与 [manifest.json、messages.jsonl](../src/GlowRailLab/src/Providers/MiniMax/MiniMaxFiles.swift)。按 profile、session、turn、role 和时间核对。归档、隐藏、父子关系优先。索引不可用时不得从旧日志恢复已隐藏会话。核对主会话正文、排队提问、真实已读与命名项目。

### 5. Kimi Code

- **第一层**。CLI 可用插件或用户级 `~/.kimi-code/config.toml` 的 `[[hooks]]`。关注 `UserPromptQueued`、`TurnStarted`、`PermissionRequest`、`PermissionResult`、`Stop`、`StopFailure`、`Interrupt`。只处理主代理。排队不等于已开始，心跳不等于生成中。优先选不会重写用户 TOML 的方式。[官方事件](https://www.kimi.com/code/docs/en/kimi-code-cli/customization/hooks.html)
- **桌面和接口**。先验证官方桌面插件的 `session.onEvent` 能否后台监听已打开的指定会话，只采集公开 `message.delta`，不采集思考事件。KAP 具备会话和工作区只读查询，但需要 Bearer 令牌。项目禁止读取凭据，目前不得接入该认证路径。CLI 的 ACP 可列磁盘会话，不能据此认定可以旁听正在生成的文本。[上游插件测试](https://github.com/MoonshotAI/kimi-code/blob/896503ce6dd3422c8b5d812b4b9db6f74f54e46f/apps/desktop/tests/renderer/client/uiPluginWorkspaceSessionEvents.test.ts#L289) [KAP 协议](https://github.com/MoonshotAI/kimi-code/blob/main/packages/kap-server/docs/kap.md) [Kimi ACP](https://www.kimi.com/code/docs/en/kimi-code-cli/reference/kimi-acp)
- **第三层**。保留 [桌面和 CLI 索引](../src/GlowRailLab/src/Providers/Kimi/KimiAdapter.swift) 和 [Wire 解析](../src/GlowRailLab/src/Providers/Kimi/KimiWire.swift)。同一主会话只选一个日志，区分新旧事件版本，按 session、main、turn、step 和分片 ID 去重。只接受可验证的 managed 项目。验收中途订阅、分片重复、审批在原客户端解除以及用户中断。

### 6. ZCode

- **第一层**。用户级入口为 `~/.zcode/cli/config.json`。核实 `SessionStart`、`UserPromptSubmit`、`PermissionRequest`、`PostToolUse`、`PostToolUseFailure`、`Stop`。配置通常需要新会话或用户主动重载。Hook 的 `transcript_path` 是临时文件，不能作为历史索引。工具失败与整轮失败分开处理。[ZCode Hooks](https://zcode.z.ai/en/docs/hooks)
- **第二、三层**。尚未确认公开的、覆盖已运行桌面会话的只读 API。保留 [CLI 会话库与桌面任务索引](../src/GlowRailLab/src/Providers/ZCode/ZCodeAdapter.swift)。分别校验 session、message、part 与任务表。只接收有明确显示权限的消息片段。项目通过桌面任务和唯一主根关联，不使用 CLI 仓库路径代替。
- **验收**。分别验证桌面任务和 CLI 的 ID 对应关系、已读、审批拒绝后继续、Stop 续跑、归档及 WAL 切换。工作区跳转与会话定位分开计数。

### 7. Grok Build 桌面端和 CLI

- [桌面端官方 Hooks](https://docs.grok.com/build/agents-window/hooks) 使用 `~/.cursor/hooks.json` 的版本 1 格式，监听提交、回复和停止。仅用会话与轮次摘要匹配，未确认身份的事件不创建卡片。没有验证到能读取已有桌面会话的公开 App Server 接口。
- Grok Build 3.36.19 在本机新增 `~/.grok/agent-host-daemon/`。读取 `sessions/<UUID>/meta.json` 版本 1，核对主会话 ID、来源、时间和归档标记。正文仅来自 `projects/*/agent-transcripts/<UUID>/<UUID>.jsonl`。迁移记录可以引用旧版主对话日志，按 ID 去重。新记录并不总有 `turn_ended`，只把匹配的官方停止事件或显式终态作为完成证据。第一次发现的静态问答不会补发蓝色提醒。
- [桌面端读取器](../src/GlowRailLab/src/Providers/Grok/GrokWindow.swift) 只选择本机 Grok Build 对应的会话元数据。查询前校验 `cursorDiskKV` 的 `key`、`value` 字段，按版本 18 和 UUID 校验主会话。只读取同名主对话 JSONL 的可见提问和回答，跳过工具、推理和子任务。旧索引缺列或文件缺失时仍处理宿主的明确归档和健康记录。损坏的日志只隔离依赖该日志的会话。

- **CLI**。优先在 `~/.grok/hooks/` 使用 Kajo 独立文件。关注 `SessionStart`、`UserPromptSubmit`、`Notification`、`Stop`、`StopFailure`、`StopCancelled`。仅明确的 `permission_prompt` 触发审批。双命名字段按官方规则归一，冲突即拒绝。取消、拒绝和限额停止不能一律算成功或人工中断。[Hook 格式](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-pager/docs/custom-hooks.md) [事件语义](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-pager/docs/user-guide/10-hooks.md)
- **公开入口**。CLI 的 `grok sessions list` 按工作目录列举。ACP 的装载及事件流不证明可以旁听已有任务。暂不使用会混入远端结果的搜索。CLI 兜底按 [updates.jsonl](../src/GlowRailLab/src/Providers/Grok/GrokCLI.swift) 的会话 ID、请求 ID、事件类型、时间与去重键重组，推理日志只作为活动线索。[官方会话说明](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-pager/docs/user-guide/17-sessions.md)

### 8. WorkBuddy

- **第一层**。官方列出 Hook 插件类型。先在指定测试任务验证插件可用事件、任务 ID、批准与撤回、前后台覆盖、停用和卸载。CodeBuddy CLI 的事件清单只提供候选，不承诺 WorkBuddy 桌面端逐项支持。[WorkBuddy 插件](https://www.workbuddy.cn/docs/workbuddy/Plugins) [CodeBuddy CLI 事件](https://www.workbuddy.cn/docs/cli/hooks)
- **第二层**。官方本地助理历史支持分页与增量，但通过带授权的开放平台访问，云端任务列表和 ACP 通道另有范围。当前不读取令牌、不发送消息、不把接口当作本机所有任务的列表。[开放平台](https://open.workbuddy.cn/docs/openapi)
- **第三层**。继续使用 [workbuddy.db](../src/GlowRailLab/src/Providers/WorkBuddy/WorkBuddyAdapter.swift) 的 sessions、spaces 和[各任务 JSONL](../src/GlowRailLab/src/Providers/WorkBuddy/WorkBuddyTranscript.swift)。核对账号、可见性、归档、空间、sessionId、conversationRequestId、角色与输出块。拒绝元数据和内部任务。用生成中的真实长答区分上游何时写入、Kajo 何时读到与动画何时显示。

## 迁移验收与退出条件

1. 每个客户端单独记录版本、能否发出六类事件、是否能读取过去会话、项目、真实回执和生成中文本。CLI 与桌面不可互相替代。本次对 `agy`、`mcode` 只在临时目录做 ACP 初始化和列表查询，没有读取真实凭据或开启新接入。
2. 新旧读取路径只读并行，对齐同一账号与会话，比较会话集合、来源、标题、项目、最新轮次、公开正文、状态、回执、实际跳转目的地。将新增轮次、明确冲突、缺证据和无样本分别列出。只汇总数量。
3. 注入断流、丢事件、重复、乱序、半行、跨账号、缺字段、加字段、错误类型和版本变化。验证不误亮审批、不误清未读、不复活归档、不跨轮拼接、不继续执行被拦截的 SQL。恢复后不重复提醒。
4. 验证关掉 Hook、无 API、停用 SQL、服务恢复与冷启动。每一项分别检查静态预览、展开、历史搜索、双屏、项目筛选、书签和已读。用同一批会话比较刷新和搜索时延，任何明确回退都要记录并处理。
5. 只有覆盖对应版本和真实会话且验证通过，才停用该字段原有的读取路径。没有真实样本时标为未验证。新增外部配置均需验证首次启用、重复启用、保留第三方改动和还原。

本次移除后的离线检查覆盖 8 个来源、13 份 SQL 结构定义和 124 个缺列样本。真实只读聚合连续两轮均为 333 条会话，22 个项目、110 条关联、0 重复 ID。模拟模式覆盖 26 个预设、旧收藏转换和随机分配。隔离构建及打包各通过 27 组自检，含并行界面修改的工作区通过 28 组。已确认旧命令参数被拒绝，应用包不再包含已移除来源的图标和名称。旧有 12 条 zstd 链接警告仍在。上述验收只覆盖本次实现，另六个来源的 Hook 迁移仍为方案。
