#!/bin/bash
# Headless app harness: workspaces, splits, focus-by-click, hooks -> sidebar ->
# notify decision, CLI, hooks installer, persistence round trip. No window is
# shown, no focus is taken, no system notification is posted, and nothing
# outside a temp dir is written (state dir, sockets and settings.json are temp).
#
#   App/scripts/apptest.sh                  run the checks (panes that run a shell get an isolated zsh:
#                                           temp ZDOTDIR / HISTFILE, see isolated-shell.sh)
#   App/scripts/apptest.sh --quick          only the main pass (no restore / 50MB transcript / latency runs)
#   App/scripts/apptest.sh --settings|--dashboard|--agent-setup   only that mode, 180 s limit
#   App/scripts/apptest.sh --dashboard-shots|--agent-setup-shots D   its pictures into D
#   App/scripts/apptest.sh --restore        only the main pass and the relaunch on its saved layout
#   App/scripts/apptest.sh --rewind         only ✎ × ⌘Z on the fake rewind menu (part of the main pass too)
#   App/scripts/apptest.sh --screenshots D  also write D/p1-dark.png and D/p1-light.png
#   App/scripts/apptest.sh --real-window [SHOTS_DIR]
#                                           CI ONLY (refuses unless GITHUB_ACTIONS=true): a VISIBLE window
#                                           driven by real CGEvents (window drag, traffic lights, titlebar
#                                           buttons, clicks after every overlay, 200 randomized steps)
set -euo pipefail
if [ "${1:-}" = "--real-window" ] && [ "${GITHUB_ACTIONS:-}" != "true" ]; then
  echo "apptest.sh --real-window shows a window and moves the pointer: GitHub Actions only (GITHUB_ACTIONS=true)" >&2
  exit 2
fi
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
source "$APP_DIR/scripts/swift-sdk.sh"
cd "$APP_DIR"
swift build --product bratty-apptest >/dev/null
swift build --product bratty-cli >/dev/null
(cd ../Core && swift build --product bratty-hook >/dev/null)
BIN="$(swift build --show-bin-path)"

# Short temp path: Unix socket paths are limited to ~104 bytes.
T="$(mktemp -d /tmp/bratty-apptest.XXXXXX)"
# #14: a run ended with exit 1 and no FAIL line. Name whatever fails: a command that trips set -e,
# a failed cleanup, and the status the script really exits with. (Not under set +e, where a
# non-zero wait is expected.)
trap 'rc=$? ln=$LINENO cmd=$BASH_COMMAND; [[ $- == *e* ]] && echo "FAIL  [harness] apptest.sh line $ln: \"$cmd\" exited $rc"' ERR
trap 'st=$?; rm -rf "$T" || echo "FAIL  [harness] cleanup: rm -rf $T exited $?"; [ "$st" = 0 ] || echo "INFO  [harness] apptest.sh exits $st"' EXIT
mkdir -p "$T/bin" "$T/sink" "$T/state" "$T/tmp"
# Panes that run a shell get an isolated zsh (temp ZDOTDIR and HISTFILE), never the user's.
source "$APP_DIR/scripts/isolated-shell.sh"
HIST0="$(history_stamp)"
bratty_isolated_shell "$T/shell"
# The harness's own temp files (pasted images, diffs, config snippets) go in the run dir.
ORIG_TMP="${TMPDIR:-/tmp}"
before_tmp="$(ls -d "$ORIG_TMP"/bratty-* 2>/dev/null | sort || true)"
export TMPDIR="$T/tmp"
leftovers() {
  # No bratty-* temp dir from this run may be left behind in the real temp dir.
  local after new
  after="$(ls -d "$ORIG_TMP"/bratty-* 2>/dev/null | sort || true)"
  new="$(comm -13 <(echo "$before_tmp") <(echo "$after") | grep -v '^$' || true)"
  if [ -n "$new" ]; then echo "FAIL  [hygiene] temp dirs left behind: $new"; return 1; fi
  echo "PASS  [hygiene] no temp dirs left behind in $ORIG_TMP"
}
# Every window of this run's processes stays off every display, and none of them is a regular
# (Dock / ⌘Tab) app: the window server is polled every 50 ms for the whole run (window-watch.swift).
WATCH_BIN="$APP_DIR/.build/window-watch"
if [ ! -x "$WATCH_BIN" ] || [ "$APP_DIR/scripts/window-watch.swift" -nt "$WATCH_BIN" ]; then
  xcrun swiftc -O "$APP_DIR/scripts/window-watch.swift" -o "$WATCH_BIN"
fi
if [ "${1:-}" != "--real-window" ]; then
  "$WATCH_BIN" $$ "$T/watch.out" "$T/watch.stop" &
  WATCH=$!
fi
windows_unseen() {
  touch "$T/watch.stop"; wait "$WATCH" 2>/dev/null || true
  if [ -s "$T/watch.out" ]; then
    echo "FAIL  [hygiene] a test window reached a display or a test process was a regular app:"; sed 's/^/      /' "$T/watch.out"
    return 1
  fi
  echo "PASS  [hygiene] no window of this run on any display, no test process in the Dock / ⌘Tab (polled every 50 ms)"
}
history_unchanged() {
  # No pane of this run may have written the user's shell history.
  local now; now="$(history_stamp)"
  if [ "$now" != "$HIST0" ]; then echo "FAIL  [hygiene] ~/.zsh_history changed during the run ($HIST0 -> $now)"; return 1; fi
  echo "PASS  [hygiene] ~/.zsh_history untouched (size/mtime $now)"
}
cp "$BIN/bratty-cli" "$T/bin/bratty"
cp "$(cd ../Core && swift build --show-bin-path)/bratty-hook" "$T/bin/bratty-hook"
cat > "$T/sink.sh" <<'SINK'
#!/bin/sh
# Pane stand-in: raw pty, everything the terminal writes lands in a file named by BRATTY_PANE_ID.
stty raw echo
: > "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.bin"
env > "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.env"
touch "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.ready"
exec /bin/cat > "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.bin"
SINK
chmod +x "$T/sink.sh"

export BRATTY_HEADLESS=1 BRATTY_STATE_DIR="$T/state" BRATTY_BIN_DIR="$T/bin" BRATTY_SINK_DIR="$T/sink"
export BRATTY_FONTS_DIR="$APP_DIR/Resources/Fonts" BRATTY_SCRIPTS_DIR="$APP_DIR/scripts"
export CLAUDE_CONFIG_DIR="$T/claude"   # never the real ~/.claude
export CODEX_HOME="$T/codex" BRATTY_CODEX_HOME="$T/codex"   # never the real ~/.codex
export BRATTY_PI_SESSIONS="$T/pi" BRATTY_OMP_SESSIONS="$T/omp"   # never the real ~/.pi and ~/.omp
export BRATTY_CONFIG_FILE="$T/bratty-config"   # never the real ~/.config/bratty/config
export BRATTY_IGNORE_GHOSTTY_CONFIG=1          # never the user's Ghostty config: its theme / keys would decide the results
export BRATTY_CMUX_HOME="$T/no-cmux"         # cmux import reads only fixtures, never the real cmux
export BRATTY_ALLOW_EXTERNAL_SEND=1          # the harness drives panes with `bratty send` from outside (security.swift turns it off)
RES="$APP_DIR/build/test-resources/ghostty"
mkdir -p "$RES/themes" && cp "$APP_DIR/Resources/themes/"* "$RES/themes/"
export GHOSTTY_RESOURCES_DIR="$RES"

filter() { grep --line-buffered -v '^\(info\|debug\|warning\)(' || true; }
status=0
# A phase that exits non-zero fails the run; say which, since it may have printed no FAIL line.
phase_failed() { echo "FAIL  [harness] the phase on apptest.sh line ${BASH_LINENO[0]} exited $1"; status=1; }
if [ "${1:-}" = "--real-window" ]; then
  unset BRATTY_HEADLESS
  [ -n "${2:-}" ] && export BRATTY_SHOTS_DIR="$2"
  BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --real-window 2>/dev/null | filter || phase_failed $?
  exit $status
fi
# Settings, Dashboard and Agent Setup: each runs alone, with its own state, config and HOME, and a time limit.
# (--agent-manager and --agent-sync are their older names.)
case "${1:-}" in
  --settings|--settings-shots|--dashboard|--dashboard-shots|--agent-setup|--agent-setup-shots|--agent-setup-parity|--agent-manager|--agent-sync|--side-panel|--side-panel-shots|--inspector|--inspector-shots|--gallery-shots|--content-shots|--theme|--theme-shots|--files-page|--files-page-shots|--remote-files-shots|--ssh-files|--ssh-files-ui|--ssh-editor|--ssh-follow|--esc-idle|--status-extras)
    M="$T/mode"; LIMIT=180; rc=0
    mkdir -p "$M/state" "$M/home" "$M/claude" "$M/codex"
    # perl's alarm survives exec: macOS has no timeout(1). SIGALRM is exit 142.
    HOME="$M/home" BRATTY_STATE_DIR="$M/state" BRATTY_CONFIG_FILE="$M/bratty-config" CLAUDE_CONFIG_DIR="$M/claude" \
      CODEX_HOME="$M/codex" BRATTY_CODEX_HOME="$M/codex" BRATTY_PANE_COMMAND="$T/sink.sh" \
      perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$LIMIT" "$BIN/bratty-apptest" "$@" 2>/dev/null | filter || rc=$?
    if [ "$rc" = 142 ]; then echo "FAIL  [harness] $1 did not finish within ${LIMIT} s and was killed"; status=1
    elif [ "$rc" != 0 ]; then phase_failed "$rc"; fi
    windows_unseen || status=1
    exit $status ;;
esac
if [ "${1:-}" = "--contrast" ]; then
  mkdir -p "$T/contrast"
  BRATTY_STATE_DIR="$T/contrast" BRATTY_CONTRAST_DIR="$APP_DIR/scripts/contrast" BRATTY_PANE_COMMAND="$T/sink.sh" \
    BRATTY_IGNORE_GHOSTTY_CONFIG=1 BRATTY_CONFIG_FILE="$T/contrast/bratty-config" "$BIN/bratty-apptest" --contrast 2>/dev/null | filter || phase_failed $?
  exit $status
fi
if [ "${1:-}" = "--settings" ]; then
  mkdir -p "$T/settings"
  BRATTY_STATE_DIR="$T/settings" BRATTY_CONFIG_FILE="$T/settings/bratty-config" BRATTY_PANE_COMMAND="$T/sink.sh" \
    "$BIN/bratty-apptest" --settings 2>/dev/null | filter || phase_failed $?
  exit $status
fi
if [ "${1:-}" = "--sidebar" ]; then
  mkdir -p "$T/sidebar"
  BRATTY_STATE_DIR="$T/sidebar" "$BIN/bratty-apptest" --sidebar 2>/dev/null | filter || phase_failed $?
  exit $status
fi
if [ "${1:-}" = "--rewind" ]; then
  BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --rewind 2>/dev/null | filter || phase_failed $?
  exit $status
fi
BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" 2>/dev/null | filter || phase_failed $?
# --restore: only the pass above (it saves the layout) and the relaunch that checks it.
if [ "${1:-}" = "--restore" ]; then
  rm -f "$T/sink/"*
  BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --restore 2>/dev/null | filter || phase_failed $?
  exit $status
fi
# Titlebar buttons and ⇧⌘H in the real titled chrome (built off screen, never shown).
mkdir -p "$T/titlebar"
BRATTY_STATE_DIR="$T/titlebar" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --titlebar 2>/dev/null | filter || phase_failed $?
# Sidebar: the row × on hover, ⌘/⇧-click multi-selection, closing idle shells and busy panes.
mkdir -p "$T/sidebar"
BRATTY_STATE_DIR="$T/sidebar" "$BIN/bratty-apptest" --sidebar 2>/dev/null | filter || phase_failed $?
# Split zoom, manual Clear Status, and sidebar drag-to-reorder.
mkdir -p "$T/zoomclear"
BRATTY_STATE_DIR="$T/zoomclear" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --zoom-clear-reorder 2>/dev/null | filter || phase_failed $?
# Tabs inside a pane (keys, strip, status across tabs, splits, CLI, layout.json), then the relaunch.
mkdir -p "$T/tabs"
for phase in --pane-tabs --pane-tabs-restore; do
  BRATTY_STATE_DIR="$T/tabs" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" $phase 2>/dev/null | filter || phase_failed $?
done
# Where a new workspace / split starts (Ghostty's working-directory keys, written to a temp Bratty config;
# never the user's Ghostty config), then a relaunch: saved panes keep their directories.
mkdir -p "$T/nwd/state" "$T/nwd/sink"
cat > "$T/nwd/pwd.sh" <<'PWD'
#!/bin/sh
pwd -P > "$BRATTY_SINK_DIR/$BRATTY_PANE_ID.pwd"
exec /bin/cat > /dev/null
PWD
chmod +x "$T/nwd/pwd.sh"
for phase in --new-workspace-dir --new-workspace-dir-restore; do
  BRATTY_STATE_DIR="$T/nwd/state" BRATTY_SINK_DIR="$T/nwd/sink" BRATTY_PANE_COMMAND="$T/nwd/pwd.sh" \
    BRATTY_IGNORE_GHOSTTY_CONFIG=1 BRATTY_CONFIG_FILE="$T/nwd/bratty-config" \
    "$BIN/bratty-apptest" $phase 2>/dev/null | filter || phase_failed $?
done
# Settings (themes, font, toggles; Bratty's config is $BRATTY_CONFIG_FILE) and the cmux import from fixtures.
mkdir -p "$T/settings"
BRATTY_STATE_DIR="$T/settings" BRATTY_CONFIG_FILE="$T/settings/bratty-config" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --settings 2>/dev/null | filter || phase_failed $?
# Unattended rows: the breathing reminder (fake clock) and its idle cost.
mkdir -p "$T/attention"
BRATTY_STATE_DIR="$T/attention" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --attention 2>/dev/null | filter || phase_failed $?
# Running rows' subagent count, the bypass / auto badge, the usage-limit wait, the quiet hint (fake clock).
mkdir -p "$T/extras"
BRATTY_STATE_DIR="$T/extras" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --status-extras 2>/dev/null | filter || phase_failed $?
# The bell's notification list.
mkdir -p "$T/bell"
BRATTY_STATE_DIR="$T/bell" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --bell 2>/dev/null | filter || phase_failed $?
# Esc / Ctrl+C stops Claude with no hook: the transcript's interrupt marker turns the row idle.
mkdir -p "$T/escidle"
BRATTY_STATE_DIR="$T/escidle" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --esc-idle 2>/dev/null | filter || phase_failed $?
# Any agent's own status (OSC 7501 app=), bratty wait, bratty list --json.
mkdir -p "$T/agents"
BRATTY_STATE_DIR="$T/agents" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --agents 2>/dev/null | filter || phase_failed $?
# Codex CLI: a fake codex in a pane (real payloads, real bratty-hook), then the restore of that pane.
mkdir -p "$T/codex-state"
BRATTY_STATE_DIR="$T/codex-state" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --codex 2>/dev/null | filter || phase_failed $?
BRATTY_STATE_DIR="$T/codex-state" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --codex-restore 2>/dev/null | filter || phase_failed $?
# Security: pane tokens on both sockets, external send off by default, typed commands, transcript
# paths, the state dir, link labels, socket read caps.
mkdir -p "$T/security"
BRATTY_STATE_DIR="$T/security" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --security 2>/dev/null | filter || phase_failed $?
# Contrast: Claude Code's real output (its dark and light themes) and ls / git / ANSI samples stay
# readable in every theme pair, measured from the renderer's pixels (fixtures: scripts/contrast).
mkdir -p "$T/contrast"
# Hermetic: Bratty's defaults only, never the user's Ghostty config (BRATTY_CONFIG_FILE is a temp path).
BRATTY_STATE_DIR="$T/contrast" BRATTY_CONTRAST_DIR="$APP_DIR/scripts/contrast" BRATTY_PANE_COMMAND="$T/sink.sh" \
  BRATTY_IGNORE_GHOSTTY_CONFIG=1 BRATTY_CONFIG_FILE="$T/contrast/bratty-config" \
  "$BIN/bratty-apptest" --contrast 2>/dev/null | filter || phase_failed $?
# Ghostty parity: the scrollback's overlay scroller, link hover and ⌘-click (opening is captured).
mkdir -p "$T/parity"
BRATTY_STATE_DIR="$T/parity" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --parity 2>/dev/null | filter || phase_failed $?
# A new user's first days: the README's shortcut table on a real (isolated) zsh, a keybind in the
# "user's" Ghostty config (XDG_CONFIG_HOME on a temp dir), edge cases, cmux leftovers.
mkdir -p "$T/newuser" "$T/xdg"
BRATTY_IGNORE_GHOSTTY_CONFIG= BRATTY_STATE_DIR="$T/newuser" XDG_CONFIG_HOME="$T/xdg" "$BIN/bratty-apptest" --newuser 2>/dev/null | filter || phase_failed $?
# Where features meet (restore without hooks, zoom + arrows / attention, undo with an image, Clear
# Status vs pending work, drag + selection change): a real isolated zsh with a fake claude / codex
# first on its PATH (the phase writes them), so a resumed session never starts a real agent.
mkdir -p "$T/regress/state" "$T/regress/fakebin"
( bratty_isolated_shell "$T/regress/shell"
  echo "PATH='$T/regress/fakebin':\$PATH" >> "$T/regress/shell/zdot/.zshrc"
  BRATTY_STATE_DIR="$T/regress/state" BRATTY_QA_FAKEBIN="$T/regress/fakebin" \
    GHOSTTY_RESOURCES_DIR="$APP_DIR/../vendor/ghostty/zig-out/share/ghostty" \
    "$BIN/bratty-apptest" --regressions 2>/dev/null | filter ) || phase_failed $?
# Quitting by signal (kill, logout) hangs up the panes' processes like ⌘Q: none is orphaned.
swift build --product bratty >/dev/null
mkdir -p "$T/term"
cat > "$T/long.sh" <<'LONG'
#!/bin/sh
echo $$ > "$BRATTY_SINK_DIR/long.pid"
exec /bin/sleep 600
LONG
chmod +x "$T/long.sh"
BRATTY_STATE_DIR="$T/term" BRATTY_PANE_COMMAND="$T/long.sh" "$BIN/bratty" >/dev/null 2>&1 &
APP=$!
for _ in $(seq 50); do [ -s "$T/sink/long.pid" ] && break; sleep 0.1; done
CHILD="$(cat "$T/sink/long.pid" 2>/dev/null || echo)"
kill -TERM $APP 2>/dev/null || true
gone=0
for _ in $(seq 20); do
  if [ -n "$CHILD" ] && ! kill -0 "$CHILD" 2>/dev/null && ! kill -0 $APP 2>/dev/null; then gone=1; break; fi
  sleep 0.1
done
if [ -n "$CHILD" ] && [ $gone = 1 ]; then
  echo "PASS  [lifecycle] SIGTERM quits Bratty and its pane's process is gone within 2s"
else
  echo "FAIL  [lifecycle] SIGTERM: pane process ${CHILD:-?} or Bratty $APP still running"; status=1
  [ -n "$CHILD" ] && kill "$CHILD" 2>/dev/null; kill -9 $APP 2>/dev/null || true
fi
rm -f "$T/sink/long.pid"
# One Bratty per state dir, even when two start at the same moment (Finder double-launch, login
# item + click): the second hands off to the first and exits 0 without restoring the layout,
# so every pane runs once.
cat > "$T/race.sh" <<'RACE'
#!/bin/sh
echo $$ >> "$BRATTY_SINK_DIR/race.pids"
exec /bin/sleep 600
RACE
chmod +x "$T/race.sh"
race_ok=0
for round in 1 2 3; do
  rm -rf "$T/race"; mkdir -p "$T/race"; : > "$T/sink/race.pids"
  BRATTY_STATE_DIR="$T/race" BRATTY_PANE_COMMAND="$T/race.sh" "$BIN/bratty" >/dev/null 2>&1 &
  A=$!
  BRATTY_STATE_DIR="$T/race" BRATTY_PANE_COMMAND="$T/race.sh" "$BIN/bratty" >/dev/null 2>&1 &
  B=$!
  for _ in $(seq 50); do [ -s "$T/sink/race.pids" ] && break; sleep 0.1; done
  sleep 2
  alive=""; for p in $A $B; do kill -0 $p 2>/dev/null && alive="$alive $p"; done
  panes="$(wc -l < "$T/sink/race.pids" | tr -d ' ')"
  loser_status=x
  for p in $A $B; do
    if ! kill -0 $p 2>/dev/null; then set +e; wait $p; loser_status=$?; set -e; fi
  done
  # A third launch while one runs: hands off and exits 0 right away.
  set +e
  BRATTY_STATE_DIR="$T/race" BRATTY_PANE_COMMAND="$T/race.sh" "$BIN/bratty" >/dev/null 2>&1
  third=$?
  set -e
  panes_after="$(wc -l < "$T/sink/race.pids" | tr -d ' ')"
  if [ "$(echo $alive | wc -w | tr -d ' ')" = 1 ] && [ "$panes" = 1 ] && [ "$loser_status" = 0 ] && [ "$third" = 0 ] \
     && [ "$panes_after" = 1 ]; then
    race_ok=$((race_ok + 1))
  else
    echo "      race round $round: alive=[$alive] panes=$panes loser_exit=$loser_status third_exit=$third panes_after=$panes_after"
  fi
  for p in $A $B; do kill -TERM $p 2>/dev/null || true; done
  for p in $A $B; do set +e; wait $p 2>/dev/null; set -e; done
  for c in $(cat "$T/sink/race.pids"); do kill "$c" 2>/dev/null || true; done
done
if [ $race_ok = 3 ]; then
  echo "PASS  [single-instance] two Bratty started at once: one runs (one pane), the other exits 0 unrestored; a third hands off (3/3)"
else
  echo "FAIL  [single-instance] concurrent launches: $race_ok/3 rounds clean"; status=1
fi
rm -f "$T/sink/race.pids"
if [ "${1:-}" = "--quick" ]; then leftovers || status=1; history_unchanged || status=1; windows_unseen || status=1; exit $status; fi
rm -f "$T/sink/"*
BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --restore 2>/dev/null | filter || phase_failed $?
# A fresh process (no panes left over from the run above), so its memory is the app's.
mkdir -p "$T/big"
BRATTY_STATE_DIR="$T/big" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --big 2>/dev/null | filter || phase_failed $?
# Idle surfaces release their GPU memory and rebuild it on the next frame (scripts/ghostty.patch),
# under output, resize, zoom, split / close, occlusion, an appearance change and 220 cycles.
mkdir -p "$T/gpuidle"
BRATTY_STATE_DIR="$T/gpuidle" BRATTY_IGNORE_GHOSTTY_CONFIG=1 BRATTY_CONFIG_FILE="$T/gpuidle/bratty-config" \
  "$BIN/bratty-apptest" --gpu-idle 2>/dev/null | filter || phase_failed $?
# Clicks the event queue held back (delivered directly, the queued copy later): every one still
# lands once and keeps its ⌘ / ⇧ / ⌥ (they used to come from whatever event was current).
mkdir -p "$T/late-titlebar" "$T/late-sidebar"
BRATTY_APPTEST_LATE_COPY=1 BRATTY_STATE_DIR="$T/late-titlebar" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --titlebar 2>/dev/null | filter || phase_failed $?
BRATTY_APPTEST_LATE_COPY=1 BRATTY_STATE_DIR="$T/late-sidebar" "$BIN/bratty-apptest" --sidebar 2>/dev/null | filter || phase_failed $?
# Key -> pty latency (headless; reported, not asserted against Ghostty).
mkdir -p "$T/lat"
BRATTY_STATE_DIR="$T/lat" BRATTY_PANE_COMMAND="$T/sink.sh" "$BIN/bratty-apptest" --latency 2>/dev/null | filter || phase_failed $?
# Everyday terminal work off the happy path: real programs (python fixtures, vim, less, top) in the
# isolated shell, wide text, huge output, storms, kitty keys, mouse, pastes, resizes, corrupted state files.
mkdir -p "$T/compat"
# vim / less / top need xterm-ghostty's terminfo (the test resources dir has themes only).
BRATTY_COMPAT_TERMINFO="$APP_DIR/../vendor/ghostty/zig-out/share/terminfo" BRATTY_STATE_DIR="$T/compat" "$BIN/bratty-apptest" --compat 2>/dev/null \
  | filter || phase_failed $?
# Terminal output across a relaunch: plain shell panes save it at quit, the next launch shows it
# above the new prompt. Real isolated zsh with Ghostty's shell integration (knows "at a prompt").
mkdir -p "$T/scrollback"
GHOSTTY_RESOURCES_DIR="$APP_DIR/../vendor/ghostty/zig-out/share/ghostty" BRATTY_STATE_DIR="$T/scrollback" \
  "$BIN/bratty-apptest" --scrollback 2>/dev/null | filter || phase_failed $?
GHOSTTY_RESOURCES_DIR="$APP_DIR/../vendor/ghostty/zig-out/share/ghostty" BRATTY_STATE_DIR="$T/scrollback" \
  "$BIN/bratty-apptest" --scrollback-restore 2>/dev/null | filter || phase_failed $?
if [ "${1:-}" = "--screenshots" ]; then
  mkdir -p "$T/shots"
  # Real shells with shell integration (titles, OSC 7 cwd) need the bundle's resources.
  if [ -d "$APP_DIR/build/Bratty.app/Contents/Resources/ghostty/shell-integration" ]; then
    export GHOSTTY_RESOURCES_DIR="$APP_DIR/build/Bratty.app/Contents/Resources/ghostty"
  fi
  BRATTY_STATE_DIR="$T/shots" "$BIN/bratty-apptest" --screenshots "${2:?dir}" 2>/dev/null | filter
fi
leftovers || status=1
history_unchanged || status=1
windows_unseen || status=1
exit $status
