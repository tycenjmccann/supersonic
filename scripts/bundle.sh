#!/bin/bash
# Builds build/SuperSonic.app: a release build of the menu-bar app, its
# Info.plist, its icon, and a signature.
#
#   scripts/bundle.sh
#
# Signing. macOS ties the Microphone, Accessibility and Screen Recording
# permissions to the app's signature:
#   - with SUPERSONIC_SIGN_ID set to a signing identity (its name or hash,
#     see `security find-identity -v -p codesigning`), every rebuild has the
#     same signature and KEEPS its permissions;
#   - without it the app is signed ad hoc, every rebuild counts as a new app
#     and LOSES them.
# The script says which one it made.
#
# SUPERSONIC_BUILD_PATH picks another SwiftPM build folder than the usual .build.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# An array, so that no option at all is passed when the usual build folder is wanted.
BUILD_FLAGS=(-c release)
if [ -n "${SUPERSONIC_BUILD_PATH:-}" ]; then
    BUILD_FLAGS+=(--build-path "$SUPERSONIC_BUILD_PATH")
fi
APP="build/SuperSonic.app"
ENTITLEMENTS="Resources/SuperSonic.entitlements"
ICON="Resources/AppIcon.icns"

echo "Building SuperSonic (release)..."
swift build "${BUILD_FLAGS[@]}" --product SuperSonic
BINARY="$(swift build "${BUILD_FLAGS[@]}" --show-bin-path)/SuperSonic"

# The icon is drawn by the app's own code. Draw it again when that code has changed.
if [ ! -f "$ICON" ] || [ Sources/SuperSonic/UI/MachCone.swift -nt "$ICON" ] || [ Sources/SuperSonic/UI/Theme.swift -nt "$ICON" ]; then
    scripts/make-icon.sh "$BINARY" "$ICON"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BINARY" "$APP/Contents/MacOS/SuperSonic"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist" > /dev/null

# Hardened runtime, with the microphone entitlement. Not sandboxed.
if [ -n "${SUPERSONIC_SIGN_ID:-}" ]; then
    codesign --force --options runtime --timestamp=none --entitlements "$ENTITLEMENTS" --sign "$SUPERSONIC_SIGN_ID" "$APP"
    SIGNED="SIGNED with the identity in SUPERSONIC_SIGN_ID. This build keeps its macOS permissions across rebuilds."
else
    codesign --force --options runtime --timestamp=none --entitlements "$ENTITLEMENTS" --sign - "$APP"
    SIGNED="AD HOC signed (SUPERSONIC_SIGN_ID is not set). macOS sees every rebuild as a new app: Microphone, Accessibility and Screen Recording must be granted again after each one."
fi
codesign --verify --strict "$APP"

echo
echo "Built $ROOT/$APP"
echo "$SIGNED"
