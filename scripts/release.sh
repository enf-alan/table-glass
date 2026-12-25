#!/bin/bash
# Publishes the version in Cargo.toml as a release on GitHub, where TableGlass's "Check for Updates..." finds it.
#
#   scripts/release.sh <notes.md>             build, pack, and ask before publishing
#   scripts/release.sh <notes.md> --dry-run   build and pack only
#
# First raise `version` in Cargo.toml and merge that. The release is made from main as it is on GitHub.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
NOTES="${1:-}"; DRY="${2:-}"
[ -s "$NOTES" ] || { echo "usage: scripts/release.sh <notes.md> [--dry-run]" >&2; exit 2; }
fail() { echo "error: $1" >&2; exit 1; }

VERSION="$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml | head -1)"
TAG="v$VERSION"
if [ "$DRY" != "--dry-run" ]; then
    [ -z "$(git status --porcelain)" ] || fail "there are changes that are not committed"
    git fetch -q origin main
    [ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "this is not the newest main"
    if gh release view "$TAG" > /dev/null 2>&1; then fail "$TAG is released already; raise the version in Cargo.toml"; fi
    scripts/build.sh test
fi
scripts/build.sh release

ZIP="build/TableGlass-$VERSION.zip"
rm -f "$ZIP"
codesign --verify --deep --strict build/TableGlass.app
[ "$(plutil -extract CFBundleShortVersionString raw build/TableGlass.app/Contents/Info.plist)" = "$VERSION" ] || fail "the app was built with another version"
if LC_ALL=C grep -raqF "$HOME" build/TableGlass.app; then fail "the app names your home folder; nothing was packed"; fi
ditto -c -k --keepParent build/TableGlass.app "$ZIP"
echo "Packed $ZIP ($(du -h "$ZIP" | cut -f1 | tr -d ' '), sha256 $(shasum -a 256 "$ZIP" | cut -d' ' -f1))"
if [ "$DRY" = "--dry-run" ]; then exit 0; fi

read -r -p "Publish TableGlass $VERSION on GitHub for everybody? [y/N] " answer
[ "$answer" = y ] || { echo "Not published."; exit 1; }
gh release create "$TAG" "$ZIP" --target "$(git rev-parse HEAD)" --title "TableGlass $VERSION" --notes-file "$NOTES" --latest
