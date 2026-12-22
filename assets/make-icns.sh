#!/bin/zsh
# assets/icon.svg -> assets/icons/<id>.{svg,png} and assets/AppIcon.icns (the "bratty" default).
# The colors and the rasterizer (AppKit's SVG support + iconutil, no installs) live in
# App/Sources/bratty-apptest/IconTests.swift.
#
#   assets/make-icns.sh            # from the repo root or anywhere
#   DEVELOPER_DIR=/path/to/Xcode.app/Contents/Developer assets/make-icns.sh
set -euo pipefail

app=${0:A:h:h}/App
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
source "$app/scripts/swift-sdk.sh"
cd "$app"
swift build --product bratty-apptest
state=$(mktemp -d -t bratty-icon)
trap 'rm -rf "$state"' EXIT
BRATTY_HEADLESS=1 BRATTY_STATE_DIR="$state" "$(swift build --show-bin-path)/bratty-apptest" --icon-build
