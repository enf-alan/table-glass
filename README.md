# TableGlass

A native macOS database client with a Liquid Glass look, for PostgreSQL, MySQL, MariaDB, SQLite, Redis, Valkey and MongoDB.

The goal is a client that works the way [TablePlus](https://tableplus.com) does, so that anyone used to TablePlus can use it without relearning anything, with its own look: a see-through window with adjustable opacity and blur, and a colour style remembered for each connection.

TableGlass is an independent project. It is not affiliated with TablePlus or its makers, and it contains none of their code or artwork.

## Status

Early development. The app starts and shows a see-through window, the Rust core is linked in and tested, and the test databases are ready. It cannot connect to a database yet.

[PARITY.md](PARITY.md) lists every function the app has to match and which ones are done.

## How it is built

| Part | Folder | Language | What it does |
|---|---|---|---|
| Core | `core/` | Rust | Everything that talks to a database: drivers, queries, edits, import and export |
| Bridge | generated | — | [UniFFI](https://mozilla.github.io/uniffi-rs/) turns the core's API into Swift |
| App | `app/` | Swift | The windows: AppKit for the data grid and SQL editor, SwiftUI around them |

The core has no user interface, so it is tested on its own against real databases.

## Build

You need macOS 26 or later on Apple silicon, [Rust](https://rustup.rs), and Xcode (the Command Line Tools alone also work).

```bash
scripts/build.sh
```

```bash
open build/TableGlass.app
```

`scripts/build.sh debug` makes a debug build, and `scripts/build.sh test` runs the Rust and Swift tests.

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
| SQLite | — | the file `build/testdb/tableglass.sqlite` |

User `tableglass`, password `tableglass-test`, database `tableglass`; see `scripts/testdb/env.sh`. The seed data in `scripts/testdb/seed/` is the same shape in every database: customers, products, orders, a table with one column per data type, an empty table, a table without a primary key, a table whose names need quoting, and a table with a million rows.

## Licence

[MIT](LICENSE)
