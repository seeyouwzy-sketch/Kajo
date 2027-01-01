# Kajo

[简体中文](README.md) · **English**

Keep your AI sessions at the edge of your Mac screen. See which agents are still working, which have replied, and which need your input.

<p align="center">
  <img src="docs/media/edge-glow.webp" width="536" alt="The edge glows green, then blue. Hovering reveals the session cards.">
</p>

<p align="center"><strong>Cover Flow</strong></p>

<p align="center">
  <img src="docs/media/card-flow.webp" width="536" alt="Cover Flow">
</p>

<p align="center"><strong>Bookmark a session, search for it, and open its project</strong></p>

<p align="center">
  <img src="docs/media/session-tools.webp" width="536" alt="Bookmark a session, search for it, and open its project">
</p>

<p align="center"><a href="https://kajo.leonlink.top/edge/kajo.mp4">▶ Watch the full demo · Sample sessions</a></p>

This repository now includes the [full Kajo desktop app for macOS](src/GlowRailLab/), including the edge glow, Cover Flow cards, hover reader, and token usage badge. [Build and launch Kajo](#1-build-and-launch-kajo) on your Mac.

## Desktop capability tests

December 31, 2026 · macOS · [Full capability matrix (Chinese)](docs/Kajo-Agent能力总表.md). The current run covers **Kimi Code**. The other seven desktop results come from the December 30 tests. Codex, WorkBuddy and Kimi Code reached the intended conversation. Four clients confirmed native read sync.

Source priority is **① official hooks or plugin events → ② public read-only APIs → ③ validated local databases or logs**. Combined numbers identify complementary inputs. “① saved” means Kajo stored and replayed official events. App activation and manual acknowledgements are local actions.

Each agent refreshes independently. If a lookup fails, Kajo keeps the confirmed state, skips the missing details and retries on the next read. See [failure isolation and regression tests (Chinese)](docs/Kajo-三级接入故障隔离验收.md).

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

The account plan blocked hosted Kimi requests. Computer Use drove 11 turns in the official desktop app with an isolated local model fixture. An AppKit reader check confirmed the end marker. Each of the other seven clients used an independent 18-line test reply.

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
| Kimi Code | **Exact chat**, official link checked against ③ | Yes | No verified per-turn receipt |

The click column counts exact navigation. Antigravity, Grok, MiniMax, TRAE and ZCode can also clear a clicked alert when the matching app reaches the foreground. This does not verify the selected conversation. Manual acknowledgements stay local. Hovering and scrolling keep the result unread.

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
| Kimi Code | ✓ ①＋③ | Failure observed ③ | ✓ ① | ✓ ① |

A same-turn correction requires evidence tying the event to that turn. The controlled Kimi Code failure lasted only 38 ms. The observer saw the red failure state and missed the short green phase.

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
| Kimi Code | 4,000 → 6,684 |

These separate samples count visible characters including line breaks. A matching end marker only confirms completeness for that sample. TRAE CN depends on saved events, with up to 32,768 characters per new reply and no separate full-text API for older fragments.

| Replay only | Green → blue | Green → yellow | Green → red | Blue → yellow, same turn | Blue → red, same turn |
| --- | --- | --- | --- | --- | --- |
| Kimi Code CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| Grok CLI | ✓ | ✓ | ✓ | ✓ | ✓ |
| MiniMax CLI | ✓ | ✓ | No input | Stays blue | No input |
| TRAE Global | ✓ | ✓ | No input | Stays blue | No input |

These four rows show isolated color replays. One additional Kimi Code CLI turn used the local model fixture.

</details>

## Get started

### 1. Build and launch Kajo

You’ll need an Apple Silicon Mac running macOS 14 or later, Xcode Command Line Tools, and Homebrew. Run these commands in Terminal:

```sh
brew install zstd
sh src/GlowRailLab/package.sh
```

The last line of the build output shows the path to `Kajo.app`. In Finder, press **⌘⇧G**, paste the path, and open the app.

### 2. Connect your agents

Kajo automatically finds available sessions on your Mac. For real-time alerts, open **Kajo → Agent 接入 (Agent integrations) → 一键接入 (Connect all)** in the menu bar. This adds event rules or installs plugins for detected clients. You can undo these changes in the same window.

### 3. Check your sessions

- **Check status.** The green ring counts active sessions. Blue bars indicate unread replies. A yellow glow means an agent needs approval or an answer.
- **Move away to dismiss.** Hover previews close after 380 ms outside the visible cards, controls, or token badge. Transparent gaps count as outside. Move back within that time to keep the preview open. Pinned panels stay open.
- **Preview replies.** Scroll vertically to browse cards, swipe horizontally to switch sessions, and hover to expand a reply. Previews leave replies unread.
- **Resume work.** Click a card to return to its client. Click the clock at the bottom to browse recent sessions.

[Detailed guide (Chinese)](docs/Kajo-详细指南.md) · [MIT + NO CLAUDE 1.0](LICENSE) · [Third-party marks](src/GlowRailLab/marks/NOTICE.txt)
