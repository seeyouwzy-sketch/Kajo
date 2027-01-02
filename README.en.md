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

## Supported agents

✓ Supported　✗ Unsupported　? Unverified　✓* Partially supported

| Desktop client | Running | Unread reply | Hover preview | Needs input | Failure alert | Exact jump | Read sync | Quota |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| Codex | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Antigravity | ✓ | ✓ | ✓ | ✓ | ✓ | ✗ | ✓ | ✓ |
| Grok Build | ✓ | ✓ | ✓ | ? | ✓ | ? | ? | ✗ |
| MiniMax Code | ✓ | ✓ | ✓ | ✓* | ✓ | ✗ | ? | ✓ |
| TRAE CN | ✓ | ✓ | ✓ | ✓ | ✓ | ✗ | ✗ | ✓ |
| WorkBuddy | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✗ |
| ZCode | ✓ | ✓ | ✓ | ✓* | ✓ | ? | ✓ | ✗ |
| Kimi Code | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ? | ✓ |

- **Needs input** covers approvals and questions. MiniMax Code and ZCode detected questions but missed some approvals. Failure alerts include isolated replay tests.
- **Exact jump** opens the matching conversation. Antigravity, MiniMax Code and TRAE CN open the app. Grok Build opened the app only, and ZCode showed a workspace prompt. Exact navigation remains unverified for both.
- **Read sync** clears the alert when you read the reply in the original app. Hovering in Kajo leaves it unread. **Quota** requires valid usage data from the client.

This repository now includes the [full Kajo desktop app for macOS](src/GlowRailLab/), including the edge glow, Cover Flow cards, hover reader, and token usage badge. [Build and launch Kajo](#1-build-and-launch-kajo) on your Mac.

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

## How the main features work

- **Alerts.** Green means running, blue indicates an unread reply, yellow asks for approval or an answer, and red signals a failure. The events available vary by client. For example, the Grok Build replay had no approval event to test.
- **Navigation and read status.** Codex, WorkBuddy and Kimi Code opened the exact conversation in testing. For other clients, bringing the app to the foreground may clear the alert after a click. This alone cannot confirm which conversation opened. Kajo records manual acknowledgements locally for the current reply.
- **Long replies.** Hover to expand a preview and scroll to continue reading. TRAE CN relies on saved events. Kajo cannot retrieve missing text from older, truncated replies.
- **Data sources.** Kajo checks official hooks or plugin events first, then public read-only APIs, then validated local databases or logs. Each agent refreshes independently. If a query fails, Kajo keeps confirmed state and retries on the next refresh.

The desktop results come from macOS tests on December 30–31, 2026. Kimi Code used a local test model with the official client. Waiting and failure scenarios used isolated replays. See the [full results, including CLI clients and TRAE International](docs/Kajo-Agent能力总表.md) and [fault isolation tests](docs/Kajo-三级接入故障隔离验收.md) (Chinese).

[Detailed guide (Chinese)](docs/Kajo-详细指南.md) · [MIT + NO CLAUDE 1.0](LICENSE) · [Third-party marks](src/GlowRailLab/marks/NOTICE.txt)
