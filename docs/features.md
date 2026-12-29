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

**Agent Setup** (a page of the Dashboard; Settings > Agents has a button to it) lists the skills, agents, hooks, MCP servers, plugins and settings keys of every agent, and changes them. See "Agent Setup" below.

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
- **History** (`⇧⌘H`): every past session is searchable, Korean included, and resumes from any directory with the right CLI. Codex, omp and pi sessions are in there too, marked with their name.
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
- The right sidebar opens on **Files** by itself when the focused pane runs `ssh`, and closes again when the session ends. Close it yourself and it stays closed until you start another `ssh` session. Settings, General can turn that off. It rides the shared connection, so there is no second password or 2FA prompt. Without a shared connection it works only when your keys or agent allow a login without a prompt. See [The Files page](#the-files-page).

## The Files page

- **View, Files** (`⌥⌘F`) opens the right sidebar on Files, or hides it when Files is in front. It shows the focused pane's folder on this Mac, or the host's files when the pane runs `ssh`, and follows the pane. **Pin folder** in the `...` menu keeps it where it is; **Working folder** goes back.
- The crumbs on top open each folder above. The `...` menu has Upload here, Working folder, Hide hidden files, New file, New folder, Refresh, Sort by (name, size, modified) and Pin folder.
- A click on a folder opens or closes it; a double click makes it the root. A click on a file previews it in a tab with a slanted title that the next preview replaces; a double click, or typing in it, keeps the tab.
- Type to filter the listed files; Escape clears. Arrows move, Space previews, Return renames, Delete or `⌘⌫` removes, `⌘↓` opens, `⌘↑` goes up, `⌘R` refreshes, `⌘C` copies paths. `⌘` and `⇧` clicks select several.
- Over `ssh`, right-click one or more files and folders for **Download to Downloads**, **Download To...** and **Delete**. A folder downloads with everything in it except symbolic links, and is deleted with everything in it. Deleting is final, because a server has no Trash: Bratty counts what is inside before it asks, removes only what it counted, and shows a Cancel button while it runs. Cancelling, or an error partway, does not bring back what is already deleted.
- Files in a git repository on this Mac carry a small mark (M, A, U, R, D), folders a dot. From a sidebar 520 points wide, files also show size and date.
- Drag a file into the terminal to type its path. Drag files in from Finder to copy or upload them; drag files out to Finder to copy or download them.
- On this Mac, removing moves to the Trash. On a server it deletes, after asking, a file or an empty folder. A link is removed as the link: nothing behind it is touched.
- Nothing is overwritten unasked: a name clash on upload asks Replace, Keep Both or Skip; a rename onto an existing name is refused; an upload is written under a temporary name and moved into place only when complete.
- Not yet: uploading or downloading whole folders to or from a server.

### Editing a remote file

- Double-click a file in Files, or right-click it and choose **Edit**, to open it in a new tab next to the terminal tab. Opening a file that is already open selects its tab.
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

## Dashboard

**View > Dashboard** (`⇧⌘O`) opens one window with five pages, and your open workspaces below them.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/screenshots/dashboard-overview-dark.png">
  <img src="../assets/screenshots/dashboard-overview-light.png" alt="The Dashboard's Overview: agents that need you, agents at work, repositories that need attention and tokens per day" width="800">
</picture>

- **Open**: every workspace of the main window. Pick one, open a project, start an agent or press Go to, and its terminals show in the Dashboard, with New tab, Split and the right sidebar (`⌥⌘R`). It is the same workspace as in the main window: its terminals move to the window you use, and nothing restarts.
- **Overview**: agents that need you, that are working, and that are open but idle or finished, each with a button to go there, and the usage of Claude Code, Codex, omp and pi over the last 14 days. An agent running outside Bratty shows while it writes its session file.
- **Projects**: the git repositories in the folders you add, with branch, ahead, behind, changed and conflict counts. Search (`⌘F`), sort, pin, select several, Fetch, Fetch all, Pull (fast-forward only), Push..., Open Terminal Here, Start agent and Reveal in Finder. **Fetch every 15 minutes** is off by default. **Folders and Rules...** has the folders to watch, how deep to look, and what to leave out: a folder name (`_archive`, `*-old`), a path below a watched folder (`Agentic/_archive`; `*` stays inside one folder, `**` crosses them) or a regular expression between slashes (`/backup|legacy/`). Upper and lower case are the same. **Remove from List** takes a repository off the list until you put it back there; its files stay.
- **Activity**: open agents and past sessions of every agent, filtered by agent and repository.
- **Tasks**: the to-do list of every open agent as it works through it, with its subagents and background commands. Your own tasks are on the [Board](#right-sidebar) page of the right sidebar.
- **Agent Setup**: below.

The folders, rules, pins and tasks are saved in `projects.json` in Bratty's state folder.

## Right sidebar

**View > Right Sidebar** (`⌥⌘R`), or the button at the end of the title bar, shows a panel on the right. Each workspace keeps its own tabs and width, starting with Files; the `+` menu opens the other pages, or makes a new Terminal, Browser tab or Note (a Markdown file in Bratty's state folder). The pages follow the focused pane.

- **Files** (`⌥⌘F`): see [The Files page](#the-files-page).
- **Changes** (folders on this Mac only): the git changes of the pane's folder, or of the commits since upstream, with diffs inline or side by side. Stage, unstage, commit staged, and Discard Changes..., which first copies the file to `discarded/` in Bratty's state folder.
- **Steps**: what the agent in the pane did, step by step, with Copy Input, Copy Output and Show in Terminal.
- **Session info**: the session's overview, trace, prompt, context, tasks and raw data, for Claude Code, Codex, pi and omp. Cost comes from a dated price table; a model not in it shows none.
- **Terminals**: what is running for the workspace: panes, tmux sessions, windows and panes (on this Mac and on the pane's ssh host), subagents, background shells and servers.
- **Board**: your open tasks, the open items of `TODO.md`, `ROADMAP.md` and `docs/ROADMAP.md` in the project, and the to-do lists of its agent sessions. Edit, tick off, copy, or hand an item to an agent.

## Agent Setup

A page of the Dashboard; **Settings > Agents > Open Agent Setup** goes there too. One list across claude, codex, omp and pi. The same item in several agents is one row with a column per agent: the agent's mark when it is on, a dashed outline when off, a dot when the versions differ, a small link when the agent reads it from another agent's folder, a dash when it cannot be there (point at it for the reason), and a plus on hover to copy it there; click a mark to switch it. The switch shows a middle position when an item is on for some agents only. Above the list, each agent shows how many items it has on; click one to see only its items. Search (`⌘F`), filter by state, tick rows (shift-click for a range) and use the floating bar for Turn On, Turn Off, Copy to and Remove.

- Turning on or off happens at once and has Undo. Removing, copying and syncing show one sheet first: what happens to each item, with the technical steps and paths behind Show details. Removed files go to the Trash; for a link only the link is removed.
- The details pane shows where an item lives and how the agents differ, and edits the file (with line numbers and an edited mark, naming the agents that share it), the MCP command or URL, or the hook. A broken JSON or TOML file is not saved.
- **Library** is one folder of skills and agents linked into each agent, in `~/.config/bratty/library` or a folder you choose, grouped by kind, with the filters On anywhere, Off everywhere, Different from the list and Missing source. Removing a library item from one agent keeps the original. **Review and Sync** shows the differences per agent and you pick which to apply. **Clean Up Missing Entries** drops list entries whose source is gone. A folder your agents only link into is never used on its own: **Move the library into Bratty** copies it, points the links and the paths in agent config files at the copy, and leaves the old folder untouched.
- **Settings** shows each agent's keys, with secret-looking values hidden until you reveal them. Keys that loosen safety carry a warning.
- Add skills, agents, hooks, MCP servers, plugins and marketplaces from the Add button, for one or several agents.

Limits:

- Values of env variables and headers are never copied. Plugins are not converted between agents.
- Library commands and hook folders are linked as one folder and cannot be switched one by one.

## Browser tabs

A new tab shows a start page with the servers started from the workspace's panes (not those inside a detached tmux) and the pages visited since Bratty started. The address field takes a URL or a search; `⌘L` goes to it, `⌘R` reloads, `⌘F` finds in the page. See [SSH and remote files](#ssh-and-remote-files) for tabs that go through a host.

## Settings

`⌘,` opens a real Settings window: a gallery of 68 themes (16 light, 52 dark; Nord by default; Bratty Graphite, Catppuccin, Tokyo Night, Gruvbox, Solarized, Dracula and more; pointing at one previews it on the whole app, Esc goes back), fonts, appearance, notifications and general options.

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

Its state dir `~/Library/Application Support/bratty` (layout, settings, the sessions index, the History archive, any `forgotten/` backups left by older versions (deleted after 7 days), `hooks-pristine/`, the Dashboard, Agent Setup and right sidebar files listed in [Privacy and files on disk](guide/privacy.md), and between a quit and the next launch `scrollback/`, your shell panes' last output), `~/.config/bratty/config`, and the hooks it adds to `~/.claude/settings.json` (and `~/.codex/hooks.json` if you use Codex). To remove it all: Bratty → Uninstall Claude Code Hooks… (and Uninstall Codex Hooks…), delete the app, then delete those two paths and its preferences (`defaults delete io.github.w159.bratty`: the hooks offer you answered and Secure Keyboard Entry). Bratty has no telemetry; its own network use is Check for Updates, browser tabs, `ssh`, and git fetch, pull and push when you ask (or every 15 minutes if you turn that on).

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
