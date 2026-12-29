<p align="center">
  <picture>
    <source media="(prefers-reduced-motion: reduce) and (prefers-color-scheme: dark)" srcset="assets/brand/logo-dark.svg">
    <source media="(prefers-reduced-motion: reduce)" srcset="assets/brand/logo.svg">
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/logo-animated-dark.svg">
    <img src="assets/brand/logo-animated.svg" alt="Bratty" width="360">
  </picture>
</p>

<h3 align="center">The terminal for agents that want attention.</h3>

<p align="center">A native macOS terminal that shows which of your coding agents is working, which is done and which is waiting for you.</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/hero-dark.png">
    <img src="assets/screenshots/hero-light.png" alt="Bratty with workspaces in the sidebar and two Claude Code sessions side by side" width="900">
  </picture>
</p>

<p align="center"><a href="https://github.com/w159/bratty/releases/latest/download/bratty-arm64.dmg"><b>Download for macOS</b></a></p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-2E2140?logo=apple&logoColor=white" alt="macOS 26+">
  <img src="https://img.shields.io/badge/Apple%20silicon-arm64-2E2140" alt="Apple silicon">
  <a href="https://github.com/w159/bratty/releases/latest"><img src="https://img.shields.io/github/v/release/w159/bratty?label=release&color=E0245A" alt="latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2E2140" alt="MIT license"></a>
</p>

<p align="center"><a href="#install">Install</a> &middot; <a href="#what-it-does">Features</a> &middot; <a href="#limits">Limits</a> &middot; <a href="docs/README.md">Docs</a></p>

## Install

1. [Download bratty-arm64.dmg](https://github.com/w159/bratty/releases/latest/download/bratty-arm64.dmg). Older versions and the zip are on [Releases](https://github.com/w159/bratty/releases).
2. Open it and drag Bratty.app to Applications.

**Bratty, Check for Updates...** installs newer releases. It runs only when you choose it.

## Why Bratty

- **You see who needs you.** Every workspace in the sidebar shows the state of its agents, and `⇧⌘J` jumps to the one that is waiting.
- **It listens, it does not wrap.** `claude` and `codex` start, run and print exactly as they do without Bratty. It reads their hooks and the files they already write.
- **It comes back.** After a quit, an update or a restart, the same workspaces, splits and folders return and the agent sessions resume.

## What it does

### Agents

- **Status.** Running, needs you, done or failed, for Claude Code and Codex, with a ring on the pane, a mark on the row and one notification per event. omp and pi report status in the sidebar too, and any program can by printing [OSC 7501](docs/agents.md#any-agent-osc-7501).

  <img src="assets/gifs/needs-input.gif" alt="A background agent waits for a permission and ⇧⌘J jumps to it" width="800">

- **Hooks you approve.** Claude Code and Codex hooks are optional. Bratty shows the exact diff before it changes a file, and uninstall takes its lines out again.
- **Undo a prompt.** Sent it to the wrong session? Press `⌘Z` while the "Sent to" toast is up, or hover a turn and press `×` to rewind to just before it, `✎` to edit it again. Claude Code only.

  <img src="assets/gifs/forget.gif" alt="Taking back a prompt that went to the wrong session" width="800">

- **History.** `⇧⌘H` searches past Claude Code, Codex, omp and pi sessions, Korean included, and resumes one in its own folder.

  <img src="assets/gifs/history.gif" alt="Searching History and resuming a past session" width="800">

### SSH

- **Files.** A file tree in the right sidebar for the pane's folder, on this Mac or over the pane's `ssh` login. Preview, edit, upload, download, rename and delete.
- **Links through the host.** A link clicked in an `ssh` pane opens in a Bratty browser tab that reaches the network, and the host's localhost, through that pane's connection.
- **New tabs follow.** A split or tab opened from an `ssh` pane connects to the same host.

### Browser and extensions

- **Browser tabs** next to your terminals (`⌥⌘B`), using the system WebKit engine. Microsoft sign-in and Microsoft 365 links, and sites you add, always open outside Bratty.
- **Extensions** are off by default. Install one from a folder or .zip; Bratty shows its permissions first.

### tmux

tmux sessions started from a pane are listed under its workspace, with Watch (read-only) and Attach. The `+` menu has the others.

<img src="assets/screenshots/launcher.png" alt="The sidebar with a tmux line under a workspace, and the launcher menu's items" width="800">

### Agent Setup and Dashboard

**View > Dashboard** (`⇧⌘O`) shows the agents at work with their to-do lists, your repositories and past sessions, and your workspaces open right in it. Its Agent Setup page is one list of skills, agents, hooks, MCP servers, plugins and settings across claude, codex, omp and pi, with a shared library, copy and sync.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/dashboard-overview-dark.png">
  <img src="assets/screenshots/dashboard-overview-light.png" alt="The Dashboard's Overview: agents that need you, agents at work, repositories that need attention and tokens per day" width="800">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/screenshots/dashboard-tasks-dark.png">
  <img src="assets/screenshots/dashboard-tasks-light.png" alt="The Dashboard's Tasks page: the to-do list of each open agent" width="800">
</picture>

### Right sidebar

`⌥⌘R` opens pages that follow the focused pane. It starts with Files (`⌥⌘F`); the `+` menu adds Changes, Steps, Session info, Terminals and Board.

### Settings

`⌘,` opens themes, fonts, colors you set one by one, notifications, the app icon and more. Your Ghostty config is read as it is. Workspaces can be colored, pinned and grouped, and Korean, Japanese and Chinese input compose in place.

The full list is in [docs/features.md](docs/features.md).

## First five minutes

1. On first launch Bratty offers the Claude Code hooks, and the Codex hooks if Codex is installed. **Show the exact change** shows the diff. Codex asks once to trust them: choose **Trust all and continue**.
2. Run `claude` or `codex` in the pane and give it a task. The sidebar row shows a spinner.
3. Press `⌘N` for a second workspace and keep working. When the first agent needs you, `⇧⌘J` takes you there.
4. Split with `⌘D`, open a tab with `⌘T`, search past sessions with `⇧⌘H`.
5. Quit and open Bratty again. Your workspaces and sessions come back.

Coming from cmux? Bratty offers to [bring over your setup](docs/guide/from-cmux.md).

## The `bratty` command

`bratty` is on the `PATH` in every Bratty pane.

```sh
# Every workspace and pane, with each agent's state
bratty list --json

# Start a Codex review in the background; it prints the new pane's id
bratty new-workspace --background --cwd . --cmd "codex 'Review the diff. Write your findings to .review.md.'"
# Wait for it, using that id
bratty wait <pane> --until done --timeout 1800

# Post a notification from a script
bratty notify --title "Build" "done"
```

More in [the CLI guide](docs/guide/cli.md) and [docs/agents.md](docs/agents.md).

## Shortcuts

A `keybind` line in your Ghostty config overrides these.

| to do this | press |
|---|---|
| new workspace | `⌘N` |
| split right / down | `⌘D` / `⇧⌘D` |
| new tab | `⌘T` |
| close a tab / a workspace | `⌘W` / `⇧⌘W` |
| switch tab | `⇧⌘[` / `⇧⌘]` |
| switch workspace | `⌘1` to `⌘9`, `⌃⌘[` / `⌃⌘]` |
| move between panes | `⌘[` / `⌘]` |
| zoom the focused pane | `⇧⌘↩` |
| jump to the agent that needs you | `⇧⌘J` |
| search past sessions | `⇧⌘H` |
| copy the last reply as markdown | `⌥⌘C` |
| find in scrollback | `⌘F` |
| new browser tab | `⌥⌘B` |
| show or hide Files | `⌥⌘F` |
| show or hide the right sidebar | `⌥⌘R` |
| Dashboard | `⇧⌘O` |
| toggle the sidebar | `⌃⌘S` |
| Settings | `⌘,` |

All of them: [docs/guide/shortcuts.md](docs/guide/shortcuts.md).

## Privacy

Bratty has no telemetry, no crash reporting and no background update check. The network is used by what you do: Check for Updates reads this repository's latest release, browser tabs load the pages you open, the Files page and tmux rows talk to your `ssh` host, git fetch, pull and push run when you ask (or every 15 minutes if you turn that on), and the programs you run do what they do. Every file Bratty writes, and how to remove it, is listed in [Privacy and files on disk](docs/guide/privacy.md).

## Limits

- Apple silicon and macOS 26 or later only. No Intel, Linux or Windows.
- Microsoft sign-in and Microsoft 365 pages open outside Bratty.
- No Chrome Web Store downloads, no .crx, no native messaging. Some Chrome extensions will not work.
- tmux sessions are listed for this Mac only, not for `ssh` hosts.
- While a host's browser tab is open, other programs on this Mac can use the same connection.
- Edit, remove and undo of a sent prompt work with Claude Code only.

## Build from source

You need an Apple silicon Mac on macOS 26 or later with a full Xcode (Swift 6.2 tools or newer).

```sh
git clone https://github.com/w159/bratty.git
cd bratty
scripts/bootstrap.sh     # fetches the pinned Ghostty and Zig, builds GhosttyKit
App/scripts/bundle.sh    # builds App/build/Bratty.app
```

Tests and the ground rules are in [CONTRIBUTING.md](CONTRIBUTING.md). Report security issues as described in [SECURITY.md](SECURITY.md). The name, mark and colours are in [the brand guide](docs/brand.md).

## Credits

Bratty began as a fork of an MIT-licensed project by Soohwan Kim (see [LICENSE](LICENSE)) and is now developed independently. It is built on [Ghostty](https://github.com/ghostty-org/ghostty), and the layout idea comes from [cmux](https://github.com/manaflow-ai/cmux).

## License

MIT, see [LICENSE](LICENSE). Third-party licenses are in [THIRD_PARTY_NOTICES](App/THIRD_PARTY_NOTICES.md). Bratty is not affiliated with cmux, Ghostty, Anthropic or OpenAI.
