# Changelog

Newest first. Versions up to 0.5.0 were released as lmux; earlier history is in the git log.

## 1.0.0 (2026-12-22)

- The project is now Bratty, an independent app. The app is Bratty.app, the command is `bratty`, the bundle id is `io.github.w159.bratty`, and releases come from `w159/bratty`.
- lmux 0.5.0 cannot update itself to Bratty: install Bratty once by hand.
- At its first start, when it has no state of its own, Bratty copies `~/Library/Application Support/lmux`, `~/.config/lmux/config` and the preferences of `dev.lmux.app`. If lmux is running, it asks you to quit it or to start without copying. A failed or interrupted copy is tried again at the next start. Sockets, and files over 200 MB other than the History index, are left out. Nothing of lmux's is moved or deleted.
- Installing hooks, the skill or the pi extension replaces what lmux installed; uninstalling removes it. Until then, lmux's hooks and the `lmux` command keep working inside Bratty's panes.
- New mark, wordmark, app icon and brand guide ([docs/brand.md](brand.md)). Icon choices: Aubergine (default), Graphite, Midnight, Forest, Ember and Blush. A saved choice that no longer exists becomes Aubergine.
- New About window. Its mark winks once when the window opens or when you click it, never with Reduce Motion or in Low Power Mode.
- The accent color is now raspberry. Your own colors in Settings > Colors still win.
- Fixed: a link from an ssh session no longer opens on this Mac's network when the session has no shared connection; the tab offers "Connect Through <host>" or "Open on This Mac".
- Fixed: links in the markdown preview of a remote file open through that host.
- Added: the browser button and New Browser Tab in an ssh pane open a tab through the host.
- Added: Settings > Browser shows whether the current pane's ssh session is shared.
- Fixed: a host tab now says when the server refuses forwarding, instead of loading without end.
- Fixed: a link clicked in a local tmux pane running ssh opens through that host.
- Fixed: background ssh connections left by a crash are ended at the next start.
- Tabs that go through a host have no force-click link previews and no browser extensions, so neither loads anything outside the host.
- A link clicked in a split tmux window opens only if all its panes lead to the same place; otherwise the tab asks.
- A page's own request for a new localhost port still asks after "Connect Through".
- Turning "Send a host tab's traffic through the host" on takes effect at once.

## 0.5.0 (2026-12-21)

- Settings > Agents: a table at the top compares claude, codex, omp and pi (MCP servers, skills, custom agents, command hooks, plugins), with Copy to and Replace in. Sync also copies custom agents and command hooks, changes a setting in any of the four, and has "Replace existing" (off by default). pi packages (by pi's CLI) and claude, codex and omp marketplaces can be managed.
- Settings > Agents now changes things: install, uninstall, update, enable and disable plugins (codex plugins have no update; refresh their marketplace); add, edit and remove MCP servers; change single settings; create, copy and remove custom agents; add, update and remove skills; add, copy and remove command hooks. Each change is shown before it runs or is written. Newly installed agents appear without a restart.
- The hook installer no longer writes a settings file that lives in an osprey checkout.
- Settings > Browser: "Open links from ssh sessions in lmux, through the host" (on by default). Off, those links follow "Open links in", and a localhost link then means this Mac.
- Fix: the Sync and agent lists in Settings > Agents keep a usable height in the Settings window.
- Known limits: ssh inside a local tmux is not detected; tmux sessions on ssh hosts are not shown; lmux adds LMUX_PANE_ID to a running tmux server's update-environment; Microsoft sites open outside lmux.
- Browser: the globe button moved from the titlebar to each pane's tab strip and opens the tab in that pane.
- Launcher: the + button and a right-click on empty sidebar space offer New Project, New Coding Agent (claude, codex, omp, pi; installed only), New Terminal, New SSH Host, and tmux sessions no workspace owns.
- Settings: a window with a section list, including new Browser and Agents sections.
- Links clicked in an ssh pane open in an lmux browser tab that goes through that host, including its localhost, over the pane's existing connection. Setting "Send a host tab's traffic through the host"; off, only localhost links use the host.
- Host tabs: a page or redirect asks before a new localhost port is forwarded, and WebRTC peer connections are off.
- Microsoft sign-in and Microsoft 365 links always open outside lmux; new settings for where other links open and for more sites that never open in lmux.
- "Open in Edge" and "Open in ego lite" in the browser tab's menus and the View menu.
- Added: the sidebar shows a workspace's tmux sessions ("tmux: 2 sessions, 5 panes, 1 done"), with Watch (read-only) and Attach. Watch keeps the window size while another client is attached; as the only client it resizes the window to the watching pane. Setting "Show tmux sessions", on by default.
- Changed: lmux adds LMUX_PANE_ID to the update-environment option of running tmux servers.
- Claude Code hooks now include Interrupt, PreCompact, PostCompact and PostModelSwitch; Codex hooks include PreCompact and PostCompact.
- lmux offers to update installed hooks when a release listens to more events.
- Install lmux Skill (Claude Code, Codex) and Install pi Extension, each with uninstall.
- The sidebar shows "compacting" while an agent compacts its context.
- Browser extensions (Apple WKWebExtension), off by default: install from a folder or zip with consent, on/off and Remove in Settings.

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
