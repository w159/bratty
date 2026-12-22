# The Bratty CLI

Bratty, a macOS terminal for Claude Code and Codex, ships a small command line tool, `bratty`, for scripts and agents. It's on the `PATH` in every Bratty pane. It talks to the running Bratty app over a local socket.

## `bratty list`

Lists workspaces and their panes: ids, titles, folders, each pane's agent state (`idle`, `running`, `needs input`, `done`, `failed`) and agent (`claude`, `codex`, or [another agent's name](any-agent.md)). `--json` also has each pane's `session` and `workspaceTitle`. The selected workspace is marked with `*`. Each tab is listed as its own pane, with its position (`tab 2/3`) and `*` on the visible one. In JSON: `tab`, `tabs` and `tabShown`.

```sh
bratty list
bratty list --json   # the same, as JSON
```

## `bratty send`

Types text into a pane. `\n` presses Return (`\t` and `\\` work too).

```sh
bratty send "npm test\n"            # into this pane
bratty send --pane <id> "y\n"       # into a pane by id (bratty list shows them)
```

Without `--pane`, it's the pane it runs in (`$BRATTY_PANE_ID`). From inside a pane, `send` may only target that same pane, so an agent can't type into the wrong one by mistake. To lift that:

```sh
defaults write io.github.w159.bratty allowCrossPaneSend -bool true
```

## `bratty new-workspace`

Opens a workspace and prints its id and its pane's id.

```sh
bratty new-workspace                         # in your home folder (or Ghostty's working-directory)
bratty new-workspace --cwd ~/code/app        # in that folder
bratty new-workspace --cwd . --cmd "claude"  # and run a command in it
bratty new-workspace --background --cmd "codex"  # without switching to it
```

## `bratty new-tab`

Opens a tab and prints the workspace id and the new tab's id. `bratty send --pane` takes that id.

```sh
bratty new-tab                                  # after this tab, or in the focused pane from outside Bratty
bratty new-tab --pane <id> --cmd "npm test"     # in that pane, running a command
bratty new-tab --background                     # behind the current tab, without switching to it
```

## `bratty notify`

Posts a notification, attributed to the pane it runs in. At most one per pane every 5 seconds; a burst becomes one, with the latest text.

```sh
bratty notify --title "Build" "done in 42 s"
```

## `bratty wait`

Blocks until a pane's agent (or a workspace, as its row shows it) gets somewhere, then prints its state and, for a done turn, its last reply (otherwise what the row says: the question asked, the error).

```sh
bratty wait <id>                          # until it's no longer running
bratty wait <id> --until done --timeout 1800 --json
```

- `--until`: `done` (done or failed), `needs-you`, `idle`, or `any` (the next change). By default, anything but running.
- Only a state reached after the last input Bratty typed there with a Return (`bratty send "…\n"`, `new-workspace --cmd`) counts, so `send` then `wait` never returns the previous turn. If that input starts nothing, the state never changes: always pass `--timeout`.
- `--json` gives `state`, `pane`, `workspace`, `agent`, `session`, `reply` and `detail`.
- Exit 0 when it got there, 1 on timeout, 2 when the pane or workspace is gone (or Bratty quit), 3 on other errors (Bratty not running or not answering too).
- The CLI just waits on Bratty's socket: nothing polls, in the CLI or in the app.

An agent starting another one: `bratty new-workspace --background --cwd . --cmd "codex 'Review the diff. Write your findings to .review.md.'"`, then `bratty wait <pane> --until done --timeout 1800 && cat .review.md`. `--background` adds the workspace's row without switching your screen to it. [Worked example](https://github.com/w159/bratty/blob/main/docs/agents.md#worked-example-claude-asks-codex-for-a-review).

## From outside Bratty

From another terminal, Raycast or Hammerspoon, `bratty list` and `bratty notify` just work. `bratty send`, `bratty new-workspace --cmd` and `bratty new-tab --cmd` type into a shell, so they're refused from outside Bratty unless you turn on **Settings → General → Allow other apps to send input to bratty** (the same as `defaults write io.github.w159.bratty allowExternalSend -bool true`). Leave it off unless you need it.

Outside Bratty the CLI finds the app's socket in `~/Library/Application Support/bratty/control.sock` (or `$BRATTY_CONTROL_SOCKET`). It only talks to Bratty running as the same user.

These rules guard against mistakes, like an agent typing into the wrong pane. They aren't a security boundary.
