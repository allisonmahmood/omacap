#!/bin/bash
# Render the desktop SVG at each point size and Retina scale during the build.
set -euo pipefail
svg=$1
out=$2
icons=$out/Turin.iconset
mkdir -p "$icons"
for size in 16 32 128 256 512; do
  for scale in 1 2; do
    suffix=
    if ((scale == 2)); then suffix=@2x; fi
    px=$((size * scale))
    sips -s format png -z "$px" "$px" "$svg" \
      --out "$icons/icon_${size}x${size}${suffix}.png" >/dev/null
  done
done
iconutil -c icns "$icons" -o "$out/Turin.icns"
