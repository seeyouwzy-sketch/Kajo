# Codex 重构功能审计

2026 年 12 月 29 日，macOS 本机。对照移除旧客户端前的 `469bda5` 和新版 `c10030e`，另列本次恢复结果。旧版路径相对旧提交，新版文件均在 [原生客户端源码](../src/GlowRailLab/src) 下。可用 `git show 469bda5:src/Sessions.swift` 查看旧实现。

## 直接执行

**异步提问已恢复。** 旧版 `Sessions.swift` 中的 `PendingQuestions`、`Chat.applyLiveStatus` 和 `Check.swift` 中的对应测试随 `3901c8c` 一同移除。`7f8bb04` 重新接入时只处理阻塞等待状态，遗漏了仍在运行的会话中可单独回答的问题。

初次修复 `214ea0a` 只恢复了异步提问。下文的差异表保留当时的版本对照，供追溯。

**后续处理**　按确认的范围，恢复第 1 项多账号筛选、第 2 项实时审批和阻塞提问、第 3 项项目冲突保护、第 8 项长标题分支编号。详细标准、独立验收与返工情况见[四项恢复验收](Codex-分项验收.md)。第 4、5 项沿用运行卡片动态正文，第 6 项维持同批提醒只播一次，第 7 项保留现有排序设计。此次未引入原生已读写回。

| 场景 | 恢复后的行为 | 证据 |
| --- | --- | --- |
| Codex 继续执行，同时显示问题 | 识别 `delivery=async` 且有有效 `questions` 的公开助手消息。以未答问题的标题作为卡片正文，保留原始用户提问，进入「需要介入」，不重复计入绿色运行数 | [问题归并](../src/GlowRailLab/src/Providers/Codex/CodexQuestions.swift)、[卡片状态](../src/GlowRailLab/src/Sessions/AgentData.swift) |
| 普通通知、工具回执、后续进度 | 空问题列表和单独的工具名不触发提醒。工具返回 `accepted`、新进展、改标题都不能代替用户作答，也不重置等待时间 | [事件读取](../src/GlowRailLab/src/Providers/Codex/CodexRollout.swift)、[历史读取](../src/GlowRailLab/src/Providers/Codex/CodexHistory.swift) |
| 同批多题、并行提问、跨轮回复 | 按会话、轮次、消息 ID 和题目序号匹配结构化用户回执。优先显示最早的未答题。答完一题只移除该题，同一轮的下一题可以再次提醒 | [提醒](../src/GlowRailLab/src/Sidebar/Rail/Beacon.swift)、[折叠后定位](../src/GlowRailLab/src/Reader/ReadingPosition.swift) |
| 审批、重启、来源不同步 | 阻塞请求优先。当前轮的历史记录与增量日志合并，问题或答案只出现在一边也能匹配。重启后可从历史库恢复超出日志尾部的问题 | [来源合并](../src/GlowRailLab/src/Providers/Codex/CodexAdapter.swift)、[分组](../src/GlowRailLab/src/Sidebar/Interaction/Interaction.swift) |
| 答完、超时、结束 | 答完后恢复运行内容，不重播启动提醒。保留当前 30 分钟紧急提醒窗口，按原始提问时间计算。完成、失败、中断、新轮次均不继承旧问题 | [状态时限](../src/GlowRailLab/src/Sessions/StatusReliability.swift)、[回归样本](../src/GlowRailLab/src/Checks/CodexQuestionChecks.swift) |

### 验收范围

- 用同一组脱敏事件回放三版逻辑。旧版进入待回答，新版首个接入提交和修复前版本均进入运行中。修复后用临时构建只读查询用户指定的真实会话，连续两轮均得到待回答、问题正文非空、所在分组为「需要介入」。未记录会话 ID、标题、提问或回复内容。
- 后续观察到两批共 3 题，一条用户回执同时引用了两批的第 1 题。修复后的卡片继续显示待回答，等待时长与第二批一致。已用合成数据验证剩下的是第二批的第 2 题。此处的待回答依据是未见匹配回执，未读取客户端窗口。
- 对本机近期结构化数据做有限抽样，15 个回复引用均能按问题编号和序号匹配。另有 7 条异步通知的问题数组为空。此处统计只说明样本格式。
- 在仓库根目录运行 `./scripts/check-offline.sh`，9 个来源的离线检查通过。新增测试使用一次性 SQLite 库和 JSONL 文件，覆盖常规回执、空回答回执、部分回答、跨批作答、乱序、错轮、重复信号、日志截断、重启、后台进度、阻塞优先、过期、结束、取消和历史搜索隔离。构建仍有原先的静态 zstd 库最低系统版本警告。
- 没有点击、回答、跳过或批准真实任务。空回答带有效编号时按已处理测试。若客户端在跳过时没有留下可匹配的回执，本地只读数据无法证明已跳过。只有日志且问题已超出冷启动读取范围时，也不能凭文字推断待回答。
- 本次验证到原生会话模型、卡片数据和分组。未替换或重启已安装的 Kajo，未对本次改动进行真实窗口点击测试。

## 深度交互

### 建议优先补齐的四项

| 优先级 | 旧版能力 | 当前差异与实际影响 | 核查结果与建议 |
| --- | --- | --- | --- |
| 高 | 桌面多账号筛选。旧 `Sessions.swift` 的 `LocalData.fetch` 按最近有完整身份的桌面记录筛选创建者和账号 | [CodexCatalog.swift](../src/GlowRailLab/src/Providers/Codex/CodexCatalog.swift) 未读取两个创建者字段。多账号共用本机数据目录时，列表、预览与历史搜索可能混入其他账号的会话 | 双账号样本复现。本机当时只有一组非空身份，未发现现实混用。优先使用明确的当前账号证据，旧版最近更新时间只能近似判断。兼顾没有账号字段的 CLI |
| 高 | 运行时校验阻塞状态。旧 `LocalSocket.swift` 的 `LiveStatus.active` 对进行中的桌面会话读取本机 `thread/list` 的 `activeFlags` | [CodexHistory.swift](../src/GlowRailLab/src/Providers/Codex/CodexHistory.swift) 和 [CodexRollout.swift](../src/GlowRailLab/src/Providers/Codex/CodexRollout.swift) 能识别落盘的审批与阻塞提问。只存在于实时接口的 `waitingOnApproval` 或 `waitingOnUserInput` 可能漏报，失联的任务也可能短时间显示为运行中 | 只读调用旧查询，采样时有 2 条活动会话，两个等待标志均为 0。没有真实审批样本，不能断言发生过漏报。建议独立补充只读状态查询，验证所连服务与桌面实例一致，不引入已读写回 |
| 高 | 项目归属冲突保护。旧 `Projects.swift` 的 `ProjectCatalog.resolve` 核对主机、无项目标记、新旧项目 ID 与显式分配 | [ProjectIndexes.swift](../src/GlowRailLab/src/Projects/ProjectIndexes.swift) 只查三类桌面设置，[ProjectLinks.swift](../src/GlowRailLab/src/Projects/ProjectLinks.swift) 在无管理工具覆盖时先采纳分配，再检查无项目。远程归属、本地 ID 冲突、无项目与分配并存均可能错误归组 | 三种独立样本均复现。旧版可见范围内抽查的 144 条本机记录没有这三种冲突。建议冲突时停止自动绑定，保留原会话可见性和当前管理工具的明示归属 |
| 中 | 新进展记忆和逐条定位。旧 `Sessions.swift` 以输出版本跟踪未看进展，`ProjectViews.swift` 的 `nextProgress` 逐条定位，成功打开后只清除看到的版本 | [AgentData.swift](../src/GlowRailLab/src/Sessions/AgentData.swift) 以有无消息区分执行中的两种显示状态，[Study.swift](../src/GlowRailLab/src/Preview/Study.swift) 展示当前内容。缺少「上次看过后有更新」的独立标记、数量和下一条入口 | 源码确认。高并发巡视时，已有回复和新增进展无法据此区分。建议只跟踪公开助手消息版本，与 Codex 的已读状态分开 |

### 其他确认差异

| 功能 | 旧版行为 | 当前行为及判断 |
| --- | --- | --- |
| 同时到达的提醒 | `Notice.swift` 的 `NoticeQueue` 批量排队，同级先到先播，播前重新核验目标，可以插入高优先级提醒 | [Beacon.swift](../src/GlowRailLab/src/Sidebar/Rail/Beacon.swift) 的 `Arrival.changed` 每次选一条。在同批放入失败、审批、提问，三条都入列，只选失败播放。其他提示没有补播队列 |
| 同一会话连续启动 | `Sessions.swift` 的 `Inbox.replace` 能发现两次轮询之间换到新轮次的运行任务。长时间空档后先建立基线 | 样本里连续两轮均为运行中时，新轮次没有新启动光效。已有初次加载、恢复抑制和完成去重，但没有旧版超过 10 秒间隔即整体静默的规则 |
| 优先级与位置 | 阻塞请求先于异步问题。同类先等先看。运行项按开始时间排列，连续输出不换位 | [Interaction.swift](../src/GlowRailLab/src/Sidebar/Interaction/Interaction.swift) 已恢复异步问题排在阻塞请求之后并按提问时间排序。其余列表仍偏向最近更新，悬停阅读时由 [Study.swift](../src/GlowRailLab/src/Preview/Study.swift) 保持位置 |
| 运行中还有未读 | `ProjectViews.swift` 能标出「有未读」，主列表仍只有一条会话 | 新版保留来源回执，但运行卡片以时长和进度为主，旧回合的未读不会直接点亮当前轮。避免旧回执误报，但缺少之前有未读的提示 |
| 标题尾号 | `Views.swift` 和 `ProjectViews.swift` 对数字括号结尾的长标题使用中间省略 | [Preview.swift](../src/GlowRailLab/src/Preview/Preview.swift) 通过 [Surface.swift](../src/GlowRailLab/src/Sidebar/Layout/Surface.swift) 默认从尾部截断，相同前缀的分支可能看不到编号 |
| 按下到松开期间发生变化 | `Edge.swift` 在打开前比对会话、轮次、等待状态、问题及已读版本 | [Study.swift](../src/GlowRailLab/src/Preview/Study.swift) 在刷新时取消目标已变化的按压，[LiveMonitor.swift](../src/GlowRailLab/src/Sessions/LiveMonitor.swift) 在跳转前复核目标和回复。点击不代答 |
| 旧项目设置迁移 | `Projects.swift` 能用主机下的新旧项目 ID 映射，设置库不存在时兼容旧 JSON | [ProjectIndexes.swift](../src/GlowRailLab/src/Projects/ProjectIndexes.swift) 只查 SQLite。旧格式或多根项目不一定能恢复原归属。新版还按本地目录聚合，不同 ID 共用根目录时会合并。不能仅凭使用过旧 ID 推断已经错分 |

### 当前约束或产品取舍，不宜照搬旧代码

| 项目 | 核查结果 |
| --- | --- |
| 已读回写、失败重试 | 旧版打开成功后调用 `thread/readState/update` 并核对结果。当前所有 Agent 在跳转成功后由 [Kajo 本地记录](../src/GlowRailLab/src/Sessions/LocalReadReceipts.swift) 已读，刷新和重启后继续生效。失败保留未读，旧回复的成功回调不会清除新回复。不向客户端写回或重试同步 |
| 中断、失败和过期 | 旧版会把中断未读放入待查看。新版实测中断进入最近会话，不播放完成动效。失败按未读和时限进入介入区，等待 30 分钟后停止紧急提示，运行 15 分钟无新证据降为未知。这些有当前说明或测试支撑 |
| 最近会话 | 旧版在内存中保留最近已读 10 条，重开前移。新版 [SessionPreferences.swift](../src/GlowRailLab/src/Settings/SessionPreferences.swift) 默认按最近 24 小时筛选，可改为不限，支持搜索、历史命中和标记。30 小时前的已读样本在旧版可见，在新版默认范围外 |
| 会话范围 | 旧版只接受特定桌面来源，排除附属记录。新版支持 CLI、独立 Fork、明确的管理工具来源和缺少来源字段时的元数据回退。仍过滤归档与子 Agent。仅带 `attached_thread_parent_id` 或未识别的 `thread_source` 的桌面记录可能进入列表，需要区分附属会话和独立 Fork。独立 Fork 已由 `d1b1589` 明确保留 |
| 项目交互与外观 | 旧版有项目封面、悬停连线、列表宽度、指定目标提醒预览及 12/20/30 条模拟菜单。新版采用分区卡片、项目列表、按任务和 Agent 筛选、提醒强度及独立模拟模式。经典翻卡和旧悬浮胶囊在 `85cdd03` 已移除，不计入此次回退 |
| 读取和重试 | 旧版用 WAL 变更时间与周期复核触发刷新，失败时保留旧列表。新版每秒轮询、避免重叠、按来源报告错误，短暂读取失败缓存两轮，格式错误停止使用该来源。两者都不应因悬停修改真实会话 |

### 仍然保留或已扩展的能力

- [目录与来源](../src/GlowRailLab/src/Providers/Codex/CodexCatalog.swift) 支持桌面端和 CLI、改名、归档、来源回退、独立 Fork 及已读回执。新读取层包含 SQLite 只读保护、路径边界和缓存恢复检查。
- [会话跳转](../src/GlowRailLab/src/Providers/Codex/CodexJump.swift) 保留校验桌面客户端并打开原会话，增加 CLI 原终端定位、失败原因和用户明确选择的桌面回退。没有自动批准、代发消息或悬停已读。
- [显示器管理](../src/GlowRailLab/src/App/DisplayController.swift) 保留多屏共享快照、左右停靠、屏幕变更处理。卡片可悬停、滚动和拖动，支持减弱动态效果。历史搜索、静音和标记已有独立离线覆盖。本次未插拔显示器或复测全部动画。

### 复核方法

1. 比较 `git diff 469bda5 3901c8c -- src` 与 `git show 7f8bb04 -- src/GlowRailLab/src`，结合旧 `Check.swift`、`ProjectCheck.swift` 和界面调用路径。历史说明中的演示不单独作为功能存在的依据。
2. 取五条合成桌面记录，一条属于旧账号，一条附属于其他会话，一条带未识别来源，另两条符合旧版范围。旧版筛选出两条，新版五条。将账号、附属关系与来源三项分别核对，不将三条差额都归因于账号。
3. 为三个独立样本放入同一本地项目分配，分别设置外地主机、不同的原生项目 ID、无项目标记。独立执行旧版项目解析和新版项目索引及归组，旧版关联零条，新版关联三条。未访问样本指向的工程。
4. 另用临时模型回放中断未读、同会话连续启动、批量提醒与超过默认时限的已读记录。真实源只做只读状态查询，测试报告只保留汇总和合成样本。未验证真实多账号切换、真实审批、用户点击后的系统行为或旧 macOS 运行兼容性。
