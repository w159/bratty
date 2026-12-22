# Bratty agent guide

You're an agent helping someone set up Bratty. This file is everything you need, in one place. Human docs: [README](https://github.com/w159/bratty#readme) and [docs/features.md](https://github.com/w159/bratty/blob/main/docs/features.md).

Walk the person through it step by step. Ask before changing any file, show them each command before you run it, and let them click the buttons in Bratty themselves.

## What Bratty is

- A light, native macOS terminal for living in Claude Code and Codex all day. Built on libghostty.
- One window: a sidebar of **workspaces** (like tabs), each holding one or more **panes** (splits in any direction).
- It shows each agent's state per pane (running, needs you, done, failed), lets the user take back a Claude Code turn, and resumes every Claude Code and Codex session after a relaunch.
- It never wraps `claude` or `codex`. It listens to their hooks and reads the files they already write. `✎`, `×` and `⌘Z` drive Claude Code's own rewind menu in the running `claude`; Bratty never edits a transcript.
- No telemetry, no crash reports and no background network activity. Bratty uses the network only when the user asks (browser tabs, `ssh`, git fetch, pull and push; fetch every 15 minutes only if turned on in the Dashboard): **Check for Updates...** reads this repository's latest release, a browser tab loads the pages the user opens, and Remote Files talks to the host a pane is already connected to over ssh.

## Requirements

- macOS 26 or later, Apple silicon. Check with `sw_vers -productVersion` and `uname -m` (must print `arm64`).
- Not for Linux or Windows.

## Install

Download the .dmg from https://github.com/w159/bratty/releases/latest/download/bratty-arm64.dmg (older versions: https://github.com/w159/bratty/releases) and drag Bratty.app to Applications. Inside any Bratty pane, `bratty` is always on `PATH`.

Update with **Bratty, Check for Updates...** (the user starts it). Quitting for an update loses nothing: workspaces, splits, folders and agent sessions come back.

## First launch (the user clicks; you explain)

1. **cmux import** (only if cmux is installed): a sheet lists what it found and offers **Bring over my cmux setup**. It imports theme, fonts, shortcuts, appearance, notifications and open workspaces with their Claude Code / Codex sessions. Nothing changes in cmux's files. **Undo Import** reverts it until Bratty quits. Not imported: browser panes, SSH/remote workspaces, custom commands, command palette, sidebar extras (ports, PRs, logs, progress).
2. **Claude Code hooks**: Bratty offers to add hooks to `~/.claude/settings.json`. **Show the exact change** shows the diff (it only adds lines). Recommend yes: without hooks there's no agent status. The hooks do nothing outside an Bratty pane.
3. **Codex hooks** (only if Codex is installed): same, in `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`). Then the next time `codex` starts it shows "Hooks need review": the user must choose **Trust all and continue**.

All of these stay available later: the Bratty app menu (Import from cmux…, Install / Uninstall Claude Code Hooks…, Install / Uninstall Codex Hooks…) and Settings (`⌘,`) → General.

## Verify it works

Ask the user to run `claude` in an Bratty pane and send a prompt. The sidebar row should show a spinner, then a check when done. Inside the pane, `bratty list` prints workspaces and panes with each pane's state (`idle`, `running`, `needs input`, `done`, `failed`).

## Daily shortcuts

| action | keys |
|---|---|
| new workspace | `⌘N` |
| split right / down | `⌘D` / `⇧⌘D` |
| new tab / close tab / close workspace | `⌘T` / `⌘W` / `⇧⌘W` |
| switch tab / workspace | `⇧⌘[` `⇧⌘]` / `⌘1` to `⌘9`, `⌃⌘[` `⌃⌘]` |
| move between panes | `⌘[` / `⌘]` |
| zoom focused pane | `⇧⌘↩` |
| jump to the agent that needs you | `⇧⌘J` |
| latest unread | `⇧⌘U` |
| History (search past sessions) | `⇧⌘H` |
| Dashboard | `⇧⌘O` |
| right sidebar / its Files page | `⌥⌘R` / `⌥⌘F` |
| copy / edit & resend / remove a turn | hover it, then `⧉` / `✎` / `×` |
| copy last reply as markdown | `⌥⌘C` |
| undo the prompt just sent | `⌘Z` while the "Sent to …" toast is up |
| find in scrollback | `⌘F` |
| toggle sidebar | `⌃⌘S` |
| Settings | `⌘,` |

`✎`, `×` and `⌘Z` undo are Claude Code only.

## Configuration

- Bratty reads the user's Ghostty config as is: `~/.config/ghostty/config` (also `config.ghostty`, and `~/Library/Application Support/com.mitchellh.ghostty/config`). Themes, fonts, `keybind`, colors and padding work as in Ghostty.
- Bratty's own file, `~/.config/bratty/config` (Ghostty syntax), is loaded last and wins. Settings writes theme, font and size there.
- Defaults when unset: `theme = light:Nord Light,dark:Nord`, window padding 14 x 10, `minimum-contrast = 2` (unreadable text drawn black or white), no dimming of unfocused splits. Font: JetBrains Mono, or D2Coding on Korean systems.
- New workspaces start in home, or in `working-directory` if set. To inherit the focused pane's folder: `working-directory = inherit` or `window-inherit-working-directory = true`. Splits inherit their pane's folder unless `split-inherit-working-directory = false`.
- A `keybind` overrides Bratty's defaults. Ghostty actions map onto bratty: `new_window` = new workspace, `new_split:right|down`, `close_surface` = close tab, `close_window` = close workspace, `goto_tab:N`, `next_tab`, `previous_tab`, `goto_split:next|previous`, `toggle_split_zoom`.
- Other settings (about ten) are in Settings and stored in `~/Library/Application Support/bratty/settings.plist`: appearance, sidebar matches terminal background, notification sound, Dock badge, ring on a pane that needs you, reminder delay (default 3 minutes), reminder notification, ask before quitting, restore terminal output after relaunch, allow other apps to send input.

## CLI

The commands, flags, JSON fields, exit codes and the socket protocol are in [docs/agents.md](https://github.com/w159/bratty/blob/main/docs/agents.md). Short version: `bratty list --json --pane $BRATTY_PANE_ID`, `bratty send --paste`, `bratty wait ID --until done --timeout S --max-chars N`, `bratty new-workspace --background --cmd CMD`, `bratty notify`. Always pass `--timeout` to `wait`.

- From inside a pane, `send` may only target that same pane. Lift with `defaults write io.github.w159.bratty allowCrossPaneSend -bool true`.
- From outside Bratty, `send` and `new-workspace --cmd` are refused unless Settings -> General -> **Allow other apps to send input to bratty** is on (`defaults write io.github.w159.bratty allowExternalSend -bool true`). Don't turn it on unless the user needs it.
- Any agent can show its status with OSC 7501 (`printf '\e]7501;state=blocked:app=my-agent\e\\'`, printed by `my-agent` itself); see the OSC 7501 section of docs/agents.md.

## Troubleshooting

- **Claude's prompt is a dark band on a light theme**: in Claude Code run `/theme` and pick Auto.
- **The sidebar never updates for a `claude`**: hooks are usually in the wrong folder. If `CLAUDE_CONFIG_DIR` is exported in the shell rc, Bratty (opened from the Dock) installed into `~/.claude`. The pane shows a card after ~10 s with **Install There…** / **Choose Folder…**. A `claude` started before the hooks were installed needs a restart. A `claude` inside `script`, tmux or screen shows no state: run it directly in the pane.
- **Codex shows nothing**: the hooks weren't trusted. Restart `codex` and choose **Trust all and continue**. Inside ssh or tmux, status comes only through hooks.
- **A row is stuck**: right-click it → **Clear Status**.
- **macOS asks Bratty for Accessibility, Screen Recording…**: it's for a program run in the pane (programs borrow the terminal's identity). Bratty needs none for itself. If it keeps asking although allowed (after a dev build): `tccutil reset Accessibility io.github.w159.bratty` or `tccutil reset ScreenCapture io.github.w159.bratty`, then allow once.
- **`bratty: Bratty is not running`**: open Bratty first.

## Files Bratty writes

- `~/Library/Application Support/bratty/` (0700): `layout.json`, `settings.plist`, `sessions.db` (History index), `archive/`, `forgotten/` (backups from older versions' Forget, deleted after 7 days), `hooks-pristine/`, `scrollback/` (between quit and relaunch), sockets.
- `~/.config/bratty/config`, `~/Library/Preferences/io.github.w159.bratty.plist`, temporary pasted images (`bratty-paste` in the temp folder, removed after a day).
- Hooks in `~/.claude/settings.json` and `~/.codex/hooks.json`.

## Uninstall

1. In bratty: **Uninstall Claude Code Hooks…** and **Uninstall Codex Hooks…** (restores the files exactly if unedited).
2. Move Bratty.app to the Trash.
3. `rm -rf ~/Library/Application\ Support/bratty ~/.config/bratty` and `defaults delete io.github.w159.bratty`.

## Links

- Docs: https://github.com/w159/bratty#readme
- Source and issues: https://github.com/w159/bratty (Bratty began as a fork of an MIT-licensed project by Soohwan Kim, see LICENSE)
