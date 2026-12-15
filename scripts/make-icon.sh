#!/bin/bash
# Makes the app icon (an .icns file) from the app's own drawing code.
# No art is downloaded or kept: the SuperSonic binary draws its mark at each
# size an icon needs (`--shot icon-<pixels>`, off screen), and iconutil
# packs the pictures.
#
#   scripts/make-icon.sh <path to the SuperSonic binary> <output.icns>
set -euo pipefail

BINARY="${1:?usage: make-icon.sh <SuperSonic binary> <output.icns>}"
OUTPUT="${2:?usage: make-icon.sh <SuperSonic binary> <output.icns>}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/supersonic-icon.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"

# name in the icon set : pixels
for entry in \
    "icon_16x16:16" "icon_16x16@2x:32" \
    "icon_32x32:32" "icon_32x32@2x:64" \
    "icon_128x128:128" "icon_128x128@2x:256" \
    "icon_256x256:256" "icon_256x256@2x:512" \
    "icon_512x512:512" "icon_512x512@2x:1024"; do
    name="${entry%%:*}"
    pixels="${entry##*:}"
    "$BINARY" --shot "icon-$pixels" --out "$SET/$name.png" > /dev/null
done

mkdir -p "$(dirname "$OUTPUT")"
iconutil --convert icns "$SET" --output "$OUTPUT"
echo "Icon: $OUTPUT"
