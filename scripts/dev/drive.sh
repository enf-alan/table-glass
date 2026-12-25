#!/bin/bash
# Uses the debug build of TableGlass the way a person does, from the command line.
#
#   scripts/dev/drive.sh start [app arguments...]   start the app in the background
#   scripts/dev/drive.sh tree                       list what is on screen
#   scripts/dev/drive.sh windows                    list the open windows
#   scripts/dev/drive.sh click <target> [index]     click a button, row or field
#   scripts/dev/drive.sh dclick <target> [index]    double-click
#   scripts/dev/drive.sh drag <x,y> [<x,y>...] [cmd|option]   press, move and let go; one point is a click
#   scripts/dev/drive.sh type <target> <text>       click a text field, replace its text
#   scripts/dev/drive.sh key <name> [modifier...]   press a key: return, escape, tab, delete, down, ...
#   scripts/dev/drive.sh choose <popup> <value> [index]   pick an item of a popup button
#   scripts/dev/drive.sh context <target> <item> [<subitem>...]   right-click, then pick from the menu
#   scripts/dev/drive.sh toolbar [label] [entry]     press a toolbar button; with no label, list them;
#                                                    for a menu button: list its entries, or pick one
#   scripts/dev/drive.sh slide <target> <0..1>       click a slider's track at that part of its length
#   scripts/dev/drive.sh scroll <target> [lines]     turn the scroll wheel over it; negative scrolls up
#   scripts/dev/drive.sh value <target>             print a field's value
#   scripts/dev/drive.sh pasteboard                 print what the app last copied (its own clipboard, not yours)
#   scripts/dev/drive.sh pasteboard set <text>      put text on the app's own clipboard
#   scripts/dev/drive.sh menu <title> <title>...    run a menu bar item
#   scripts/dev/drive.sh grid [rows]                the data grid: columns, selection, first rows
#   scripts/dev/drive.sh cell <row> <col> [cmd|shift]  click a cell; "cell <row> <col> menu <item>..." for its menu
#   scripts/dev/drive.sh header <column> [item...]  click a column header, or choose from its menu
#   scripts/dev/drive.sh edit <row> <col> <text> [escape]  double-click a cell, type, press Return (or Esc)
#   scripts/dev/drive.sh alert <button title>       answer the alert that is up
#   scripts/dev/drive.sh close [window title]       close a window
#   scripts/dev/drive.sh app away|back              as if the user went to another app, or came back
#   scripts/dev/drive.sh panel [path]               the file that open and save panels answer with; no path: real panels
#   scripts/dev/drive.sh shot <out.png>             picture of the app's windows only
#   scripts/dev/drive.sh stop                       quit the app
#
# <target> is an accessibility identifier ("form.name"), else the exact label of
# an element ("Save"), else part of a label. `tree` shows both.
#
# Everything happens inside the app: no Accessibility permission, the real mouse
# pointer does not move, and the app stays in the background.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
APP="$ROOT/build/TableGlass.app"
DIR="$ROOT/build/dev/driver"
BIN="$ROOT/build/dev"
SRC="$ROOT/scripts/dev/src"

usage() { sed -n '2,33p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 2; }
[ $# -ge 1 ] || usage
OP="$1"; shift

# Sends one command (a JSON object) and prints the answer.
send() {
    [ -f "$DIR/ready" ] || { echo "error: the app is not running; use: scripts/dev/drive.sh start" >&2; exit 1; }
    rm -f "$DIR/reply.json"
    printf '%s' "$1" > "$DIR/command.tmp"
    mv "$DIR/command.tmp" "$DIR/command.json"
    for _ in $(seq 1 100); do
        if [ -f "$DIR/reply.json" ]; then
            python3 - "$DIR/reply.json" <<'PY'
import json, sys
reply = json.load(open(sys.argv[1]))
if not reply.get("ok"):
    print("error:", reply.get("error"), file=sys.stderr)
    sys.exit(1)
result = reply.get("result")
print("\n".join(result) if isinstance(result, list) else result)
PY
            # Give the app a moment to act on the click or key before the next command.
            sleep 0.4
            return
        fi
        sleep 0.05
    done
    echo "error: the app did not answer (is a menu open, or did it stop?)" >&2
    exit 1
}

# Builds a JSON object from key=value pairs; a value that is a whole number stays a number for "index" and "count".
json() {
    python3 - "$@" <<'PY'
import json, sys
out = {}
for pair in sys.argv[1:]:
    key, value = pair.split("=", 1)
    if key in ("index", "count", "row", "column"):
        out[key] = int(value)
    elif key == "follow":
        out[key] = True
    elif key in ("modifiers", "path", "points"):
        out[key] = json.loads(value)
    else:
        out[key] = value
print(json.dumps(out))
PY
}

list() { python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "$@"; }

# Ends the copy of the app that this script started, and no other one (the user may have the app open).
stop_own() { pkill -f -- "-debug\.driver $DIR( |\$)" 2>/dev/null || true; }

case "$OP" in
    start)
        [ -d "$APP" ] || { echo "error: $APP not found; run scripts/build.sh debug first" >&2; exit 1; }
        stop_own
        rm -rf "$DIR"; mkdir -p "$DIR"
        open -g -n "$APP" --args -ApplePersistenceIgnoreState YES -debug.driver "$DIR" "$@"
        for _ in $(seq 1 100); do [ -f "$DIR/ready" ] && break; sleep 0.1; done
        [ -f "$DIR/ready" ] || { echo "error: the app did not start its driver (is it a debug build?)" >&2; exit 1; }
        sleep 1
        echo "started"
        ;;
    stop)
        stop_own
        rm -rf "$DIR"
        echo "stopped"
        ;;
    tree | windows | keytrace) send "$(json op="$OP")" ;;
    click) [ $# -ge 1 ] || usage; T="$1"; I=0; shift; [[ "${1:-}" =~ ^[0-9]+$ ]] && { I="$1"; shift; }; send "$(json op=click target="$T" index="$I" modifiers="$(list "$@")")" ;;
    drag)
        # drag <x,y> [<x,y>...] [cmd|shift|option] [hold] [on]: from the window's top left corner; with "hold" the
        # button stays down at the end, and "on" goes on with a button that is down already
        [ $# -ge 1 ] || usage; PTS=(); while [[ "${1:-}" =~ ^-?[0-9.]+,-?[0-9.]+$ ]]; do PTS+=("$1"); shift; done
        send "$(json op=drag points="$(list "${PTS[@]}")" modifiers="$(list "$@")")"
        ;;
    dclick) [ $# -ge 1 ] || usage; send "$(json op=click target="$1" index="${2:-0}" count=2)" ;;
    type) [ $# -ge 2 ] || usage; send "$(json op=type target="$1" text="$2")" ;;
    key) [ $# -ge 1 ] || usage; K="$1"; shift; send "$(json op=key key="$K" modifiers="$(list "$@")")" ;;
    choose)
        # choose <popup> <item> [index]   or   choose <popup> <submenu> <item>...
        [ $# -ge 2 ] || usage
        if [ $# -ge 3 ] && ! [[ "$3" =~ ^[0-9]+$ ]]; then
            T="$1"; shift; send "$(json op=choose target="$T" path="$(list "$@")")" > /dev/null
        else
            send "$(json op=choose target="$1" value="$2" index="${3:-0}")" > /dev/null
        fi
        sleep 0.4; send "$(json op=menuresult)" ;;
    context) [ $# -ge 2 ] || usage; T="$1"; shift; send "$(json op=context target="$T" path="$(list "$@")")" > /dev/null; sleep 0.4; send "$(json op=menuresult)" ;;
    toolbar) send "$(json op=toolbar target="${1:-}" item="${2:-}")" ;;
    slide) [ $# -ge 2 ] || usage; send "$(json op=slide target="$1" value="$2")" ;;
    scroll) [ $# -ge 1 ] || usage; send "$(json op=scroll target="$1" count="${2:-5}")" ;;
    value) [ $# -ge 1 ] || usage; send "$(json op=value target="$1")" ;;
    pasteboard) if [ "${1:-}" = set ]; then send "$(json op=setpasteboard text="${2:-}")"; else send "$(json op=pasteboard)"; fi ;;
    menu) [ $# -ge 1 ] || usage; send "$(json op=menu path="$(list "$@")")" ;;
    grid) send "$(json op=grid count="${1:-5}")" ;;
    cell)
        # cell <row> <column> [modifier]            click a cell of the data grid
        # cell <row> <column> menu <item> [sub...]  right-click it and choose from its menu
        [ $# -ge 2 ] || usage; R="$1"; C="$2"; shift 2
        if [ "${1:-}" = menu ]; then
            shift; send "$(json op=cell row="$R" column="$C" path="$(list "$@")")" > /dev/null; sleep 0.4; send "$(json op=menuresult)"
        elif [ "${1:-}" = follow ]; then
            # cell <row> <column> follow                click the arrow of a foreign key cell
            send "$(json op=cell row="$R" column="$C" follow=yes)"
        else
            send "$(json op=cell row="$R" column="$C" modifiers="$(list "$@")")"
        fi
        ;;
    hover)
        # hover <row> <column>   rest the pointer on a cell of the data grid; hover away
        if [ "${1:-}" = away ]; then send "$(json op=hover)"; else [ $# -ge 2 ] || usage; send "$(json op=hover row="$1" column="$2")"; fi
        ;;
    complete)
        # complete [n]   list the editor's suggestions at the caret, or accept number n (from 0)
        if [ $# -ge 1 ]; then send "$(json op=complete index="$1")"; else send "$(json op=complete)"; fi
        ;;
    caret)
        # caret <offset> [length]   put the caret (or a selection) in the text view that has the keyboard
        [ $# -ge 1 ] || usage
        send "$(json op=caret index="$1" count="${2:-0}")"
        ;;
    edit)
        # edit <row> <column> <text> [escape]  double-click a cell, type, then press Return (or Esc)
        [ $# -ge 3 ] || usage
        send "$(json op=cell row="$1" column="$2" count=2)" > /dev/null; sleep 0.5
        send "$(json op=type target="" text="$3")" > /dev/null
        send "$(json op=key key="${4:-return}" modifiers="$(list)")"
        ;;
    header)
        # header <column>                 click a column header of the data grid
        # header <column> <item> [sub...]  right-click it and choose from its menu
        [ $# -ge 1 ] || usage; T="$1"; shift
        if [ $# -ge 1 ]; then
            send "$(json op=header target="$T" path="$(list "$@")")" > /dev/null; sleep 0.4; send "$(json op=menuresult)"
        else
            send "$(json op=header target="$T")"
        fi
        ;;
    app)
        # app away | app back   as if the user went to another app, or came back
        [ $# -ge 1 ] || usage; send "$(json op=app target="$1")" ;;
    alert) [ $# -ge 1 ] || usage; send "$(json op=alert target="$1")" ;;
    open) [ $# -ge 1 ] || usage; send "$(json op=open target="$1")" ;;
    close) send "$(json op=close target="${1:-}")" ;;
    panel) mkdir -p "$DIR"; printf '%s' "${1:-}" > "$DIR/panel-path" ;;
    shot)
        [ $# -ge 1 ] || usage
        if [ ! -x "$BIN/windowshot" ] || [ "$SRC/windowshot.swift" -nt "$BIN/windowshot" ]; then
            mkdir -p "$BIN/windowshot-src"
            cp "$SRC/windowshot.swift" "$BIN/windowshot-src/main.swift"
            swiftc -O -o "$BIN/windowshot" "$BIN/windowshot-src/main.swift" 2> >(grep -v "search path" >&2)
        fi
        "$BIN/windowshot" "$1" TableGlass --hidden
        ;;
    *) usage ;;
esac
