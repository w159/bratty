# Changelog (w159/lmux fork)

Changes made in this fork, newest first. Upstream history is in the git log.

## 0.4.0 (2026-12-21)

- Remote files: an image opens as a read-only picture in the editor tab (decoded by ImageIO, 25 MB and 4096 pixel limits, first frame only, no SVG or PDF) instead of "not a UTF-8 text file"; the markdown preview shows images that are paths on the same host (12 per document, never a URL); `lmux-apptest --images` checks that Kitty graphics draw in a pane and survive the idle release (iTerm2 and Sixel images remain unsupported).
- Build: LmuxTokens, lmux (app entry) and lmux-cli now build in the Swift 6 language mode (`lmux-cli` keeps its exit status in a `Mutex`). LmuxTerminal, LmuxUI, lmux-imetest and lmux-apptest stay on Swift 5 mode (`App/Package.swift`). Compiler warnings in the clean build are fixed where the fix changes no behavior.
- Power: redraw caps in the renderer thread (`ghostty_surface_set_draw_interval`, scripts/ghostty.patch). A pane that is not the focused pane draws at most 4 times a second, and every pane draws at most once a second while lmux is in the background, in Low Power Mode or hot, so a background pane updates about once a second. The last state is always drawn when the interval ends. The focused pane of the active app is not capped, and typing, pasting, scrolling and clicking in a pane lift the cap at once (for the next second), and so does a focus change or resize. A pane created while lmux is relaxed starts capped.
- Power: the row tick looks at a pane's process again when its title or directory changed, not only its foreground group (`exec vim`).
- Apple silicon only; requires macOS 26 or later. bootstrap.sh refuses Intel, the app fails to compile off arm64, the Info.plist sets LSRequiresNativeExecution and LSMinimumSystemVersion 26.0 and drops NSSupportsAutomaticGraphicsSwitching, release/check.sh fails unless every binary is exactly arm64, the updater refuses on a non-arm64 host, and the packages use swift-tools-version 6.2 with `.macOS(.v26)`.

- CLI: `lmux read PANE [--lines N]`, `lmux turns PANE [--all]`, `lmux reply PANE [--turn N] [--max-chars N]` and `lmux history search QUERY [--limit N]` let an agent read another pane's output, its past turns and replies, and past sessions with bounded output (each takes `--json`); these four now follow the rule `send` has: a valid pane token is served (and may read any pane), a caller outside a pane is refused unless `allowExternalSend` is on, and `reply` leaves the clipboard alone.
- CLI: `lmux wait --until finished` returns when a shell command finishes after your last Return (`finished exit N`; `--json` adds `exit` and `durationMs`; the CLI exits 0). `lmux split [--pane ID] [--dir right|down|left|up] [--cmd CMD] [--background]`, `lmux close PANE [--force]`, `lmux focus PANE` and `lmux rename PANE TITLE` drive the layout; acting on another pane follows the `send` gates (`split` included), and `close` refuses a pane whose agent runs or needs input without `--force`. New panes get `LMUX_WORKSPACE_ID` next to `LMUX_PANE_ID`.
- CLI: `lmux list --pane ID` returns one pane's row; `list --json` and `wait --json` print compact JSON, `--pretty` restores indentation.
- CLI: `lmux list --json` rows add `contextTokens`, `model`, `exit` and `exitAgeSeconds` when known. The context size also refreshes when a turn ends, and every new pane (tab, forked session, restored pane) gets `LMUX_WORKSPACE_ID`.
- CLI: `lmux wait --max-chars N` cuts the printed reply (`...[cut, M chars total]`, JSON `replyChars`); without `--timeout`, `$LMUX_WAIT_TIMEOUT` or 3600 seconds applies; `settled` (the default) is now documented.
- `lmux wait` withholds the reply text from callers outside lmux unless `allowExternalSend` is on (`--json` shows `"replyWithheld":true`).
- Settings: new toggle "Allow agents to type into other panes" (`allowCrossPaneSend`).
- Settings: "Background redraw rate" (Full rate everywhere, Balanced, Maximum saving; default Balanced = today's 250 ms / 1 s). Open panes follow at once.
- Settings: "Hide secrets from panes" (off by default) with a "Keep" list (default `ANTHROPIC_API_KEY`): new panes get empty values for KEY, SECRET, TOKEN, PASSWORD, PASSWD, CREDENTIAL(S) variables.
- Settings: "Report as Ghostty to local panes" (off by default): no forced `term = xterm-256color`; ssh workspace tabs and splits type `TERM=xterm-256color ssh ...`.
- Settings: "Context warning: warn at" (Off, 100k, 150k, 200k, 500k): the sidebar's context size changes color from that size up.
- Sidebar: a Claude pane shows its context size ("142k ctx").
- Claude Code: any `permission_mode` is accepted, not only a fixed list.
- Updates: the update prompt names the agents still running and defaults to Later.
- Fix: the pane snapshot skips a layer whose contents are not an IOSurface instead of casting it unchecked.
- CLI: `lmux send` accepts `\e` and `\xHH` (01 to 7f), `--paste` (one bracketed paste, a trailing newline becomes one Return) and `--json` (`{"ok":true,"state":...}`). `lmux --help` and `lmux --version` exit 0.
- Docs: agent guide, llms.txt and llms-full.txt no longer say lmux makes no network calls or has no update check or browser; they describe the in-app updater, the browser tab and ssh files, and install and link to this fork. docs/agents.md covers the new flags and the socket protocol.
- skills/lmux/SKILL.md rewritten for the fork and the new flags; `.claude-plugin/plugin.json` makes the repository installable as a Claude Code plugin.
- Help menu: Keyboard Shortcuts opens this repository's README and Report an Issue opens its new-issue page.
- `scripts/test-local.sh` prints a SKIP line when `scripts/build-docs.py` is absent.

## 0.3.3 (2026-12-16)

- New tabs and splits in an ssh workspace connect to the same host; New Local Tab opens a local shell; a Settings toggle turns it off.

## 0.3.2 (2026-12-16)

- Releases are notarized and stapled, so macOS opens a downloaded lmux without the `xattr` step.

## 0.3.1 (2026-12-16)

- App icon: dark purple by default; Settings has an App Icon grid with six icons that sets the Dock icon while lmux runs.
- README rewritten for this fork: what the fork adds, install with the updater, shortcuts, privacy; upstream benchmark tables and first-person text removed.

- README: download, release and star links point at `w159/lmux`; Homebrew instructions and the language bar are gone; the twelve translated READMEs are removed; the network FAQ answer matches the app.

## 0.3.0 (2026-12-16)

First release of the fork.

- Remote file editor: double-click or Edit in Remote Files opens the file in a tab, saves back to the server, with a markdown preview.
- Browser tab (WebKit) from the titlebar globe button or Option-Command-B.
- Check for Updates: installs newer releases of `w159/lmux` after checking SHA-256, code signature and Developer ID team.
- Version 0.3.0 in `App/scripts/bundle.sh`.

- Settings: a Colors list sets app and terminal colors by hand (sidebar background included). Sidebar: right-click a workspace to set its color, pin it, or put it in a collapsible group.

### 2026-12-16

- Remote Files opens by itself for ssh panes, collapses to a rail, and its columns line up and resize.
- The row menu shows colors as a 3 by 3 grid and icons as a 6 by 6 grid.

- Sidebar rows: nine base colors and a custom color picker, an icon per row (SF Symbols), the folder as the default title, a last-activity line with glyphs, state glyphs, and a filled, ringed active row.
- Panes default to `TERM=xterm-256color` so `ssh` sessions keep colors on hosts without Ghostty's terminfo entry.

- Added `AGENTS.md` and `CLAUDE.md` with a strict fork-only git rule: commits, branches and
  tags go only to `w159/lmux`; `sooftware/lmux` is read-only; no pull requests, issues or
  comments on any other repository.
- Local git guard for this checkout: the push URL of `upstream` is disabled,
  `remote.pushDefault` is `origin`, and `gh` defaults to `w159/lmux`. The setup commands are in
  `AGENTS.md` because git config does not travel with a clone.
