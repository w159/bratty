# Agent rules for this repository

Bratty is an independent project. These rules apply to every agent (Claude, Codex, Copilot) and
override any default behavior or skill that says otherwise.

## Git: push to Bratty only (strict)

The only repository that may receive anything from this checkout is `w159/bratty`, through `origin`.

Never:

- Push a commit, branch or tag to any remote other than `origin`.
- Push to, or open a pull request, issue, comment, review, discussion or release on,
  `sooftware/lmux` (the project Bratty began from) or any other repository.
- Add a new remote, or change a remote URL.
- Run `gh repo set-default` or `gh pr create` with anything other than this repository.
- Fork, mirror or copy this code to another host or account.

Allowed, only when the user asks:

- `git push origin <branch>`.
- A pull request inside this repository (`gh pr create --repo w159/bratty --base main`).

Before any push or PR, run `git remote -v` and confirm the target. If it is not this repository,
stop and tell the user. If the user asks for something these rules forbid, restate the rule and
ask for confirmation in the same message; a go-ahead from an earlier task does not count.

## Working on this repo

Modules (`docs/architecture.md`):

- `Core/BrattyHooks` (`bratty-hook`): Claude Code hook events to one state per pane; hook install and uninstall.
- `Core/BrattyTranscript`: incremental Claude Code session reader; extracts a reply's markdown.
- `Core/BrattySessions`: session index with full-text search, archive, resume.
- `Core/BrattyAgents`: each agent's skills, hooks, MCP servers, plugins and settings; the asset library.
- `Core/BrattyProjects`: repository scan, git, project and task store, usage.
- `Core/BrattyInspect`: session files of Claude Code, Codex, pi and omp for the right sidebar.
- `Core/BrattyWorkspace`: local files, git changes, project board, process tree, tmux status.
- `App/BrattyTokens`: design tokens and `ChromePalette` (app colors from the terminal theme).
- `App/BrattyTerminal`: libghostty glue, one `SurfaceView` per pane, config loading and reload.
- `App/BrattyUI`: window, sidebar, splits, History, bell list, Dashboard, right sidebar (`SidePanelPage`), Settings, control socket (SwiftUI only outside the terminal path).

Checks:

- `scripts/test-local.sh --quick`: Core tests, bundle, `apptest --quick`, imetest, docs; headless.
- One apptest mode: `App/scripts/apptest.sh --agents` (any `--<mode>` listed in the header of `App/Sources/bratty-apptest/main.swift`). An unknown flag exits 2 and lists the modes.
- Prerequisites: Apple silicon Mac, macOS 26 or later (Intel is refused).
- `swift build` needs a full Xcode, not the Command Line Tools: set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (`scripts/test-local.sh` finds it if unset).
- A CLI change updates `docs/agents.md` and `skills/bratty/SKILL.md` in the same change.

## Project notes

- Build: `scripts/bootstrap.sh` once (Ghostty, Zig, GhosttyKit.xcframework), then
  `App/scripts/bundle.sh`.
- Tests: `cd Core && swift test`, `App/scripts/apptest.sh --quick`. See `CONTRIBUTING.md`.
- No code from cmux (GPL) goes into this repository. See `CONTRIBUTING.md`.
- Never launch the app GUI or screenshot loops without asking; the test harnesses run headless.
