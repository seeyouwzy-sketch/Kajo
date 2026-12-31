# Kajo

[简体中文](README.md) · **English**

Keep your AI sessions at the edge of your Mac screen. See which agents are still working, which have replied, and which need your input.

<p align="center">
  <img src="media/edge-glow.webp" width="536" alt="The edge glows green, then blue. Hovering reveals the session cards.">
</p>

<p align="center"><strong>Cover Flow</strong></p>

<p align="center">
  <img src="media/card-flow.webp" width="536" alt="Cover Flow">
</p>

<p align="center"><strong>Bookmark a session, search for it, and open its project</strong></p>

<p align="center">
  <img src="media/session-tools.webp" width="536" alt="Bookmark a session, search for it, and open its project">
</p>

<p align="center"><a href="https://kajo.leonlink.top/edge/kajo.mp4">▶ Watch the full demo · Sample sessions</a></p>

This repository contains the Swift core with a standard session list and an **展开正文** (expand reply) button. The results below cover the [full macOS app](https://kajo.leonlink.top/), including its hover reader. The custom motion implementation is excluded.

## Desktop capability tests

**December 31, 2026 · macOS**　Codex, WorkBuddy and **Kimi Code** opened the intended conversation. Four clients confirmed native read sync. Kimi Code desktop and CLI replace the previous Kimi client integration.

① Official hooks or plugin events　② Public read-only APIs　③ Validated local databases, indexes or logs. Combined numbers indicate complementary inputs. “① saved” means Kajo stored and replayed official events.

Computer Use drove Kimi Code Desktop 1.9.0 with an isolated local model fixture because the account plan blocked hosted requests. In two conversations, nine turns completed, one failed and one was interrupted. One additional turn used CLI 2.12.0. Other results come from the December 30 desktop tests and December 31 intervention tests.

Each agent refreshes independently. Kajo uses official events first, then fills missing fields from read-only APIs and validated local records. Fresh evidence from the same turn can reveal a pending approval. A failed lookup keeps the confirmed state and unread status intact. The next read retries automatically.

### From prompt to expanded reply

| Client | Prompt | Running | Unread | Reply on card | End reached on hover |
| --- | --- | --- | --- | --- | --- |
| Codex | ① | ① | ①＋② | 203 chars ① | ✓ ①＋② |
| Antigravity | ① | ① | ①＋③ | 422 chars ①＋③ | ✓ ①＋③ |
| Grok Build | ① | ① | ① | 450 chars ① | ✓ ①＋③ |
| MiniMax Code | ① | ① | ① | 441 chars ① | ✓ ①＋③ |
| TRAE CN | ① saved | ① saved | ① saved | 398 chars ① saved | ✓ ① saved |
| WorkBuddy | ① | ① | ①＋③ | 423 chars ① | ✓ ①＋③ |
| ZCode | ① | ① | ①＋③ | 348 chars ①＋③ | ✓ ①＋③ |
| Kimi Code | ①＋③ | ①＋③ | ①＋③ | 4,000 chars ①＋③ | 6,684 chars ①＋③ |

Kimi Code keeps the final 4,000 characters on the card. Expanding the same turn recovered all 6,684 characters, including the end marker. In both long replies the client wrote the text about 1 ms before completion. Running status was visible. Token-by-token delivery remains unverified.

### Navigation and read sync

| Client | Where a click lands | Clears on click | Clears after reading in the client |
| --- | --- | --- | --- |
| Codex | **Exact chat**, link verified via ② | Yes | Yes ② |
| Antigravity | App only | No | Yes ①＋③, completion and view times match |
| Grok Build | App only, no verified local chat link | No | No per-turn receipt in this format |
| MiniMax Code | App only | No | No, read state unknown |
| TRAE CN | App only | No | No view event |
| WorkBuddy | **Exact chat**, task link verified via ③ | Yes | Yes ③ |
| ZCode | ③ Workspace prompt, not approved | No | Yes ③ |
| Kimi Code | **Exact chat**, official link checked against ③ | Yes | No verified per-turn receipt |

Click results count exact conversation links. The public core also supports manual local acknowledgement. Opening an app or workspace alone creates no exact-session receipt. New replies can alert again. Kajo leaves the original read state untouched.

### Approvals, questions and recovery

| Client | Command approval | File approval | Blocking question | Async question | Recovery | After rejection |
|---|---|---|---|---|---|---|
| Codex | No prompt | No prompt | Untested | Yes ② or ③ | Completion only | Untested |
| Antigravity | Yes ③ | Yes ③ | Yes ③ | Unverified | Running, then done ③ | Yes ③ |
| Grok Build | No prompt | No prompt | Undetected ③ | Unverified | Unknown | Untested |
| MiniMax Code | No prompt | **Missed ③** | Yes ③ | Pending only | Yes ③ | Unverified |
| TRAE CN | No prompt | No prompt | Yes ① saved | Unverified | Yes ① saved | Untested |
| TRAE Global | Untested | Untested | Untested | Untested | Untested | Untested |
| WorkBuddy | No prompt | No prompt | Yes ③ | Unverified | Yes ③ | Untested |
| ZCode | **Missed ③** | **Missed ③** | Yes ③ | Unverified | Missed next approval | Yes ③ |
| **Kimi Code** | **Yes ①＋③** | **Yes ①＋③** | **Yes ③** | Unverified | **Running, then done ①＋③** | **Yes ①＋③** |

“No prompt” means the original client did not ask. “Missed” means the client was waiting and the tested source failed to identify it. Handle approvals in the original app.

<details>
<summary><strong>Kimi Code · Sources by scenario</strong></summary>

| Scenario | Source | Result |
|---|---|---|
| Cold start | ③ | Only the Code sessions root, overridden by an absolute KIMI_CODE_HOME. Deduplicate main sessions and distinguish desktop from CLI |
| Rename, project, archive | ③ | State titles take priority over older Stop titles. Check explicit managed projects. Archiving invalidates the row, search result and link |
| Prompt and running | ①＋③ | 11 submissions and 11 turn starts. Match turn IDs. Queuing alone does not begin a new turn |
| In-progress text | ③ | Each long reply arrived in one text event after about 16 seconds |
| Tools and approvals | ①＋③ | Pair permission requests and results by approval ID. Both command and file prompts returned to running and completed |
| Rejection | ①＋③ | The test command was rejected. Its file was absent. The turn continued and completed |
| Blocking question | ③, then ① | One answered and one dismissed. Both resumed and completed |
| Async question | Unverified | Minimizing the question left the same turn waiting for about two minutes |
| Completion and unread | ①＋③, local | Nine successful stops. A new reply after acknowledgement triggered a new alert |
| Failure and interruption | ①＋③ | A controlled HTTP 400 produced a failed turn. Manual cancellation kept partial text without a failure alert |
| Reading and search | ①＋③ | Verified the final marker after full expansion, and found earlier and latest replies |
| Navigation | ③ and official link | Recheck session visibility and identity before opening the desktop URL. Verified exact session IDs after switching conversations |
| ACP and KAP | ② limited | ACP initialization succeeded, but listing failed under the read-only sandbox. KAP requires authentication and is unused |

[Hooks](https://www.kimi.com/code/docs/en/kimi-code-cli/customization/hooks.html) · [ACP visibility](https://moonshotai.github.io/kimi-code/en/reference/kimi-acp.html) · [KAP](https://github.com/MoonshotAI/kimi-code/blob/main/packages/kap-server/docs/kap.md) · [Session links](https://github.com/MoonshotAI/kimi-code/blob/main/apps/desktop/src/main/app/deep-link.ts)

</details>

<details>
<summary><strong>All agents · Desktop, CLI and data sources</strong></summary>

| Client | ① Events | ② Read-only APIs | ③ Local fallback and history | Named projects |
|---|---|---|---|---|
| Codex desktop / CLI | Submit, permissions, tools, stop | App Server | State and history databases, input queue, turn logs | Yes |
| Antigravity desktop / IDE / CLI | Input, tools, stop reason | ACP for CLI | SQLite steps, logs, read status | Unverified |
| Grok Build desktop | Submit, response, stop | None integrated | Native index, transcripts, migration records | Unverified |
| Grok Build CLI | Submit, notifications, tools, stop | ACP replay | Session updates and logs | Unverified |
| MiniMax Code desktop | Extension events | None integrated | Tasks, questionnaires, main replies, optional receipts | Yes |
| MiniMax CLI | Command hooks | ACP query failed | History and failures | Unverified |
| TRAE CN / Global | Submit, notifications, tools, stop | None integrated | Saved events only (① saved) | Unverified |
| WorkBuddy | Submit, tools, stop, failures | None integrated | Task database, transcripts, receipts and links | Unverified |
| ZCode | Submit, permissions, tools, stop | None integrated | Task index, sessions, receipts, history | Yes |
| **Kimi Code desktop** | **11 observed event types** | **KAP unused** | **Wire, session state and project JSON** | **Yes** |
| Kimi Code CLI | Command hooks | ACP read-only query failed | CLI main sessions in the same Code root | Explicit binding required |

KETTU and Orca can also supply explicit project bindings. A working directory alone does not establish project membership.

</details>

### Waiting and failures

| Client | Green → yellow | Green → red | Blue → yellow, same turn | Blue → red, same turn |
| --- | --- | --- | --- | --- |
| Codex | ✓ ① | ✓ ①＋② | ✓ ① | ✓ ①＋② |
| Antigravity | ✓ ①＋③ | ✓ ① | ✓ ①＋③ | Stays blue ① (turn unclear) |
| Grok Build | No input | ✓ ① | No input | ✓ ① |
| MiniMax Code | ✓ ①＋③ | ✓ ① | ✓ ①＋③ | ✓ ① |
| TRAE CN | ✓ ① | ✓ ① saved | Stays blue ① | ✓ ① saved |
| WorkBuddy | ✓ ① | ✓ ① | ✓ ① | ✓ ① |
| ZCode | ✓ ① | ✓ ①＋③ | Stays blue ① | ✓ ①＋③ |
| Kimi Code | ✓ ①＋③ | Failure observed ③ | ✓ ① | ✓ ① |

Same-turn corrections require a matching turn. “Stays blue” indicates insufficient evidence. These are isolated replays. Kimi Code also had live checks for waiting and failure. The failed request lasted only 38 ms, so the observer saw the red state without a separate green frame.

<details>
<summary>Additional samples · expanded replies and four replay variants</summary>

| Client | Snapshot → expanded reply (characters) |
| --- | --- |
| Codex | 4,000 → 8,322 |
| Antigravity | 2,000 → 2,141 |
| Grok Build | 462 → 462 |
| MiniMax Code | 4,000 → 13,433 |
| TRAE CN | 398 → 398 |
| WorkBuddy | 1,715 → 1,982 |
| ZCode | 1,835 → 1,835 |
| Kimi Code | 4,000 → 6,684 |

Counts include newlines. TRAE CN retains up to 32,768 characters for new events. Older fragments have no independent full-text API.

| Replay only | Green → blue | Green → yellow | Green → red | Blue → yellow, same turn | Blue → red, same turn |
| --- | --- | --- | --- | --- | --- |
| Kimi Code CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| Grok CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| MiniMax CLI | ✓ | ✓ | No input | Stays blue | No input |
| TRAE Global | ✓ | ✓ | No input | Stays blue | No input |

These four rows show isolated color replays. One additional Kimi Code CLI turn used the local model fixture.

</details>

---

Build the core on Apple Silicon with macOS 14+ and the Xcode Command Line Tools. Run in zsh from the repository root.

```zsh
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -whole-module-optimization src/**/*.swift -o KajoCore
```

Run [`./scripts/check-priority.sh`](scripts/check-priority.sh) to test failure isolation, retries, same-turn updates and independent polling. It uses synthetic sessions and temporary SQLite databases without opening your real conversations.

[MIT + NO CLAUDE 1.0](LICENSE) · [Agent Visor](Agent-Visor-LICENSE.txt)
