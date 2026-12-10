#!/usr/bin/env bash
# Draws Spinne's app icon (UI/SwiftUI/Icon/Spinne.svg) at every size the iconset needs. Run it after changing the SVG,
# and commit the PNGs: the build turns the iconset into app_icon.icns with iconutil, and needs no SVG renderer.
# Needs rsvg-convert (brew install librsvg).
set -euo pipefail
dir="$(cd "$(dirname "$0")/../Icon" && pwd)"
out="$dir/Spinne.iconset"
mkdir -p "$out"
for size in 16 32 128 256 512; do
    rsvg-convert -w "$size" -h "$size" "$dir/Spinne.svg" -o "$out/icon_${size}x${size}.png"
    rsvg-convert -w $((size * 2)) -h $((size * 2)) "$dir/Spinne.svg" -o "$out/icon_${size}x${size}@2x.png"
done
echo "Wrote $out"
