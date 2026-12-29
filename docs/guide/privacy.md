# Privacy & files on disk

Bratty, a macOS terminal for Claude Code and Codex, sends no telemetry and no crash reports. **Check for Updates…** asks GitHub for the latest release, only when you click it. Otherwise it uses the network for what you ask: browser tabs, `ssh`, and git fetch, pull and push (fetch also every 15 minutes if you turn that on in Dashboard > Projects). Everything it writes is listed here, with how to remove it.

## What Bratty writes

### Its state folder

`~/Library/Application Support/bratty/`, readable only by you (the folder is 0700, the files Bratty makes 0600):

| file | what it is |
|---|---|
| `layout.json` | your workspaces, splits, folders, titles and which session runs in each pane |
| `settings.plist` | Bratty's own settings (see [Configuration](configuration.md#settings)) |
| `sessions.db` (and `-wal`, `-shm`) | the History index, made once you first open History |
| `archive/` | compressed copies of sessions Claude Code is about to clean up, so History keeps them |
| `forgotten/` | transcript backups from older Bratty versions, which edited transcripts to forget a turn; deleted 7 days after they were made |
| `hooks-pristine/` | your hook files as they were before Bratty's hooks went in, for an exact uninstall |
| `sync-pristine/` | backups of agent files changed from **Agent Setup**: the first original of each, and the last version before the latest change (`.previous`). They can hold anything those files held, keys and tokens included |
| `scrollback/` | your shell panes' last output, only between a quit and the next launch |
| `ssh/` | the control sockets of shared `ssh` connections, and the small shell scripts that make `ssh` in a pane share them |
| `extensions/` | the web extensions you added to browser tabs (a copy of each) and their list |
| `edit/` | temporary copies of files opened from a remote host; removed when done, and at the next launch after a crash |
| `codex-tokens` | identifiers of closed panes that ran Codex, so a shared Codex server started there is still recognised (the last 256) |
| `projects.json` | the folders, rules, removed projects, pins and tasks of the Dashboard |
| `usage-cache.json` | usage counts read from session files, so they are not read again |
| `shelf/` | items switched off in Agent Setup, kept so they can be switched back on |
| `library` | where your agent library folder is |
| `notes/` | notes made from the right sidebar |
| `discarded/` | copies of files made before Discard Changes on the Changes page |
| `bratty.lock` | keeps a second Bratty from running on the same state |
| `bratty.sock`, `control.sock` | the sockets the hooks and the CLI talk to |
| `<name>.bad-<time>` | a state file Bratty couldn't read, kept aside instead of written over |

If the state folder's path is too long for a socket, the sockets and `ssh` files go to `/tmp/bratty-<your user number>/` instead.

### Elsewhere

- `~/.config/bratty/library/`: your Agent Setup library, if you create or move one there. Agent folders link into it, and moving one also rewrites paths in agent config files. Uninstall steps that delete `~/.config/bratty` delete it too: copy it elsewhere first, or those links break.
- `~/.config/bratty/config`: the theme, font and size from Settings, and what a cmux import brings, in Ghostty's syntax.
- `~/Library/Preferences/io.github.w159.bratty.plist`: macOS preferences, such as **Allow other apps to send input to bratty**.
- Browser tabs keep cookies, site data and caches as WebKit does, under `~/Library/WebKit/io.github.w159.bratty`, `~/Library/Caches/io.github.w159.bratty` and `~/Library/HTTPStorages/io.github.w159.bratty*`. **Clear Browsing Data** empties the browser's own.
- Your user's temp folder: pasted or dropped images (`bratty-paste`, removed after a day), and short-lived `bratty-*` files and folders for hook diffs, `ssh` requests, config loading and updates.
- Files you download or save yourself (browser tabs, the Files page) go where you put them, and edits to remote files are saved to the remote host.
- **Check for Updates…**, when you choose to install, replaces Bratty.app.

## What Bratty reads

- Agent session files (Claude Code, Codex, `~/.pi/agent/sessions`, `~/.omp/agent/sessions`), for History, usage, the Dashboard's Tasks, Session info, Steps and Board. Tasks also reads sessions of agents running outside Bratty, while they are being written.
- Agent configuration (skills, agents, hooks, MCP servers, plugins, settings), for Agent Setup.
- The git repositories in the folders you add, and the folder of the focused pane (on this Mac or over `ssh`) for the right sidebar.

## What Bratty changes in your agents' files

- **Hooks**: a few entries in Claude Code's `~/.claude/settings.json` (or the folder your `CLAUDE_CONFIG_DIR` names), and in `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`) if you use Codex. Only after you say yes to a diff you can read, and they come out exactly with **Bratty → Uninstall Claude Code Hooks…** and **Uninstall Codex Hooks…**.
- **Skill folders and the pi extension**, only when you choose to install them, after showing you the file:
  - `~/.claude/skills/bratty/SKILL.md` (or under `CLAUDE_CONFIG_DIR`)
  - `~/.agents/skills/bratty/SKILL.md` (Codex and others)
  - `~/.pi/agent/extensions/bratty.ts`

  Their **Uninstall** entries in the Bratty menu and **Settings > Agents** remove them.
- **Agent Setup**: switching, editing, copying, adding or removing skills, agents, MCP servers and plugins changes the other agent's own files (under `~/.claude`, `~/.claude.json`, `~/.codex`, `~/.agents` and the like) or runs that agent's own command, after a preview (switching on or off happens at once and has Undo). The library links items into each agent's folders. What is removed goes to the Trash; changed files are backed up in `sync-pristine/`.
- **`✎`, `×` and `⌘Z` undo**: Bratty changes no files for these. They drive Claude Code's own rewind menu, so Claude forks the conversation as it does when you rewind by hand, and the turns rewound past stay in the session file. See [Claude Code](claude-code.md#never-wraps-never-edits-a-session).
- **History**: resuming a session Claude Code already deleted puts it back from Bratty's archive first. **Move to Trash** on a History result moves that session's file to the Trash.

Bratty never changes the sessions of Codex, omp and pi; it only reads them (**Move to Trash** on a History result aside).

## Removing it all

1. In Bratty: **Uninstall Claude Code Hooks…**, **Uninstall Codex Hooks…**, and the **Uninstall** entries for the skills and the pi extension you installed.
2. What you copied or added from **Agent Setup** is now part of those agents: remove it there, or in the agent, first. Copy anything you want back out of `sync-pristine/` before the next step.
3. Quit Bratty, delete the app, then what it left:

```sh
rm -rf ~/Library/Application\ Support/bratty ~/.config/bratty /tmp/bratty-$(id -u)
rm -rf ~/Library/WebKit/io.github.w159.bratty ~/Library/Caches/io.github.w159.bratty ~/Library/HTTPStorages/io.github.w159.bratty*
defaults delete io.github.w159.bratty 2>/dev/null
```

The temp folder's files are cleared by macOS. Removing the app alone leaves all of the above. See [Install](install.md#uninstalling-cleanly).

## What macOS asks about

Bratty needs no privacy permissions for its own features. When macOS asks about Bratty (Accessibility, Screen Recording, Full Disk Access…), it's for a program you started in a pane, which borrows the terminal's identity; see [Troubleshooting](troubleshooting.md#why-does-macos-ask-bratty-for-permissions).
