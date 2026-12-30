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

December 30, 2026 · macOS · 8 real clients. **All 8 showed the prompt, a green running state and a blue unread card with text. The reader reached the end of all 8 test replies.** Exact navigation worked in **2/8**, and reading in the original app cleared the notification in **4/8**. Kimi Work was tested. Kimi Chat is currently unsupported.

Source priority is **① official hooks or plugin events → ② public read-only APIs → ③ validated local databases or logs**. Combined numbers identify complementary inputs. “① saved” means Kajo stored and replayed official events. App activation and manual acknowledgements are local actions.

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
| Kimi Work | ③ | ③ | ③ | 346 chars ③ | ✓ ③ |

Each client ran a separate conversation. The card column counts characters in the received reply. The desktop reader simulated hover and scrolling and checked the end marker of an 18-line reply. Each client showed at least one blue card with text. Replies already read in the foreground may skip the alert.

### Navigation and read sync

**Clears on click** means Kajo returns to the exact conversation and clears its alert. **Clears after reading in the client** means opening the reply directly in the original app removes the blue alert without a click in Kajo.

| Client | Where a click lands | Clears on click | Clears after reading in the client |
| --- | --- | --- | --- |
| Codex | **Exact chat**, link verified via ② | Yes | Yes ② |
| Antigravity | App only | No | Yes ①＋③, completion and view times match |
| Grok Build | App only, no verified local chat link | No | No per-turn receipt in this format |
| MiniMax Code | App only | No | No, read state unknown |
| TRAE CN | App only | No | No view event |
| WorkBuddy | **Exact chat**, task link verified via ③ | Yes | Yes ③ |
| ZCode | ③ Workspace prompt, not approved | No | Yes ③ |
| Kimi Work | App only, task not selected | No | No, completion alone does not confirm a view |

Codex and WorkBuddy cleared blue cards on exact navigation in the first run. In the retest, reading in the client cleared the alert first, then navigation was checked from another page. App activation, workspace prompts, cancellations and failed jumps leave unread status intact. You can mark the current reply read locally without changing the original app. Hovering and scrolling keep it unread.

### Waiting and failures · isolated replay

Green means running, blue means an unread reply, yellow means approval or an answer is needed, and red means failure. These tests replayed events or states. No real task was deliberately failed or approved.

| Client | Green → yellow | Green → red | Blue → yellow, same turn | Blue → red, same turn |
| --- | --- | --- | --- | --- |
| Codex | ✓ ① | ✓ ①＋② | ✓ ① | ✓ ①＋② |
| Antigravity | ✓ ①＋③ | ✓ ① | ✓ ①＋③ | Stays blue ① (turn unclear) |
| Grok Build | No input | ✓ ① | No input | ✓ ① |
| MiniMax Code | ✓ ①＋③ | ✓ ① | ✓ ①＋③ | ✓ ① |
| TRAE CN | ✓ ① | ✓ ① saved | Stays blue ① | ✓ ① saved |
| WorkBuddy | ✓ ① | ✓ ① | ✓ ① | ✓ ① |
| ZCode | ✓ ① | ✓ ①＋③ | Stays blue ① | ✓ ①＋③ |
| Kimi Work | ✓ ③ | ✓ ③ | ✓ ③ | ✓ ③ |

From green, **7/8** turned yellow and **8/8** red. From blue in the same turn, **5/8** turned yellow and **7/8** red. A new turn returned to green first, then matched the first two columns per client (**7/8** yellow, **8/8** red). “Stays blue” means evidence was insufficient to revise that turn. “No input” means no verifiable event was available.

<details>
<summary>Additional samples · expanded reply lengths and four replay-only clients</summary>

| Client | Snapshot → expanded reply (characters) |
| --- | --- |
| Codex | 4,000 → 8,322 |
| Antigravity | 2,000 → 2,141 |
| Grok Build | 462 → 462 |
| MiniMax Code | 4,000 → 13,433 |
| TRAE CN | 398 → 398 |
| WorkBuddy | 1,715 → 1,982 |
| ZCode | 1,835 → 1,835 |
| Kimi Work | 1,063 → 1,063 |

These separate samples count visible characters including line breaks. A matching end marker only confirms completeness for that sample. TRAE CN depends on saved events, with up to 32,768 characters per new reply and no separate full-text API for older fragments.

| Replay only | Green → blue | Green → yellow | Green → red | Blue → yellow, same turn | Blue → red, same turn |
| --- | --- | --- | --- | --- | --- |
| Kimi CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| Grok CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| MiniMax CLI | ✓ | ✓ | No input | Stays blue | No input |
| TRAE Global | ✓ | ✓ | No input | Stays blue | No input |

These four variants are excluded from the eight live desktop clients. ✓ indicates the expected transition. After a new turn returned to green, the yellow and red outcomes matched the corresponding transitions from green.

</details>

---

Build the core on Apple Silicon with macOS 14+ and the Xcode Command Line Tools. Run in zsh from the repository root.

```zsh
xcrun swiftc -swift-version 5 -target arm64-apple-macosx14.0 -whole-module-optimization src/**/*.swift -o KajoCore
```

[MIT + NO CLAUDE 1.0](LICENSE) · [Agent Visor](Agent-Visor-LICENSE.txt)
