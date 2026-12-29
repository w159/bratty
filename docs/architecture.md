# How Bratty works

Plain Swift on top of libghostty. Nothing in it is a web page, and nothing runs between you
and `claude`.

## Modules

The agent features live in three small libraries (`Core/`), each usable and tested on its own:

- **hooks** (`BrattyHooks`, `bratty-hook`): turns Claude Code hook events into one honest state
  per pane (running, needs you, done, failed), and installs and uninstalls those hooks cleanly.
  Uninstall puts your `settings.json` back exactly as it was; if you edited it since, only
  Bratty's lines come out.
- **transcript** (`BrattyTranscript`): reads Claude Code session files incrementally and pulls
  out the original markdown of a reply.
- **sessions** (`BrattySessions`): indexes every session with full-text search (Korean too),
  archives the ones Claude Code is about to clean up, and resumes them from anywhere.
- **inspect** (`BrattyInspect`): the data for the Session info and Steps pages (conversations,
  usage and cost, trace, steps, prompt, context, tasks, raw entries) from Claude Code, Codex, pi
  and omp session files, read incrementally; `SessionInspector` is the entry point. Prices are
  dated in `InspectPrices`; an unlisted model has no cost.

Further libraries in `Core/` serve the Dashboard, Agent Setup and the right sidebar:

- **agents** (`BrattyAgents`): the inventory of each agent's skills, agents, hooks, MCP servers,
  plugins and settings, the changes to them, and the asset library (`AgentLibrary`, `Library.swift`
  and `LibraryPlans.swift`): one folder with a `library.json` (an `osprey.json` folder is read when chosen), linked into the agents; `LibraryMove.swift` copies such a folder into `~/.config/bratty/library`.
- **projects** (`BrattyProjects`): finds git repositories, runs git, keeps `projects.json`
  (`ProjectStore`) and counts usage.
- **workspace** (`BrattyWorkspace`): the local file system, the changes of a repository
  (`ChangesReader`), the project board (`ProjectBoard`), the process tree and tmux status.

The app (`App/`) adds these layers:

- **BrattyTerminal**: libghostty glue. One `SurfaceView` per pane (rendering, keyboard and the
  Korean IME fixes), config loading (Bratty defaults → your Ghostty config →
  `~/.config/bratty/config`) and live config reload.
- **BrattyTokens**: design tokens. `ChromePalette` derives the app's colors from the terminal
  theme.
- **BrattyUI**: the window, the sidebar, splits, the hover actions over a turn, cards and
  toasts, History, the bell's notification list, the Dashboard, the right sidebar (each page implements
  `SidePanelPage` and registers in `SidePanelPages`), Settings and the cmux import. The sidebar,
  the bell list and Settings are SwiftUI; the terminal path never touches it. The selected
  workspace's terminals are one view tree, `root.content`; `DashboardStage` takes it into the
  Dashboard while its Terminals page is open and the Dashboard is the key window
  (`stageWindow` is the window it is in). `AgentSessions` finds the session file of an agent
  that reports none.

## Listening, not wrapping

Bratty never wraps `claude`. It only listens. The hooks it installs run a tiny `bratty-hook`
binary that forwards each event, with the pane it came from, over a Unix socket. Nothing
changes how `claude` starts, which flags it gets or what it prints, so a pane is still just a
shell, and Claude Code works the same with or without Bratty.

The rest comes from files Claude Code already writes: the transcript gives the original
markdown for Copy original and the turn under the pointer; the session files give History.
To edit or remove a turn, Bratty drives Claude Code's own rewind menu in the running `claude`,
reading the pane after every key, and never edits the transcript.

## Where state lives

- `~/Library/Application Support/bratty/`: `layout.json` (workspaces, splits, which Claude
  session each pane resumes), `settings.plist` (Bratty's own settings), `sessions.db` (the
  History index), `archive/` (sessions saved from cleanup), and the sockets.
- `~/.config/bratty/config`: terminal settings in Ghostty syntax (theme, font, size, keybinds),
  written by Settings and the cmux import, loaded after `~/.config/ghostty/config`.
- `~/.claude/settings.json`: only the hook entries, and only when you say yes.

The cmux import only reads cmux's files (its Ghostty config, `settings.json`, defaults and
session) and never writes them.

## Tests that stay out of your way

`App/scripts/apptest.sh` drives the real app headless: the window lives off every display,
is never key, and the app never activates, so it can run while you work. Every pane runs an
isolated zsh (`App/scripts/isolated-shell.sh`: a temp `ZDOTDIR` and `HISTFILE`), so test
commands never land in your `~/.zsh_history`, and the run checks that afterwards. State,
sockets, Claude's config dir, Bratty's config file and the cmux files all point at temp
directories. Clipboard work uses a private pasteboard. The real-window run
(`--real-window`) moves the pointer and shows a window, so it only runs on CI.
