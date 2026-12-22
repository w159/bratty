# Features

Everything Bratty does, in one page. For the short version, see the [README](../README.md); for GIFs, see [the tour](tour.md). The full docs, page by page, are in [the docs index](README.md).

## Light

- Native Swift on libghostty: no bundled browser engine, no Electron. Browser tabs use the system WebKit.
- Windows that are hidden, minimized or covered stop drawing. Nothing animates unless it means something, and what does animate runs on Core Animation, off the main thread.
- A pane that isn't the focused one redraws at most 4 times a second, and while Bratty is in the background, in Low Power Mode or running hot every pane redraws at most once a second (the sidebar rows refresh every 5 s, with no animations). The last state always lands, and typing, scrolling or clicking in a pane lifts its cap at once.
- CI fails any change that pushes idle CPU over budget, both with idle shells and with agents running. Busy cases have budgets too: agents working in hidden panes, hook events, spinner titles, restoring 120 workspaces and History's first index.
- Numbers and methodology: [scripts/BENCH.md](../scripts/BENCH.md).

## Bring your cmux setup

On first launch, if cmux is on your Mac, Bratty shows what it found ("Theme, font, 12 shortcuts and 5 open workspaces") and one button: **Bring over my cmux setup** (or press Return). Nothing is imported until you click it, and cmux's own files are never changed. The same sheet is under **Bratty → Import from cmux…**.

- theme, fonts (Nerd Font fallbacks included), shortcuts, appearance and notifications
- your open workspaces (from every cmux window) with their names, colors, directories, splits and Claude Code / Codex sessions, which resume where they were

The empty shell Bratty opened on first launch steps aside so your cmux workspaces start at the top (only if you haven't typed in it).

**Choose what to import…** shows a checkbox per part if you want only some of it. Afterwards the sheet says what came over and, in one line, what Bratty doesn't have (the browser, SSH workspaces…), so nothing disappears silently.

Changed your mind? **Undo Import** (in the sheet, and as **Bratty → Undo cmux Import** until you quit) puts `~/.config/bratty/config` back exactly as it was, restores Bratty's settings and closes the imported workspaces. Any you've changed since (split, renamed) stay open.

## Workspaces and splits

- Workspaces in the sidebar with branch and directory. Hover a row and `×` closes it; `⌘`-click or `⇧`-click picks several.
- Press-and-drag a row to reorder it (a small threshold keeps clicks, multi-select and rename working); dragging a row that's part of a selection moves the whole selection, in order. Esc cancels. The order is saved and `⌘1`–`⌘8` follow it.
- A row is named after its focused pane's folder (`~/Projects/app`) until you rename it. The line under it shows the last thing that happened there: an agent's question, error, last prompt or reply, or the last line on a shell's screen. A small glyph in front of it says what the text is (a command, output, an agent's reply, a question, an error). The trailing glyph is the state: a spinner while an agent works or a shell runs a command, a question bubble when an agent needs you, a check when it is done, a warning when it failed. The last line is read once a second while the window is visible and is never saved.
- Right-click a row (or a selection of rows) to organize it:
  - **Color** picks one of nine base colors from a 3 by 3 grid of swatches (Blue, Red, Green, Orange, Purple, Yellow, Pink, Teal, Gray), or **Custom Color…** opens the color panel. The active workspace's row is filled with its color, with a white ring, a bold title and white text. The other colored rows stay quiet: a soft tint of the color, a bar of it on the leading edge and the icon tile in the full color. A color too light for white text is drawn a little darker. The color also shows on the content header and the input legend. **Default** removes it; rows you never colored stay plain.
  - **Icon** picks the row's icon from a 6 by 6 grid of SF Symbols. Until you pick one, the icon follows what runs there: sparkles for Claude Code, a code mark for Codex, a network globe for `ssh` or `mosh`, a terminal otherwise.
  - **Pin Workspace** keeps the row at the top of the sidebar with a pin glyph. A pinned row doesn't close until you unpin it (closing its last tab or pane beeps instead), and rows can't be reordered across the pinned boundary.
  - **Add to Group** puts the row in a named group (**New Group…** makes one). A group's rows stay together under a header; click the header to collapse or expand it. The selected workspace stays visible in a collapsed group. Right-click the header to **Rename Group…**, **Ungroup** or **Close Group**. Dragging a row between two rows of a group adds it to that group; dragging it out removes it. Groups don't nest, and a pinned row isn't in a group.
  - Colors, pins, groups and which groups are collapsed are saved with the layout.
- Splits in any direction, `⌘[` / `⌘]` to move between panes.
- A new workspace (`⌘N`, `+`, the menu) starts in your home folder, or in Ghostty's `working-directory` if you set it (a path, `~/…`, or `home`). To start it in the focused pane's folder instead, set `working-directory = inherit` or `window-inherit-working-directory = true` in your Ghostty config. Ghostty itself inherits by default; Bratty doesn't unless you say so. A split starts in its pane's folder, unless you set `split-inherit-working-directory = false`. A relaunch brings every pane back in its own folder either way.
- `⇧⌘↩` (**View → Zoom Split**) maximizes the focused pane within its workspace; the rest stop rendering until you toggle it back. Closing or splitting while zoomed unzooms first. A relaunch brings each workspace back zoomed as you left it.
- Your `~/.config/ghostty/config` is read, and a `keybind` there wins over Bratty's defaults.
- Unplug or rearrange displays and the window comes back onto a screen, keeping its size when it fits.

The + button and a right-click on empty sidebar space open the launcher: New Project, New Coding Agent (those installed), New Terminal, New SSH Host, and tmux sessions no workspace owns.

tmux: sessions started from a pane are listed under its workspace, with Watch (read-only) and Attach; others are under "Other tmux Sessions". Watch keeps the window size while another client is attached; when it is the only client, tmux resizes the window to the watching pane. TMUX_TMPDIR is not changed, so `tmux ls` works as before. Bratty adds BRATTY_PANE_ID to the update-environment option of running tmux servers; Settings > Panes & Tabs turns the listing off. Limit: tmux on ssh hosts is not shown.

## Tabs

Every pane has a tab bar, and each tab is its own terminal. It looks and works like cmux's.

- `⌘T` opens a tab right after the one you're on. So does the terminal button at the right end of the bar, or a double-click on its empty part; the two buttons next to it split the pane right and down.
- `⇧⌘[` / `⇧⌘]` (or `⌃⇧⇥` / `⌃⇥`) switch tabs, `⌃1`–`⌃8` pick one by its place, `⌃9` the last. `⌥⇧⌘[` / `⌥⇧⌘]` move the tab. Workspaces moved to `⌃⌘[` / `⌃⌘]`, as in cmux; `⌘1`–`⌘9` still pick one.
- Drag a tab to reorder it. Drop it on another pane's bar to move it there, on the middle of a pane to add it to that pane's tabs, or near a pane's edge to split that pane with the tab on that side.
- `⌘W`, the tab's `×` or a middle-click closes the tab; it asks first unless the tab is an idle shell. The tab to its right comes forward, or the one to its left if it was the last. Closing a pane's last tab closes the pane. Double-click a tab to zoom its pane.
- Right-click a tab for the rest, in cmux's order: Rename Tab… (`⌘R`), Close Tabs to Left / Right, Close Other Tabs (`⌥⌘T`), Move Tab (to a new workspace or another one, or the pane beside it), Pin Tab and Mark Tab as Unread.
- A pinned tab sits at the front of the bar with a pin instead of `×`, and nothing closes it until you unpin it: `×`, middle-click and `⌘W` beep, Close Others skips it.
- A tab that needs you, or has an alert you haven't seen, gets a blue dot where its `×` goes; the workspace's row shows the state of all its tabs, and `⇧⌘J` or a notification brings the right tab to the front. In bypass or auto mode the shown tab's bar carries the **bypass** / **auto** badge.
- Tabs you can't see don't render, like a hidden workspace's panes. They keep running, and after a relaunch they come back in order, pinned ones still pinned, with the one you were on in front.
- The bar shows on every pane, one tab or more (cmux's default). To show it only once a pane has two tabs, turn off **Settings → Appearance → Tab bar on panes with one tab**; split panes then get a plain title bar.
- `bratty new-tab` opens a tab from a script, and `bratty list` shows each tab with its place (`tab 2/3`). See [the CLI](guide/cli.md).

## Agent status

- Running, needs you, done or failed, straight from Claude Code's hooks, and for Codex from what Codex itself reports in its terminal (plus its hooks for the session).
- Stopping Codex yourself (Esc) just sets the row back to idle, no alert.
- With Codex, Bratty notifies only when Codex is really waiting for you (an approval it asks you for) and when a turn ends. Auto-approved commands, `--yolo` runs and subagents never ping you.
- A Claude Code row shows its context size after the time on the right (for example "142k ctx"), taken from the latest request in its transcript.
- A ring on the pane and a badge on the row when an agent needs you. `⇧⌘J` jumps to it.
- Stop Claude Code with Esc or `⌃C` and its row goes idle within about a second: no alert, no notification, no done ✓. Claude sends no hook when it's interrupted, so Bratty takes one look at what Claude just wrote to its transcript when you press the key (nothing polls). Esc that only closed a menu leaves the row running.
- One notification per event (plus an optional reminder if you turn it on), never one per subagent. The bell keeps the last 50.
- While Claude runs subagents, the row counts them ("3 subagents"). In bypass permissions or auto mode (Codex: `--yolo`), the pane's tab bar (or header) shows a small **bypass** or **auto** badge.
- A usage limit isn't a failure: the row shows a still clock and "waiting for usage limit · resets 3pm", since Claude Code continues by itself once it resets. If it won't, or still hasn't 15 minutes after the reset, you get the usual done alert.
- A running row with no hook event and no output for ten minutes says "no output for 12m", hidden panes included. Just a hint: new output clears it within a minute.
- A row that's been done or waiting for three minutes while you looked elsewhere breathes (its check dims and brightens with a soft accent glow behind it) until you come back. Pick the delay or turn it off in Settings; with Reduce Motion on it gets a still ring instead.
- If a hook gets missed, a row's **Clear Status** (right-click, works on a multi-selection too) resets its badge and ring to idle by hand, without touching the agent process; the next hook event updates it normally again.
- If a `claude` has been running in a pane for about ten seconds and Bratty has heard no hook from it, that pane gets one calm card saying so, with the likely reason and a button: the hooks aren't installed, they're in `~/.claude` while this `claude` uses another `CLAUDE_CONFIG_DIR` (**Install There…** or **Choose Folder…**), or this `claude` started before you installed them (restart it). Once a hook arrives from a pane, it never asks again.

omp and pi report status in the sidebar (omp built in; pi through Bratty's extension). "compacting" shows while an agent compacts its context. The Bratty skill and the pi extension install with one click from the Bratty menu or Settings > Agents; a file Bratty did not write is never overwritten.

Settings > Agents also lists, per agent, the user-level settings keys, MCP servers, plugins, agents, skills and hook events. Secret values are not shown, key names only. osprey-managed items are read-only.

## Undo for the wrong session

Hover any turn of a Claude session:

- `⧉` copies the original markdown, not terminal soup. `⌥⌘C` does the same for the last reply.
- `×` rewinds to just before that prompt: that turn and everything after it are gone from the conversation. The session keeps running; Bratty drives Claude Code's own rewind (Esc Esc), so background shells and MCP servers aren't touched. Files changed in those turns stay as they are.
- `✎` does the same rewind and puts the prompt back in the input to edit.
- When Claude edited files in those turns, `×`'s card also offers **Remove and Restore Files** (Claude Code's "Restore code and conversation"): the files Claude edited with its own tools go back, over any later edits to them. Changes made by shell commands aren't covered, and if Claude Code has no file checkpoint for that turn it says so and changes nothing. **Don't ask again** remembers the button you click; Settings › General › "× on a Claude message" changes it back. `⌘Z` follows the same choice; `✎` only ever rewinds the conversation.

Sent to the wrong one? `⌘Z` while the "Sent to …" toast is up.

With Codex, `⧉` and `⌥⌘C` work the same. `×`, `✎` and `⌘Z` undo are Claude Code only, so a Codex turn shows just `⧉`.

A `!` shell command shows just `⧉` too. Rewinding to one would leave Claude Code's input stuck in shell mode.

## Sessions

- **Restart and pick up where you left off.** Quit Bratty (for an update, say) and it reopens the same workspaces, splits, directories and window, and every Claude session resumes with the flags it was started with. A Codex session comes back as `codex resume <id>` with its model, sandbox, approval, profile and `-c` flags.
- **Your shell output comes back too.** A plain shell pane shows its last output (up to 2,000 lines, as plain text) above the new prompt, under a dim "restored from your last session" line. Bratty saves it only when you quit, in its private state dir (readable only by you), and deletes it once it's shown. Panes in a full-screen program (vim, less, a TUI) or running something, and agent panes that resume, save nothing. Whatever was on screen is saved, so turn it off in **Settings → General → Restore terminal output after relaunch** if that's ever secrets.
- **History** (`⇧⌘H`): every past session is searchable, Korean included, and resumes from any directory with the right CLI. Codex sessions are in there too, marked "Codex".
- Once you've opened History, sessions are quietly archived before Claude Code's cleanup deletes them, so nothing vanishes as long as you open Bratty now and then. (Until then Bratty doesn't index anything.) Codex keeps its own sessions, so Bratty only reads them.
- If a state file (the layout, the History index, settings) is ever unreadable, Bratty keeps it aside as `<name>.bad-<time>` and starts that part fresh, instead of writing over it.
- **Session titles from the agent.** Each session shows the title Claude Code gives it (or the name you set with `/rename`), or Codex's own thread name, and follows it when the agent writes a new one. Bratty never calls a model for it. Names you type yourself are never touched.

## Codex

Codex CLI gets most of what Claude Code gets, by listening only:

- **Status and notifications**: running, needs you ("Permission: Bash"), done and failed, with the same ring, badge and `⇧⌘J`. They come from Codex itself: its terminal UI reports its state in its own pane (OSC 7501), so each pane's status is that codex's, even when its hooks can't say which pane they're from. Bratty takes it only while codex is the pane's foreground program (a codex inside ssh or tmux reports through hooks only). Stopping it with Esc sets the row back to idle with no alert.
- **Sessions from hooks**: resume, History and titles need to know which session runs in which pane, which Codex's hooks tell. Codex runs all sessions on one shared background server by default, whose hooks name the pane that started it, so Bratty matches a new session, when it starts a turn, to the pane whose codex started a turn at that moment, and only one to one (two panes prompted in the same second, or a codex outside Bratty prompting as a pane's does, stay unmatched rather than mixed up; their status is still right, and the next prompt matches them). A background server started outside Bratty sends Bratty no hooks: status works, the session isn't remembered for resume (Bratty says so once).
- **No floods**: Bratty notifies only when Codex is really waiting for you and when a turn ends. Auto-approved commands, `--yolo` runs and subagents never ping you.
- **Resume on restart** as `codex resume <id>`, with its model, sandbox, approval, profile and `-c` flags. cmux's Codex panes come back the same way when you import.
- **Session titles** from Codex's own thread name, **History** (marked "Codex") and **copy as markdown** (`⧉`, `⌥⌘C`).
- **Claude Code only**: edit and resend (`✎`), remove (`×`) and `⌘Z` undo send. A Codex turn shows just `⧉`.

The hooks go in `~/.codex/hooks.json` (or `$CODEX_HOME/hooks.json`), and Codex asks once to trust them; see [below](#never-wraps-claude-or-codex).

## Any agent, and agents driving Bratty

- **Any agent, via OSC 7501.** A program that prints its own status, as Codex does, gets the same ring, badge and one notification per wait: `printf '\e]7501;state=blocked:app=my-agent\e\\'`, from `my-agent` itself (a file shown with `cat` can't). Status only, no session. See [any agent](agents.md#any-agent-osc-7501).
- **`bratty wait`.** An agent in one pane can start another in a new workspace (`bratty new-workspace --background --cmd "codex '…'"`, which doesn't switch your screen), block until it's done or needs you (`bratty wait <pane>`, event-driven, no polling), and read its reply. `bratty list --json` names each pane's agent, state and session. There's a Claude Code skill for it; see [Bratty for agents](agents.md).

## Korean input

- Bratty fixes the cases where upstream Ghostty drops or mangles Hangul while composing: Enter, Shift+Enter, Backspace on the last jamo, Esc, `⌘T` and `⌘V` mid-syllable, and the first jamo committing on its own.
- Shortcuts with `⌃` or `⌥` (`⌃⌘S`, `⌥⌘C`…) work with the Korean input source on, too.
- Hangul renders in D2Coding at exactly two cells, whatever Latin font you use. D2Coding is the default on Korean systems.

## SSH and remote files

- `ssh` typed in a pane shares its connection (OpenSSH ControlMaster, with the socket in Bratty's private state folder and no persistence after you log out). Bratty stores no passwords or keys, and host key checking stays with OpenSSH. Non-interactive `ssh` (git, rsync, scripts) is left alone. Turn it off in Settings, General.
- A new tab or split opened from a pane that is logged in over `ssh` connects to the same host: Bratty starts your local shell there and types the same `ssh` command (its options and destination, without any remote command or port forwards), so the shared connection logs you in without another password. A local pane, or an editor or browser tab, follows the workspace's ssh session when the workspace has only one. Logging out leaves a local shell. **New Local Tab** in the tab menu opens a local shell when you want one, a new workspace is always local, and Settings, General has a toggle to turn this off.
- A file explorer opens beside the terminal by itself when the focused pane runs `ssh`, and goes away when it does not. The chevron in its header collapses it to a narrow rail; click the rail to bring it back. **View, Remote Files** (`⌥⌘F`) toggles it by hand, and Settings, General can turn the automatic opening off. It rides the shared connection, so there is no second password or 2FA prompt. Without a shared connection it works only when your keys or agent allow a login without a prompt.
- Browse with the outline and the path bar. The Name, Size and Modified columns resize by dragging their dividers, and the panel resizes by dragging its edge. Double-click a folder to enter it, or a file to edit it (see below). **Download** in the context menu saves it to `~/Downloads`.
- Drag files in from Finder to upload them; drag files out to Finder to download them.
- Right-click for Download, Upload Files…, New Folder, Rename, Delete, Copy Path, Insert Path in Terminal and Refresh.
- Nothing is overwritten unasked: a name clash on upload asks Replace, Keep Both or Skip; a rename onto an existing name is refused; an upload is written under a temporary name and moved into place only when complete. Delete asks first and removes a file or an empty folder only.
- Not yet: folders as a whole (upload, download, delete), pasting images and dropping files into the terminal.

### Editing a remote file

- Double-click a file in Remote Files, or right-click it and choose **Edit**, to open it in a new tab next to the terminal tab. Opening a file that is already open selects its tab.
- `⌘S` saves back to the server. The upload goes to a temporary name and is renamed over the original, so a failed save leaves the server's copy as it was. The file keeps its line endings (LF or CRLF) and its mode.
- If the file changed on the server since you opened it, Bratty asks whether to overwrite, reload or cancel. Closing a tab with unsaved changes asks Save, Discard or Cancel. A dot before the tab title marks unsaved changes.
- Markdown files (`.md`, `.markdown`, `.mdx`) get an **Edit / Split / Preview** switch. The preview never loads anything from the network. An image whose target is a path on the same host (relative to the file's folder, or absolute) is fetched over the same connection and shown, scaled to the text width, up to 12 per document. Any other target (`http`, `https`, `data`, `file`, anything with `://`), and an image that is missing or cannot be decoded, shows as its alt text.
- The editor refuses text files over 5 MB and files that are neither UTF-8 text nor an image, and offers Download instead.
- **Image preview.** Opening a PNG, JPEG, GIF, HEIC, TIFF or other bitmap image shows it read-only in the tab (no Save), scaled down to fit and never past its own size. Bratty decides by decoding the bytes, not the extension. Limits: 25 MB per image (over that the tab says so, with the size), decoded at 4096 pixels on the longest side at most, first frame only for animated files. SVG and PDF are not previewed.
- Editor tabs are not restored after a relaunch. The working copy lives in Bratty's private state directory and is deleted when the tab closes.

## Images in the terminal

- The terminal draws images sent with the **Kitty graphics protocol**, and keeps them across the idle GPU release (`bratty-apptest --images` checks both and the query answer).
- iTerm2 inline images (OSC 1337) and Sixel are not supported. Tell a tool to use kitty output, for example `chafa -f kitty` or `kitten icat`.

## Browser tab

- The globe button on a pane's tab strip opens a browser tab in that pane; **New Browser Tab** (`⌥⌘B`) opens one in the focused pane. It uses the system WebKit engine; it does not share sign-ins or bookmarks with any other browser.
- Type an address or a search in the address field (`⌘L`). `⌘R` reloads; `⌘[` and `⌘]` go back and forward.
- Only `http` and `https` pages load. `http://localhost` works for local dev servers; other plain `http` sites are subject to App Transport Security. Camera and microphone requests are denied. Downloads are not supported yet.
- **Clear Browsing Data…** removes all cookies and site data. Browser tabs are not restored after a relaunch.

Links from ssh sessions open in a Bratty tab that uses the server's network: its localhost, its internal names (looked up by the server) and its internal addresses. This covers clicked and OSC 8 links, links in a remote file's preview, new windows from a page, typed addresses and the browser button. If the session has no shared connection, the tab asks: "Connect Through <host>" starts a background ssh connection with the session's options (no password prompt; closed with the last tab and at quit), or "Open on This Mac". If the server refuses forwarding, the tab says so. Microsoft sign-in and 365, and your "never open in Bratty" sites, open outside Bratty. Links clicked in ssh inside a local tmux use the server's network too; if Bratty cannot ask tmux, the tab explains that and does not load the link.

Tabs that go through an ssh host never get browser extensions or force-click link previews. In a split tmux window, Bratty asks you to choose when its panes are not all on the same host or all local.

A link clicked in an ssh pane opens in a Bratty tab marked "via <host>", whatever "Open links in" says, that reaches the network and the host's localhost through the pane's existing connection. Each host has its own cookies; forwards end with the last tab and at quit. While a host tab is open, other programs on this Mac can use the same connection. In Settings > Browser, turning off "Send a host tab's traffic through the host" limits this to localhost links, and turning off "Open links from ssh sessions in Bratty, through the host" makes these links follow "Open links in" like any other (a localhost link then means this Mac). Limit: ssh run inside a local tmux is not detected, so its links are treated as local. A page or redirect that goes to a localhost port not yet forwarded asks first (default: don't forward); this includes pages served by the host. WebRTC peer connections are off in host tabs, so sites that need them (calls, for example) do not work there; open those in another browser.

Microsoft sign-in and Microsoft 365 links, and sites you add, always open outside Bratty. "Open in Edge" and "Open in ego lite" are in the tab's menus and the View menu.

### Browser extensions

Off by default (Settings > Browser). Install from a folder or .zip; Bratty keeps its own copy and shows the name, permissions and sites before installing. Later permission requests ask, and the default is no. Extension actions are in the browser tab's "..." menu. No Chrome Web Store download, no .crx, no native messaging. Some Chrome extensions will not work. An extension can read the pages it is allowed on. Turning the main switch on or off applies to new browser tabs.

## Updates

Bratty runs on Apple silicon with macOS 26 or later; on any other architecture it neither offers nor installs an update.

- **Bratty, Check for Updates…** looks at the latest release of `w159/bratty` on GitHub. Bratty contacts the network only when you choose it; there is no background check.
- Before installing, Bratty checks the download's SHA-256, its code signature, and that it is signed by the same Developer ID team as the running app and is a newer version. A build without a Developer ID signature (a local dev build) cannot update itself and offers the release page instead.

## Managing agents

Settings > Agents starts with one table of what claude, codex, omp and pi have at user level: a row per MCP server, skill, custom agent, command hook and plugin, a column per agent (present, missing, differs, not possible). Filter by kind or show only differences. A row's menu copies the item to an agent that lacks it, or replaces a different copy. Plugin rows only show where each is installed: plugins do not convert between agents.

Below it, the per-agent list manages plugins, MCP servers, settings, custom agents, skills and command hooks. Listing marketplaces runs at once (it is read only). Everything else shows the command or the file edit first; nothing runs or is written until you confirm. While a change is applied, the table, the list and Sync are off, and all three read the files again afterwards. A copy or replacement that lands outside the agent's folder (through a link) asks a second time. Adding or copying an MCP server means the target agent starts it by itself at its next start.

- **Marketplaces** (claude, codex, omp): list, add, remove, refresh. codex has no plugin update; **Update...** offers to refresh its marketplaces.
- **pi packages**: list (from `packages` in pi's settings.json), install, remove and update all, by pi's own commands. A package runs code: review its source first. The buttons are off when pi is not installed.
- **omp and pi hooks** are TypeScript files; Bratty only opens their extensions folder.
- **pi and MCP**: pi reads `mcp.json` with its built-in MCP support (turned off by `-builtin:mcp` in its settings).

Limits:

- Items managed by osprey are read-only.
- A setting that looks like a secret or loosens permissions is not edited; open the file instead.
- The table compares a server's command, URL and on/off state, a skill's files, an agent's name, description and prompt, and a hook's event, matcher and command. Env and header values are not compared, and Bratty's own hooks are not listed.
- A server that differs only in being disabled has no Replace.
- A hook command that may hold a secret is shown as "(hidden: may hold a secret)" and is not copied or added; have the command read the value from a file or the keychain. This errs on the side of hiding (any `-H` header, for one).
- Replacing a custom agent lists what the replaced one loses, such as its tool or sandbox limits.
- For claude and codex, editing an MCP server removes it and adds it again. It is refused when env variables, headers or other fields would be lost; if the add fails, the server is put back as it was. Before a removal Bratty checks that the server is still the one previewed and keeps the first original of the file, plus one rolling copy (`.previous`) of the version just before the latest removal or edit.
- For omp and pi, the command or URL of a server with env variables, headers or a bearer setting is not changed (they would go to the new address); open the file.

## Syncing agents

Settings > Agents, **Sync** copies MCP servers, skills, custom agents and command hooks (claude and codex) from one agent to others, and can change one setting in each target. **Preview** lists every step and everything that will not carry over. Nothing runs or is written until you press **Apply...** and confirm.

Limits:

- Values of env variables and headers are never copied; the preview names the ones to set yourself. A server whose URL or arguments look like they hold a secret is not copied.
- An existing server, skill or custom agent with the same name is left alone unless **Replace existing** is on (off by default). A server is then replaced by the edit above; the old skill or agent goes to the Trash. A skill that an agent only reads from another agent's folder is not replaced from there.
- Plugins are not converted.
- One setting can be changed per run, in claude, codex, omp or pi; setting it overwrites the old value.
- One file is edited once per run: if two changes need the same file, the preview says which to run again after Apply.
- Files managed by osprey are not touched. A skill with a link that leads outside its folder is not copied.
- Skill removal moves folders to the Trash.
- Apply stops at the first failure; steps already done are not undone, except that a replacement that fails puts the old copy back from the Trash (or says it is in the Trash). When Bratty edits a file itself, it keeps the first original in `sync-pristine` (in Bratty's Application Support folder). From the second change on, it also writes the version just before that change to one rolling `.previous` file beside it (readable only by you).

## Settings

`⌘,` opens a real Settings window: a gallery of 26 popular themes (Nord by default; Catppuccin, Tokyo Night, Gruvbox, Solarized, Dracula and more), fonts, appearance, notifications and general options.

**Colors** (in Settings) lists each color so you can set it by hand on top of the theme:

- App colors: the sidebar background, row hover and selection, the three text levels, the accent, the separator, the agent state colors and the eight workspace colors. Each has a light value and a dark value, a reset, and **Reset All Colors** (app colors only; terminal colors are reset one at a time). They are saved in Bratty's `settings.plist`. The sidebar color is not used while the sidebar matches the terminal.
- Terminal colors: background, foreground, cursor, selection and the 16 ANSI colors. They are written to `~/.config/bratty/config` as Ghostty keys, apply to both the light and the dark theme, and stay when you choose another theme. Reset removes the key so the theme's color returns.

Panes start with `TERM=xterm-256color`, which remote hosts know, so `ssh` sessions keep their colors. To get Ghostty's own entry back, put `term = xterm-ghostty` in your config, or turn on **Report as Ghostty to local panes** (Settings → General, off by default): new panes then start with `TERM=xterm-ghostty` unless your config sets `term`, and a new tab or split that starts `ssh` for an ssh workspace types `TERM=xterm-256color ssh ...`. An `ssh` you type by hand in such a pane may need `TERM=xterm-256color ssh host`. Panes already open keep their TERM.

Your `~/.config/ghostty/config` is read; Settings saves to `~/.config/bratty/config`, which wins for the keys it sets.

**Allow other apps to send input to bratty** (Settings → General, off by default) lets scripts like Raycast or Hammerspoon use `bratty send`, `bratty new-workspace --cmd` and `bratty new-tab --cmd` from outside Bratty. Leave it off unless you need it; from inside a pane they always work.

**Allow agents to type into other panes** (Settings → General, off by default) lets an agent in one pane use `bratty send`, `split`, `close`, `focus` and `rename` on a different pane; each agent's own pane always works.

**Background redraw rate** (Settings → General) picks how often panes that are not focused redraw: *Full rate everywhere* (no cap), *Balanced* (the default: 250 ms for a pane that is not focused, 1 s while Bratty is in the background or power is low) or *Maximum saving* (500 ms and 2 s). Open panes follow at once.

**Hide secrets from panes** (Settings → General, off by default): a new pane gets an empty value for each variable whose name has KEY, SECRET, TOKEN, PASSWORD, PASSWD or CREDENTIAL(S) as an underscore-separated word after the first (`API_KEY`, `GITHUB_TOKEN`; not `KEYBOARD` or `TOKENIZERS_PARALLELISM`). The **Keep** field lists exact names to leave alone, comma separated; it starts as `ANTHROPIC_API_KEY` so Claude Code keeps working. `SSH_AUTH_SOCK` and `BRATTY_*` are never touched. Panes already open keep their environment. Ghostty can only add or replace a pane's variables, so a hidden one is empty, not removed.

**Context warning** (Settings → General, Off by default): choose 100k, 150k, 200k or 500k tokens, and the "142k ctx" in a sidebar row takes the failed-state color from that size up. No notification or sound.

### App icon

- Settings has an **App Icon** grid with six icons in the same shape: Aubergine (the default), Graphite, Midnight, Forest, Ember and Blush. A saved choice that no longer exists shows as Aubergine.
- The choice changes the Dock icon while Bratty is running. Finder, and the Dock when Bratty is not running, show the default Aubergine icon, because Bratty never rewrites its own bundle.
- **About Bratty** shows the version, with links to the repository, the license, third-party notices and credits.

## Never wraps `claude` or `codex`

Bratty only listens, through hooks and the files the agents already write. `claude` and `codex` start, run and print exactly as they do without Bratty. Before installing the hooks Bratty shows the exact diff to your `settings.json` (Claude Code) or `~/.codex/hooks.json` (Codex, or `$CODEX_HOME/hooks.json`); uninstall puts it back byte for byte, and if you edited it since, only Bratty's lines come out. Bratty adds its Codex hooks after yours, so the hooks you already trusted stay trusted.

**Codex asks once.** Codex runs a new hook only after you trust it: the next time it starts it shows "Hooks need review", and you choose **Trust all and continue**. If you skip it, Codex runs without them and Bratty says so in the pane, once.

## Troubleshooting

### Why is Claude's prompt a dark band on a light theme?

Claude Code's own theme defaults to dark, so it paints its prompt row dark whatever your terminal looks like. Run `/theme` in Claude and pick Auto. It then follows Bratty's colors, light or dark.

### What does Bratty write to disk, and how do I remove it?

Its state dir `~/Library/Application Support/bratty` (layout, settings, the sessions index, the History archive, any `forgotten/` backups left by older versions (deleted after 7 days), `hooks-pristine/`, and between a quit and the next launch `scrollback/`, your shell panes' last output), `~/.config/bratty/config`, and the hooks it adds to `~/.claude/settings.json` (and `~/.codex/hooks.json` if you use Codex). To remove it all: Bratty → Uninstall Claude Code Hooks… (and Uninstall Codex Hooks…), delete the app, then delete those two paths and its preferences (`defaults delete io.github.w159.bratty`: the hooks offer you answered and Secure Keyboard Entry). Bratty has no telemetry; its own network use is Check for Updates, browser tabs and Remote Files.

### The sidebar never updates for a `claude`

Usually the hooks aren't where that `claude` looks for them. If you export `CLAUDE_CONFIG_DIR` in your shell rc and open Bratty from the Dock, Bratty installs the hooks into `~/.claude/settings.json` while `claude` reads another folder. Bratty notices (a card in the pane: "Bratty isn't receiving Claude Code hooks from this pane") and offers to install them in the right one.

### Why does macOS ask Bratty for permissions?

Programs you start in a terminal borrow its identity for macOS privacy prompts (Accessibility, Automation, Contacts, Full Disk Access…), so when a script or app you launch from Bratty wants one, macOS asks about Bratty. That's macOS, and Terminal, iTerm2 and Ghostty work the same way. Bratty needs none of these for its own features, so grant only what the program you're running needs, or start that program outside the terminal.

### macOS keeps asking even though Bratty is already allowed

macOS remembers a permission together with the app's signature. If an older Bratty with a different signature (a build from source, say) was allowed, System Settings still shows Bratty as on, but the Bratty you run now doesn't match it, so macOS asks again. Reset that entry once and allow it at the next prompt:

```sh
tccutil reset Accessibility io.github.w159.bratty   # or ScreenCapture, AppleEvents…
```

The same goes for Screen Recording: after switching from a dev build, Bratty can keep asking for it although it's ON in System Settings. Reset it and allow it once:

```sh
tccutil reset ScreenCapture io.github.w159.bratty
```
