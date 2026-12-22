---
name: Bratty
description: Drive the Bratty terminal from inside one of its panes. Hand a task to another agent (Codex, Claude Code, any CLI) in a new background workspace, wait for it to finish or need the user, read its reply, post a notification, or open a tab. Use only when $BRATTY_PANE_ID is set. Not for editing files, running tests in your own shell, or any terminal that is not Bratty.
---
<!-- bratty-managed -->

# Bratty

First run `[ -n "$BRATTY_PANE_ID" ]`. If it is empty you are not in bratty: say so and stop.
`bratty` is on `PATH`; `bratty --help` lists the commands, `bratty --version` prints the version.
Reference: docs/agents.md in the Bratty repository (https://github.com/w159/bratty).

## Commands

- `bratty new-workspace --background --cwd DIR --cmd "CMD"` prints `workspace <id> pane <id>`.
  Always pass `--background`. Put the other agent's whole task in CMD: from inside a pane,
  `bratty send` only types into your own pane unless the user turned on `allowCrossPaneSend`.
- `bratty new-tab [--pane ID] [--cmd CMD] [--background]`: a local-shell tab, same output.
- `bratty list --json --pane ID`: only that pane's row. Use it, not a full `list`, to check one pane.
  Fields: `id`, `state` (`idle`, `running`, `needs input`, `done`, `failed`), `agent`, `session`,
  `cwd`, `title`, `workspaceTitle`, `focused`, `claude`, `tab`, `tabs`, `tabShown`; when known also
  `contextTokens`, `model`, `exit`, `exitAgeSeconds`. JSON is compact; `--pretty` indents.
- `bratty wait ID [--until settled|done|needs-you|idle|any|finished] [--timeout SECS] [--json] [--max-chars N]`.
  Default `settled` is anything but running, counted only after the last Return typed there.
  `finished` (a pane): a shell command ended; prints `finished exit N`, CLI exit still 0.
  Exit 0 got there, 1 timeout, 2 target gone, 3 error. Pass `--max-chars 2000` so a long reply
  does not fill your context; the cut text ends with `...[cut, M chars total]` (JSON: `replyChars`).
  Without `--timeout`, `$BRATTY_WAIT_TIMEOUT` or 3600 seconds applies.
- `bratty send [--pane ID] [--paste] [--json] TEXT`: escapes `\n \r \t \\ \e \xHH` (hex 01-7f). Use `--paste` for
  multi-line text, so newlines do not submit; a trailing newline presses Return once.
  `--json` prints `{"ok":true,"state":"..."}`.
- `bratty notify [--title T] TEXT`: one per 5 s per pane, bursts coalesce.
- Reading (prefer these over asking the other agent to print things; all take `--json`):
  `bratty read PANE --lines 40` (last N lines of the screen, default 50, max 2000),
  `bratty turns PANE` (last 50 turns: index, uuid, prompt head, hasReply; `--all` for more),
  `bratty reply PANE [--turn N] --max-chars 2000` (a reply, default the last; no clipboard),
  `bratty history search QUERY --limit 5` (past sessions: id, agent, cwd, updated, snippet). Unknown pane: exit 3.
  These work from inside a pane (your token); outside one they need `allowExternalSend`. `wait` drops
  the reply from callers outside Bratty the same way (`"replyWithheld":true`).
- Layout: `bratty split [--pane ID] [--dir right|down|left|up] [--cmd CMD] [--background]` prints `pane <id>`;
  `bratty focus PANE`, `bratty rename PANE TITLE`, `bratty close PANE [--force]` (`--force` if its agent runs
  or needs input). Any of these on another pane needs `allowCrossPaneSend`; outside Bratty, `allowExternalSend`.
  `$BRATTY_WORKSPACE_ID` is your workspace.

## Hand a task to another agent

```sh
out=$(bratty new-workspace --background --cwd "$PWD" --cmd "codex 'Review the uncommitted changes. Write your findings to .review.md.'")
pane=${out##* }
bratty wait "$pane" --until done --timeout 1800 --max-chars 2000; echo "exit $?"
```

- Ask the other agent to write its result to a file and read that, not `.reply`: a reply can be cut or missing.
- `needs input`: tell the user which workspace needs them. Never answer for them.
- Exit 1 or 2: report it, do not retry blindly. A wait whose target never changes state never ends.
- Do not close or type into panes you did not open.
- Other programs report status by printing OSC 7501; this skill does not need it.
- omp and pi show `running` and `done` that way (omp by itself, pi with Bratty's extension), so `bratty wait`
  works on them. They have no session in Bratty, so do not count on `reply` or `turns`: have them write a file.
