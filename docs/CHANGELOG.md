# Changelog

Newest first. Versions up to 0.5.0 were released under the app's earlier name; earlier history is in the git log.

## 2.0.2 (2026-12-30)

- Fixed: once the Dashboard had been opened, every new title or tool call of an agent recalculated its whole Overview or Activity page, also with the Dashboard closed. With several agents working, that kept the app busy until it was restarted. New titles and tool calls no longer recalculate those figures and lists, and a closed Dashboard does not draw them; both pages start at the top when it opens again.
- Fixed: the `bratty` skill carried a name with a capital letter, which agents warn about. **Install Bratty Skill for Claude Code…** and **for Codex…** in the Bratty menu update an installed copy.

## 2.0.1 (2026-12-29)

### Dashboard

- You can work inside the Dashboard. The navigation lists the open workspaces under **Open**; picking one, opening a project, starting an agent, resuming a session or Go to shows its terminals right there, with tabs, splits and the right sidebar. The main window keeps the same workspace; the terminals are in whichever of the two windows you use.
- Projects: **Folders and Rules...** leaves out folders by name (`_archive`, `*-old`), by path (`Agentic/_archive`, `Web/**/old`) or by a regular expression (`/backup|legacy/`), and sets how many folders deep to look. **Remove from List** takes a repository off the list for good, without touching its files; it replaces Hide, and Folders and Rules puts it back.
- Tasks shows the to-do list of every open agent as it works, with its subagents and background commands. Agents outside Bratty show too while they write their session. Your own tasks are on the right sidebar's Board page.
- Overview and Activity include omp and pi: sessions, turns, tokens and models. Agents that finished or are idle are no longer listed as working, and an omp or pi pane is no longer called Claude. Tokens read from the cache are shown next to the count. Activity lists every session, not only the newest 500, and both pages refresh while the window is open.
- Fixed: prompts of newer Codex versions were not counted as turns.
- `⌘W` in the Dashboard closes the Dashboard when it shows no terminal. It closed a pane of the main window behind it.

### Agent Setup

- What a cell shows is what a click can do. A cell that cannot be filled shows a dash and says why; a skill an agent reads from another agent's folder is marked as such. No more "already there" for something shown as missing, or "nothing to change" for something shown as there.
- Fixed: skills and agents could not be removed from an agent whose whole folder is linked into the library when the library's list leaves that agent out (often pi).
- Fixed: plugins omp installed from a marketplace were missing. A plugin can be copied to another agent that knows its marketplace.
- Fixed: a dangling link kept a skill from being added; the same agent in Codex's format counted as different; two hooks with hidden commands could share one row; Undo did not bring back an item the library had linked.
- A change confirmed in a sheet no longer fails because a running agent rewrote its file in the meantime.

### History and right sidebar

- History lists and searches omp and pi sessions and resumes them with their own CLI.
- Session info, Steps, Terminals and Board work for omp and pi panes, and for Claude Code without its hooks.
- Session info counts the usage pi records outside its replies, tells 1 hour cache writes apart, and shows pi's nested tool calls and renamed subagents.
- A workspace's right sidebar starts with the Files tab only; the `+` menu opens the others. The six tabs 1.1.0 opened by itself go back to Files; a set you changed stays.
- The right sidebar stays closed during an ssh session however you close it. The titlebar button, the Right Sidebar menu item and Hide Right Sidebar in the sidebar's menu let it open again by itself.
- Files over ssh: Download to Downloads and Download To... take folders, and several files and folders at once. Symbolic links inside a folder are skipped.
- Files over ssh: Delete removes a folder with everything in it. It used to fail unless the folder was empty. The question says how many items are inside, a running delete can be cancelled, and a folder left partly deleted is reported as such.

## 1.1.0 (2026-12-22)

### Agent Setup

- One list of skills, agents, hooks, MCP servers, plugins and settings keys across claude, codex, omp and pi, with a column per agent, counts, search, filters and bulk Turn On, Turn Off, Copy to and Remove. It replaces the manager and sync views in Settings > Agents, which now has a button that opens it.
- A library: one folder of skills and agents linked into each agent, with Review and Sync and Clean Up Missing Entries. It lives in `~/.config/bratty/library` (`library.json`), or in a folder you choose.
- Bratty does not adopt a folder because agent homes link into it, and writes nothing there until you choose it. **Move the library into Bratty** copies such a folder (or a chosen osprey checkout) and points the links at the copy; the old folder is left as it is.
- Items can be edited in place (files, MCP command or URL, hooks). A broken JSON or TOML file is not saved.
- MCP servers for claude and codex can be written by editing the file (`~/.claude.json` for claude), not only through their CLIs.
- Turning off a linked skill never deletes a real folder.
- Adding an agent to the library stops if the file changed in the meantime.
- A hook is never added twice.
- A folder split that fails is undone.

### Dashboard

- New window, **View > Dashboard** (`⇧⌘O`): Overview, Projects, Activity, Tasks and Agent Setup.
- Projects lists the repositories in folders you add, with their git state, Fetch, Pull and Push. Fetching every 15 minutes is off unless you turn it on.
- Usage over the last 14 days from Claude Code and Codex session files, and a task list you can hand to an agent.
- Discard, pull and branch switch are refused for a repository with its own git filters, and a filter with `=` in its name does not run.
- A commit never includes an unstaged edit you did not choose. A discard stops if its backup would be cut.
- A long task is handed to an agent through a private file that the typed command reads and deletes.
- Fetch runs up to 8 repositories at a time. The 15 minute fetch skips hidden repositories.

### Right sidebar

- New right sidebar, **View > Right Sidebar** (`⌥⌘R`), with tabs per workspace: Files, Changes, Steps, Session info, Terminals and Board, and a button at the end of the title bar.
- The Remote Files panel is now the **Files** page, for folders on this Mac and over ssh: a tree with filter as you type, preview tabs, git marks, pinning, drag into the terminal, and removal to the Trash on this Mac. `⌥⌘F` opens it. The collapsed rail and the column headers are gone.
- Session info reads Claude Code, Codex, pi and omp session files (usage and cost, trace, prompt, context, tasks, raw entries).
- Local files open in the editor.

### Themes

- 68 bundled themes (16 light, 52 dark), including Bratty Graphite, Bratty Midnight and Bratty Ember.
- The window, sidebars, dashboard and content tabs take their colors from the terminal theme. In the theme gallery, pointing at a theme or using the arrow keys previews it on the whole app; Esc goes back.

### Browser and editor

- A new browser tab shows a start page: servers started from the workspace's panes and pages visited since launch.
- Find in page, and a toolbar, error page, editor and markdown preview in the theme's colors.

### Removed

- The Remote Files panel, the earlier agent manager, overview and sync views, and the import and cleanup code for the app's earlier name.

### Fixed

- A git repository that sets its own `credential.helper`, `core.sshCommand` or a similar setting is refused for fetch, pull and push.
- Secret-looking values in hook and MCP commands are masked in the list.
- More forms of secrets are masked, and they are masked before long text is shortened.
- Pasting or dropping a file whose path has a newline or another control character skips that file instead of typing the path into the shell.

## 1.0.0 (2026-12-22)

- The project is now Bratty, an independent app. The app is Bratty.app, the command is `bratty`, the bundle id is `io.github.w159.bratty`, and releases come from `w159/bratty`.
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
- Settings > Browser: "Open links from ssh sessions in Bratty, through the host" (on by default). Off, those links follow "Open links in", and a localhost link then means this Mac.
- Fix: the Sync and agent lists in Settings > Agents keep a usable height in the Settings window.
- Known limits: ssh inside a local tmux is not detected; tmux sessions on ssh hosts are not shown; Bratty adds BRATTY_PANE_ID to a running tmux server's update-environment; Microsoft sites open outside Bratty.
- Browser: the globe button moved from the titlebar to each pane's tab strip and opens the tab in that pane.
- Launcher: the + button and a right-click on empty sidebar space offer New Project, New Coding Agent (claude, codex, omp, pi; installed only), New Terminal, New SSH Host, and tmux sessions no workspace owns.
- Settings: a window with a section list, including new Browser and Agents sections.
- Links clicked in an ssh pane open in a Bratty browser tab that goes through that host, including its localhost, over the pane's existing connection. Setting "Send a host tab's traffic through the host"; off, only localhost links use the host.
- Host tabs: a page or redirect asks before a new localhost port is forwarded, and WebRTC peer connections are off.
- Microsoft sign-in and Microsoft 365 links always open outside Bratty; new settings for where other links open and for more sites that never open in Bratty.
- "Open in Edge" and "Open in ego lite" in the browser tab's menus and the View menu.
- Added: the sidebar shows a workspace's tmux sessions ("tmux: 2 sessions, 5 panes, 1 done"), with Watch (read-only) and Attach. Watch keeps the window size while another client is attached; as the only client it resizes the window to the watching pane. Setting "Show tmux sessions", on by default.
- Changed: Bratty adds BRATTY_PANE_ID to the update-environment option of running tmux servers.
- Claude Code hooks now include Interrupt, PreCompact, PostCompact and PostModelSwitch; Codex hooks include PreCompact and PostCompact.
- Bratty offers to update installed hooks when a release listens to more events.
- Install Bratty Skill (Claude Code, Codex) and Install pi Extension, each with uninstall.
- The sidebar shows "compacting" while an agent compacts its context.
- Browser extensions (Apple WKWebExtension), off by default: install from a folder or zip with consent, on/off and Remove in Settings.

## 0.4.0 (2026-12-21)

- Remote files: an image opens as a read-only picture in the editor tab (decoded by ImageIO, 25 MB and 4096 pixel limits, first frame only, no SVG or PDF) instead of "not a UTF-8 text file"; the markdown preview shows images that are paths on the same host (12 per document, never a URL); `bratty-apptest --images` checks that Kitty graphics draw in a pane and survive the idle release (iTerm2 and Sixel images remain unsupported).
- Build: BrattyTokens, Bratty (app entry) and bratty-cli now build in the Swift 6 language mode (`bratty-cli` keeps its exit status in a `Mutex`). BrattyTerminal, BrattyUI, bratty-imetest and bratty-apptest stay on Swift 5 mode (`App/Package.swift`). Compiler warnings in the clean build are fixed where the fix changes no behavior.
- Power: redraw caps in the renderer thread (`ghostty_surface_set_draw_interval`, scripts/ghostty.patch). A pane that is not the focused pane draws at most 4 times a second, and every pane draws at most once a second while Bratty is in the background, in Low Power Mode or hot, so a background pane updates about once a second. The last state is always drawn when the interval ends. The focused pane of the active app is not capped, and typing, pasting, scrolling and clicking in a pane lift the cap at once (for the next second), and so does a focus change or resize. A pane created while Bratty is relaxed starts capped.
- Power: the row tick looks at a pane's process again when its title or directory changed, not only its foreground group (`exec vim`).
- Apple silicon only; requires macOS 26 or later. bootstrap.sh refuses Intel, the app fails to compile off arm64, the Info.plist sets LSRequiresNativeExecution and LSMinimumSystemVersion 26.0 and drops NSSupportsAutomaticGraphicsSwitching, release/check.sh fails unless every binary is exactly arm64, the updater refuses on a non-arm64 host, and the packages use swift-tools-version 6.2 with `.macOS(.v26)`.

- CLI: `bratty read PANE [--lines N]`, `bratty turns PANE [--all]`, `bratty reply PANE [--turn N] [--max-chars N]` and `bratty history search QUERY [--limit N]` let an agent read another pane's output, its past turns and replies, and past sessions with bounded output (each takes `--json`); these four now follow the rule `send` has: a valid pane token is served (and may read any pane), a caller outside a pane is refused unless `allowExternalSend` is on, and `reply` leaves the clipboard alone.
- CLI: `bratty wait --until finished` returns when a shell command finishes after your last Return (`finished exit N`; `--json` adds `exit` and `durationMs`; the CLI exits 0). `bratty split [--pane ID] [--dir right|down|left|up] [--cmd CMD] [--background]`, `bratty close PANE [--force]`, `bratty focus PANE` and `bratty rename PANE TITLE` drive the layout; acting on another pane follows the `send` gates (`split` included), and `close` refuses a pane whose agent runs or needs input without `--force`. New panes get `BRATTY_WORKSPACE_ID` next to `BRATTY_PANE_ID`.
- CLI: `bratty list --pane ID` returns one pane's row; `list --json` and `wait --json` print compact JSON, `--pretty` restores indentation.
- CLI: `bratty list --json` rows add `contextTokens`, `model`, `exit` and `exitAgeSeconds` when known. The context size also refreshes when a turn ends, and every new pane (tab, forked session, restored pane) gets `BRATTY_WORKSPACE_ID`.
- CLI: `bratty wait --max-chars N` cuts the printed reply (`...[cut, M chars total]`, JSON `replyChars`); without `--timeout`, `$BRATTY_WAIT_TIMEOUT` or 3600 seconds applies; `settled` (the default) is now documented.
- `bratty wait` withholds the reply text from callers outside Bratty unless `allowExternalSend` is on (`--json` shows `"replyWithheld":true`).
- Settings: new toggle "Allow agents to type into other panes" (`allowCrossPaneSend`).
- Settings: "Background redraw rate" (Full rate everywhere, Balanced, Maximum saving; default Balanced = today's 250 ms / 1 s). Open panes follow at once.
- Settings: "Hide secrets from panes" (off by default) with a "Keep" list (default `ANTHROPIC_API_KEY`): new panes get empty values for KEY, SECRET, TOKEN, PASSWORD, PASSWD, CREDENTIAL(S) variables.
- Settings: "Report as Ghostty to local panes" (off by default): no forced `term = xterm-256color`; ssh workspace tabs and splits type `TERM=xterm-256color ssh ...`.
- Settings: "Context warning: warn at" (Off, 100k, 150k, 200k, 500k): the sidebar's context size changes color from that size up.
- Sidebar: a Claude pane shows its context size ("142k ctx").
- Claude Code: any `permission_mode` is accepted, not only a fixed list.
- Updates: the update prompt names the agents still running and defaults to Later.
- Fix: the pane snapshot skips a layer whose contents are not an IOSurface instead of casting it unchecked.
- CLI: `bratty send` accepts `\e` and `\xHH` (01 to 7f), `--paste` (one bracketed paste, a trailing newline becomes one Return) and `--json` (`{"ok":true,"state":...}`). `bratty --help` and `bratty --version` exit 0.
- Docs: agent guide, llms.txt and llms-full.txt no longer say Bratty makes no network calls or has no update check or browser; they describe the in-app updater, the browser tab and ssh files, and install and link to this fork. docs/agents.md covers the new flags and the socket protocol.
- skills/bratty/SKILL.md rewritten for the fork and the new flags; `.claude-plugin/plugin.json` makes the repository installable as a Claude Code plugin.
- Help menu: Keyboard Shortcuts opens this repository's README and Report an Issue opens its new-issue page.
- `scripts/test-local.sh` prints a SKIP line when `scripts/build-docs.py` is absent.

## 0.3.3 (2026-12-16)

- New tabs and splits in an ssh workspace connect to the same host; New Local Tab opens a local shell; a Settings toggle turns it off.

## 0.3.2 (2026-12-16)

- Releases are notarized and stapled, so macOS opens a downloaded Bratty without the `xattr` step.

## 0.3.1 (2026-12-16)

- App icon: dark purple by default; Settings has an App Icon grid with six icons that sets the Dock icon while Bratty runs.
- README rewritten for this fork: what the fork adds, install with the updater, shortcuts, privacy; upstream benchmark tables and first-person text removed.

- README: download, release and star links point at `w159/bratty`; Homebrew instructions and the language bar are gone; the twelve translated READMEs are removed; the network FAQ answer matches the app.

## 0.3.0 (2026-12-16)

First release of the fork.

- Remote file editor: double-click or Edit in Remote Files opens the file in a tab, saves back to the server, with a markdown preview.
- Browser tab (WebKit) from the titlebar globe button or Option-Command-B.
- Check for Updates: installs newer releases of `w159/bratty` after checking SHA-256, code signature and Developer ID team.
- Version 0.3.0 in `App/scripts/bundle.sh`.

- Settings: a Colors list sets app and terminal colors by hand (sidebar background included). Sidebar: right-click a workspace to set its color, pin it, or put it in a collapsible group.

### 2026-12-16

- Remote Files opens by itself for ssh panes, collapses to a rail, and its columns line up and resize.
- The row menu shows colors as a 3 by 3 grid and icons as a 6 by 6 grid.

- Sidebar rows: nine base colors and a custom color picker, an icon per row (SF Symbols), the folder as the default title, a last-activity line with glyphs, state glyphs, and a filled, ringed active row.
- Panes default to `TERM=xterm-256color` so `ssh` sessions keep colors on hosts without Ghostty's terminfo entry.

- Added `AGENTS.md` and `CLAUDE.md` with a strict fork-only git rule: commits, branches and
  tags go only to `w159/bratty`; the upstream repository is read-only; no pull requests, issues or
  comments on any other repository.
- Local git guard for this checkout: the push URL of `upstream` is disabled,
  `remote.pushDefault` is `origin`, and `gh` defaults to `w159/bratty`. The setup commands are in
  `AGENTS.md` because git config does not travel with a clone.
