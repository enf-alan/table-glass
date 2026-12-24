#!/bin/bash
# Makes app/Resources/AppIcon.icns from scripts/icon/make-icon.swift.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swift "$ROOT/scripts/icon/make-icon.swift" "$WORK/icon.png"
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"
for size in 16 32 128 256 512; do
    sips -z $size $size "$WORK/icon.png" --out "$SET/icon_${size}x${size}.png" > /dev/null
    double=$((size * 2))
    sips -z $double $double "$WORK/icon.png" --out "$SET/icon_${size}x${size}@2x.png" > /dev/null
done
mkdir -p "$ROOT/app/Resources"
iconutil -c icns "$SET" -o "$ROOT/app/Resources/AppIcon.icns"
if [ -n "${1:-}" ]; then cp "$WORK/icon.png" "$1"; fi
echo "Wrote app/Resources/AppIcon.icns"
