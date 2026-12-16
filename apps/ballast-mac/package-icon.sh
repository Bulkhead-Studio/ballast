#!/bin/sh
# Use the shared AppIcon master for the Mac's Finder and Login Items icon.
# Only the derived build directory holds the generated iconset.
set -eu
out="$SCRIPT_OUTPUT_FILE_1"
mkdir -p "$out"
for side in 16 32 128 256 512; do
  sips -z "$side" "$side" "$SCRIPT_INPUT_FILE_0" --out "$out/icon_${side}x${side}.png" >/dev/null
  double=$((side * 2))
  sips -z "$double" "$double" "$SCRIPT_INPUT_FILE_0" --out "$out/icon_${side}x${side}@2x.png" >/dev/null
done
iconutil -c icns "$out" -o "$SCRIPT_OUTPUT_FILE_0"
