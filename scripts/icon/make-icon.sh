#!/bin/bash
# Makes app/Resources/AppIcon.icns from scripts/icon/make-icon.swift.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swiftc -o "$WORK/make-icon" "$ROOT/scripts/icon/make-icon.swift"
"$WORK/make-icon" "$WORK/icon.png"
"$WORK/make-icon" "$WORK/small.png" small
SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"
picture() { # <pixels> <name>
    local from="$WORK/icon.png"
    if [ "$1" -le 64 ]; then from="$WORK/small.png"; fi
    sips -z "$1" "$1" "$from" --out "$SET/$2.png" > /dev/null
}
for size in 16 32 128 256 512; do
    picture $size "icon_${size}x${size}"
    picture $((size * 2)) "icon_${size}x${size}@2x"
done
mkdir -p "$ROOT/app/Resources"
iconutil -c icns "$SET" -o "$ROOT/app/Resources/AppIcon.icns"
if [ -n "${1:-}" ]; then cp "$WORK/icon.png" "$1"; fi
echo "Wrote app/Resources/AppIcon.icns"
