#!/bin/bash
# Run the Bratty IME checklist in-process and headless: no window is shown, no
# focus is taken, nothing appears in the Dock (prohibited activation policy,
# borderless off-screen windows). Exit code 0 = all checks passed.
#
#   App/scripts/imetest.sh                       simulated Korean 2-Set, Pinyin and Japanese IMEs (default)
#   App/scripts/imetest.sh --visible             + checks against the REAL Korean IME
#                                                (shows a window, takes focus and
#                                                temporarily switches the input source)
#   App/scripts/imetest.sh --visible --probe     print the real IME's call traces, then run every shortcut
#                                                (Shortcuts.swift) against it: about 3 minutes
set -euo pipefail
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
source "$APP_DIR/scripts/swift-sdk.sh"
cd "$APP_DIR"
swift build --product bratty-imetest >/dev/null
BIN="$(swift build --show-bin-path)/bratty-imetest"
# Everything the harness writes to the temp dir (sink scripts, pasted images) goes in one run dir.
export TMPDIR="$(mktemp -d /tmp/bratty-imetest-run.XXXXXX)"
# This Mac's own terminal settings stay out of the test, as in apptest.sh.
export BRATTY_IGNORE_GHOSTTY_CONFIG=1 BRATTY_CONFIG_FILE="$TMPDIR/bratty-config"
trap 'rm -rf "$TMPDIR"' EXIT
# Its panes are byte sinks, never a shell; anything that does start one gets an isolated zsh.
source "$APP_DIR/scripts/isolated-shell.sh"
HIST0="$(history_stamp)"
bratty_isolated_shell "$TMPDIR/shell"
# Fonts are normally registered from Bratty.app/Contents/Resources/Fonts.
export BRATTY_FONTS_DIR="$APP_DIR/Resources/Fonts"
export BRATTY_HEADLESS=1
# Theme files as bundled in Bratty.app (Contents/Resources/ghostty/themes).
RES="$APP_DIR/build/test-resources/ghostty"
mkdir -p "$RES/themes" && cp "$APP_DIR/Resources/themes/"* "$RES/themes/"
export GHOSTTY_RESOURCES_DIR="$RES"
set +e
ERRLOG="$TMPDIR/stderr.log"
touch "$ERRLOG.start"
"$BIN" "$@" 2>"$ERRLOG" | grep -v '^\(info\|debug\|warning\)('
st=${PIPESTATUS[0]}
set -e
# 0 = passed, 1 = a check failed; anything else is the harness dying mid-run: show what it said last.
if [ "$st" -gt 1 ]; then
  echo "FAIL  [harness] bratty-imetest exited $st before reporting (a crash?); its last stderr lines:"
  grep -v '^\(info\|debug\)(' "$ERRLOG" | tail -25 | sed 's/^/      /'
  # …and the crash report macOS wrote for it, if any: why it stopped and the crashed thread's top frames.
  IPS="$(ls -t "$HOME/Library/Logs/DiagnosticReports"/bratty-imetest*.ips 2>/dev/null | head -1 || true)"
  if [ -n "$IPS" ] && [ "$IPS" -nt "$ERRLOG.start" ]; then
    echo "      crash report: $IPS"
    python3 - "$IPS" <<'PY' | sed 's/^/      /'
import json, sys
raw = open(sys.argv[1]).read()
body = json.loads(raw[raw.index('\n') + 1:])
print("exception:", body.get("exception"), "termination:", body.get("termination", {}).get("indicator"))
print("asi:", body.get("asi"))
images = body.get("usedImages", [])
for t in body.get("threads", []):
    if t.get("triggered"):
        for f in t.get("frames", [])[:15]:
            img = images[f["imageIndex"]].get("name", "?") if f.get("imageIndex") is not None and f["imageIndex"] < len(images) else "?"
            print(f"{img}  {f.get('symbol', '?')}  +{f.get('symbolLocation', '')}")
PY
  fi
fi
if ls -d "$TMPDIR"/bratty-imetest-* >/dev/null 2>&1; then
  echo "FAIL  [hygiene] the harness left its temp dir behind: $(ls -d "$TMPDIR"/bratty-imetest-*)"; st=1
else
  echo "PASS  [hygiene] the harness removed its temp dir"
fi
if [ "$(history_stamp)" != "$HIST0" ]; then echo "FAIL  [hygiene] ~/.zsh_history changed during the run"; st=1
else echo "PASS  [hygiene] ~/.zsh_history untouched"; fi
exit $st
