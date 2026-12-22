# Bratty and cmux

<!-- description: What Bratty and cmux share, where Bratty differs, and when cmux is the better pick. -->

Bratty borrows its layout from [cmux](https://github.com/manaflow-ai/cmux) and has a smaller scope. It contains no cmux code.

## What's the same

- **The layout.** A sidebar of workspaces on the left and your panes on the right.
- **Splits and tabs**, with shortcuts to move between them.
- **Notifications.** The workspace that needs you lights up in the sidebar, and `⇧⌘U` jumps to the latest unread one.
- **libghostty.** Both read your Ghostty config.
- **Your cmux setup.** On first launch Bratty offers to bring over your theme, fonts, shortcuts and open workspaces from cmux.

## What Bratty adds or does its own way

- Edit, remove or undo a sent turn (`✎`, `×`, `⌘Z`) in Claude Code.
- History (`⇧⌘H`) over past Claude Code and Codex sessions.
- Remote files, and links opened through the host, in `ssh` panes.
- One manager for Claude Code, Codex, omp and pi in Settings.

## When cmux may be the better pick

Bratty does not have these: agents driving the browser, a remote daemon for SSH workspaces, a phone app, a command palette, sidebar widgets for ports and pull requests, or a CLI that can do everything the app can. Check [cmux's documentation](https://cmux.com/docs) for what it offers today.

## Moving over

[Switching from cmux](from-cmux.md) covers the one-click import, what comes over, what doesn't and how to undo it.

## Coming from Ghostty and tmux

- **Your Ghostty config works as is.** Themes, fonts and `keybind` lines behave the same. See [Configuration](configuration.md).
- **No prefix key.** Workspaces replace tmux sessions and windows, and splits replace panes. `⌘D` and `⇧⌘D` split, `⌘[` and `⌘]` move between panes.
- **There's no server.** Running processes don't survive a quit the way they do in a detached tmux session. Claude Code and Codex sessions resume on the next launch, but a build or a dev server has to be started again.
- **Running tmux in a pane** still works, and Bratty lists its sessions under the workspace. An agent inside tmux reports status through its hooks only.

## FAQ

### Is Bratty a fork of cmux?

No. It is MIT licensed and there's no cmux code in it. It began as a fork of an MIT-licensed project by Soohwan Kim (see [LICENSE](../../LICENSE)).

### Can I keep cmux installed?

Yes. The import only reads cmux's files and never changes them, and **Undo Import** puts Bratty back the way it was.
