<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/logo-dark.svg">
    <img src="assets/logo.svg" alt="lmux" width="240">
  </picture>
</p>

<h3 align="center">light mux.</h3>

<p align="center">
  A light, native macOS terminal for living in Claude Code and Codex all day.
</p>


<p align="center">
  <a href="https://github.com/w159/lmux/releases/latest/download/lmux-arm64.dmg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="assets/download-macos-dark.svg">
      <img src="assets/download-macos.svg" alt="Download app for macOS" width="146" height="60">
    </picture>
  </a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-26%2B-2E3440?logo=apple&logoColor=white" alt="macOS 26+">
  <img src="https://img.shields.io/badge/built%20on-libghostty-5E81AC" alt="built on libghostty">
  <a href="https://github.com/w159/lmux/releases/latest"><img src="https://img.shields.io/github/v/release/w159/lmux?label=release&color=88C0D0" alt="latest release"></a>
  <img src="https://img.shields.io/badge/license-MIT-A3BE8C" alt="MIT">
</p>

---

lmux is a native macOS terminal multiplexer built on libghostty: workspaces in a sidebar, splits and tabs in each one, and status for the Claude Code and Codex sessions running in them. This repository is a fork that adds manual color control, richer sidebar rows, SSH file tools, a browser tab and a built-in updater.

## What this fork adds

- **Colors you set yourself.**<br>
  Settings has a Colors list for the app (sidebar background, text, accents, borders) and for the terminal (background, foreground, cursor, selection and the 16 ANSI colors). Each color has its own reset, and the 26 themes still work as a starting point.

- **Sidebar rows that say more.**<br>
  A row is titled with its folder, shows the last input or output on a second line, and carries a glyph for what is happening (working, needs input, done, failed). Right-click a row to give it one of nine colors or a custom one, pick an icon from a grid of SF Symbols, pin it to the top, or put it in a collapsible group. The active row is filled with its color; inactive rows are tinted.

- **SSH that looks and works right.**<br>
  Panes start with `TERM=xterm-256color`, so remote shells have color without a terminfo entry on the host. When the focused pane runs `ssh`, a Remote Files panel opens beside it and reuses that login (OpenSSH connection sharing), so there is no second password prompt. New tabs and splits opened from an ssh pane connect to the same host. Browse, rename, delete, make folders, download, and upload by drag and drop or from the context menu. The panel collapses to a rail and `⌥⌘F` toggles it.

- **Edit remote files in a tab.**<br>
  Double-click a file in Remote Files, or right-click it and choose Edit, to open it in a tab next to the terminal. `⌘S` saves back to the host through a temporary file, so a failed upload leaves the original as it was. Markdown files get an Edit / Split / Preview switch. Line endings and file mode are kept.

- **A browser tab.**<br>
  The globe button at the right of a pane's tab bar opens a WebKit browser tab in that pane, and `⌥⌘B` opens one in the focused pane. It is meant for docs and local dev servers (`http://localhost` works). Only `http` and `https` pages load, and camera, microphone and location requests are denied.

- **A darker icon, and a choice of icons.**<br>
  The app icon is dark purple. Settings has an App Icon grid with five more (the original white, graphite, midnight, forest and ember) that change the Dock icon while lmux runs.

- **Updates from this repository.**<br>
  **lmux, Check for Updates...** reads the latest release here and installs it after checking its SHA-256, its code signature and that it was signed by the same Developer ID team as the running app. Nothing is checked in the background.

## What it already did

- **Know which agent needs you.** Status comes from Claude Code's hooks and from Codex: running, needs you, done or failed. There is a ring on the pane, a glyph on the row and one notification per event; `⇧⌘J` jumps to whoever is waiting.

  <img src="assets/gifs/needs-input.gif" alt="Five workspaces in the sidebar; two agents stop on a permission prompt, their rows get a badge and the pane a ring, and ⇧⌘J jumps to each one" width="700">

- **Take back a prompt.** Hover a turn and press `×` to rewind Claude to just before it, or `✎` to get the prompt back for editing. `⌘Z` undoes the prompt you just sent.
- **Everything comes back.** After a quit, an update or a reboot, the same workspaces, splits and folders return, and Claude Code and Codex sessions resume. History (`⇧⌘H`) finds closed sessions.
- **cmux import.** One click brings over a cmux theme, fonts, shortcuts and open workspaces.
- **CJK input.** Korean, Japanese and Chinese input methods compose in place, and wide characters take exactly two cells.
- **Never wraps `claude` or `codex`.** lmux listens through hooks and the files the agents already write, so they behave the same with or without it.

The full list is in [docs/features.md](docs/features.md). Changes made in this fork are in [docs/CHANGELOG.md](docs/CHANGELOG.md).

## Installation

Download [lmux-arm64.dmg](https://github.com/w159/lmux/releases/latest/download/lmux-arm64.dmg), open it and drag lmux.app to Applications. Older versions and the zip are on [Releases](https://github.com/w159/lmux/releases). It needs macOS 26 or later on Apple silicon (Intel Macs are not supported).

Releases are signed with a Developer ID and notarized by Apple. After the first install, **lmux, Check for Updates...** installs newer releases.

To build from source, run `scripts/bootstrap.sh` once and then `App/scripts/bundle.sh`. Details are in [App/README.md](App/README.md).

## Usage

On first launch lmux offers to install a few Claude Code hooks, and Codex hooks if the Codex CLI is present. It shows the exact diff before changing anything, and the app works without them; you only lose agent status.

These are the default shortcuts. A `keybind` line in your Ghostty config overrides them, and the menus show whatever is bound.

| to do this                                    | press                                            |
|-----------------------------------------------|--------------------------------------------------|
| new workspace                                 | `⌘N`                                             |
| split right / down                            | `⌘D` / `⇧⌘D`                                     |
| close a tab / a workspace                     | `⌘W` / `⇧⌘W`, or `×` on a hovered row            |
| new tab in the pane                           | `⌘T`                                             |
| switch tab                                    | `⇧⌘[` / `⇧⌘]`, `⌃1`–`⌃8`, `⌃9` for the last      |
| switch workspace                              | `⌘1`–`⌘8`, `⌘9` for the last, `⌃⌘[` / `⌃⌘]`     |
| reorder workspaces                            | drag a row                                       |
| move between panes                            | `⌘[` / `⌘]`                                      |
| zoom the focused pane (hide the rest)         | `⇧⌘↩`                                            |
| jump to the agent that needs you              | `⇧⌘J`                                            |
| latest unread / recent notifications          | `⇧⌘U` / click the bell                           |
| reset a row's status by hand                  | right-click it, then **Clear Status**            |
| search past sessions                          | `⇧⌘H`                                            |
| copy / edit & resend / remove a turn          | hover it, then `⧉` / `✎` / `×`                   |
| copy the last reply as markdown               | `⌥⌘C`                                            |
| undo the prompt you just sent                 | `⌘Z` while the "Sent to …" toast is up          |
| find in scrollback                            | `⌘F`                                             |
| toggle the sidebar                            | `⌃⌘S`                                            |
| color, icon, pin or group a workspace        | right-click its row                              |
| show or hide Remote Files (ssh panes)         | `⌥⌘F`                                            |
| edit a remote file                            | double-click it in Remote Files; `⌘S` saves      |
| new browser tab                               | `⌥⌘B`, or the globe button on a pane's tab bar   |
| new project, coding agent, terminal or SSH   | `+`, or right-click empty sidebar space          |
| check for updates                             | **lmux, Check for Updates...**                   |
| theme, font and the rest                      | `⌘,`                                             |

## Privacy

There is no telemetry, no crash reporting and no background network activity. lmux uses the network only when you ask: Check for Updates reads this repository's latest release, a browser tab loads the pages you open, and Remote Files talks to the host your pane is already connected to. What lmux writes to disk, and how to remove it, is listed in [docs/features.md](docs/features.md).

## Development

- Tests: `cd Core && swift test`, and `App/scripts/apptest.sh --quick` for the headless app checks. See [CONTRIBUTING.md](CONTRIBUTING.md).
- Idle cost matters: nothing should run on a timer when no pane is changing.
- No code from cmux (GPL) goes into this repository.

## Acknowledgements

- lmux was created by Soohwan Kim; this fork builds on that work under the MIT license
- [Ghostty](https://github.com/ghostty-org/ghostty) and libghostty, for the terminal itself
- [cmux](https://github.com/manaflow-ai/cmux), for the idea and the layout

<sub>MIT. Not affiliated with cmux, Ghostty, Anthropic or OpenAI; their names are used only to describe what lmux works with. Third-party licenses are in <a href="App/THIRD_PARTY_NOTICES.md">THIRD_PARTY_NOTICES</a>, also shipped inside lmux.app.</sub>
