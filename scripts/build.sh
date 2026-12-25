#!/bin/bash
# Builds TableGlass.
#
#   scripts/build.sh           release build -> build/TableGlass.app
#   scripts/build.sh debug     debug build   -> build/TableGlass.app
#   scripts/build.sh test      run the Rust and Swift tests
#
# Needs: Rust (cargo) and the Swift toolchain (Xcode or the Command Line Tools).
# Set TABLEGLASS_SIGN_IDENTITY to sign with a certificate; the default is an
# ad-hoc signature, which is enough to run the app on the Mac that built it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE="${1:-release}"
case "$MODE" in
    release | debug) CONFIG="$MODE" ;;
    test) CONFIG="debug" ;;
    *)
        echo "usage: scripts/build.sh [release|debug|test]" >&2
        exit 2
        ;;
esac

# The oldest macOS the app runs on. Must match `platforms` in app/Package.swift
# and LSMinimumSystemVersion in app/Info.plist.
export MACOSX_DEPLOYMENT_TARGET="26.0"

step() { printf '\n==> %s\n' "$*"; }

# Copies a file only when its content changed, so Swift does not rebuild for nothing.
sync_file() {
    if ! cmp -s "$1" "$2"; then
        mkdir -p "$(dirname "$2")"
        cp "$1" "$2"
    fi
}

step "Rust core ($CONFIG)"
if [ "$CONFIG" = release ]; then
    # What is given to others does not say in which folder it was built.
    RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$ROOT=. --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo" \
        cargo build -p tableglass-core --release
else
    cargo build -p tableglass-core
fi
LIB_DIR="$ROOT/target/$CONFIG"

# Each mode has its own Swift build folder, so a release build never makes the
# tests rebuild.
SCRATCH="$ROOT/app/.build/$MODE"

# The folders that hold Swift's macro plugins (@Observable, @Test). The build
# system should pass them to the compiler itself, but with Swift 6.4.2 and the
# Command Line Tools it now and then leaves them out, and the build then fails
# with "plugin for module 'TestingMacros' not found". Naming them here makes
# every build the same.
SWIFT_FLAGS=(--package-path app --scratch-path "$SCRATCH" -Xlinker "-L$LIB_DIR")
# A slow machine (GitHub's) must not give up on an expression that a fast one compiles.
SWIFT_FLAGS+=(-Xswiftc -Xfrontend -Xswiftc -solver-expression-time-threshold=600)
if [ "$CONFIG" = release ]; then SWIFT_FLAGS+=(-Xswiftc -file-prefix-map -Xswiftc "$ROOT=." -Xswiftc -gnone); fi
TOOLCHAIN="$(cd "$(dirname "$(xcrun -f swiftc)")/.." && pwd)"
for dir in "$TOOLCHAIN/lib/swift/host/plugins" "$TOOLCHAIN/lib/swift/host/plugins/testing"; do
    if [ -d "$dir" ]; then
        SWIFT_FLAGS+=(-Xswiftc -plugin-path -Xswiftc "$dir")
    fi
done

step "Swift bindings"
mkdir -p build/bindings
cargo run --quiet -p uniffi-bindgen -- generate "$LIB_DIR/libtableglass_core.a" \
    --language swift --out-dir build/bindings --no-format
sync_file build/bindings/tableglass_coreFFI.h app/Sources/tableglass_coreFFI/tableglass_coreFFI.h
sync_file build/bindings/tableglass_coreFFI.modulemap app/Sources/tableglass_coreFFI/module.modulemap
sync_file build/bindings/tableglass_core.swift app/Sources/TableGlassCore/tableglass_core.swift

if [ "$MODE" = test ]; then
    step "Rust tests"
    cargo test -p tableglass-core
    step "Swift tests"
    swift test "${SWIFT_FLAGS[@]}"
    exit 0
fi

step "Swift app ($CONFIG)"
swift build "${SWIFT_FLAGS[@]}" -c "$CONFIG"
BIN_DIR="$(swift build "${SWIFT_FLAGS[@]}" -c "$CONFIG" --show-bin-path)"

step "App bundle"
APP="$ROOT/build/TableGlass.app"
VERSION="$(sed -n 's/^version = "\(.*\)"$/\1/p' Cargo.toml | head -1)"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/TableGlass" "$APP/Contents/MacOS/TableGlass"
cp "$BIN_DIR/tableglass-mcp" "$APP/Contents/MacOS/tableglass-mcp"
if [ "$CONFIG" = release ]; then
    # The list of object files for the debugger names the build folder too.
    strip -S "$APP/Contents/MacOS/TableGlass" "$APP/Contents/MacOS/tableglass-mcp"
fi
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/$BUILD_NUMBER/" app/Info.plist > "$APP/Contents/Info.plist"
if [ -f app/Resources/AppIcon.icns ]; then
    cp app/Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi
python3 scripts/acknowledgements.py "$APP/Contents/Resources/Acknowledgements.json"
codesign --force --sign "${TABLEGLASS_SIGN_IDENTITY:--}" "$APP/Contents/MacOS/tableglass-mcp"
codesign --force --sign "${TABLEGLASS_SIGN_IDENTITY:--}" "$APP"

echo
echo "Built $APP (version $VERSION, build $BUILD_NUMBER)"
