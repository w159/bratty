# Install

Bratty, a light terminal for Claude Code and Codex, runs on macOS 26 or later, on Apple silicon. It's one app, with the `bratty` command line tool inside it.

## Download

Download [bratty-arm64.dmg](https://github.com/w159/bratty/releases/latest/download/bratty-arm64.dmg), open it and drag Bratty.app to Applications. The zip and older versions are on [GitHub Releases](https://github.com/w159/bratty/releases).

To use `bratty` from other terminals too, link it into any folder on your `PATH`, for example:

```sh
ln -s /Applications/Bratty.app/Contents/Resources/bin/bratty ~/.local/bin/bratty
```

## Build from source

`scripts/bootstrap.sh` fetches the pinned Ghostty and Zig and builds the terminal framework, then `App/scripts/bundle.sh` builds `App/build/Bratty.app`. The details, and the test harnesses, are in [App/README.md](https://github.com/w159/bratty/blob/main/App/README.md) and [CONTRIBUTING.md](https://github.com/w159/bratty/blob/main/CONTRIBUTING.md).

## Updating

**Bratty → Check for Updates…** asks GitHub for the latest release, only when you click it, and installs it after checking it. You can also replace Bratty.app with a newer download by hand. Either way, quitting for the update loses nothing: Bratty reopens the same workspaces, splits and folders, and every Claude Code or Codex session resumes where it was (see [Workspaces & panes](workspaces.md#after-a-relaunch)).

## Coming from lmux

lmux cannot update itself to Bratty: install Bratty by hand once. At its first start Bratty copies your lmux settings, layout and history (see [Privacy & files on disk](privacy.md)); lmux's files stay as they are. Quit lmux first: while it is running, Bratty asks you to quit it, or to start without copying.

## Uninstalling cleanly

Bratty adds a few hooks to your agents' settings. Take those out first, while Bratty is still there:

1. In Bratty, choose **Bratty → Uninstall Claude Code Hooks…**, and **Uninstall Codex Hooks…** if you installed those. If you haven't edited the file since, it goes back byte for byte; if you have, only Bratty's lines come out. Uninstall the skills and the pi extension too, if you installed them.
2. Quit Bratty and drag Bratty.app to the Trash.
3. Delete what's left, with the commands in [Privacy & files on disk](privacy.md#removing-it-all). That page lists everything Bratty writes, and what to keep from it first.
