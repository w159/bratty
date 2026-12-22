#!/bin/bash
# Build Bratty with SwiftPM and assemble a proper Bratty.app bundle.
#   App/scripts/bundle.sh [debug|release]   (default: release)
# Output: App/build/Bratty.app
set -euo pipefail

CONFIG="${1:-release}"
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
GHOSTTY="$APP_DIR/../vendor/ghostty"
export DEVELOPER_DIR="${DEVELOPER_DIR:-$(xcode-select -p)}"
source "$APP_DIR/scripts/swift-sdk.sh"

cd "$APP_DIR"
# vendor/ghostty must carry scripts/ghostty.patch (idle GPU release). Checked only on a git checkout
# (CI's cache restores just the built xcframework); a release build refuses to go without it.
if [ -d "$GHOSTTY/.git" ] && ! git -C "$GHOSTTY" apply --reverse --check "$APP_DIR/../scripts/ghostty.patch" 2>/dev/null; then
  msg="vendor/ghostty lacks scripts/ghostty.patch: git -C vendor/ghostty checkout -- . && scripts/bootstrap.sh"
  if [ "$CONFIG" = release ]; then echo "error: $msg" >&2; exit 1; fi
  echo "warning: $msg" >&2
fi
swift build -c "$CONFIG" --product bratty
swift build -c "$CONFIG" --product bratty-cli
BINDIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BINDIR/bratty"
# AppKit keeps old behavior for a binary linked against an old SDK (⌘-drag in the sidebar breaks).
# A toolchain without a full Xcode can record SDK 26.0 here whatever SDK it compiled with.
SDK="$(otool -l "$BIN" | awk '/LC_BUILD_VERSION/ { b = 1 } b && $1 == "sdk" { print $2; exit }')"
if [ "${SDK%%.*}" -lt 26 ] 2>/dev/null || [ -z "$SDK" ]; then
  echo "error: Bratty was built against SDK ${SDK:-unknown}; set DEVELOPER_DIR to a full Xcode (26 or later)" >&2
  exit 1
fi
# bratty-hook (Claude Code hook client) comes from the Core package.
(cd "$APP_DIR/../Core" && swift build -c "$CONFIG" --product bratty-hook)
HOOK="$(cd "$APP_DIR/../Core" && swift build -c "$CONFIG" --show-bin-path)/bratty-hook"

OUT="$APP_DIR/build/Bratty.app"
rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources/ghostty/themes" "$OUT/Contents/Resources/Fonts" \
         "$OUT/Contents/Resources/bin"
cp "$BIN" "$OUT/Contents/MacOS/bratty"
# Helpers on PATH inside panes: `bratty` (CLI) and `bratty-hook` (installed into Claude Code settings).
cp "$BINDIR/bratty-cli" "$OUT/Contents/Resources/bin/bratty"
cp "$HOOK" "$OUT/Contents/Resources/bin/bratty-hook"
# The CLI's earlier name, for scripts and skills written before the rename.
ln -s bratty "$OUT/Contents/Resources/bin/lmux"
cp "$APP_DIR/../assets/AppIcon.icns" "$OUT/Contents/Resources/AppIcon.icns"
# The Settings ▸ App Icon choices (AppIcon.swift).
mkdir -p "$OUT/Contents/Resources/icons"
cp "$APP_DIR/../assets/icons/"*.png "$OUT/Contents/Resources/icons/"

# The Bratty skill and pi's extension (SkillSetup.swift).
cp -R "$APP_DIR/Resources/agents" "$OUT/Contents/Resources/agents"
mkdir -p "$OUT/Contents/Resources/agents/skills/bratty"
cp "$APP_DIR/../skills/bratty/SKILL.md" "$OUT/Contents/Resources/agents/skills/bratty/"

# libghostty resources. Ghostty finds them by looking for
# Contents/Resources/terminfo/78/xterm-ghostty next to the executable.
cp -R "$GHOSTTY/zig-out/share/terminfo" "$OUT/Contents/Resources/terminfo"
cp -R "$GHOSTTY/zig-out/share/ghostty/shell-integration" "$OUT/Contents/Resources/ghostty/"
# Only the default theme pair is bundled (the full set is ~3.2 MB / 800+ files).
cp "$APP_DIR/Resources/themes/"* "$OUT/Contents/Resources/ghostty/themes/"
# Fonts as TTF (CoreText maps a TTF; a WOFF is inflated into the heap, ~33 MB for the two faces).
for f in "$APP_DIR/Resources/Fonts/"*; do
  case "$f" in
    *.woff) python3 "$APP_DIR/scripts/woff-to-ttf.py" "$f" "$OUT/Contents/Resources/Fonts/$(basename "${f%.woff}").ttf" ;;
    *) cp "$f" "$OUT/Contents/Resources/Fonts/" ;;
  esac
done
xcrun swift "$APP_DIR/scripts/check-fonts.swift" "$OUT/Contents/Resources/Fonts"
cp "$APP_DIR/../LICENSE" "$APP_DIR/THIRD_PARTY_NOTICES.md" "$OUT/Contents/Resources/"

cat > "$OUT/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleExecutable</key><string>bratty</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIdentifier</key><string>io.github.w159.bratty</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleName</key><string>Bratty</string>
	<key>CFBundleDisplayName</key><string>Bratty</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>CFBundleDocumentTypes</key>
	<array>
		<dict>
			<key>CFBundleTypeName</key><string>Folder</string>
			<key>CFBundleTypeRole</key><string>Editor</string>
			<key>LSHandlerRank</key><string>Alternate</string>
			<key>LSItemContentTypes</key><array><string>public.folder</string></array>
		</dict>
	</array>
	<key>LSMinimumSystemVersion</key><string>26.0</string>
	<key>LSRequiresNativeExecution</key><true/>
	<key>NSHumanReadableCopyright</key><string>Copyright © 2026 Soohwan Kim. MIT License.</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSPrincipalClass</key><string>NSApplication</string>
	<!-- Browser tabs: http://localhost dev servers load; App Transport Security stays on otherwise. -->
	<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
	<!-- TCC prompts for programs running in a pane are attributed to Bratty; without these keys macOS
	     denies (or kills) them silently. Same set and wording as Ghostty's macOS app. -->
	<key>NSAppleEventsUsageDescription</key><string>A program running in Bratty would like to use AppleScript.</string>
	<key>NSAudioCaptureUsageDescription</key><string>A program running in Bratty would like to access your system's audio.</string>
	<key>NSBluetoothAlwaysUsageDescription</key><string>A program running in Bratty would like to use Bluetooth.</string>
	<key>NSCalendarsUsageDescription</key><string>A program running in Bratty would like to access your Calendar.</string>
	<key>NSCameraUsageDescription</key><string>A program running in Bratty would like to use the camera.</string>
	<key>NSContactsUsageDescription</key><string>A program running in Bratty would like to access your Contacts.</string>
	<key>NSLocalNetworkUsageDescription</key><string>A program running in Bratty would like to access the local network.</string>
	<key>NSLocationUsageDescription</key><string>A program running in Bratty would like to access your location information.</string>
	<key>NSMicrophoneUsageDescription</key><string>A program running in Bratty would like to use your microphone.</string>
	<key>NSMotionUsageDescription</key><string>A program running in Bratty would like to access motion data.</string>
	<key>NSPhotoLibraryUsageDescription</key><string>A program running in Bratty would like to access your Photo Library.</string>
	<key>NSRemindersUsageDescription</key><string>A program running in Bratty would like to access your reminders.</string>
	<key>NSSpeechRecognitionUsageDescription</key><string>A program running in Bratty would like to use speech recognition.</string>
	<key>NSSystemAdministrationUsageDescription</key><string>A program running in Bratty requires elevated privileges.</string>
</dict>
</plist>
PLIST

# Release: drop local symbols from the binaries (-3.7 MB on Bratty). Crash reports from the bundle
# then name few Bratty functions: symbolicate them against the unstripped build output (same UUID),
# e.g. `atos -o App/.build/release/bratty -l <load address> <addresses>`. Before signing, which
# covers the result.
if [ "$CONFIG" = release ]; then
  strip -x "$OUT/Contents/MacOS/bratty" "$OUT/Contents/Resources/bin/bratty" "$OUT/Contents/Resources/bin/bratty-hook"
fi

# Ad-hoc sign so TCC / input methods treat it as a stable app identity.
codesign --force --sign - "$OUT" >/dev/null 2>&1 || true
echo "$OUT"
