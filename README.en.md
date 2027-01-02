<p align="center"><img src="website/dist/icon.svg" width="80" alt=""></p>
<h1 align="center">Kajo</h1>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14%2B-26354A" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Apple-Silicon-3563AE" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MITNC--1.0-167356" alt="MIT + NO CLAUDE 1.0"></a>
</p>

[简体中文](README.md) · **English**

**Follow your AI agents from the edge of your Mac screen.**

Keep coding while Codex runs tests and Kimi Code drafts documentation. Kajo brings their sessions into one sidebar. Hover to read a reply, then return to the original app when you're ready.

🟢 Running　🔵 Unread reply　🟡 Approval or answer needed　🔴 Failed

[Supported agents](#supported-agents) · [Quick start](#quick-start) · [Privacy and permissions](#privacy-and-permissions)

<p align="center"><strong>Watch the edge glow change when a reply arrives</strong></p>

<p align="center"><img src="docs/media/edge-glow.webp" width="536" alt="The edge glows green, then blue. Hovering reveals the session cards."></p>

<p align="center"><strong>Browse sessions with Cover Flow and hover to read a reply</strong></p>

<p align="center"><img src="docs/media/card-flow.webp" width="536" alt="Cover Flow"></p>

<p align="center"><strong>Bookmark a session, search for a release checklist, then explore its project</strong></p>

<p align="center"><img src="docs/media/session-tools.webp" width="536" alt="Bookmark a session, search for it, and open its project"></p>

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

**Exact jump** opens the matching conversation. **Read sync** clears an alert in Kajo when you read the reply in the original app. **Quota** indicates an integration is available. The badge appears only when Kajo has valid usage data.

<details>
<summary>Partial support, unverified behavior and test coverage</summary>

- MiniMax Code and ZCode surfaced questions but missed some approval requests. The Grok Build samples contained no verifiable approval event.
- Antigravity, MiniMax Code and TRAE CN open the app only. Grok Build opened the app in testing and ZCode showed a workspace prompt. Direct navigation remains unverified for both.
- Desktop results come from macOS tests on December 30–31, 2026. Kimi Code used the official client with a local test model. Input and failure alerts include isolated replays. See the [full matrix](docs/Kajo-Agent能力总表.md) for CLI clients and TRAE International.

</details>

## Everyday use

| Goal | How to do it |
| --- | --- |
| Read a long reply | Hover over a card and scroll. Previewing and paging through replies leave them unread. |
| Review a project | Click the project name on a card to see sessions across agents and filter by agent. The link appears only for confirmed project assignments. |
| Find a past decision | Click the clock and search recent sessions by title, project or available conversation text. Step through matching turns with the arrows. |
| Keep important threads nearby | Hover and click the bookmark. Use the crossed-out eye to hide a session without deleting it or stopping the task. |
| Check usage | Hover over the quota badge to see usage percentages and reset times when available. |
| Move to another display | Drag the capsule and release it to snap to the nearest edge. Use the menu bar to select a display or show Kajo on all displays. |

## Quick start

Use an Apple Silicon Mac running macOS 14 or later with Xcode Command Line Tools and Homebrew installed.

```sh
git clone https://github.com/seeyouwzy-sketch/Kajo.git
cd Kajo
brew install zstd
sh src/GlowRailLab/package.sh
```

1. **Open Kajo.** Copy the path to `Kajo.app` from the final line of output. Press **⌘⇧G** in Finder, paste the path and open the app. The build also produces `Kajo-Mac.zip`.
2. **Find your sessions.** Kajo discovers readable sessions on this Mac. Hover over the capsule at the screen edge to see recent work.
3. **Enable live alerts if needed.** Open **Kajo → Agent 接入** in the menu bar. Choose **…** for one client or **一键接入** for all detected clients. If a client shows **已配置** (configured) but sends no events, check its permission prompts, refresh its plugins or start a new session.

## Privacy and permissions

- **Local data.** Kajo reads available session indexes, state databases, messages and event logs. Bookmarks, hidden sessions and manual read receipts stay on your Mac. A manual receipt applies only to the current reply in Kajo.
- **Configuration changes.** First launch leaves other clients’ settings untouched. When you enable an integration, Kajo backs up settings and adds event rules or installs a plugin. Undo one integration or choose **全部回退** to undo all. Rollback preserves unrelated edits made later.
- **Network and automation.** For quota checks, Kajo uses locally stored client access tokens to query the official MiniMax or Kimi usage API. MiniMax can also use its configured first-party API key. When opening a Codex CLI session, macOS may ask for Automation access to locate its terminal window.

## How it works

Kajo prioritizes official hooks and plugin events, then fills gaps using public read-only APIs and validated local databases or logs. Agents refresh independently. If a query fails, Kajo keeps confirmed state and retries on the next refresh. Search coverage depends on the source. TRAE search covers captured excerpts only.

Hover previews use the visible outlines of cards, controls and the quota badge. Move back within **380 ms** to keep a preview open. Pinned panels stay open.

[User guide](docs/Kajo-详细指南.md) · [Project matching](docs/项目归属核对.md) · [Fault isolation tests](docs/Kajo-三级接入故障隔离验收.md) (Chinese)

## Development and verification

The [full macOS client](src/GlowRailLab/) uses Swift and AppKit. Open the [Xcode project](Kajo.xcodeproj) or follow the [entry point](src/GlowRailLab/src/App/main.swift) through [providers](src/GlowRailLab/src/Providers/), [session state](src/GlowRailLab/src/Sessions/) and [sidebar interactions](src/GlowRailLab/src/Sidebar/).

Run these commands from the repository root. The first builds and checks the app offline with temporary fixtures. The second tests source isolation, fallback and retries.

```sh
./scripts/check-offline.sh
./scripts/check-priority.sh
```

## License and credits

Kajo uses the [MIT + NO CLAUDE 1.0 license](LICENSE). Parts of terminal matching are adapted from [Agent Visor](src/GlowRailLab/Agent-Visor-LICENSE.txt). See the [Lobe Icons attribution](src/GlowRailLab/marks/NOTICE.txt) and [license](src/GlowRailLab/marks/LICENSE.txt) for client marks. The packaged app includes the Zstandard license.
