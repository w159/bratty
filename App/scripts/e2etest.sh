#!/bin/bash
# End-to-end message actions on the real Claude Code binary, offline: ✎ edit & resend, × remove,
# ⌘Z undo send (all through Claude Code's own rewind menu, in the running claude), Copy original.
# Headless: no window on screen, no focus change.
#
# Nothing outside a temp dir is read or written: claude runs with its own HOME and
# CLAUDE_CONFIG_DIR in the temp dir (onboarding done, the fake API key approved, the scratch dir
# trusted, only Bratty's hooks in its settings), and talks to a local stand-in for the Anthropic API
# (scripts/claude-api-mock.py), which logs every request, so the run can check what Claude really
# sent after a rewind. No login, no network, no cost.
#
#   App/scripts/e2etest.sh            (BRATTY_E2E_DUMP=1 prints the screens;
#                                      --bench: rewind timings instead, see RewindBench.swift;
#                                      --hover: hover band / pill / × per turn, see E2EHover.swift;
#                                      --running: ✎ / × on the turn Claude is still on, see E2ERunning.swift;
#                                      BRATTY_E2E_THEME=light: Claude's light theme;
#                                      BRATTY_E2E_CLAUDE=/path/to/claude picks the binary)
set -euo pipefail
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
source "$APP_DIR/scripts/swift-sdk.sh"
cd "$APP_DIR"

# The claude binary itself (a version manager's shim would need the real HOME).
CLAUDE_BIN="${BRATTY_E2E_CLAUDE:-}"
if [ -z "$CLAUDE_BIN" ]; then
  CLAUDE_BIN="$( (asdf which claude 2>/dev/null) || command -v claude || true)"
fi
[ -n "$CLAUDE_BIN" ] || { echo "FAIL  [e2e] claude not found (set BRATTY_E2E_CLAUDE)"; exit 1; }
CLAUDE_BIN="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$CLAUDE_BIN")"
echo "      claude: $CLAUDE_BIN ($("$CLAUDE_BIN" --version 2>/dev/null | head -1))"

swift build --product bratty-apptest >/dev/null
(cd ../Core && swift build --product bratty-hook >/dev/null)
BIN="$(swift build --show-bin-path)"

# Short temp path: Unix socket paths are limited to ~104 bytes.
T="$(mktemp -d /tmp/bratty-e2e.XXXXXX)"
T="$(cd "$T" && pwd -P)"
mkdir -p "$T/tmp" "$T/bin" "$T/state" "$T/home/.claude" "$T/work"
WORK="$T/work"
CFG="$T/home/.claude"
cp "$(cd ../Core && swift build --show-bin-path)/bratty-hook" "$T/bin/bratty-hook"
# Only Bratty's hooks, written by Bratty's own installer into the temp config's settings.
BRATTY_STATE_DIR="$T/state" "$T/bin/bratty-hook" install --settings "$CFG/settings.json" --hook-path "$T/bin/bratty-hook" >/dev/null

PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
KEY="sk-ant-api03-bratty-e2e-$(python3 -c 'import secrets; print(secrets.token_hex(24))')"
python3 - "$CFG/.claude.json" "$KEY" "$WORK" <<'PY'
import json, os, sys
path, key, work = sys.argv[1:4]
json.dump({"hasCompletedOnboarding": True, "theme": os.environ.get("BRATTY_E2E_THEME", "dark"),
           "customApiKeyResponses": {"approved": [key[-20:]], "rejected": []},
           "projects": {work: {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True}}},
          open(path, "w"))
PY
# `claude-e2e` in the pane: the real binary with the temp HOME / config and the mock API.
cat > "$T/bin/claude-e2e" <<SH
#!/bin/sh
export HOME='$T/home' CLAUDE_CONFIG_DIR='$CFG' ANTHROPIC_API_KEY='$KEY' ANTHROPIC_BASE_URL='http://127.0.0.1:$PORT'
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1 TMPDIR='$T/tmp'
exec '$CLAUDE_BIN' "\$@"
SH
chmod +x "$T/bin/claude-e2e"

python3 "$APP_DIR/scripts/claude-api-mock.py" "$PORT" "$T/api.log" >/dev/null 2>"$T/api.err" &
API_PID=$!

cleanup() {
  pkill -f "bratty-apptest --e2e" 2>/dev/null || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -f -- "$CLAUDE_BIN --model claude-e2e-mock" >/dev/null 2>&1 || break
    pkill -f -- "$CLAUDE_BIN --model claude-e2e-mock" 2>/dev/null || true
    sleep 0.5
  done
  kill "$API_PID" 2>/dev/null || true
  # Claude Code keeps per-project scratch under /private/tmp/claude-<uid>/<cwd as a name>: only this run's.
  TOKEN="$(basename "$T")"
  case "$TOKEN" in
    bratty-e2e.??????)
      for d in "/private/tmp/claude-$(id -u)"/*"${TOKEN//./-}"*; do
        [ -d "$d" ] && rm -rf "$d"
      done ;;
  esac
  rm -rf "$T"
}
trap cleanup EXIT

# Running this from inside a Claude Code session must not leak its child-session markers
# (they turn off transcript saving in the Claude we start).
for v in $(env | grep -o '^CLAUDE[A-Z_]*=' | tr -d '=' | grep -v '^CLAUDE_CONFIG_DIR$'); do unset "$v"; done
export TMPDIR="$T/tmp"
export BRATTY_HEADLESS=1 BRATTY_STATE_DIR="$T/state" BRATTY_BIN_DIR="$T/bin"
# The harness refuses to start without these (never the real user files).
export BRATTY_CONFIG_FILE="$T/bratty-config" CLAUDE_CONFIG_DIR="$CFG" CODEX_HOME="$T/codex" BRATTY_CODEX_HOME="$T/codex"
export BRATTY_FONTS_DIR="$APP_DIR/Resources/Fonts" BRATTY_CLAUDE_PROJECTS="$CFG/projects"
export BRATTY_E2E_CWD="$WORK" BRATTY_E2E_API_LOG="$T/api.log" BRATTY_E2E_CLAUDE_CMD="'$T/bin/claude-e2e'"
# Plain zsh (no rc files, so no history), from an isolated environment (temp ZDOTDIR / HISTFILE).
source "$APP_DIR/scripts/isolated-shell.sh"
bratty_isolated_shell "$T/shell"
if [ -d "$APP_DIR/build/Bratty.app/Contents/Resources/ghostty" ]; then
  export GHOSTTY_RESOURCES_DIR="$APP_DIR/build/Bratty.app/Contents/Resources/ghostty"
fi
# A pane Bratty opens itself (Fork Session) runs the real binary, not the claude-e2e wrapper: its shell
# gets the mock API from here (CLAUDE_CONFIG_DIR comes from the forked session, as on restore).
export ANTHROPIC_API_KEY="$KEY" ANTHROPIC_BASE_URL="http://127.0.0.1:$PORT"
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1
MODE=--e2e
[ "${1:-}" = "--bench" ] && MODE=--e2e-bench
[ "${1:-}" = "--hover" ] && MODE=--e2e-hover
[ "${1:-}" = "--running" ] && MODE=--e2e-running
"$BIN/bratty-apptest" "$MODE" 2>/dev/null | grep -v '^\(info\|debug\|warning\)(' | tee "$T/out.txt"
exit "${PIPESTATUS[0]}"
