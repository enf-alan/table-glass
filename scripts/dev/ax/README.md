# Reading another app's menus and windows

Small tools for the parity pass (see "Compared with the running app" in PARITY.md). They use the accessibility interface of macOS, so the program that runs them needs the Accessibility permission.

Build one with `swiftc -O menudump.swift -o /tmp/menudump`.

- `menudump <app name>`: every item of the app's menu bar, one per line: path, key, enabled, check mark. Read only.
- `wins <app name>`: the app's windows and which one is the main one. Read only.
- `axtree <app name> <window title prefix> [depth]`: the controls of one window. Read only.
- `axdo <app name> <window title prefix> select-row <text>` or `press <text>`: acts inside the one window whose title starts with the prefix, and refuses when no window or several match. Use it only on a window of a test database.

To compare the menu bars: open the same test table in both apps, then `diff <(menudump TablePlus | cut -f1,2) <(menudump TableGlass | cut -f1,2)` after replacing the app names.

- `axmenu <app> <window title prefix> <text> [nth]`: opens the right-click menu of the element showing that text inside the one matching window, prints it (path, shortcut, on or off) and closes it without choosing. The menu shows on screen for a moment.
- `axmove <app> <window title prefix> <x> <y>`: moves the one matching window; `6000 6000` parks a test window in the corner of the screen, out of the way.
