#!/bin/sh
# Builds StayAwake.app. No Xcode project: a few Swift files plus a bundle.
#
# Signs with a Developer ID Application certificate when one is in the keychain,
# otherwise ad-hoc. Only a Developer ID build can be notarised, and only a
# notarised build opens without a Gatekeeper warning on someone else's Mac.
set -e
cd "$(dirname "$0")"

APP="StayAwake.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"

# Menu bar art. Regenerate from the masters with tools/make-icons.py.
cp Assets/*.png Assets/AppIcon.icns "$APP/Contents/Resources/"

# Deployment target pinned to LSMinimumSystemVersion. Left unpinned, swiftc
# stamps the binary with the SDK's own version, and LaunchServices refuses to
# launch an executable whose minimum OS is newer than the running one
# (error -10825), which is exactly what a beta SDK produces.
TARGET="arm64-apple-macos13.0"

# The menu bar app.
swiftc -O -target "$TARGET" -parse-as-library -o "$APP/Contents/MacOS/StayAwake" \
	Icon.swift Claims.swift Usage.swift Resume.swift Activity.swift Login.swift Setup.swift SMC.swift Thermal.swift LocalModels.swift MagSafeLED.swift MagSafeLight.swift Power.swift IslandLink.swift Panel.swift SetupView.swift SettingsWindow.swift SettingsView.swift StayAwake.swift

# The hook helper Claude Code invokes. Shares ClaimStore with the app.
swiftc -O -target "$TARGET" -parse-as-library -o "$APP/Contents/MacOS/stayawake-claim" \
	Claims.swift ClaimTool.swift

# The MagSafe light helper. Setup copies it to a root-owned directory and
# grants it through sudoers; the copy in the bundle is never run as root.
swiftc -O -target "$TARGET" -parse-as-library -o "$APP/Contents/MacOS/stayawake-led" \
	SMC.swift MagSafeLED.swift MagSafeHelper.swift

IDENTITY="${CODESIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
	| grep "Developer ID Application" | head -1 | sed -E 's/.*"(.*)".*/\1/')}"

if [ -n "$IDENTITY" ]; then
	# Hardened runtime and a secure timestamp are both required by notarisation.
	# Nested code is signed before the bundle that contains it.
	codesign --force --timestamp --options runtime --sign "$IDENTITY" \
		"$APP/Contents/MacOS/stayawake-claim"
	codesign --force --timestamp --options runtime --sign "$IDENTITY" \
		"$APP/Contents/MacOS/stayawake-led"
	codesign --force --timestamp --options runtime --sign "$IDENTITY" "$APP"
	echo "Signed with: $IDENTITY"
else
	codesign --force --sign - "$APP/Contents/MacOS/stayawake-claim"
	codesign --force --sign - "$APP/Contents/MacOS/stayawake-led"
	codesign --force --sign - "$APP"
	echo "Ad-hoc signed (no Developer ID certificate found)"
fi

codesign --verify --strict --deep "$APP"
echo "Built $(pwd)/$APP"
