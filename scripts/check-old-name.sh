#!/bin/bash
# The app's earlier name must not come back: no tracked file outside the allowlist, and nothing in
# the built bundle's binaries, plists or file names. Pass the bundle to check it too.
#   scripts/check-old-name.sh [App/build/Bratty.app]
# Allowed: LICENSE, the git safety rules (AGENTS.md, CLAUDE.md), and the agent run records in .atlas/.
set -uo pipefail
cd "$(dirname "$0")/.."
old='l''mux' # split, so this script does not match itself
bad=0
if git grep -Iil "$old" -- . ':!LICENSE' ':!AGENTS.md' ':!CLAUDE.md' ':!.atlas'; then bad=1; fi
# File names too (a file deleted but not yet committed does not count).
while IFS= read -r f; do
  if [ -e "$f" ]; then echo "$f"; bad=1; fi
done < <(git ls-files -- . ':!.atlas' | grep -i "$old")
if [ -n "${1:-}" ]; then
  [ -d "$1" ] || { echo "no bundle at $1"; exit 2; }
  if find "$1" -iname "*$old*" | grep .; then bad=1; fi
  # Test the output, not the status: grep exits 2 on a missing folder even when another one matched.
  found="$(grep -rli "$old" "$1/Contents/MacOS" "$1/Contents/Resources/bin" 2>/dev/null)"
  if [ -n "$found" ]; then echo "$found"; bad=1; fi
  while IFS= read -r -d '' plist; do
    if plutil -convert xml1 -o - "$plist" | grep -qi "$old"; then echo "$plist"; bad=1; fi
  done < <(find "$1" -name '*.plist' -print0)
fi
[ $bad = 0 ] || echo "FAIL: the old name is in the files above"
exit $bad
