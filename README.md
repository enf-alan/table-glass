<p align="center">
  <img width="160" alt="TableGlass icon" src="https://github.com/user-attachments/assets/8f2a0278-f910-4e30-b15b-f650c19a01ff" />
</p>

# TableGlass

A native macOS database client with a Liquid Glass look, for PostgreSQL, MySQL, MariaDB, SQLite, Redis, Valkey and MongoDB.

The goal is a client that works the way [TablePlus](https://tableplus.com) does, so that anyone used to TablePlus can use it without relearning anything, with its own look: a see-through window with opacity and blur settings, and a style that each connection remembers.

TableGlass is an independent project. It is not affiliated with TablePlus or its makers, and it contains none of their code or artwork.

<img width="720" alt="The connection list" src="https://github.com/user-attachments/assets/5cb98c95-7279-415f-a5d0-5cf664bf948b" />

## What it does

- **Connections.** A list with groups, colour tags and search. Password, TLS, SSH tunnel, socket or a connection URL. Passwords are kept in the Keychain. Export and import of the list. Open All opens a whole group side by side in one window.
- **Data grid.** Browse, page, sort and filter a table. Edit cells in place: changes are pending, tinted, and sent on Commit (⌘S), with a preview of the SQL. Add, duplicate and delete rows; NULL, EMPTY and DEFAULT; copy rows in seven forms; paste rows and cells; jump along a foreign key; hide columns.
- **Quick Look Editor** (⌘↩ on a cell): long text, JSON as text or as a tree, pictures, PDFs and bytes.
- **SQL editor.** Highlighting, autocomplete, run the current statement, the selection or all, several results, messages, history, saved queries, Beautify and Uglify, open and save files.
- **Structure.** Columns, indexes, foreign keys and triggers of a table; new tables; views, functions and procedures from their definitions; rename, truncate, clone and drop.
- **Tools.** Database switcher (⌘K), Open Anything (⌘P), process list, user management, backup and restore with the servers' dump tools, export to CSV, JSON and SQL, import from CSV, JSON and SQL dumps.
- **Safe mode.** Per connection: ask before statements are sent, or before the ones that change data.
- **Redis and Valkey.** Keys with type and TTL, values of every type, a command tab.
- **MongoDB.** Collections as tables of documents, edits, a query tab.
- **AI agents.** A local MCP server (Preferences > MCP) through which an agent such as Claude Code opens connections or a whole group, runs queries, and adds, edits, groups and deletes saved connections. Every change of the list is shown and asked about first, and passwords are never sent to it.
- **Look.** Ten styles (light: Solarized, GitHub, Atom One, Latte, Rosé Dawn; dark: Dracula, Atom One, Nord, Tokyo Night, Night Owl), window opacity and blur, all remembered per connection.

| | |
|---|---|
| <img width="440" alt="Data grid, dark" src="https://github.com/user-attachments/assets/93c9da4e-f807-4b2a-917d-044a46a33b1c" /> | <img width="440" alt="Data grid, light" src="https://github.com/user-attachments/assets/43f0a6d4-de44-4302-9c49-a5d7ab8d5b96" /> |
| A table in a dark style | The same app in a light style |
| <img width="440" alt="SQL editor" src="https://github.com/user-attachments/assets/6c82543d-eb15-4958-8dba-ff48ce0fa4b1" /> | <img width="440" alt="Structure view" src="https://github.com/user-attachments/assets/d188adc9-0695-4b22-83fb-996cdc96240f" /> |
| A query and its result | The structure of a table |

## Status

Version 0.2.3. The functions above are built and tested against real servers in containers.

[PARITY.md](PARITY.md) lists every function of TablePlus the app has to match, row by row. A row counts as done only after the same operation was done in both apps, so most rows are still open there even where the function is built; the section "Compared with the running app" at its top says what was compared and what is not built yet.

Not planned: licence and account screens, iCloud sync, team sharing, JavaScript plugins, other database engines.

## How it is built

| Part | Folder | Language | What it does |
|---|---|---|---|
| Core | `core/` | Rust | Everything that talks to a database: drivers, queries, edits, import and export |
| Bridge | generated | — | [UniFFI](https://mozilla.github.io/uniffi-rs/) turns the core's API into Swift |
| App | `app/` | Swift | The windows: AppKit for the data grid and SQL editor, SwiftUI around them |

The core has no user interface, so it is tested on its own against real databases.

## Download

You need macOS 26 or later on Apple silicon. Get `TableGlass-<version>.zip` from the [releases](https://github.com/enf-alan/table-glass/releases), unpack it and move TableGlass to the Applications folder.

The app is not signed by a registered Apple developer, so macOS refuses to open it the first time. Allow it once in System Settings > Privacy & Security > Open Anyway. Later versions come through `TableGlass > Check for Updates...`.

## Build

You need macOS 26 or later on Apple silicon, [Rust](https://rustup.rs), and Xcode (the Command Line Tools alone also work).

```bash
scripts/build.sh
```

```bash
open build/TableGlass.app
```

`scripts/build.sh debug` makes a debug build, and `scripts/build.sh test` runs the Rust and Swift tests.

To keep the app, copy it to the Applications folder:

```bash
ditto build/TableGlass.app /Applications/TableGlass.app
```

The icon is drawn by a script; `scripts/icon/make-icon.sh` makes `app/Resources/AppIcon.icns` again after a change to it.

### Releases

`TableGlass > Check for Updates...` looks for the newest release on GitHub. To publish one, raise `version` in `Cargo.toml`, merge that, and run this on the newest `main`:

```bash
scripts/release.sh notes.md
```

It runs the tests, builds and packs the app, and asks before anything is published. With `--dry-run` it only builds and packs.

## Test databases

The tests use throwaway databases in containers ([podman](https://podman.io), or docker with `CONTAINER=docker`). They listen on `127.0.0.1` only, on unusual ports so they do not collide with databases you already run.

```bash
scripts/testdb/up.sh
```

```bash
scripts/testdb/down.sh
```

| Database | Port | Notes |
|---|---|---|
| PostgreSQL 18 | 54320 | |
| MySQL 8.4 | 33061 | |
| MariaDB 11.4 | 33062 | |
| Redis 8 | 63790 | with a password |
| Valkey 8 | 63791 | no password |
| MongoDB 8 | 27018 | |
| PostgreSQL 18 | 54329 | only with a client certificate |
| Valkey 8 | 63799 | only with a client certificate |
| SQLite | — | the file `build/testdb/tableglass.sqlite` |

User `tableglass`, password `tableglass-test`, database `tableglass`; see `scripts/testdb/env.sh`. The seed data in `scripts/testdb/seed/` is the same shape in every database: customers, products, orders, a table with one column per data type, an empty table, a table without a primary key, a table whose names need quoting, and a table with a million rows.

## Licence

[MIT](LICENSE)
