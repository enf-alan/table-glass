#!/bin/bash
# Takes a picture of the TableGlass window for checking the look and for pull requests.
#
#   scripts/dev/shot.sh window <out.png> [--backdrop] [app arguments...]
#       Pictures only TableGlass's window, wherever it is and whatever is in
#       front of it. The app starts in the background and does not take focus.
#       Limit: the system blur behind the window is not reproduced in this kind
#       of picture (anything behind comes out as one flat colour); use "screen"
#       to check the blur.
#
#   scripts/dev/shot.sh screen <out.png> [app arguments...]
#       A true picture of that part of the screen, blur included. Needs the
#       debug build. The window is kept above all others for about two seconds
#       with a striped backdrop directly behind it, so the picture holds only
#       those two windows and nothing of what else is on the screen.
#
# App arguments set a setting for that run only, for example:
#   scripts/dev/shot.sh screen out.png -appearance.window.opacity 0.3 -appearance.window.blur 60
#
# The app is started fresh and stopped again afterwards. Needs Screen Recording
# permission for the terminal (or app) that runs this script.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/build/TableGlass.app"
BIN="$ROOT/build/dev"
SRC="$ROOT/scripts/dev/src"

usage() { sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 2; }
[ $# -ge 2 ] || usage
MODE="$1"; OUT="$2"; shift 2
[ -d "$APP" ] || { echo "error: $APP not found; run scripts/build.sh first" >&2; exit 1; }

# Compiles a helper when it is missing or older than its source.
tool() {
    local name="$1"
    if [ ! -x "$BIN/$name" ] || [ "$SRC/$name.swift" -nt "$BIN/$name" ]; then
        mkdir -p "$BIN/$name-src"
        cp "$SRC/$name.swift" "$BIN/$name-src/main.swift"
        swiftc -O -o "$BIN/$name" "$BIN/$name-src/main.swift" 2> >(grep -v "search path" >&2)
    fi
}

# Ends only the copy built here, never an installed TableGlass that is in use.
stop_app() { pkill -f "^$APP/Contents/MacOS/TableGlass" 2>/dev/null || true; }
trap stop_app EXIT
stop_app
sleep 0.5

case "$MODE" in
    window)
        tool windowshot
        BACKDROP=""
        if [ "${1:-}" = "--backdrop" ]; then BACKDROP="--backdrop"; shift; fi
        open -g -n "$APP" --args -ApplePersistenceIgnoreState YES "$@"
        "$BIN/windowshot" "$OUT" TableGlass $BACKDROP
        ;;
    screen)
        tool winid
        tool backdrop
        open -g -n "$APP" --args -ApplePersistenceIgnoreState YES -debug.floatingWindows YES "$@"
        # Wait until the window is there and has stopped changing size (it animates open).
        PREV="" CUR=""
        for _ in $(seq 1 30); do
            sleep 0.3
            CUR="$("$BIN/winid" TableGlass | head -1 || true)"
            if [ -n "$CUR" ] && [ "$CUR" = "$PREV" ]; then break; fi
            PREV="$CUR"
        done
        [ -n "$CUR" ] || { echo "error: no TableGlass window appeared" >&2; exit 1; }
        read -r ID X Y W H <<<"$CUR"
        "$BIN/backdrop" "$X" "$Y" "$W" "$H" "$ID" 2 &
        sleep 1.0
        screencapture -x -R "$X,$Y,$W,$H" "$OUT"
        wait
        echo "$(basename "$OUT"): window ${W}x$H"
        ;;
    *) usage ;;
esac
