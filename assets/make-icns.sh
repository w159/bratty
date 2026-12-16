#!/bin/zsh
# assets/icon.svg -> assets/icons/<id>.{svg,png} and assets/AppIcon.icns (the Dark Purple default).
# The colors and the rasterizer (AppKit's SVG support + iconutil, no installs) live in
# App/Sources/lmux-apptest/IconTests.swift. Classic is assets/icons/classic.icns, kept as built.
#
#   assets/make-icns.sh            # from the repo root or anywhere
#   DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer assets/make-icns.sh
set -euo pipefail

app=${0:A:h:h}/App
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
source "$app/scripts/swift-sdk.sh"
cd "$app"
swift build --product lmux-apptest
state=$(mktemp -d -t lmux-icon)
trap 'rm -rf "$state"' EXIT
LMUX_HEADLESS=1 LMUX_STATE_DIR="$state" "$(swift build --show-bin-path)/lmux-apptest" --icon-build
