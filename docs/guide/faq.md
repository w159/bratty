# FAQ

<!-- description: Is Bratty a cmux alternative, does it work with Codex or without Claude Code, does it phone home, and more. -->

## Is Bratty a cmux alternative?

Yes, with a smaller scope. It has no cmux code in it. Here's [how Bratty and cmux differ](vs-cmux.md).

## Why not Ghostty and tmux?

That is a fine setup. Bratty adds a sidebar that knows which agent is waiting on you, a prompt you can take back, and Claude Code and Codex sessions that resume after a relaunch. Your Ghostty config comes along as is ([Configuration](configuration.md)).

## Does it work without Claude Code?

Yes. Say no to the hooks and it's a terminal with a sidebar, tabs and splits. Agent status and the hover actions only wake up when a `claude` (or `codex`) is running in a pane.

## Does it work with Codex?

Yes. The Codex CLI gets status, notifications, resume on restart, its own session titles, History and copy as markdown. Edit, remove and undo send are Claude Code only. Codex asks once to trust Bratty's hooks ("Trust all and continue"); until you do, it runs without them. See [Codex](codex.md).

## Other agents? Linux?

Any CLI runs in it. Resume, History and the hover actions are built for Claude Code and Codex, but any agent gets status and notifications by reporting its state with one escape sequence (OSC 7501) ([Any agent](any-agent.md)). There is no Linux or Windows version.

## Does it phone home?

No. There is no telemetry and there are no crash reports. **Check for Updates…** asks GitHub for the latest release, only when you click it. Everything it writes to disk, and how to remove it, is in [Privacy & files on disk](privacy.md).

## Is there a browser?

Yes, a browser tab in any pane (`⌥⌘B`), using the system WebKit engine. Agents cannot drive it. See [all features](../features.md#browser-tab).

## Will you add feature X?

Only if it stays light. [Open an issue](https://github.com/w159/bratty/issues) and say who it's for.

## Links from ssh sessions

A link from an ssh pane loads with that server's network. When Bratty says there is no shared connection (ssh was started by a full path, a script, `ssh -o ...`, or before sharing was on), choose "Connect Through <host>". This needs a key or agent login, and a host key ssh already knows. If it fails, run `ssh <host>` again in the pane and reload. If the page says forwarding was refused, the server has `AllowTcpForwarding no` or does not permit that address. In a host tab, type `name/` (with the slash) to reach a single-word internal name.

Links clicked in ssh inside a local tmux use the server's network too. If Bratty cannot ask tmux, the tab says so and does not load the link.
