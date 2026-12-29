# Bratty for agents

An agent running in a Bratty pane can open workspaces, start other agents in them, wait for them
to finish and read what they said, with the bundled `bratty` command (on `PATH` in every pane).
Any agent can also show its status in the sidebar with one escape sequence.

For Claude Code there's a ready-made skill: copy [`skills/bratty`](../skills/bratty) to
`~/.claude/skills/bratty`, and Claude uses `bratty` when you ask it to hand work to another agent.
Or let Bratty do it: **Bratty → Install Bratty Skill for Claude Code…** (`~/.claude/skills/bratty`, or under
`CLAUDE_CONFIG_DIR`) and **Install Bratty Skill for Codex…** (`~/.agents/skills/bratty`). Each shows the
file first, never overwrites or removes one without Bratty's `bratty-managed` line, and asks again with
the real path when a symlink leads outside that config folder.
The repository root also works as a Claude Code plugin (`.claude-plugin/plugin.json`, skill in `skills/bratty`).

## The commands

```sh
bratty new-workspace [--cwd DIR] [--cmd CMD] [--background]
                                              # prints: workspace <id> pane <id>
bratty new-tab [--pane ID] [--cmd CMD] [--background]
                                              # a tab in that pane (default: yours); prints the same
bratty send [--pane ID] [--paste] [--json] TEXT # types TEXT; see "Sending text" below
bratty list [--json] [--pane ID] [--pretty]     # every workspace and pane, with its agent and state
bratty wait ID [--until S] [--timeout SECS] [--json] [--max-chars N] [--pretty]
bratty read PANE [--lines N] [--json] [--pretty]
                                              # the last N lines of a pane (default 50, max 2000)
bratty turns PANE [--all] [--json] [--pretty]   # a pane's conversation turns, newest last (last 50 unless --all)
bratty reply PANE [--turn INDEX] [--max-chars N] [--json] [--pretty]
                                              # the reply text of a turn (default the last)
bratty history search QUERY [--limit N] [--json] [--pretty]
                                              # past sessions that match (default 10, max 50)
bratty split [--pane ID] [--dir right|down|left|up] [--cmd CMD] [--background]
                                              # splits a pane (default: yours, to the right); prints: pane <id>
bratty close PANE [--force]                     # closes a pane; one whose agent runs or needs input needs --force
bratty focus PANE                               # shows the pane's workspace and focuses it
bratty rename PANE TITLE                        # sets the pane's title (an empty TITLE gives it back)
bratty notify [--title T] TEXT                  # a notification from your pane (max 1 per 5 s per pane)
bratty --help | -h                              # usage on stdout, exit 0
bratty --version                                # the app version, exit 0
```

A bad command prints usage on stderr and exits 2. Other errors print `bratty: <message>` on stderr
and exit 1 (3 for `wait`, `list --pane`, `read`, `turns`, `reply`, `history`, `split`, `close`, `focus` and `rename`).

Ids are the full ids `bratty list` and `new-workspace` print. Inside a pane, `$BRATTY_PANE_ID` is your own
and `$BRATTY_WORKSPACE_ID` is the workspace it started in (set for new workspaces, splits, tabs, forked sessions and restored panes).
`--background` adds the workspace's row without switching to it, so the user's screen and focus
stay where they are; use it whenever an agent starts one.

**Who may type where.** `new-workspace --cmd` works from inside any pane. `bratty send` from inside a
pane only types into that same pane, unless the user turned on
`defaults write io.github.w159.bratty allowCrossPaneSend -bool true`. So to give another agent its task,
put it in the command that starts it (`--cmd "codex '…'"`), not in a later `send`.

**Settings that change what a pane's agent sees** (both apply to new panes only). "Hide secrets from
panes" (off by default) gives a new pane empty values for variables named like `*_KEY`, `*_TOKEN`,
`*_SECRET`, `*_PASSWORD` or `*_CREDENTIALS`, except the names in its Keep list (default
`ANTHROPIC_API_KEY`); `SSH_AUTH_SOCK` and `BRATTY_*` stay. "Report as Ghostty to local panes" (off by
default) starts panes with `TERM=xterm-ghostty` instead of `xterm-256color`.

**Access rule.** Who may call each verb (a "valid token" is the `BRATTY_PANE_NONCE` of a pane, so the
caller runs inside Bratty; the Settings toggles are "Allow other apps to send input to bratty" =
`allowExternalSend` and "Allow agents to type into other panes" = `allowCrossPaneSend`):

- `list`: any process of the same user. It returns metadata only (the keys in the table below),
  never pane text.
- `wait`: the state goes to anyone. The reply text follows the read rule: a caller without a valid
  token and without `allowExternalSend` gets the state, `detail` and ids but no `reply`, and
  `--json` adds `"replyWithheld":true`.
- `read`, `turns`, `reply`, `history search`: a valid token (and then any pane may be read), else
  `allowExternalSend`. The error names that setting.
- `send`: a valid token and its own pane, else `allowCrossPaneSend` for another pane; no token
  needs `allowExternalSend`.
- `split`, `close`, `focus`, `rename`: no valid token needs `allowExternalSend`; a token holder
  acting on a pane other than its own needs `allowCrossPaneSend`. Splitting your own pane is allowed.
- `new-workspace` and `new-tab`: served to any caller, except that `--cmd` without a valid token
  needs `allowExternalSend`. They do not check which pane's token you hold.

`close` has no confirmation dialog, so it refuses a pane whose agent is running or waiting for an
answer (`needs input`) unless `--force`.

### Sending text

`bratty send` escapes: `\n` (Return), `\r`, `\t`, `\\`, `\e` (ESC, 0x1b) and `\xHH` (two hex digits, 01 to 7f only: `\x03` is Ctrl-C; `\x00`, 80 and up, or bad hex is an
error, exit 1). Any other `\` pair is sent as typed. `--paste` sends TEXT as one bracketed paste, so embedded newlines do
not submit; if TEXT ends with a newline (or `\r`) it is stripped from the paste and Return is pressed once
after it. Use it for multi-line text. `--json` prints `{"ok":true,"state":"<pane state after the send>"}`
(the same strings as `list`); without it `send` prints nothing. The gates below apply to `--paste` too.

### `bratty list --json`

`--json` prints one compact line; `--pretty` indents it. `--pane ID` returns only that pane's row
(an unknown id is an error, exit 3), so an agent checking one pane does not read every workspace.
The output is an array of workspaces (`id`, `title`, `selected`, `panes`). Each pane:

| key | |
|---|---|
| `id` | the pane id |
| `title` | the pane's title (the session title, else the terminal title, else the folder) |
| `cwd` | its directory |
| `state` | `idle`, `running`, `needs input`, `done` or `failed` |
| `agent` | `claude`, `codex`, the `app=` of a program that reports itself (below), or `""` |
| `session` | the Claude Code or Codex session id, or `""` |
| `workspaceTitle` | the title of its workspace's row |
| `focused`, `claude` | the focused pane of its workspace; a Claude Code or Codex session runs there |
| `tab`, `tabs`, `tabShown` | the pane's current tab, its tab count, and whether its tab strip is shown |
| `contextTokens` | the size of the session's latest request in tokens (its context fill); left out until a Claude transcript is read and after a compaction |
| `model` | the model of the session's latest reply; left out when unknown |
| `exit` | the exit code of the last shell command that finished in the pane; left out until one has (needs shell integration) |
| `exitAgeSeconds` | seconds since that command finished; present exactly when `exit` is |

### `bratty wait`

Blocks until a pane (or a whole workspace, as its sidebar row shows it) gets to a state, then
prints it. The CLI sleeps on Bratty's socket; nothing polls, in the CLI or in the app.

| `--until` | ends when the state is |
|---|---|
| (none), `settled` | anything but running: done, failed, needs input or idle (the default) |
| `done` | done or failed (the turn ended) |
| `needs-you` | needs input |
| `idle` | idle |
| `any` | different from what it was when the wait began |
| `finished` | a shell command finished (a pane only, not a workspace) |

`--until finished` needs the shell to report command ends (OSC 133, which Ghostty's shell
integration emits). It counts a command that ended after the last input that pressed Return there.
Output: `finished exit N`, or just `finished` when the shell gave no code; `--json` adds `exit`
(left out when there is none) and `durationMs`. The CLI exits 0 either way: N is data, not the
CLI's status.

Only a state that came **after** the last input Bratty typed into the target with a Return
(`bratty send "…\n"`, or the `--cmd` of `new-workspace`) counts, so `send` (or `new-workspace --cmd`)
followed by `wait` never returns the previous turn's done. Without `--until any`, a target that is
already there answers at once. If that input starts nothing (a plain shell, an agent that ignores
it), the state never changes and the wait never ends: always pass `--timeout`.

`wait` is for the `bratty` CLI: it keeps its connection open until the answer, and a client that
closes its side early (`nc -N`, `socat`) has its wait dropped.

Output: the state on the first line, then the reply of a done turn (or what the row says: the
question asked, the error). `--json` gives `state`, `pane`, `workspace`, `agent`, `session`,
`reply` (the whole last reply, when the agent's hooks said it) and `detail` (the row's line 2).
`agent`, `session`, `reply` and `detail` are left out when no pane matches the target.
The pane can also be given as `--pane ID` instead of the positional id.
`--json` is compact unless `--pretty`.

`--max-chars N` cuts the printed reply to N characters. A cut text reply ends with
` ...[cut, M chars total]`; with `--json`, `replyChars` holds the full length M next to the cut
`reply`. Without `--max-chars` the reply is printed whole.

Timeout: without `--timeout`, `wait` uses `$BRATTY_WAIT_TIMEOUT` seconds if it is set to a valid
number of 0 or more, else 3600. A timeout exits 1. `--timeout 0` waits 0.05 s: a state the
target is already in still answers.

| exit | |
|---|---|
| 0 | got there |
| 1 | `--timeout` passed first |
| 2 | the pane or workspace is gone (closed, never existed, or Bratty quit) |
| 3 | anything else (bad arguments, Bratty not running or not answering) |

### Reading another pane and past turns

Prefer these to asking the other agent to print something. Each takes `--json` (one compact line,
`--pretty` indents). They need a pane token (run them inside a pane) or `allowExternalSend`; see
the access rule above. An unknown pane or turn is an error, exit 3.

- `bratty read PANE [--lines N]`: the last N lines (default 50, max 2000) of the pane's screen and
  scrollback as plain text, no escape sequences, trailing blank lines dropped. `--json` gives
  `{"lines":[...],"total":M}`, M being the lines Bratty read for the request (N plus up to one screen, at most 2000).
- `bratty turns PANE [--all]`: the transcript's turns, newest last, the last 50 unless `--all`.
  Plain: `index uuid reply|- prompt`. `--json`: an array of `index`, `uuid`, `prompt` (first 80
  characters) and `hasReply`.
- `bratty reply PANE [--turn INDEX] [--max-chars N]`: a turn's reply text, default the last one. It
  does not touch the clipboard and shows no toast. `--max-chars` cuts as in `wait`
  (` ...[cut, M chars total]`; `--json`: `replyChars`). `--json` gives `turn` and `reply`.
- `bratty history search QUERY [--limit N]`: past Claude Code and Codex sessions, one hit per session
  (default 10, max 50): `id`, `agent`, `cwd`, `updated` (ISO 8601) and `snippet` (120 characters). The first search
  indexes History, which can take a few seconds. One search runs at a time: a second one that arrives
  meanwhile gets the error `history search busy, retry` (exit 3).

### Socket protocol

The CLI talks to a Unix socket: one JSON request line per connection, one JSON response line back.
Only same-uid peers are served, a request over 1 MB is dropped, and at most 32 clients (64 waits) are
served at once. Requests: `{"cmd":"new-workspace","cwd":"/x","command":"make test","background":true}`,
`{"cmd":"send","pane":"<id>","text":"ls\n","token":"<BRATTY_PANE_NONCE>","paste":true}` (`paste` is optional: one paste, a trailing newline becomes one Return after it),
`{"cmd":"read","pane":"<id>","lines":50}`, `{"cmd":"turns","pane":"<id>","all":false}`,
`{"cmd":"reply","pane":"<id>","turn":2}`, `{"cmd":"history","query":"..","limit":10}`,
`{"cmd":"split","pane":"<id>","dir":"right","command":"..","background":true}`,
`{"cmd":"close","pane":"<id>","force":true}`, `{"cmd":"focus","pane":"<id>"}`,
`{"cmd":"rename","pane":"<id>","title":".."}` (these and `read`, `turns`, `reply` and `history` also take `token`),
`{"cmd":"notify","text":"..","title":"..","pane":"<id>"}` and
`{"cmd":"wait","target":"<pane or workspace id>","until":"done"}`. Inside a pane, `send` may only
target that pane (the token is the pane's `BRATTY_PANE_NONCE`); without a valid token it needs
`allowExternalSend`. A `wait` keeps its connection open until the answer; Bratty quitting answers
`{"ok":true,"gone":true}`. A `wait` request takes `token` too: without a valid one (and without `allowExternalSend`) the answer has no `reply`. Source of truth: the header of `App/Sources/BrattyUI/ControlServer.swift`.

### Worked example: Claude asks Codex for a review

Claude Code, in a pane, opens a workspace in the same folder (in the background: the user keeps
looking at Claude) with Codex reviewing the diff, waits for it, and reads the result:

```sh
out=$(bratty new-workspace --background --cwd "$PWD" \
  --cmd "codex 'Review the uncommitted changes. Write your findings to .review.md, most important first.'")
pane=${out##* }                                   # "workspace <id> pane <id>" -> the pane id

bratty wait "$pane" --until done --timeout 1800     # blocks until Codex's turn ends
case $? in
  0) cat .review.md ;;                            # Codex's findings
  1) echo "Codex is still at it; look at its workspace" ;;
  2) echo "the review workspace was closed" ;;
esac
```

If Codex stops to ask for an approval instead, a plain `bratty wait "$pane"` returns `needs input`
(the user answers it in that pane; `bratty send` from Claude's pane can't without `allowCrossPaneSend`). For a short answer,
`bratty wait "$pane" --until done --json` has Codex's last reply in `.reply` when its hooks are
installed; a file, as above, is the sure way to get a long one.

## Hook events

Bratty's Claude Code hooks also listen to `Interrupt` (the pane goes idle), `PreCompact` and
`PostCompact` (the running row says "compacting") and `PostModelSwitch` (the model label). Its Codex
hooks also listen to `PreCompact` and `PostCompact`; Codex asks you to trust new hooks once. When a
release listens to more events than your installed hooks send, Bratty offers the update once.

## omp and pi

- **omp** prints OSC 7501 itself (`app=omp`; its `terminal.programStatus` setting, on by default):
  nothing to install.
- **pi**: **Bratty → Install pi Extension…** writes `~/.pi/agent/extensions/bratty.ts`, which reports
  `working`, `done` and `clear` (`app=pi`). It reports no "needs you". Uninstall it from the same menu.

Their status works as below. Their sessions are found in `~/.omp/agent/sessions` and `~/.pi/agent/sessions`, for History,
the Dashboard and the right sidebar. Two pi in the same folder both show that folder's newest session.

## Any agent: OSC 7501

Claude Code reports through its hooks and Codex prints its own status. Any other program can do
what Codex does: print an OSC 7501 report, and its pane shows it like Codex's, with a ring, a badge and one
notification per wait:

```sh
printf '\e]7501;state=blocked:app=my-agent\e\\'
```

| `state=` | the pane shows |
|---|---|
| `working` | running |
| `blocked` (`kind=permission`, `question` or `auth`) | needs you: "my-agent needs you", "my-agent has a question", "my-agent needs you to sign in" |
| `done` | done ✓ (the `idle` after it keeps it done) |
| `error` | failed |
| `idle` | idle (while running or waiting: you stopped it) |
| `clear` | nothing: it left (with or without `app=`) |

A few rules keep it honest:

- **`app=` names the program.** It's the agent's name in `bratty list`, `bratty wait --json` and the
  pane header (at most 15 characters arrive). Reports without one are ignored.
- **Only from that program.** Anything can print the escape, a file shown with `cat` too, so a
  report (`clear` included) counts only while the pane's foreground program *is* the one `app=`
  names: its executable, or the script a shell or interpreter runs (`./my-agent`,
  `node …/bin/my-agent`, `python3 -m my-agent`; `my-agent.py` counts as `my-agent`). Another
  program's argument never names it (`sort notes` isn't `notes`), and programs that show other
  bytes or run other programs (`cat`, `less`, `tail`, `sort`, `curl`, `ssh`, `docker`,
  `kubectl`, `xargs`, `sudo`, task runners like `npm`, `make` or `cargo`, …) never count. That list is best effort, not every program that
  can print a file. So the `printf` above, typed at a shell prompt, does nothing: it has to come
  from `my-agent`. One exception: the last report your program printed just before it quit
  still counts, once, if it ends the turn (`done`, `error`, `idle` or `clear`) and the shell has
  the terminal back. A program stopped with `⌃Z` hasn't quit.
- **One alert per ask.** The same report again changes nothing. After an answer (Return in the
  pane, or `bratty send` with a newline), the next `blocked` is a new ask and alerts again (no
  `working` needed in between). Arrow keys in a menu aren't an answer.
- **Hooks win.** A pane where hooks bound a Claude Code (or Codex) session ignores these
  reports, so an agent that does both never notifies twice.
- **Status only.** No session: no resume on restart, History, rewind or edit. A program that
  quits without `clear` keeps a done or failed row; a running or waiting one goes back to idle
  as soon as it exits.

The protocol, with `id`, `progress`, `msg` and the rest (Bratty reads `state`, `kind` and `app`), is
[OSC 7501](https://www.superlogical.com/rex/docs/build/program-status).
