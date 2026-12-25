# TableGlass parity list

This file lists every function of TablePlus that a user of PostgreSQL, MySQL (and MariaDB), SQLite, Redis, Valkey or MongoDB can reach.
TableGlass is checked against it, row by row: same functions, same menus, same keyboard shortcuts. The look and the code of TableGlass are its own.

Reference version: **TablePlus 27.5.0** (build 862) for macOS.

## How to read it

- Each area has a table. One row is one function.
- **ID**: area prefix and a number.
- **Function**: what the user can do, in our own words.
- **How you reach it**: menu path, default shortcut, toolbar button, context menu (and on what), or the name of the setting. Titles in "quotes" are the titles TablePlus shows.
- **Engines**: `all`, or a list. `PG` is PostgreSQL. `MySQL` also means MariaDB unless a row says `MariaDB` on its own. `SQLite`. `Redis` also means Valkey. `Mongo` is MongoDB. `SQL` is short for PG, MySQL and SQLite together.
- **Status**:
  - `open`: not yet matched.
    An open row also says how far TableGlass is, from reading its code on 2026-12-24 (not from comparing the two apps):
    `built` (the code is there), `partly` (something the row names is missing), `not built`, `unsure`.
    On that day: 691 built, 131 partly, 357 not built, 7 unsure, 11 left out, none `done`.
  - `done`: the same operation was done in both apps on the same test data, the steps, shortcut and result match, and a UI test covers it.
  - `left out`: not built, with the reason.
- A `?` means: not confirmed. Nothing in this file is a guess; where the sources did not settle a shortcut, a menu path or an engine, the cell has a `?`, and the last section says what would settle it. For example `SQL; Redis ?; Mongo ?` means the function is confirmed for the three SQL engines and unknown for the other two.
- Keys: ⌘ Command, ⇧ Shift, ⌥ Option, ⌃ Control, ↩ Return, ⌫ Delete (backspace), Esc Escape.
- IDs never change. A row that is added later takes the next free number of its area, wherever it sits in the table, and a row that is removed leaves a gap. Pull requests, tests and commit messages refer to rows by ID.

## Where the facts come from

The list was made by reading only. TablePlus was not started and no database was opened.

- The menu and window files inside the app bundle (nibs): the menu bar with every key, context menus, button titles, tooltips, popup values.
- The text tables of the app (labels, messages, setting names).
- The command names inside the Redis and MongoDB driver libraries of the app.
- The public documentation at tableplus.com/docs.

So the list says what exists and where it is. How a function behaves in detail is settled when its row is compared in both apps, which is what `done` asks for.

## Compared with the running app

From the parity pass on, rows are also compared with TablePlus running on this Mac. TablePlus opens only the local test databases, from a connection URL, so nothing is saved in it and its own connections are not opened. Its menus and windows are read through the accessibility interface of macOS; a control is pressed only inside the test window.

Compared so far:

- **Menu bar** (2026-12-23, with a PostgreSQL table open in both apps): every menu, item, separator and key of TablePlus 27.5.0 against TableGlass. After the fixes of that day the two agree except for: "Register license..." and "Check for Updates..." (left out), "Schedule Task History…", "Run Custom Script" and "Manage Plugins..." (plugin system and scheduled tasks, left out or open), "Enable SSH & Bash Script Log" (MENU-104, open), "Private message..." (left out), the Theme menu (own styles by design), and the items macOS adds for window tabs ("Show Tab Bar", "Show All Tabs", "Merge All Windows", "Move Tab to New Window", "Show Next Tab", "Show Previous Tab"), because a TablePlus workspace is a macOS window tab and a TableGlass workspace is a window.
- **Item list** (2026-12-23, PostgreSQL, MySQL, MongoDB and Redis test databases): TablePlus lists "Functions" (functions and procedures together) above "Tables" (tables, views and materialized views together), each sorted by name without regard to case, and each kind with its own icon. A MongoDB database is one list with no heading, collections and views together, including "system.views". TableGlass now lists the same names in the same order. Still different: on Redis TablePlus lists the databases ("db0", "db1") where TableGlass lists key groups; the schema popup ("Name space", SIDE-25) and the arrow next to + (SIDE-24) are open. SQLite was not compared: TablePlus did not open the test file from a URL.
- **Toolbar** (2026-12-23): the default items and their order. TablePlus has Left, Connection, the commit group, Safe Mode, Database, SQL File, the status area, Notifications, Reload, Metrics, Command, the panels group. TableGlass had Database to Command after the status area and Notifications last; it now has the same order. The status text differs: TablePlus writes "LOCAL | PostgreSQL 18.7 : name : database" (WORK-16, open).
- **Data grid** (2026-12-23, PostgreSQL test tables): the text of every cell of `all_types` (34 column types, 3 rows), the bottom bar and the row count. Fixed that day: `NaN`, `Infinity` and `-Infinity` (were "nan", "inf"); arrays written as the server writes them, `{one,"two words","with \"quote\""}` and `{NULL,""}`; the bottom bar in TablePlus's order (Data and Structure, + Row, the row count in the middle, Filters, Columns, the page buttons); the row count worded "1-200 of 200 rows" and "0 rows". Still different: on a large table TablePlus shows an estimate, "1-300 of ~1,000,000 rows", where TableGlass counts; the row count is a button there ("Click to see the details"); the bottom bar has a third view, "Index" on a table and "DDL" on a view; above the grid are "go back", "go forward" and "Split Right" buttons; a button at the end of the column headers expands the columns to fit. Not readable through the accessibility interface: how empty text, NULL and binary cells are drawn.
- **Structure and Index views** (2026-12-23, PostgreSQL and MySQL test tables). TablePlus: the bottom bar switches between Data, Structure and Index (a view has "DDL" in place of Index). Structure has "Name" and the table's name, "Primary" and the key's columns, a search field, and the columns "#", "column_name", "data_type", "is_nullable" (YES or NO), "check", "column_default", "foreign_key" and "comment"; MySQL adds "character_set", "collation" and "extra". Index has "index_name", "index_algorithm" (BTREE), "is_unique" (TRUE or FALSE) and "column_name" ("status,placed_at"); PostgreSQL adds "condition", "include", "storage_parameters" and "comment". PostgreSQL types are the server's short names ("int4", "timestamptz", "bpchar(5)", "_int4" for an array); a foreign key reads "public.customers(id)" on PostgreSQL and "customers(id)" on MySQL. TableGlass now has all of this except: the "check" column; "character_set" and "collation" on MySQL; "condition", "include", "storage_parameters" and "comment" of an index; the "DDL" and "Checks" buttons; "DDL" on a view. On purpose: "bit(8)" and "varbit(16)" keep their size (TablePlus shows "bit" and "varbit"), and a table being made keeps a "key" column to choose its primary key. Not compared: the order of the indexes, and how TablePlus edits a cell of these lists.
- **Status area and window title** (2026-12-23, six test connections: PostgreSQL with the tags production, staging and none, MySQL, Redis, MongoDB). TablePlus writes the status as "TAG | server : name : database": "LOCAL | PostgreSQL 18.7 : name : tableglass", "DEVELOPMENT | Redis 8.12.2 : name" (no database on Redis), "TESTING | Mongo 8.3.18 : name : tableglass", and without a tag only "PostgreSQL 18.7 : name : tableglass". The window's title is "name : database - PostgreSQL 18.7". The status area takes the room the toolbar has (718 points in a 1,380 point window). TableGlass now writes both the same way and its status area grows with the window (240 to 720 points); it had "name : host : database" with the tag as a coloured pill. Still different: on MySQL TablePlus adds the TLS version ("MySQL 8.4.13 : TLSv1.3 : name : database"); the "Network stats" part (WORK-20). Not compared: the connection info popover, which does not open while TablePlus is in the background (WORK-21 to WORK-27 stay as read from its files); SQLite.
- **Right-click menus** (2026-12-23, PostgreSQL test database). Read from TablePlus with `scripts/dev/ax/axmenu`: the menu of an item in the list (a table, a view and a function give the same menu), of a grid cell (text, number and boolean) and of a column header. TableGlass's three menus now have the same items, separators, submenus and order, line for line; before, items were missing or in another order ("Sort Ascending" first in the header menu, "Copy column name" for "Copy name", "Duplicate Rows" and "Delete Rows" for "Duplicate" and "Delete", no "Quick Filter"). Built in this pass: **Quick Filter** (the 14 conditions in TablePlus's five groups; it adds the line to the filter bar and applies it alone). In their place but greyed out, because the function is not built yet: Quick Look Editor, Set Value > Add a file..., Paste, Paste to Selected Cells, Copy Selected Cells (As), Import, Export current page..., Item overview, Show Diagram, Pin to top, Export, New > New Group, and Copy Script As > Creation for a table. Still different: TablePlus has one "New > Function/Procedure", TableGlass "Function" and "Procedure"; TableGlass adds "Edit Definition" on a view; a boolean reads 't' in TablePlus's Quick Filter and 'TRUE' here; the shortcut shown beside Quick Look Editor, Truncate... and Delete... of an item. Not compared: what each item does in TablePlus (nothing was chosen there), the menu of a NULL cell (not readable), which items TablePlus greys out, MySQL and MongoDB in TablePlus.
- **Filter bar, SQL editor bar and the status text with a table open** (2026-12-23, PostgreSQL; status also MySQL and MongoDB). Fixed: with a table in the front tab the status text ends with it, as in TablePlus ("... : tableglass : public.customers" on PostgreSQL, the bare name on MySQL and MongoDB), and a text that is too long is cut at its end, not in the middle. The bar under the SQL editor is in TablePlus's order: settings and "line 1, column 1, location 0" on the left; row limit, "Beautify ⌘I" and "Run Current ⌘↵" on the right (it was Run first, and "Ln 1, Col 1, Pos 0"). The filter bar's second row has TablePlus's settings, Export and SQL buttons on the left (greyed out: not built) and its tooltips. Still different: TablePlus's first filter line opened on "Raw SQL" (here on the first column; this may be a remembered choice of TablePlus, not its default); its hint reads "Show: ⌘F  Insert: ⌘I  Remove: ⌘⇧I  Apply All: ⌘Return  Up: ⌘↑" and those line shortcuts (⌘I, ⌘⇧I, ⌘B, ⌘↑) are not built here; "Apply All" has an arrow part with more choices; the editor has a line-number ruler in TablePlus and none here; TablePlus's row limit read "No limit" (here 1,000 rows); TableGlass shows the result of the last run in the bar. Not compared: the operator list and the menus of these bars (nothing was opened or typed in TablePlus).
- **Export of one table, a filter result, a page or a query result** (built 2026-12-23; IMEX-23 to IMEX-30, GRID-39, FILT-17, MENU-17). One window with "Select fields to export", the formats CSV, JSON and SQL, and the CSV options of IMEX-05 to IMEX-12 (delimiter with a custom one, quote, line break, decimal mark, "Convert NULL to EMPTY", "Convert line break to space", "Put field names in the first row", and the refusal of the same delimiter and decimal mark). Reached from "Export current page..." in a cell's menu, "Export" in the filter bar (the window shows the conditions) and "File > Export > Export this Table with Column Selection...". A whole table or filter is fetched 5,000 rows at a time and written as it comes; it can be stopped. **Not compared with the running TablePlus**: the window was built from the texts recorded here from TablePlus's files, not from its open window, so layout, defaults and the exact output are unchecked; these rows stay open. Known gaps: no Excel format; the quote choice "space"; SQL export writes only INSERT statements (no "Drop table if exists", no table structure); no file name pattern; when done the window itself says so and offers "Open containing folder" (TablePlus: a popup, and the task under the toolbar bell); booleans are written TRUE and FALSE. Still greyed out: "Export Tables..." for several tables, and all imports.
- **Export of several tables** (built 2026-12-23; IMEX-01, 02, 04 to 12, 18, 19, MENU-16, SIDE-12). "File > Export > Export Tables..." (⇧⌘E) and "Export > Export Tables..." of an item open a window with the list "Items" (the item it was opened from is ticked, or the table in the front tab), the formats CSV, JSON and SQL with the same options, "Export..." and "Cancel", and the message when no table is ticked. A folder is chosen; CSV and JSON write one file per table, SQL one file for all with a comment block naming the database and the time. "Export this Table with Column Selection..." of an item opens the item and its one-table window. **Not compared with the running TablePlus** (as above). Known gaps: the per-item columns "Structure", "Drop" and "Data" (IMEX-03: data only); Excel; gzip (IMEX-14); file name pattern (IMEX-16, 17); the run under the toolbar bell (IMEX-20 to 22: the window shows the progress and the result itself). Whether TablePlus writes one SQL file or one per table is not known.
- **Import of a CSV file into a table** (built 2026-12-23; IMEX-31, 32, 34 to 41, 43, 45; SQL databases). "File > Import > From CSV...", and "Import > From CSV..." of an item and of a cell, ask for the file and open the wizard: the title with the file's name and size; "Table" (the item it was opened from, or the table in the front tab; none chosen when there is neither); "Delimiter" (comma, semicolon, tab, custom); "Quote" (double, single, space, custom); "Encoding" (UTF-8, Windows CP1252, Mac OS Roman); "First line is header"; the matching popup with five entries; the list of file columns, each with its target or "Do not import"; a status text; the preview of the first 100 rows; "Insert option"; "Import" and "Cancel". Rows go in 500 at a time. On an error the import stops, names the row of the file and says how many rows before it stay in the table. **Not compared with the running TablePlus** (as above): layout, the wording of the five matching entries, of the status text and of the messages are TableGlass's own, and so is the reading of values (nothing at all and a bare NULL become NULL, a quoted empty value becomes empty text). Known gaps: "Create new table" (IMEX-33) and the insert options "REPLACE" and "UPDATE ON DUPLICATE" (IMEX-42) are shown greyed out; no task under the toolbar bell (IMEX-44: the wizard shows the progress itself); about 600 rows a second (one INSERT per row); the whole file is read into memory. Not offered on Redis, Valkey and MongoDB (what TablePlus offers there is not known).
- **Import of a JSON file into a table** (built 2026-12-23; IMEX-46, 47; SQL databases). "From JSON..." in the same three menus opens the CSV wizard without delimiter, quote and header. The file holds an array of objects, or objects one after another; the keys are the file's columns in the order they first appear. Numbers keep their digits, an object or array inside a row goes in as JSON text, a missing key is NULL. **Not compared with the running TablePlus**; the same gaps as the CSV wizard.
- **Import of a SQL file** (built 2026-12-23; IMEX-48 to 55; SQL databases). "From SQL Dump..." opens a window with the file's name and size, "Encoding", the first 100,000 characters, "Ignore errors and continue", "Import" and "Cancel". The statements run one by one on the connection, with a counter and Stop; nothing is undone when it stops. An error stops the import and names the statement; with errors ignored it ends with "The import finished with N errors" and the first five. Refused with the reason: psql commands such as \connect (IMEX-55), COPY ... FROM stdin, DELIMITER, a pg_dump file in its own format, a gzip file, a file that the encoding cannot read (IMEX-54). pg_dump's \restrict lines are left out; on PostgreSQL the search path is put back afterwards; on MySQL a version comment standing alone runs as a statement. The SQL editor now refuses COPY ... FROM STDIN too, which used to end the connection. **Not compared with the running TablePlus**: wording and layout are TableGlass's own; the result is shown in the window, not in an alert (IMEX-53). Known gaps: about 200 statements a second on the test server; the whole file is read into memory; other session settings a dump makes stay until the connection is opened again; IMEX-56 (a statement larger than the server accepts) shows the server's own message.
- **Current cell, Copy Selected Cells, Paste and Paste to Selected Cells** (built 2026-12-23; GRID-36, 37, EDIT-12 to 14, MENU-31 to 33). A click or right-click on a cell makes it the current cell, drawn with a thin frame in every selected row; ← and → move it, Return edits it. "The selected cells" are the current column in the selected rows. "Copy Selected Cells" (⇧⌘C) and "Copy Selected Cells As" copy them in the forms of "Copy Rows As". "Paste" (⌘V) adds every line of the clipboard as a new row, tab-separated values going to the shown columns from the left, NULL as NULL and DEFAULT as the default; a line with more values than columns is refused. "Paste to Selected Cells" (⇧⌘V) puts one value in every selected cell, or a block of lines and tabs from the first selected row down and the current column to the right; what does not fit is left out and the message says what (EDIT-14). All are pending changes until Commit. **Not compared with the running TablePlus**: what TablePlus counts as the selected cells (it may allow cells of several columns), which clipboard forms its Paste takes (CSV, JSON, INSERT are not read here) and the wording of its message are not known; these rows stay open.
- **Quick Look Editor** (built 2026-12-23; QL-01 to 07, 09 to 15). Opens under the cell from its menu, with ⌘↩ on the current cell and with the middle mouse button; Esc closes it; "Open in Window" moves it into a window. Text: the whole value in an editor with "Ln, Col" and a character count. JSON (json columns, and text that reads as JSON): tabs "Raw" with PRETTY and MINIFY, and "Tree" with keys and values to edit, a type menu per line (String, Boolean, Number, Null, REMOVE) and an add button (⌘I). Binary data: "Image" for a picture, "Pdf" for a PDF, "Bytes" for the bytes sixteen to a line, "Text" when the bytes are text; binary data is shown, not edited. Every edit goes to the cell as a pending change at once. On a view, a query result or a row marked for deletion the value is shown locked, with the reason. Key order and the digits of numbers are kept. **Not compared with the running TablePlus**: its layout, what its "Raw" and "Table" tabs show for values that are not JSON (QL-07; "Table" is not built), whether edits go to the cell at once or on closing, and the wording. **Not built**: the map for geometry values (QL-08), Quick Look in the item overview and process list (part of QL-15), "Set Value > Add a file...". The rows stay open.
- **Pin to top / Unpin from top** (built 2026-12-23; SIDE-11). The item menu's "Pin to top" moves the item to the top of its section ("Functions" or "Tables") and marks it with a pin; the menu then reads "Unpin from top". Pins are kept on this Mac per connection and database, and a search keeps pinned matches first. **Not compared with the running TablePlus**: whether its pinned items go to the top of their section or into a section of their own, and how it marks them. The row stays open.
- **Item overview** (built 2026-12-24; SIDE-07, OBJ-23). The item menu's "Item overview" opens one tab with a grid of every table and view of the open database: on PostgreSQL name, kind, schema, owner, estimated rows, total, data and index size, number of columns, comment; on MySQL and MariaDB name, kind, engine, estimated rows, data and index bytes, next auto increment, collation, created, updated, comment; on SQLite name, kind, columns, indexes, definition. The grid sorts by its headers, copies and exports as a query result does; "Open Item" opens the selected row's item and the refresh button reads the list again. Off on Redis, Valkey and MongoDB. **Not compared with the running TablePlus**: which columns its overview has, whether functions are listed, and what a double-click does. The rows stay open.
- **Item groups** (built 2026-12-24; SIDE-24, SIDE-34 to SIDE-41). "New Group..." in the arrow menu next to + and in the item menu's New submenu opens the group window: a name, and either "Add items manually" (a token for each item, names suggested) or "Use filter rules" (name contains, does not contain, has prefix, has suffix, each also without regard to case; is a table; is a view; + clones a rule, − removes it; an item must pass every rule). A group shows as a folder at the top of the list with its items by name, folds, follows the search, and has "Edit group..." and "Delete group" (the items stay). Groups are kept on this Mac per connection and database. **Not compared with the running TablePlus**: where a group sits in the list, whether its items also stay in their section, the window's exact layout, and whether several rules mean "all" or "any". The rows stay open.
- **Set Value > Add a file...** (built 2026-12-24). The file's content becomes the cell's value: bytes in a bytea, blob or binary column, text elsewhere; a file that is not UTF-8 text is refused for a text column, a file over 64 MB is refused. The change waits for Commit. **Not compared.**
- **Import wizard: Create new table, REPLACE, UPDATE ON DUPLICATE** (built 2026-12-24). "Create new table" makes a table named after the file with the file's columns; each column's type (whole number, decimal, true/false, JSON, text) is read from all rows. REPLACE deletes a row whose primary key is already there and inserts the file's row; UPDATE ON DUPLICATE updates it with the file's values and leaves its other columns. Both need a primary key that the file fills. **Not compared**: the types TablePlus gives new columns, and whether its REPLACE is the server's own REPLACE statement.
- **Filter bar: SQL** (built 2026-12-24). The button shows the page query and the count query the checked lines would run, with a copy button. **Not compared**: what TablePlus's panel shows. The gear ("Advanced Filter settings") is not built.
- **Show Diagram** (built 2026-12-24; SIDE-08, MENU-59). The item menu's and the Tools menu's "Show Diagram" open one tab that draws every table of the open database as a box with its columns (key and foreign key marked, type on the right) and a line from each foreign key column to the column it points to. Tables are placed in columns, the tables that are pointed to on the left; tables with no key to another come last. A box can be dragged, and its place is remembered per database on this Mac; "Reset layout" puts all back. Zoom 25% to 200%, save as a PNG picture, refresh, double-click a box to open the table. PostgreSQL, MySQL, MariaDB, SQLite; off on Redis, Valkey, MongoDB. **Not compared with the running TablePlus**, whose diagram is a plugin window: its layout, its controls and its export formats were not looked at. The rows stay open.
- **Menu commands** (built 2026-12-24; MENU-34 to 36, 56, 85, 92, 93; WORK-49; GRID-46 to 48). "Navigate > Go Back" (⌃⌘←) and "Go Forward" (⌃⌘→) step through the items a tab showed; opening another item drops what was ahead. "Navigate > Jump..." (⌘L) opens a bar over the grid: a number offers "Row n of this page" and "Row n of the table" (the page that holds it is loaded), text offers the columns whose name has it; ⌃N, ⌃P and the arrows move, Return goes, Esc closes. "Edit > Delete" (⌘⌫) deletes the selected rows of the grid, or the selection of a text field. "View > Toggle sidebars > Toggle Query Results Pane" (⌃`) hides and shows the pane under the SQL editor. "Edit > Select Word" selects the word at the caret; "Select all Words" (⌃⌘G) selects every whole-word occurrence, and typing or Backspace then changes all of them. **Not compared with the running TablePlus**: the jump bar's input rules (GRID-46 has a "?"), whether it also jumps to a value, and what Edit > Delete does on a selected item of the list. The rows stay open.
- **Search in Database** (built 2026-12-24; MENU-62, SIDE-42 to SIDE-48). "Tools > Search in Database..." puts a search panel in the left sidebar in place of the lists: the text, how it must match (Contains, Not contains, =, Has prefix, Has suffix), "Search all items" or "Select items" with a token for each item, one button that reads Start Search, Pause, Resume, a progress bar, and the tables that have matching rows with their row count, under their schema. A click on a table opens it in a new tab with those rows filtered by a Raw SQL line; "Done" or Esc leaves. Letters match whatever their case; a typed % or _ is a plain character. PostgreSQL, MySQL, MariaDB, SQLite. **Not compared with the running TablePlus**: the panel's layout, whether its search minds the case, and what its filter looks like in the opened table. The rows stay open.
- **Notifications bell** (built 2026-12-24; WORK-11, WORK-95 to WORK-99). The toolbar's bell opens a popover that lists the exports and imports of this run of the app: processing with a row or statement count and "Stop", completed with "Open Folder" for an export, stopped, failed with the reason; "Clear finished exports and imports"; a text when there is nothing to list. Exports and imports still run in their own sheet, which keeps the toolbar out of reach while they run, so "Stop" in the list is reachable only from another window. **Not compared.**
- **New SQL Viewer** (built 2026-12-24; MENU-15, WORK-100). "File > New SQL Viewer" (⇧⌘O) asks for a file and shows it in a window of its own: the SQL coloured, read only, with a path bar (a click shows the folder in the Finder), the line count and the size. One window per file; it opens from any window. **Not compared**: whether TablePlus's viewer edits or runs the file.
- **Filter settings and "Any column"** (built 2026-12-24; FILT-03, FILT-31 to FILT-34, FILT-36). The filter bar's gear opens a menu with the five settings; they hold for every table and are kept between runs. A filter line can look in "Any column" on the SQL engines: PostgreSQL compares each column as text; a negative operator passes the rows where no column matches. **Not compared**: TablePlus's own defaults, and what SQL its "Any column" writes. The rows stay open.
- Not compared: which items are enabled in which state. TablePlus reports its items as disabled while it is in the background, so this needs each menu opened by hand.

A row is still `open` after such a comparison: it becomes `done` only when the operation itself was done in both apps.

## Areas

| Prefix | Area | Rows |
| --- | --- | --- |
| MENU | Main menu bar | 106 |
| WEL | Welcome window and connection list | 36 |
| CONN | Connection form | 107 |
| WORK | Workspace window | 101 |
| SIDE | Sidebar item list | 84 |
| GRID | Data grid | 54 |
| FILT | Filter bar | 36 |
| EDIT | Editing data | 26 |
| DET | Row detail sidebar | 19 |
| QL | Quick Look and value editors | 15 |
| STRUC | Structure | 56 |
| OBJ | Object management | 24 |
| SQL | SQL editor | 67 |
| RES | Query results | 23 |
| IMEX | Import and export | 56 |
| BAK | Backup and restore | 16 |
| USER | Users and privileges | 26 |
| PROC | Process list | 9 |
| SAFE | Safe mode and alert mode | 17 |
| REDIS | Redis screens | 29 |
| MONGO | MongoDB screens | 34 |
| THEME | Appearance and themes | 46 |
| PREF | Preferences | 61 |
| SEC | Security | 14 |
| KEY | Full keyboard shortcut table | 135 |
| | **Total** | **1197** |

## Main menu bar (MENU)

One row per item of the menu bar, in menu order, as read from the main menu nib of 27.5.0. These rows check that the item sits in the same menu, in the same place, with the same key. What the item does is checked by the rows of the other areas. The application menu carries the app name, so TableGlass shows its own name there.

### Application menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-01 | Show the About information | Menu "TablePlus > About TablePlus" | all | open, built |
| MENU-02 | Enter a licence key | Menu "TablePlus > Register license..." | all | left out (licence screens) |
| MENU-03 | Check for a new version | Menu "TablePlus > Check for Updates..." | all | left out (update windows) |
| MENU-04 | Open the settings window | Menu "TablePlus > Preferences…" ⌘, (title at run time ?) | all | open, built |
| MENU-05 | Standard macOS Services submenu | Menu "TablePlus > Services" | all | open, built |
| MENU-06 | Hide the app | Menu "TablePlus > Hide TablePlus" ⌘H | all | open, built |
| MENU-07 | Hide all other apps | Menu "TablePlus > Hide Others" ⌥⌘H | all | open, built |
| MENU-08 | Show all hidden apps | Menu "TablePlus > Show All" | all | open, built |
| MENU-09 | Quit the app | Menu "TablePlus > Quit TablePlus" ⌘Q | all | open, built |

### File menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-10 | Open a file from disk (a `.sql` file opens in an editor tab) | Menu "File > Open..." ⌘O | all | open, built |
| MENU-11 | List recently opened files and reopen one | Menu "File > Open Recent" | all | open, not built: Nothing ever adds a file to the recent list (no noteNewRecentDocumentURL), so the submenu only holds Clear Menu |
| MENU-12 | Empty the list of recent files | Menu "File > Open Recent > Clear Menu" | all | open, partly: The Clear Menu item is there with the system action, but the recent list is never filled, so there is nothing to empty |
| MENU-13 | Save the SQL editor text to a file | Menu "File > Save As..." ⇧⌘S | all | open, built |
| MENU-14 | Show the connection list so that the chosen connection opens in a new window (which window shows the list ?) | Menu "File > New Workspace" ⌘N | all | open, built |
| MENU-15 | Open a SQL file in a separate "SQL Viewer" window | Menu "File > New SQL Viewer" ⇧⌘O | all | open, built |
| MENU-16 | Export one or more tables | Menu "File > Export > Export Tables..." ⇧⌘E | SQL; Redis ?; Mongo ? | open, built |
| MENU-17 | Export the current table with a choice of columns | Menu "File > Export > Export this Table with Column Selection..." | SQL; Redis ?; Mongo ? | open, built |
| MENU-18 | Import a CSV file into a table | Menu "File > Import > From CSV..." | SQL; Redis ?; Mongo ? | open, built |
| MENU-19 | Import a JSON file into a table | Menu "File > Import > From JSON..." | SQL; Redis ?; Mongo ? | open, built |
| MENU-20 | Run a SQL dump file against the database | Menu "File > Import > From SQL Dump..." | SQL | open, built |
| MENU-21 | Close the front window (key ?) | Menu "File > Close" (no key in the nib) | all | open, built |

### Edit menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-22 | Undo the last edit | Menu "Edit > Undo" ⌘Z | all | open, built |
| MENU-23 | Redo the undone edit | Menu "Edit > Redo" ⇧⌘Z | all | open, built |
| MENU-24 | Send pending changes to the server | Menu "Edit > Commit" ⌘S | all | open, built |
| MENU-25 | Throw away pending changes | Menu "Edit > Discard" ⇧⌘⌫ | all | open, built |
| MENU-26 | Show pending changes as statements | Menu "Edit > Preview" ⇧⌘P | all | open, built |
| MENU-27 | Add a row (or a column, index, trigger in those screens) | Menu "Edit > Add Row" ⌘I | all | open, built |
| MENU-28 | Duplicate the selected rows | Menu "Edit > Duplicate Rows" ⌘D | all | open, built |
| MENU-29 | Cut | Menu "Edit > Cut" ⌘X | all | open, built |
| MENU-30 | Copy (rows in a grid, text in an editor) | Menu "Edit > Copy" ⌘C | all | open, built |
| MENU-31 | Copy only the selected cells | Menu "Edit > Copy Selected Cells" ⇧⌘C | all | open, built |
| MENU-32 | Paste | Menu "Edit > Paste" ⌘V | all | open, built |
| MENU-33 | Paste the clipboard into the selected cells | Menu "Edit > Paste to Selected Cells" ⇧⌘V | all | open, built |
| MENU-34 | Select the word under the caret | Menu "Edit > Select Word" (no key) | all | open, built |
| MENU-35 | Select every occurrence of the current word | Menu "Edit > Select all Words" ⌃⌘G | all | open, built |
| MENU-36 | Delete the selection (rows, items, text) | Menu "Edit > Delete" ⌘⌫ | all | open, partly: Deletes selected text and selected grid rows; selected items of the item list are not deleted by this command |
| MENU-37 | Select all | Menu "Edit > Select All" ⌘A | all | open, built |
| MENU-38 | Comment or uncomment the current lines | Menu "Edit > Toggle Line Comment" ⌘/ | all | open, built |
| MENU-39 | Wrap or unwrap the selection in a block comment | Menu "Edit > Toggle Block Comment" ⌥⌘/ | all | open, built |
| MENU-40 | Make the editor font bigger | Menu "Edit > Increase Font Size" ⌘= | all | open, built |
| MENU-41 | Make the editor font smaller | Menu "Edit > Decrease Font Size" ⌘- | all | open, built |
| MENU-42 | Find in the editor, or open the filter bar or search of the front screen | Menu "Edit > Find > Find…" ⌘F | all | open, built |
| MENU-43 | Find and replace in the editor | Menu "Edit > Find > Find and Replace…" ⌥⌘F | all | open, built |
| MENU-44 | Go to the next match | Menu "Edit > Find > Find Next" ⌘G | all | open, built |
| MENU-45 | Go to the previous match | Menu "Edit > Find > Find Previous" ⇧⌘G | all | open, built |
| MENU-46 | Use the selected text as the search text | Menu "Edit > Find > Use Selection for Find" (no key) | all | open, built |
| MENU-47 | Scroll the editor to the selection | Menu "Edit > Find > Jump to Selection" ⌘J | all | open, built |
| MENU-48 | Put the caret in the search field of the left sidebar | Menu "Edit > Find > Find Items in left sidebar..." ⇧⌘F | all | open, built |
| MENU-49 | Change the selected text to upper case | Menu "Edit > Transformations > Make Upper Case" | all | open, built |
| MENU-50 | Change the selected text to lower case | Menu "Edit > Transformations > Make Lower Case" | all | open, built |
| MENU-51 | Capitalize the selected text | Menu "Edit > Transformations > Capitalize" | all | open, built |
| MENU-52 | Read the selected text aloud, and stop | Menu "Edit > Speech > Start Speaking" and "Stop Speaking" | all | open, built |

### View menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-53 | Show or hide the left sidebar | Menu "View > Toggle sidebars > Toggle Left Sidebar" ⌘0 | all | open, built |
| MENU-54 | Show or hide the right sidebar (row detail) | Menu "View > Toggle sidebars > Toggle Right Sidebar" Space | all | open, partly: The menu item toggles the row detail, but no code gives it the Space key (the grid's keyDown has no Space case) |
| MENU-55 | Show or hide the bottom sidebar (console log) | Menu "View > Toggle sidebars > Toggle Bottom Sidebar" ⌃⌘C | all | open, built |
| MENU-56 | Show or hide the result pane of the SQL editor | Menu "View > Toggle sidebars > Toggle Query Results Pane" `` ⌃` `` | all | open, built |
| MENU-57 | Enter or leave full screen | Menu "View > Enter Full Screen" ⌃⌘F | all | open, built |

### Tools menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-58 | Open the list of running queries | Menu "Tools > Process List" ⌘. | PG, MySQL | open, built |
| MENU-59 | Open the Diagram window (see Extras) | Menu "Tools > Show Diagram" | SQL | open, built |
| MENU-60 | Open the Metrics Board window (see Extras) | Menu "Tools > Show Metrics Board" | all | open, not built: The item is in the menu but nothing implements showMetricsBoard |
| MENU-61 | Open the user and privilege manager | Menu "Tools > User Management" | PG, MySQL | open, built |
| MENU-62 | Search a text in all tables of the database | Menu "Tools > Search in Database..." | SQL; Redis ?; Mongo ? | open, built |
| MENU-63 | Open the Sync Database window (see Extras) | Menu "Tools > Sync database..." | PG, MySQL | open, not built: The item is in the menu but nothing implements syncDatabase |
| MENU-64 | Open the legacy backup window | Menu "Tools > Backup database (Legacy)..." | PG, MySQL | open, built |
| MENU-65 | Open the legacy restore window | Menu "Tools > Restore database (Legacy)..." | PG, MySQL | open, built |
| MENU-66 | Run a script of a plugin | Menu "Tools > Run Custom Script" | all | left out (plugin system) |
| MENU-67 | Open the plugin manager | Menu "Tools > Manage Plugins..." | all | left out (plugin system) |

### Connection menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-68 | Create a connection | Menu "Connection > New..." | all | open, built |
| MENU-69 | Edit the connection of the front workspace | Menu "Connection > Edit..." | all | open, built |
| MENU-70 | Open the database switcher | Menu "Connection > Open a Database..." ⌘K | all | open, built |
| MENU-71 | Open the connection picker | Menu "Connection > Open a Connection..." ⇧⌘K | all | open, built |
| MENU-72 | Run the statement under the caret (or the selection) | Menu "Connection > Run Current Query" ⌘↩ | all | open, built |
| MENU-73 | Run every statement in the editor | Menu "Connection > Run All Queries" ⇧⌘↩ | all | open, built |
| MENU-74 | Choose the text encoding used to show data. The list depends on the engine: 25 MySQL character sets from "utf8mb4 - UTF8 Full Unicode" to "big5 - Big5 Traditional Chinese"; on PostgreSQL "Default", "UTF8 - all" and 31 client encodings from "EUC_TW - Traditional Chinese, Taiwanese" to "WIN1250 - Central European" (lists on SQLite, Redis, Mongo ?) | Menu "Connection > View Using Encoding" | MySQL, PG; others ? | open, partly: The MySQL and PostgreSQL lists are shown but every entry is disabled and has no action (the lists are shown, dimmed; choosing one is not built) |
| MENU-75 | Reload the whole workspace (item list and open tab) | Menu "Connection > Reload Workspace" ⌘R | all | open, built |
| MENU-76 | Reload only the content of the current tab | Menu "Connection > Reload Current Tab" ⌥⌘R | all | open, built |
| MENU-77 | Drop the connection and connect again | Menu "Connection > Reconnect" ⇧⌘R | all | open, built |
| MENU-78 | Close the connection of the front workspace | Menu "Connection > Disconnect" ⌥⌘. | all | open, built |

### Theme menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-79 | Pick one of the built-in themes (exact list and order ?) | Menu "Theme" (first group of items) | all | open, built |
| MENU-80 | Pick a theme that came from a Git repository or a file | Menu "Theme > More themes > (repository folder)" | all | open, not built: No More themes submenu and no themes from a repository or file |
| MENU-81 | Add themes from a Git repository | Menu "Theme > Import theme from Git…" | all | open, not built: No Import theme from Git item or code |
| MENU-82 | Add themes from a file or a folder | Menu "Theme > Import themes from file or folder…" | all | open, not built: No Import themes from file or folder item or code |
| MENU-83 | Open the Fonts & Themes settings pane | Menu "Theme > Theme Settings" | all | open, built |

### Navigate menu

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-84 | Open the "Open Anything" quick switcher | Menu "Navigate > Open Anything" ⌘P | all | open, built |
| MENU-85 | Open the jump bar of the data grid | Menu "Navigate > Jump..." ⌘L (a second hidden item gives ⌃G) | SQL; Redis ?; Mongo ? | open, partly: Jump with Cmd-L opens the jump bar; the second hidden key Ctrl-G is missing |
| MENU-86 | Open a new tab | Menu "Navigate > New Tab" ⌘T | all | open, built |
| MENU-87 | Close the current tab | Menu "Navigate > Close Tab" ⌘W | all | open, built |
| MENU-88 | Switch the current table tab to its data | Menu "Navigate > Show Table Data" ⌃⌘[ | SQL; Redis ?; Mongo ? | open, built |
| MENU-89 | Switch the current table tab to its structure | Menu "Navigate > Show Table Structure" ⌃⌘] | SQL; Redis ?; Mongo ? | open, built |
| MENU-90 | Move focus to the next split pane | Menu "Navigate > Select Next Pane" ⌥⌘] | all | open, not built: The item is in the menu but nothing implements selectNextPane |
| MENU-91 | Move focus to the previous split pane | Menu "Navigate > Select Previous Pane" ⌥⌘[ | all | open, not built: The item is in the menu but nothing implements selectPreviousPane |
| MENU-92 | Go back to the item shown before in this tab | Menu "Navigate > Go Back" ⌃⌘← | all | open, built |
| MENU-93 | Go forward again | Menu "Navigate > Go Forward" ⌃⌘→ | all | open, built |
| MENU-94 | Select the next tab | Menu "Navigate > Select Next Tab" ⌘] | all | open, built |
| MENU-95 | Select the previous tab | Menu "Navigate > Select Previous Tab" ⌘[ | all | open, built |
| MENU-96 | Select tab number 1 to 9 | Menu "Navigate > Select Tab at Index > Tab 1" to "Tab 9", ⌘1 to ⌘9 | all | open, built |
| MENU-97 | Go to the next open workspace | Menu "Navigate > Select Next Workspace" ⇧⌘] (the menu writes it ⇧⌘}) | all | open, built |
| MENU-98 | Go to the previous open workspace | Menu "Navigate > Select Previous Workspace" ⇧⌘[ (the menu writes it ⇧⌘{) | all | open, built |
| MENU-99 | Split the content area and show a second pane on the right | Menu "Navigate > Split Pane Right" ⇧⌘D | all | open, not built: The item is in the menu but nothing implements splitPaneRight |

### Window and Help menus

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MENU-100 | Minimize the window | Menu "Window > Minimize" ⌘M | all | open, built |
| MENU-101 | Zoom the window | Menu "Window > Zoom" | all | open, built |
| MENU-102 | Bring all windows of the app to the front | Menu "Window > Bring All to Front" | all | open, built |
| MENU-103 | Open the list of changes of each version | Menu "Help > Changelogs" | all | open, built |
| MENU-104 | Turn the log of SSH and bash script activity on or off | Menu "Help > Enable SSH & Bash Script Log" | all | open, not built: No Enable SSH and Bash Script Log item in the Help menu and no such log |
| MENU-105 | Send a private message to the vendor | Menu "Help > Private message..." | all | left out (feedback window) |
| MENU-106 | Open the public issue tracker in the browser | Menu "Help > Report bug & feedback" (no key in the running app) | all | open, built |

## Welcome window and connection list (WEL)

The window shown at start: saved connections and groups on one side, the app name and buttons on the other. The context menu below is the one of the connection list, read from the nib.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WEL-01 | Show the welcome window at launch when no workspace is reopened | App launch | all | open, built |
| WEL-02 | Bring the welcome window back while a workspace is open | ? | all | open, built |
| WEL-03 | List saved connections; each row shows the driver icon, the name and a line with host and database | Welcome window, connection list | all | open, built |
| WEL-04 | Show groups as folders that open and close, with their own icon | Welcome window, connection list | all | open, built |
| WEL-05 | Show a hint instead of the list when no connection is saved yet | Welcome window with an empty list | all | open, built |
| WEL-06 | Search connections by name | Search field "Search for connection..." above the list; ⌘F | all | open, partly: The search field filters by name, but Command-F does not move to it in the welcome window |
| WEL-07 | Open a connection | Double-click the connection; right-click > "Connect" | all | open, built |
| WEL-08 | Use the list with the keyboard (Return, Delete, arrows) ? | ? | all | open, built |
| WEL-09 | Start a new connection: opens the driver chooser | "+" button next to the search field; right-click > "New > Connection..."; menu "Connection > New..." | all | open, built |
| WEL-10 | Driver chooser: grid of database types with a search field; pick one and continue to its form | Driver chooser window, "Create" and "Cancel" buttons | all | open, built |
| WEL-11 | Driver chooser: import a connection instead of creating one | Driver chooser window, "Import Connection" button > "From URL..." or "From File..." | all | open, built |
| WEL-12 | Driver chooser: create a group instead | Driver chooser window, "New Group" button | all | open, built |
| WEL-13 | Create a group with a name and an optional icon | New group button; right-click > "New > Group..."; fields "Group name" and "Choose icon"; "Save" or "Cancel" | all | open, built |
| WEL-14 | Keep a group inside another group (how it is put there ?) | ? | all | open, built |
| WEL-15 | Move a connection into or out of a group | Drag the connection | all | open, built |
| WEL-16 | Edit a group (name, icon) | Right-click the group > "Edit..." | all | open, built |
| WEL-17 | Delete a group together with the connections inside it (confirmation ?) | Right-click the group > "Delete" | all | open, built |
| WEL-18 | Edit a connection: opens its form | Right-click > "Edit..." | all | open, built |
| WEL-19 | Duplicate a connection | Right-click > "Duplicate" | all | open, built |
| WEL-20 | Copy a connection as a URL, including passwords and options | Right-click > "Copy as URL" | all | open, built |
| WEL-21 | Ask for confirmation before copying the URL of a connection that is in a safe mode | Right-click > "Copy as URL" on such a connection | all | open, built |
| WEL-22 | Sort the list by tag, by name or by driver | Right-click > "Sort By > Tag", "Name" or "Driver" | all | open, built |
| WEL-23 | Import a connection from a URL typed or pasted into a small window | Right-click > "Import Connection > From URL..." (also under "New > Import Connection"); field "Connection URL"; "Import" or "Cancel" | all | open, built |
| WEL-24 | Import connections from an export file | Right-click > "Import Connection > From File..."; also by opening a `.tableplusconnection` file | all | open, partly: It imports its own .tableglassconnection files from the menu and from Finder; a .tableplusconnection file is refused as not an export file |
| WEL-25 | Ask for the file password when the export file is protected ? | ? | all | open, built |
| WEL-26 | Export all connections and groups to one file | Right-click > "Export Connections > Export all..." | all | open, built |
| WEL-27 | Export one group | Right-click the group > "Export Connections > Export this group..." | all | open, built |
| WEL-28 | Export one connection | Right-click the connection > "Export Connections > Export this connection.." | all | open, built |
| WEL-29 | Export options: include database passwords, include server (SSH) passwords, protect the file with a password | Export window: "Include databases password", "Include servers password", "Password", then "Save..." | all | open, built |
| WEL-30 | Never put SSH or SSL private keys into the export file, and say so in the window | Export window, note under the options | all | open, built |
| WEL-31 | Delete a connection (confirmation ?) | Right-click > "Delete" | all | open, built |
| WEL-32 | Show the tag of each connection in its row (where and in which form ?) | Welcome window, connection list | all | open, built |
| WEL-33 | If the saved connection list cannot be read, say so and offer to retry, to reset the list or to show the file | Alert at launch: "Retry", "Reset…", "Show in Finder" | all | open, built |
| WEL-34 | Open the legacy backup and restore windows from the welcome window | Bottom-left "Sync database" button (it also leads to Sync Database, see Extras) | PG, MySQL | open, partly: The welcome window has no such button; Backup and Restore open only from the File menu, and Sync database has no code behind the app-level menu item |
| WEL-35 | Show the scheduled task list instead of the connection list (see Extras) | Clock button at the top left; plug button to go back | PG, MySQL | open, not built: There is no scheduled task list and no clock button |
| WEL-36 | Show the licence state and buttons to buy or activate | Welcome window, text and buttons under the app name | all | left out (licence screens) |

## Connection form (CONN)

One window per driver. Every form has the common part first, then its own fields, then the buttons. Field labels and menu values are quoted from the form nibs.

### Common part of every form

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-01 | Title that names the driver, for example "PostgreSQL Connection" | Top of the form | all | open, built |
| CONN-02 | Name of the connection | Field "Name" | all | open, built |
| CONN-03 | Status colour: five preset colours | Row of five colour buttons in the common part | all | open, built |
| CONN-04 | Status colour: any colour from the system colour picker | Colour well after the five buttons | all | open, built |
| CONN-05 | Tag: none or one of local, testing, development, staging, production, or a custom tag | Popup "Tag" | all | open, built |
| CONN-06 | Open the tag manager from the Tag popup (entry names "NO TAG" and "Add/remove tags..." ?) | Popup "Tag" > last entry | all | open, built |
| CONN-07 | Tag manager: add a custom tag | Tag manager window, add button | all | open, built |
| CONN-08 | Tag manager: remove a custom tag; the five default tags cannot be removed | Tag manager window, remove button | all | open, built |
| CONN-09 | Tag manager: change the colour of any tag, and put a default tag back to its own colour | Tag manager window, colour well of the tag; "Default Color" | all | open, built |
| CONN-10 | Safe mode level of the connection: Silent Mode (default), Alert Mode 1, Alert Mode 2, Safe Mode 1, Safe Mode 2 | Popup "Safe Mode" | all | open, built |
| CONN-11 | Test the details without opening a workspace (how the result is shown ?) | Button "Test" | all | open, built |
| CONN-12 | Open the connection (does it also save the form ?) | Button "Connect" | all | open, built |
| CONN-13 | Save the connection to the list without connecting | Button "Save" | all | open, built |

### Password storage

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-14 | Keep the password in the macOS Keychain | Password mode "Store in keychain" | PG, MySQL, Redis | open, built |
| CONN-15 | Ask for the password at each connect | Password mode "Ask every time" (written "Ask everytime" in the MySQL, MariaDB and SSH parts); prompt at connect | PG, MySQL, Redis | open, not built: The choice is in the popup, but there is no prompt at connect: the connection goes out with no password |
| CONN-16 | Connect without sending a password | Password mode "No password" | PG, MySQL, Redis | open, built |
| CONN-17 | Get the password from a command line typed by the user | Password mode "Command Line" > popover with a command field | PG, MySQL | open, built |

### Over SSH section

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-18 | Turn the SSH tunnel on or off | Switch "Over SSH" | PG, MySQL, Redis, Mongo; SQLite ? | open, built |
| CONN-19 | SSH server address | Field "Server" | PG, MySQL, Redis, Mongo; SQLite ? | open, built |
| CONN-20 | SSH port, 22 when left empty | Field "Port" | PG, MySQL, Redis, Mongo; SQLite ? | open, built |
| CONN-21 | SSH user | Field "User" | PG, MySQL, Redis, Mongo; SQLite ? | open, built |
| CONN-22 | SSH password with its storage mode: keychain, ask each time, none | Field "Password" and popup "Store in keychain", "Ask everytime", "No password" | PG, MySQL, Redis, Mongo; SQLite ? | open, partly: Keychain and No password work; Ask everytime has no prompt, so the SSH login goes out with an empty password |
| CONN-23 | Log in with a private key file | Checkbox "Use SSH key", button "Import a private key..." | PG, MySQL, Redis, Mongo; SQLite ? | open, built |
| CONN-24 | Remove the chosen private key | Clear button next to the key | PG, MySQL, Redis, Mongo; SQLite ? | open, built |
| CONN-25 | Fall back to the user SSH config file when no key is chosen | Leave the key empty (the form says `~/.ssh/config` is used) | PG, MySQL, Redis, Mongo; SQLite ? | open, not built: The form says ~/.ssh/config is used, but no code reads it: an empty key path is handed to the core, which fails to read the key |
| CONN-26 | Ask for the passphrase of an encrypted private key | Prompt at connect | PG, MySQL, Redis, Mongo; SQLite ? | open, not built: There is no passphrase prompt and no passphrase field; the core takes a passphrase but the app only reads one from the Keychain that nothing writes (except a file import) |
| CONN-27 | Choose the SSH library version (full list and default ?) | Arrow menu of the SSH section: "SSH Version 0.11", "SSH Version 0.9.5" | PG, MySQL, Redis, Mongo; SQLite ? | open, not built: There is no SSH version menu |
| CONN-28 | Warn when the host key of a known server has changed and ask before going on | Prompt at connect | PG, MySQL, Redis, Mongo; SQLite ? | open, not built: The app always passes no known host key, so any server key is accepted and nothing is asked |
| CONN-29 | Warn when the database host is the same address as the SSH server (where the warning shows ?) | ? | PG, MySQL, Redis, Mongo; SQLite ? | open, not built: No code compares the database host with the SSH server |

### Bootstrap commands

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-30 | SQL statements that run right after the connection opens | Button "Bootstrap commands" > tab "SQL Statements" | PG, MySQL, SQLite | open, not built: The Bootstrap commands popover saves the SQL, but nothing runs it after connecting |
| CONN-31 | A bash script that runs before the connection opens | Button "Bootstrap commands" > tab "Bash Script" | PG, MySQL, SQLite | open, not built: The Bootstrap commands popover saves the script, but nothing runs it before connecting |

### PostgreSQL

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-32 | Host name, IP address or socket (how a socket is recognised ?) | Field "Host/Socket", sample 127.0.0.1 | PG | open, unsure: Host name and IP reach the core; a socket path typed here is passed on as a host, and nothing in the app or core treats it as a socket for PostgreSQL |
| CONN-33 | Port, 5432 when left empty | Field "Port" | PG | open, built |
| CONN-34 | User | Field "User" | PG | open, built |
| CONN-35 | Password with storage mode: keychain, ask each time, none, command line | Field "Password" and popup "Store in keychain", "Ask every time", "No password", "Command Line" | PG | open, partly: The Ask every time choice is in the popup but nothing asks at connect, so the connection goes out with no password; the other modes work |
| CONN-36 | Database to open | Field "Database" | PG | open, built |
| CONN-37 | SSL mode: PREFERRED, DISABLED, REQUIRED, ALLOW, VERIFY-CA, VERIFY-FULL | Popup "SSL mode" | PG | open, built |
| CONN-38 | SSL negotiation: POSTGRES or DIRECT | Popup "Negotiation" | PG | open, not built: The Negotiation popup is saved but never reaches the core |
| CONN-39 | Client key file | SSL keys, button "Key..." | PG | open, not built: The key file can be chosen, but only the dump tools use it; the core connection has no client key setting |
| CONN-40 | Client certificate file | SSL keys, button "Cert..." | PG | open, not built: The certificate file can be chosen, but only the dump tools use it; the core connection has no client certificate setting |
| CONN-41 | CA certificate file | SSL keys, button "CA Cert..." | PG | open, built |
| CONN-42 | Remove all chosen SSL files | SSL keys, clear button | PG | open, built |
| CONN-43 | Also list the system schemas of the server | Menu "Other options" > "Load system schemas" | PG | open, not built: The switch is saved, but the schema list always leaves out the system schemas |
| CONN-44 | Turn channel binding off | Menu "Other options" > "Disable channel binding" | PG | open, not built: The switch is saved, but nothing reads it when connecting |

### MySQL

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-45 | Choose between a network address and a socket file | Popup "Host/IP" or "Socket" | MySQL | open, built |
| CONN-46 | Host or socket path | Field after the popup, sample 127.0.0.1 | MySQL | open, built |
| CONN-47 | Port, 3306 when left empty | Field "Port" | MySQL | open, built |
| CONN-48 | User | Field "User" | MySQL | open, built |
| CONN-49 | Password with storage mode: keychain, ask each time, none, command line | Field "Password" and popup "Store in keychain", "Ask everytime", "No password", "Command Line" | MySQL | open, partly: The Ask every time choice is in the popup but nothing asks at connect, so the connection goes out with no password; the other modes work |
| CONN-50 | Database to open | Field "Database" | MySQL | open, built |
| CONN-51 | Server name sent for SNI routing | Field "SNI routing" | MySQL | open, not built: The SNI routing field is saved but never reaches the core |
| CONN-52 | SSL mode: PREFERRED, DISABLED, REQUIRED, VERIFY-CA, VERIFY-IDENTITY | Popup "SSL mode" | MySQL | open, built |
| CONN-53 | Client key, client certificate and CA certificate files, and a button to clear them | SSL keys: "Key...", "Cert...", "CA Cert...", clear button | MySQL | open, partly: The CA certificate is used; the client key and certificate are chosen and cleared in the form but not used for the connection |
| CONN-54 | Dialect: Default or the one for old MySQL servers | Popup "Dialect": "Default", "Old - Old MySQL" | MySQL | open, not built: The Dialect popup is saved but nothing reads it |
| CONN-55 | Dialect for SingleStore | Popup "Dialect": "SingleStore DB" | MySQL | left out (engine not in scope) |
| CONN-56 | Allow the clear text authentication plugin | Menu "Other options" > "Enable CLEARTEXT_PLUGIN" | MySQL | open, not built: The form has it and saves it, but nothing reads the value when connecting |
| CONN-57 | Allow loading local files with LOAD DATA | Menu "Other options" > "Enable LOAD DATA LOCAL INFILE" | MySQL | open, not built: The form has it and saves it, but nothing reads the value when connecting |

### MariaDB

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-58 | Choose between a network address and a socket file | Popup "Host/IP" or "Socket" | MariaDB | open, built |
| CONN-59 | Host or socket path | Field after the popup, sample 127.0.0.1 | MariaDB | open, built |
| CONN-60 | Port, 3306 when left empty | Field "Port" | MariaDB | open, built |
| CONN-61 | User | Field "User" | MariaDB | open, built |
| CONN-62 | Password with storage mode: keychain, ask each time, none, command line | Field "Password" and popup "Store in keychain", "Ask everytime", "No password", "Command Line" | MariaDB | open, partly: The Ask every time choice is in the popup but nothing asks at connect, so the connection goes out with no password; the other modes work |
| CONN-63 | Database to open | Field "Database" | MariaDB | open, built |
| CONN-64 | SSL mode: PREFERRED, ENFORCE, VERIFY-SERVER-CERT | Popup "SSL mode" | MariaDB | open, built |
| CONN-65 | Client key, client certificate and CA certificate files, and a button to clear them | SSL keys: "Key...", "Cert...", "CA Cert...", clear button | MariaDB | open, partly: The CA certificate is used; the client key and certificate are chosen and cleared in the form but not used for the connection |
| CONN-66 | Allow the clear text authentication plugin | Menu "Other options" > "Enable CLEARTEXT_PLUGIN" | MariaDB | open, not built: The form has it and saves it, but nothing reads the value when connecting |
| CONN-67 | Allow loading local files with LOAD DATA | Menu "Other options" > "Enable LOAD DATA LOCAL INFILE" | MariaDB | open, not built: The form has it and saves it, but nothing reads the value when connecting |

### SQLite

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-68 | Path of the database file, typed or picked in a file dialog | Field "File path", button "Select file..." | SQLite | open, built |
| CONN-69 | Passphrase or raw key of an encrypted file (accepted formats ?) | Field "Passphrase" | SQLite | open, not built: The Passphrase field is stored in the Keychain but never handed to the core, which has no support for encrypted SQLite files |
| CONN-70 | Ask for the password when an encrypted file is opened without a stored one | Prompt at connect | SQLite | open, not built: There is no prompt, and no support for encrypted SQLite files |
| CONN-71 | Open a SQLite file straight from Finder or the command line (file types .sqlite, .db, .sqlite3) | Double-click the file with the app set as opener; `open -a <app> file.sqlite` | SQLite | open, not built: The app declares no SQLite file types, and a file opened from Finder is treated as a connection export file |

### Redis and Valkey

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-72 | Choose between a network address and a socket file (what changes for Socket ?) | Popup "Host/IP" or "Socket" | Redis | open, built |
| CONN-73 | Host | Field after the popup, sample 127.0.0.1 | Redis | open, built |
| CONN-74 | Port, 6379 when left empty | Field "Port" | Redis | open, built |
| CONN-75 | User (ACL user); the placeholder shows "default" | Field "User" | Redis | open, built |
| CONN-76 | Password with storage mode: keychain, ask each time, none | Field "Password" and popup "Store in keychain", "Ask every time", "No password" | Redis | open, partly: The Ask every time choice is in the popup but nothing asks at connect, so the connection goes out with no password; the other modes work |
| CONN-77 | SSL mode: SSL_OFF, SSL_VERIFY_NONE, SSL_VERIFY_PEER | Popup "SSL mode" | Redis | open, built |
| CONN-78 | Client key, client certificate and CA certificate files, and a button to clear them | SSL keys: "Key...", "Cert...", "CA Cert...", clear button | Redis | open, not built: The three files can be chosen and cleared, but the Redis connection uses none of them, not even the CA certificate |
| CONN-79 | Connection mode: direct, or through Sentinel | Popup "Mode": "Default", "Sentinel" | Redis | open, partly: The Mode popup is there and Default works; choosing Sentinel changes nothing at connect |
| CONN-80 | Sentinel: accept one Sentinel address or several separated by commas, each with an optional port | Field "Host/IP" while Mode is "Sentinel" | Redis | open, not built: Only a hint line in the form; the host text is passed on as one host and is not split |
| CONN-81 | Sentinel: ask for the current master (the one named mymaster, else the first one listed) and connect to it with the same password | Connect while Mode is "Sentinel" | Redis | open, not built: No code asks a Sentinel for the master |
| CONN-82 | Sentinel: clear error when no master can be found or the node is not a master | Connect while Mode is "Sentinel" | Redis | open, not built: No Sentinel code, so no such error |
| CONN-83 | Use the same form for a Valkey server ? | Redis form | Redis | open, built |

### MongoDB

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-84 | One connection URL that holds hosts, port, user, password, database and options (separate credential fields ?) | Field "URL", sample `mongodb://localhost:27017/admin` | Mongo | open, partly: One URL field works for a single host; a URL with several hosts or mongodb+srv is refused by the core |
| CONN-85 | SSL mode: no SSL, SSL, or SSL that accepts invalid certificates | Popup "SSL mode": "NO SSL", "USE SSL", "USE SSL (Allow Invalid Certificates)" | Mongo | open, not built: The SSL mode popup is shown, but for MongoDB the settings come from the URL alone, so the popup's value is ignored |
| CONN-86 | Client certificate key file and certificate authority file, and a button to clear them | SSL keys: "Certificate Key", "Certificate Authority", clear button | Mongo | open, not built: The two files can be chosen and cleared, but for MongoDB the settings come from the URL alone, so they are ignored |
| CONN-87 | Dialect: Default, or the one for servers 3.6 and 4.0 | Popup "Dialect": "Default", "Old - MongoDB 3.6 and 4.0" | Mongo | open, not built: The Dialect popup is saved but nothing reads it |
| CONN-88 | When the Default dialect meets a server older than 4.2, tell the user to switch the dialect | Error message at connect | Mongo | open, not built: No code checks the server version against the dialect |
| CONN-89 | Sign in through an identity provider when the server asks for it (steps ?) | ? | Mongo | open, not built: No identity provider sign-in |

### Connection URL and command line

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| CONN-90 | Accept a URL of the form driver://user:password@host:port/database?options, with URL-encoded values and the default port when none is given | Import from URL; link opened by the system; command line | PG, MySQL, Redis, Mongo | open, partly: Read and written in Import from URL and Copy as URL only; links opened by the system and the command line are not handled |
| CONN-91 | Accept the SSH form driver+ssh://ssh_user:ssh_password@ssh_host:ssh_port/user:password@host:port/database | Same as above | PG, MySQL, Redis, Mongo | open, partly: Read and written in Import from URL and Copy as URL only; links opened by the system and the command line are not handled |
| CONN-92 | Be the system handler for the schemes postgresql, postgres, mysql, mariadb, redis and mongodb, each also with +ssh | Click such a link in another app | PG, MySQL, Redis, Mongo | open, not built: Info.plist declares no URL schemes and the app handles only file URLs |
| CONN-93 | Accept a `sqlite` URL in the import window | Import from URL | SQLite | open, built |
| CONN-94 | URL option `name`: connection name | URL query | PG, MySQL, Redis, Mongo | open, built |
| CONN-95 | URL option `statusColor`: hex colour without the hash sign | URL query | PG, MySQL, Redis, Mongo | open, built |
| CONN-96 | URL option `env`: tag name | URL query | PG, MySQL, Redis, Mongo | open, built |
| CONN-97 | URL option `windowMode`: `isolated` (default) or `tabbed` | URL query | PG, MySQL, Redis, Mongo | open, not built: windowMode is recognised only so that it is dropped; nothing uses it |
| CONN-98 | URL option `tLSMode`: SSL mode as a number (values ?) | URL query | PG, MySQL, Redis, Mongo | open, built |
| CONN-99 | URL option `usePrivateKey`: use an SSH key | URL query | PG, MySQL, Redis, Mongo | open, built |
| CONN-100 | URL options `safeModeLevel` (0 to 2) and `advancedSafeModeLevel` (0 or 1): safe mode level | URL query | PG, MySQL, Redis, Mongo | open, built |
| CONN-101 | URL option `driverVersion`: dialect as a number (values ?) | URL query | MySQL, Mongo | open, partly: The option sets the Dialect popup, but the dialect itself is never used |
| CONN-102 | URL option `lazyload`: load the items of a schema only when needed | URL query | PG; others ? | open, not built: lazyload is recognised only so that it is dropped; nothing uses it |
| CONN-103 | Open a table right after connecting: options `schema`, `table` (also `view`, `item`) | URL query | PG; others ? | open, not built: The options schema, table, view and item are not read |
| CONN-104 | Open that table with a filter: options `column`, `operation` (also `operator`), `value` | URL query | PG; others ? | open, not built: The options column, operation and value are not read |
| CONN-105 | Open that table with a raw condition: option `condition` (also `raw`, `query`) | URL query | PG; others ? | open, not built: The options condition, raw and query are not read |
| CONN-106 | Open a connection from the shell | `open -a <app> "<url>"` | PG, MySQL, Redis, Mongo | open, not built: The app does not handle a URL passed by open; only file URLs are handled |
| CONN-107 | App link scheme `tableplus://` (what it accepts ?) | ? | all | open, not built: No app link scheme is declared or handled |

## Workspace window (WORK)

The main window of an open connection: toolbar, item list on the left, tabs with content, row detail on the right, console log at the bottom.

### Toolbar

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-01 | Show or hide the item list | Toolbar "Left" button; ⌘0 | all | open, built |
| WORK-02 | Open the connection picker | Toolbar "Connection" button; ⇧⌘K | all | open, built |
| WORK-03 | Discard, preview and commit pending changes from one three-part control | Toolbar "Commit" group: discard ⇧⌘⌫, preview ⇧⌘P, commit ⌘S | all | open, built |
| WORK-04 | Show and change the safe mode level of this connection | Toolbar "Safe Mode" menu button with the five levels | all | open, built |
| WORK-05 | Open the database switcher | Toolbar "Database" button; ⌘K | all | open, built |
| WORK-06 | Open a SQL editor tab | Toolbar "SQL File" button; ⌘E | all | open, built |
| WORK-07 | Reload the workspace | Toolbar "Reload" button; ⌘R | all | open, built |
| WORK-08 | Open the Metrics Board (see Extras) | Toolbar "Metrics" button | all | open, not built: The Metrics toolbar button is there but nothing answers showMetricsBoard |
| WORK-09 | Open the "Open Anything" quick switcher | Toolbar "Command" button; ⌘P | all | open, built |
| WORK-10 | Show or hide the console log and the row detail sidebar from one two-part control | Toolbar "Panels" group: console ⌃⌘C, row detail Space | all | open, built |
| WORK-11 | Show the list of background tasks and notices | Toolbar "Notifications" bell button | all | open, built |
| WORK-12 | Optional item: a menu to open a database, a connection, or a connection in a new window | Customize Toolbar… > "Connect": "Open a Database..." ⌘K, "Open a Connection..." ⇧⌘K, "Open a Connection in a new Window..." ⌘N | all | open, not built: There is no optional Connect menu item among the toolbar items |
| WORK-13 | Optional item: open user management | Customize Toolbar… > "User" | PG, MySQL | open, built |
| WORK-14 | Optional item: show all open workspaces (layout ?) | Customize Toolbar… > "Workspaces"; ⇧⌘\ (backslash) | all | open, not built: There is no Workspaces toolbar item and no overview of open workspaces |
| WORK-15 | Add, remove and reorder toolbar items | Right-click the toolbar > "Customize Toolbar…"; Open Anything command "Customize Toolbar" | all | open, built |

### Status area and connection info

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-16 | Show the tag, the server version, the connection name and the database in the middle of the toolbar, in the status colour of the connection | Toolbar status area ("LOCAL \| PostgreSQL 18.7 : name : database") | all | open, built |
| WORK-17 | Show the tag of the connection in the status area | Toolbar status area | all | open, built |
| WORK-18 | Show activity while a query runs, as a moving progress bar in the status area | Toolbar status area | all | open, not built: The status area shows no progress bar while a query runs |
| WORK-19 | Show a different look for the states normal, error, disconnected and reconnecting | Toolbar status area | all | open, built |
| WORK-20 | Network stats in the status area (content ?) | Toolbar status area, part with tooltip "Network stats" | all | open, not built: The status area has no network stats part |
| WORK-21 | Open the connection info popover | Click the status area | all | open, built |
| WORK-22 | Reconnect by clicking the status area while disconnected | Click the status area when the connection is lost | all | open, not built: A click on the status area always opens the info popover and never reconnects |
| WORK-23 | Connection info: host, server version, database, user, driver and TLS cipher | Connection info popover: "Host", "Server", "DB", "User", "Driver", "Cipher" | all | open, partly: The Cipher line is always empty and DB shows the saved database not the one switched to |
| WORK-24 | Connection info: change the status colour (five presets or the colour picker) | Connection info popover, colour buttons | all | open, partly: Only the five preset colours and no colour picker |
| WORK-25 | Connection info: choose the theme used for this connection (choices and storage ?) | Connection info popover, popup "Theme" | all | open, built |
| WORK-26 | Connection info: choose the progress bar style (full list ?) | Connection info popover, popup "Progress Bar style": "Progress Line", "Energy Squares" | all | open, not built: There is no progress bar style popup |
| WORK-27 | Connection info: edit the connection, reconnect, disconnect | Connection info popover: "Edit", "Reconnect", "Disconnect" | all | open, built |

### Database strip

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-28 | Show a narrow strip at the far left with one icon per open workspace of the window (each open database is one workspace) | Left edge of the workspace window | all | open, not built: There is no strip of workspace icons at the left edge |
| WORK-29 | Switch to a workspace by clicking its icon | Click an icon in the strip | all | open, not built: There is no strip of workspace icons to click |
| WORK-30 | Show the database name, the connection name, or both under the icons | Right-click the strip > "Show database name", "Show connection name" | all | open, not built: There is no strip so no name options for it |
| WORK-31 | Close one entry, close all the others, or move one to a new window | Right-click an icon > "Close connection", "Close other connections", "Move Tab to New Window" | all | open, not built: There is no strip so no close or move commands for its entries |

### Tabs, panes and history

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-32 | Open a new tab; it holds a SQL editor or is empty, depending on a setting | ⌘T; menu "Navigate > New Tab"; tab bar context menu "New Tab" | all | open, built |
| WORK-33 | Close the current tab | ⌘W; menu "Navigate > Close Tab"; close button on the tab; middle-click the tab | all | open, partly: Middle-click on a tab does not close it |
| WORK-34 | Close all tabs except this one | Right-click a tab > "Close other Tabs" | all | open, built |
| WORK-35 | Close the tabs to the right of this one | Right-click a tab > "Close Tabs to the Right" | all | open, built |
| WORK-36 | Close all tabs ? | Right-click a tab > "Close all Tabs" ? | all | open, not built: The model has closeAllTabs but no menu entry calls it |
| WORK-37 | Give a tab a custom name | Right-click a tab > "Rename Tab"; small prompt for the name | all | open, built |
| WORK-38 | Reorder tabs by dragging ? | ? | all | open, built |
| WORK-39 | Go to the next or previous tab | ⌘] and ⌘[ | all | open, built |
| WORK-40 | Go straight to tab 1 to 9 | ⌘1 to ⌘9 | all | open, built |
| WORK-41 | Open an item in the current tab when that tab has no pending change; the item takes the place of what was shown | Open an item from the left sidebar | all | open, built |
| WORK-42 | When the current tab has pending changes or is a SQL editor, leave it alone: use an empty tab or an unchanged table, view or function tab, and make a new tab only when there is none | Open an item from the left sidebar | all | open, partly: With a pending or editor tab in front it uses an empty tab or a new tab and never an unchanged table or view tab |
| WORK-43 | Open an item and keep its tab | Double-click the item | all | open, not built: A double-click on an item does nothing more than a click and there are no kept tabs |
| WORK-44 | Always open an item in a new tab | Right-click the item > "Open in new tab" | all | open, built |
| WORK-45 | Ask before closing a tab or window that has pending changes, with a hint that ⌘S commits | Close a tab with uncommitted changes | all | open, partly: Only closing one tab asks and closing the window or Close other Tabs or Close Tabs to the Right does not |
| WORK-46 | Split the content area into two panes side by side | ⇧⌘D; menu "Navigate > Split Pane Right" | all | open, not built: Nothing answers splitPaneRight |
| WORK-47 | Move focus between panes | ⌥⌘] and ⌥⌘[ | all | open, not built: Nothing answers selectNextPane and selectPreviousPane |
| WORK-48 | Close a split pane again ? | ? | all | open, not built: There are no split panes |
| WORK-49 | Step back and forward through the items shown in a tab | ⌃⌘← and ⌃⌘→; menu "Navigate > Go Back" and "Go Forward" | all | open, built |
| WORK-50 | Go to the next or previous open workspace | ⇧⌘] and ⇧⌘[ | all | open, built |
| WORK-51 | Full screen | ⌃⌘F; menu "View > Enter Full Screen"; green window button | all | open, built |

### Database switcher

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-52 | List the databases of the server in a sheet with a search field | ⌘K; toolbar "Database"; menu "Connection > Open a Database..." | PG, MySQL; Redis ?; Mongo ?; SQLite ? | open, built |
| WORK-53 | Open the chosen database in the current tab or in a new tab | Button "Open"; right-click > "Open in current Tab" or "Open in new Tab" | PG, MySQL; Redis ?; Mongo ?; SQLite ? | open, partly: The right-click menu has only Open and no Open in current Tab or Open in new Tab |
| WORK-54 | Keyboard use of the switcher (Return, arrows, double-click) ? | ? | PG, MySQL; Redis ?; Mongo ?; SQLite ? | open, built |
| WORK-55 | Copy the name of a database | Right-click > "Copy name" | PG, MySQL; Redis ?; Mongo ?; SQLite ? | open, built |
| WORK-56 | Create a database with a name and, where the engine has them, an encoding and a collation (which popup on which engine ?) | Button "New..."; right-click > "New..."; window "New Database" with "Name", "Encoding", "Collation" | PG, MySQL; Redis ?; Mongo ? | open, partly: The New Database form has only a name and no encoding or collation |
| WORK-57 | Rename a database that is not the open one | Right-click > "Rename..."; prompt for the new name | PG, MySQL; Redis ?; Mongo ? | open, not built: There is no Rename for a database |
| WORK-58 | Drop a database that is not the open one, after the user types its name to confirm | Right-click > "Drop..." | PG, MySQL; Redis ?; Mongo ? | open, built |
| WORK-59 | Close the switcher without a change | Button "Cancel" | all | open, built |
| WORK-60 | Show a hint in the empty item list when no database is chosen yet | Left sidebar text that points to ⌘K | PG, MySQL; Redis ?; Mongo ?; SQLite ? | open, not built: The empty item list has no hint that points to Command K |

### Connection picker

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-61 | List saved connections in a sheet with a search field, to open another connection from a workspace | ⇧⌘K; toolbar "Connection"; menu "Connection > Open a Connection..." | all | open, partly: Shift Command K shows the welcome window with its search field and not a sheet on the workspace |
| WORK-62 | Open the chosen connection as a new workspace of the same window | Double-click; button "Open" | all | open, partly: A chosen connection always opens in a new window and not as a workspace of the same window |
| WORK-63 | Context menu entry "Open in new Tab" (same result as a double-click ?) | Right-click > "Open in new Tab" | all | open, not built: The connection list has no Open in new Tab entry |
| WORK-64 | Open the chosen connection in its own window | Right-click > "Open in new Window"; or ⌘N and open it from the list | all | open, partly: Every connection opens in its own window but there is no Open in new Window entry |
| WORK-65 | Create a connection from the picker | Button "New..."; right-click > "New > Connection..." | all | open, built |
| WORK-66 | Offer the same management menu as the welcome window (group, import, edit, duplicate, copy as URL, sort, export, delete) | Right-click in the picker | all | open, built |

### Open Anything

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-67 | Type part of a name to find a database, schema, table, view, materialized view, function, procedure, saved query or app command | ⌘P; toolbar "Command"; menu "Navigate > Open Anything" | all | open, partly: Schemas are not among the things it finds |
| WORK-68 | Match loosely (letters in order, not adjacent) | Type in the Open Anything field | all | open, built |
| WORK-69 | Anchor the match to the start or the end of the name | Type `^` before or `$` after the text | all | open, built |
| WORK-70 | Move through the results | ↑ and ↓; ⌃P and ⌃N | all | open, built |
| WORK-71 | Complete the typed text to the selected result | Tab | all | open, built |
| WORK-72 | Open the selected result | Return | all | open, built |
| WORK-73 | Open the selected table in a new tab | ⌘↩ | all | open, built |
| WORK-74 | Close without opening | Esc | all | open, built |
| WORK-75 | Show the shortcut of an app command next to it | Result row of a command | all | open, built |
| WORK-76 | App commands: open connection, open database, cancel running queries, user management, workspace overview, customize toolbar, settings, legacy backup, legacy restore | Type the command name in Open Anything | all | open, partly: There is no workspace overview command and the process list is listed as Process List not Cancel Running Queries |
| WORK-77 | App commands for the extras: sync database, diagram, metrics board, MCP server, MCP activity | Type the command name in Open Anything | all | open, not built: Open Anything lists no sync or diagram or metrics or MCP command |

### Console log

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-78 | Show every statement the app sent to the server, also the ones it sends in the background, with the time of each | Bottom pane; toolbar "Panels" first part; ⌃⌘C; menu "View > Toggle sidebars > Toggle Bottom Sidebar" | all | open, partly: Only editor statements and a few notes are logged and not the statements the grid and the app send in the background |
| WORK-79 | Show a hint while the log is empty | Console log pane | all | open, built |
| WORK-80 | Keep only the last 1,000 entries | Console log pane | all | open, partly: The log keeps the last 5000 entries not 1000 |
| WORK-81 | Show a short note instead of the full text of a very large statement | Console log pane | all | open, partly: A long statement is cut at 400 characters without a note that says so |
| WORK-82 | Empty the log | Console log pane, clear button (tooltip "Clear the console") | all | open, built |
| WORK-83 | Colour the statements by syntax, on or off | Console log pane, checkbox "Enable syntax highlighting" | all | open, not built: The console has no syntax colours and no checkbox for them |
| WORK-84 | Filter the log with the header segments (what they filter ?) | Console log pane, segmented control | all | open, not built: The console header has no filter segments |

### Reload, reconnect and disconnect

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-85 | Reload the item list and the open tab | ⌘R; toolbar "Reload"; menu "Connection > Reload Workspace" | all | open, partly: Reload Workspace reads only the item list again and not the open tab |
| WORK-86 | When there are pending changes, ask before reloading and offer to reload and discard them | ⌘R with uncommitted changes | all | open, not built: Reload does not ask about pending changes |
| WORK-87 | Reload only the current tab | ⌥⌘R; menu "Connection > Reload Current Tab"; grid context menu "Refresh" | all | open, built |
| WORK-88 | Reconnect | ⇧⌘R; menu "Connection > Reconnect"; connection info popover "Reconnect" | all | open, built |
| WORK-89 | Tell the user when the connection is lost and how to reconnect | Message in the workspace that names ⇧⌘R | all | open, partly: The text that names Shift Command R shows after a disconnect or failed connect but a link lost under way is not noticed |
| WORK-90 | Offer to reconnect this workspace or all workspaces (where ?) | ? | all | open, not built: There is no offer to reconnect this or all workspaces |
| WORK-91 | Disconnect and close the workspace | ⌥⌘.; menu "Connection > Disconnect"; connection info popover "Disconnect" | all | open, partly: Disconnect closes the link but leaves the window open |
| WORK-92 | When a query runs longer than the time-out setting, ask whether to keep waiting or to try again | Prompt during a long query | all | open, not built: There is no time-out setting and no prompt during a long query |
| WORK-93 | Keep an idle connection open by pinging the server every 30 seconds (setting) | Automatic; see PREF | all | open, not built: Only the SSH tunnel has a keepalive and there is no 30 second ping of the server or a setting for it |
| WORK-94 | Choose the text encoding used to show data (the lists: see MENU-74) | Menu "Connection > View Using Encoding" | MySQL, PG; others ? | open, not built: The View Using Encoding menu lists the encodings dimmed with no action |

### Notifications and other windows

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| WORK-95 | List running and finished exports and imports with their state (processing with a row count, completed, stopped) | Toolbar bell > popover | all | open, built |
| WORK-96 | Show a text when there is nothing to list | Toolbar bell > popover | all | open, built |
| WORK-97 | Stop a running export or import | Bell popover > "Stop" on the task | all | open, built |
| WORK-98 | Open the folder of a finished export | Bell popover > "Open Folder" on the task | all | open, built |
| WORK-99 | Remove finished tasks from the list | Bell popover > "Clear finished exports and imports" | all | open, built |
| WORK-100 | Open a SQL file in a viewer window with a path bar (editing and running ?) | Menu "File > New SQL Viewer" ⇧⌘O | all | open, built |
| WORK-101 | Write a log of SSH and bash script activity for trouble shooting | Menu "Help > Enable SSH & Bash Script Log" | all | open, not built: The Help menu has no SSH and Bash Script Log item |

## Sidebar item list (SIDE)

The left sidebar has three tabs: "Items", "Queries" and "History".

### Items tab

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SIDE-01 | List the objects of the open database in sections (exact titles and order ?) | Left sidebar > "Items" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-02 | Open the data of an item in the current tab | Click the item | SQL; Redis ?; Mongo ? | open, built |
| SIDE-03 | Open the selected item with the keyboard | Space | SQL; Redis ?; Mongo ? | open, partly: Moving the selection with the arrow keys opens the item but Space is not bound |
| SIDE-04 | Open an item in a tab that later single clicks do not replace | Double-click the item | SQL; Redis ?; Mongo ? | open, not built: A double-click does the same as a click and no tab is kept from later clicks |
| SIDE-05 | Open an item in a new tab | Right-click > "Open in new tab" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-06 | Open the structure of an item | Right-click > "Open structure" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-07 | Open a tab that lists all items with their details in a grid | Right-click > "Item overview" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-08 | Open the diagram for the item (see Extras) | Right-click > "Show Diagram" | SQL | open, built |
| SIDE-09 | Copy the name of the item | Right-click > "Copy name" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-10 | Copy the name of a column shown under a table | Right-click a column > "Copy name" | SQL; Redis ?; Mongo ? | open, not built: The list shows no columns under a table |
| SIDE-11 | Pin an item so it stays at the top of the list, and unpin it | Right-click > "Pin to top" / "Unpin from top" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-12 | Export from the item list | Right-click > "Export > Export Tables..." ⇧⌘E or "Export this Table with Column Selection..." | SQL; Redis ?; Mongo ? | open, built |
| SIDE-13 | Import into the item | Right-click > "Import > From CSV...", "From JSON...", "From SQL Dump..." | SQL; Redis ?; Mongo ? | open, built |
| SIDE-14 | Create an object from the context menu | Right-click > "New > Table", "View", "Function/Procedure", "Materialized View" | SQL | open, built |
| SIDE-15 | Copy a script of the item to the clipboard: create statement, drop, truncate, or select of the first 100 rows | Right-click > "Copy Script As > Creation", "Drop", "Truncate", "Select top 100" | SQL; Redis ?; Mongo ? | open, partly: Drop and Truncate and Select top 100 and Creation work but Creation is greyed out for a PostgreSQL table |
| SIDE-16 | Clone a table | Right-click > "Clone..." | SQL; Redis ?; Mongo ? | open, built |
| SIDE-17 | Truncate tables | Right-click > "Truncate..."; ⌥⌫ | SQL; Redis ?; Mongo ? | open, partly: Truncate... is in the menu but Option Delete is not bound |
| SIDE-18 | Delete items | Right-click > "Delete..."; ⌘⌫; Delete key | SQL; Redis ?; Mongo ? | open, partly: The menu entry and the Delete key work for tables and views but Command Delete does not reach the list and functions cannot be deleted |
| SIDE-19 | Work on several selected items at once (which commands ?) | Select several items, then right-click | SQL; Redis ?; Mongo ? | open, not built: The item list selects one item at a time |
| SIDE-20 | Find items by name while typing | Field "Search for item..." | SQL; Redis ?; Mongo ? | open, built |
| SIDE-21 | Jump to the search field from anywhere in the workspace | ⇧⌘F; menu "Edit > Find > Find Items in left sidebar..." | all | open, built |
| SIDE-22 | Choose how the search matches: loosely (default) or by containing the text (where ?) | ? | all | open, not built: The search always matches by containing the text and there is no loose matching or choice |
| SIDE-23 | Add a table with the + button | Button "+" of the Items tab | SQL | open, built |
| SIDE-24 | Add another kind of object or a group from the arrow next to + | Arrow menu: "New Table", "New View", "New Materialized View", "New Function/Procedure", "New Schema...", "New Group..." | SQL | open, partly: The arrow menu has no New Schema... entry |
| SIDE-25 | Choose which schema the list shows | Schema popup at the bottom of the list | PG; MySQL ?; SQLite ? | open, not built: There is no schema popup at the bottom of the list |
| SIDE-26 | Show the columns of each table under it, with a mark on key columns | Settings button > "Settings > Show table columns"; then expand a table | SQL; Redis ?; Mongo ? | open, not built: The sidebar has no settings button and shows no table columns |
| SIDE-27 | Sort those columns by name or by their position in the table | Settings button > "Settings > Sort table columns > Sort A-Z" or "Sort by Ordinal Position" | SQL; Redis ?; Mongo ? | open, not built: No table columns in the list so no sort for them |
| SIDE-28 | Show or hide the section of recently opened items | Settings button > "Settings > Show recently section" | SQL; Redis ?; Mongo ? | open, not built: There is no recently opened section |
| SIDE-29 | Show or hide the function section | Settings button > "Settings > Show function section" | PG, MySQL | open, not built: The function section cannot be hidden |
| SIDE-30 | Show or hide the sequence section | Settings button > "Settings > Show sequence section" | PG | open, not built: There is no sequence section |
| SIDE-31 | Show or hide the user defined type section | Settings button > "Settings > Show user defined type section" | PG | open, not built: There is no user defined type section |
| SIDE-32 | Also list system schemas | Settings button > "Settings > Load system schemas" | PG | open, not built: The sidebar has no Load system schemas setting (only a field of the connection form) |
| SIDE-33 | Load the items of a schema only when it is opened | Settings button > "Settings > Lazy load item in schema" | PG; MySQL ?; SQLite ? | open, not built: There is no lazy load of schema items |

### Item groups

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SIDE-34 | Create a local group of items; groups are stored on this Mac and send nothing to the server | + arrow menu > "New Group..."; right-click > "New > New Group" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-35 | Group window: name of the group | Group window, field "Name" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-36 | Group window: add items by name, one token per item | Group window, option "Add items manually" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-37 | Group window: fill the group by rules | Group window, option "Use filter rules" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-38 | Rule kinds: name contains, name does not contain, name has prefix, name has suffix, each also without regard to case; is a table; is a view | Group window, rule popup | SQL; Redis ?; Mongo ? | open, built |
| SIDE-39 | Add a rule by cloning one, and remove a rule | Group window, + and − buttons of a rule row | SQL; Redis ?; Mongo ? | open, built |
| SIDE-40 | Edit a group | Right-click the group > "Edit group..." | SQL; Redis ?; Mongo ? | open, built |
| SIDE-41 | Delete a group (the items stay) | Right-click the group > "Delete group" | SQL; Redis ?; Mongo ? | open, built |

### Search in Database

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SIDE-42 | Open a search panel in the sidebar that looks for a text in the data of many tables | Settings button > "Search in Database..."; menu "Tools > Search in Database..." | SQL; Redis ?; Mongo ? | open, partly: Reached from the Tools menu only since the sidebar has no settings button |
| SIDE-43 | Choose how the text must match: contains, does not contain, equals, has prefix, has suffix | Search panel, operator popup: "Contains", "Not contains", "=", "Has prefix", "Has suffix" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-44 | Search all items or only chosen ones | Search panel, scope popup: "Search all items", "Select items" (then a token field) | SQL; Redis ?; Mongo ? | open, built |
| SIDE-45 | Start, pause and resume the search | Search panel, button "Start Search", then "Pause" / "Resume" | SQL; Redis ?; Mongo ? | open, built |
| SIDE-46 | Show progress and, per table, how many rows matched, grouped by schema | Search panel, result list | SQL; Redis ?; Mongo ? | open, built |
| SIDE-47 | Open a matching table with a filter on any column for the searched text | Click a result | SQL; Redis ?; Mongo ? | open, built |
| SIDE-48 | Leave the search panel | Button "Done"; Esc | SQL; Redis ?; Mongo ? | open, built |

### Queries tab

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SIDE-49 | List saved queries and folders; they are files in the queries folder | Left sidebar > "Queries" | all | open, partly: Saved queries are listed but folders are not |
| SIDE-50 | Show a hint while there is no saved query | Queries tab, empty list | all | open, built |
| SIDE-51 | Find a saved query | Field "Search for query..." | all | open, built |
| SIDE-52 | Search options: match case, whole word, regular expression; a wrong expression is reported (on which sidebar fields ?) | Menu "Search Options" of a search field ? | all | open, not built: The sidebar search fields have no Search Options menu |
| SIDE-53 | Create a query file | + menu > "New File..."; right-click > "New > File..." | all | open, partly: A plain + button makes a query file and there is no + menu or right-click New > File... entry |
| SIDE-54 | Create a folder | + menu > "New Folder..."; right-click > "New > Folder..." | all | open, not built: Folders cannot be made |
| SIDE-55 | Add an existing folder from disk, for example one shared with a team | + menu > "Add a shared Folder to Queries..."; right-click > "New > Add a shared Folder to Queries..." | all | open, not built: A shared folder cannot be added |
| SIDE-56 | Sort the list by name, creation date or change date | + menu > "Sort by > Name", "Date Created", "Date Modified" | all | open, not built: The list is always sorted by name |
| SIDE-57 | Save queries automatically while editing, on or off | + menu > "Settings > Auto save Queries" | all | open, not built: There is no Auto save Queries setting |
| SIDE-58 | Run a saved query | Right-click > "Run" | all | open, built |
| SIDE-59 | Copy the text of a saved query | Right-click > "Copy" | all | open, built |
| SIDE-60 | Edit or rename a saved query in its own window | Right-click > "Edit/Rename..." | all | open, partly: Rename... asks for the new name only and there is no window to edit the query |
| SIDE-61 | Saved query window: name, text editor, and keywords that make the query show up in autocomplete | Query window: "Name:", "Keywords:" with checkbox "Use for auto suggestion"; ⌘S saves | all | open, not built: There is no saved query window with keywords |
| SIDE-62 | Import (what is imported, and into what ?) | Right-click > "Import..." | all | open, not built: There is no Import entry |
| SIDE-63 | Open a saved query in an editor tab | Double-click; right-click > "Open file in Tab" | all | open, built |
| SIDE-64 | Insert the text of a saved query into the current editor | Right-click > "Insert into SQL Editor" | all | open, built |
| SIDE-65 | Show the file of a saved query in Finder | Right-click > "Show in Finder" | all | open, built |
| SIDE-66 | Move a query into a folder | Drag the query onto the folder | all | open, not built: No folders and no drag of queries |
| SIDE-67 | Delete a saved query or folder | Right-click > "Delete" | all | open, partly: A saved query can be deleted but there are no folders |
| SIDE-68 | Save the current editor text as a saved query | Editor run menu > "Add to Queries" | all | open, built |

### History tab

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SIDE-69 | List statements sent before, each with its date and time (which statements are kept ?) | Left sidebar > "History" | all | open, built |
| SIDE-70 | Show a hint while the history is empty | History tab, empty list | all | open, built |
| SIDE-71 | Find an entry | Field "Search for history..." | all | open, built |
| SIDE-72 | Also record the old values when rows are updated or deleted, on or off | History settings button > "Log original values when updating or deleting data" | all | open, not built: History has no settings button and old values are not logged |
| SIDE-73 | Choose how long history is kept for all connections: 1, 2 or 3 years, or for ever (menu place and default ?) | History settings button > "Keep History" ? | all | open, not built: There is no Keep History choice |
| SIDE-74 | Run an entry again | Right-click > "Run" | all | open, built |
| SIDE-75 | Copy an entry | Right-click > "Copy" | all | open, built |
| SIDE-76 | Save an entry to a file | Right-click > "Save As..." | all | open, not built: The history menu has no Save As... entry |
| SIDE-77 | Import (what is imported, and into what ?) | Right-click > "Import..." | all | open, not built: The history menu has no Import entry |
| SIDE-78 | Insert an entry into the editor | Right-click > "Insert into SQL Editor"; double-click puts it in a new editor tab | all | open, built |
| SIDE-79 | Show the history file in Finder | Right-click > "Show in Finder" | all | open, not built: The history menu has no Show in Finder entry |
| SIDE-80 | Turn an entry into a saved query | Right-click > "Add to Queries" | all | open, built |
| SIDE-81 | Delete an entry | Right-click > "Delete" | all | open, built |
| SIDE-82 | Move entries older than a chosen age to the Trash, after a confirmation (menu place ?) | Right-click > "Clear History Older Than" ? | all | open, not built: There is no Clear History Older Than |
| SIDE-83 | Delete the whole history | Right-click > "Clear all History" | all | open, built |
| SIDE-84 | Warn when the history of a connection has grown large; offer to keep 1 (advised), 2 or 3 years or everything, or to decide later | Prompt with the four keep choices and "Not Now" | all | open, not built: Nothing warns about a large history |

## Data grid (GRID)

The Data view of a table or view. Menus are quoted from the table data nib; the column header menu is built at run time.

### Layout and paging

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| GRID-01 | Show the rows of the table in a grid with one column per field | Open a table | SQL; Redis ?; Mongo ? | open, built |
| GRID-02 | Switch between data and structure of the table | Bottom bar "Data" / "Structure"; ⌃⌘[ and ⌃⌘] | SQL; Redis ?; Mongo ? | open, built |
| GRID-03 | Load rows in pages; 300 rows per page unless changed | Open a table | SQL; Redis ?; Mongo ? | open, built |
| GRID-04 | Go to the next and previous page | Bottom bar arrow buttons; ⌘→ and ⌘← | SQL; Redis ?; Mongo ? | open, built |
| GRID-05 | Change the page size and the starting row | Bottom bar page settings button > popover "Limit", "Offset", "Go" | SQL; Redis ?; Mongo ? | open, built |
| GRID-06 | Reject a limit or offset that is not a valid number, with a message | Page settings popover | SQL; Redis ?; Mongo ? | open, built |
| GRID-07 | Show the row count in the bottom bar; show a waiting text while counting | Bottom bar, count text | SQL; Redis ?; Mongo ? | open, built |
| GRID-08 | For big tables show an estimated count first | Bottom bar count text (threshold in PREF) | SQL; Redis ?; Mongo ? | open, not built: The count is always an exact COUNT; no estimate is read first and there is no threshold setting |
| GRID-09 | Get the exact count on request, with or without the current filter | Click the count text > popover button "Count", checkbox "Include current filter conditions" | SQL; Redis ?; Mongo ? | open, not built: The count text is plain text; there is no popover with Count and the filter checkbox |
| GRID-10 | Show line numbers at the left of the rows (setting) | Settings > Table > "Show line numbers in table view" | SQL; Redis ?; Mongo ? | open, not built: The grid has no line number column and Settings has no such switch |
| GRID-11 | Shade every second row (setting) | Settings > Table > "Alternating row background colors" | SQL; Redis ?; Mongo ? | open, not built: Alternating row colours are switched off in code and Settings has no such switch |
| GRID-12 | Hide the scroll bars until scrolling (setting) | Settings > Table > "Auto hide table scrollers" | SQL; Redis ?; Mongo ? | open, not built: Scroll bars always hide themselves; Settings has no switch for it |
| GRID-13 | Reload the rows of the current tab | Right-click > "Refresh"; ⌥⌘R | SQL; Redis ?; Mongo ? | open, built |
| GRID-14 | Draw special values so they can be told apart: NULL, empty text, default, dates, binary data, foreign keys (exact look ?) | Grid cells | SQL; Redis ?; Mongo ? | open, partly: NULL and EMPTY and DEFAULT are dimmed words and binary is hex and a foreign key has an arrow but dates look like any other text |

### Selection and keyboard

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| GRID-15 | Select one row, a range of rows, or separate rows | Click; ⇧-click; ⌘-click | SQL; Redis ?; Mongo ? | open, built |
| GRID-16 | Select a block of cells by dragging, and resize the block by its round corner handles | Drag over cells; drag a corner handle | SQL; Redis ?; Mongo ? | open, not built: Selection is whole rows plus one current column; a block of cells cannot be dragged and there are no corner handles |
| GRID-17 | Move the selection with the arrow keys | Arrow keys | SQL; Redis ?; Mongo ? | open, built |
| GRID-18 | Jump to the first or last row | ⌘↑ and ⌘↓ | SQL; Redis ?; Mongo ? | open, built |
| GRID-19 | Clear the selection | Esc | SQL; Redis ?; Mongo ? | open, built |
| GRID-20 | Select all rows | ⌘A | SQL; Redis ?; Mongo ? | open, built |

### Columns

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| GRID-21 | Sort by a column by clicking its header: first click descending, second ascending, third no sort | Click a column header | SQL; Redis ?; Mongo ? | open, built |
| GRID-22 | Sort by a column from its menu | Right-click a column header > "Sort Ascending", "Sort Descending", "Remove sort" | SQL; Redis ?; Mongo ? | open, built |
| GRID-23 | Sort by several columns | Right-click each header > "Sort multiple Columns > Ascending" or "Descending" | SQL; Redis ?; Mongo ? | open, built |
| GRID-24 | Start a filter on a column from its header | Right-click a column header > "Filter with column" | SQL; Redis ?; Mongo ? | open, built |
| GRID-25 | Hide one column | Right-click a column header > "Hide this column" | SQL; Redis ?; Mongo ? | open, built |
| GRID-26 | Show all columns again | Right-click a column header > "Show all columns" | SQL; Redis ?; Mongo ? | open, built |
| GRID-27 | Make columns as wide as their content | Right-click a column header > "Expand columns to fit the content" | SQL; Redis ?; Mongo ? | open, built |
| GRID-28 | Put the columns back in table order | Right-click a column header > "Reset column positions" | SQL; Redis ?; Mongo ? | open, built |
| GRID-29 | Copy the name of a column | Right-click a column header > "Copy name" | SQL; Redis ?; Mongo ? | open, built |
| GRID-30 | Change a column width by dragging its edge; move a column by dragging its header | Drag in the header row | SQL; Redis ?; Mongo ? | open, built |
| GRID-31 | Remember column positions and widths per table | Automatic | SQL; Redis ?; Mongo ? | open, not built: Column order and widths live only in the open table view; nothing is saved per table |
| GRID-32 | Choose the visible columns in a popover with one token per column | Bottom bar "Columns" > "Columns to Show..."; ⌥⌘F; popover with "Add column", "Apply", "Clear" | SQL; Redis ?; Mongo ? | open, partly: The popover is a tick list with Show All and Done; no tokens and no Add column or Apply or Clear and no shortcut Option-Command-F |
| GRID-33 | Scroll to a column by name | Bottom bar "Columns" > "Jump to Column..." | SQL; Redis ?; Mongo ? | open, built |

### Copy and export

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| GRID-34 | Copy the selected rows | Right-click > "Copy Rows"; ⌘C | SQL; Redis ?; Mongo ? | open, built |
| GRID-35 | Copy the selected rows as plain text, JSON, HTML, Markdown table, CSV, CSV with a header line, or INSERT statements | Right-click > "Copy Rows As" > "Plain Text", "JSON", "HTML", "Markdown Table", "CSV", "CSV with Header", "INSERT Statement" | SQL; Redis ?; Mongo ? | open, built |
| GRID-36 | Copy only the selected cells | Right-click > "Copy Selected Cells"; ⇧⌘C | SQL; Redis ?; Mongo ? | open, built |
| GRID-37 | Copy only the selected cells in one of the same seven formats | Right-click > "Copy Selected Cells As" > same list | SQL; Redis ?; Mongo ? | open, built |
| GRID-38 | Copy every value of the clicked column | Right-click > "Copy All Column Values" | SQL; Redis ?; Mongo ? | open, built |
| GRID-39 | Export the rows of the current page | Right-click > "Export current page..." | SQL; Redis ?; Mongo ? | open, built |
| GRID-40 | Start an import into this table | Right-click > "Import > From CSV...", "From JSON...", "From SQL Dump..." | SQL; Redis ?; Mongo ? | open, built |

### Looking at values

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| GRID-41 | Open Quick Look for the selected cell | Right-click > "Quick Look Editor"; ⌘↩; middle-click the cell | SQL; Redis ?; Mongo ? | open, built |
| GRID-42 | Show the selected row in the row detail sidebar | Space; toolbar "Panels" second part | SQL; Redis ?; Mongo ? | open, partly: The toolbar button and the menu item show the row detail but the Space key does nothing in the grid |
| GRID-43 | Follow a foreign key: open the referenced table filtered to the referenced row | Click the arrow in a foreign key cell | SQL | open, built |
| GRID-44 | Filter the table by the value of a cell in one step (full list of choices ?) | Right-click a cell > "Quick Filter" > "IS NULL", "Contains", … | SQL; Redis ?; Mongo ? | open, built |
| GRID-45 | Show PostGIS geometry values as readable text (setting) | Settings > Table > "Automatically convert PostGIS geometry to WKT" | PG | open, not built: No PostGIS geometry conversion to WKT and no such setting |

### Jump bar and search within the table

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| GRID-46 | Open a bar to jump to a column, to a row number, or to a value (exact input rules ?) | ⌘L or ⌃G; menu "Navigate > Jump..." | SQL; Redis ?; Mongo ? | open, partly: The jump bar opens with Command-L and takes a row number or a column name; it does not search for a value and Control-G does not open it |
| GRID-47 | Jump bar: move through the suggestions and accept one | ⌃N and ⌃P; Return; Esc closes | SQL; Redis ?; Mongo ? | open, built |
| GRID-48 | Jump bar: go to a row of the current page or of the whole table | Jump bar suggestions | SQL; Redis ?; Mongo ? | open, built |
| GRID-49 | Jump bar: find a value in the loaded rows, with at most 1,000 matches listed | Type the value in the jump bar | SQL; Redis ?; Mongo ? | open, not built: The jump bar does not look for values in the loaded rows |
| GRID-50 | Jump bar: search options match case, whole word, regular expression; loose or contains matching | Options of the jump bar field | SQL; Redis ?; Mongo ? | open, not built: The jump bar has no search options |
| GRID-51 | Search and replace inside the loaded rows of the table | Bottom bar "Columns" > "Search and Replace Within Table..." | SQL; Redis ?; Mongo ? | open, not built: There is no Search and Replace Within Table |
| GRID-52 | Replace the current match, or all matches | Return; ⌘↩ | SQL; Redis ?; Mongo ? | open, not built: There is no Search and Replace Within Table |
| GRID-53 | Use groups of a regular expression in the replacement | Write `$1` in the replacement text | SQL; Redis ?; Mongo ? | open, not built: There is no Search and Replace Within Table |
| GRID-54 | Undo a whole replace in one step | ⌘Z | SQL; Redis ?; Mongo ? | open, not built: There is no Search and Replace Within Table and the grid has no undo |

## Filter bar (FILT)

The bar above the grid with one line per condition.

### Bar and lines

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| FILT-01 | Show or hide the filter bar | Bottom bar "Filters" button; ⌘F | SQL; Redis ?; Mongo ? | open, built |
| FILT-02 | Each line: a checkbox that includes or excludes the line when all are applied | Filter line checkbox; ⌘B | SQL; Redis ?; Mongo ? | open, partly: The checkbox is there but Command-B does not toggle it |
| FILT-03 | Each line: choose the column, or "Any column" | Filter line, first popup | SQL; Redis ?; Mongo ? | open, built |
| FILT-04 | Each line: choose "Raw SQL" and type the condition by hand | Filter line, first popup > "Raw SQL" | SQL; Redis ?; Mongo ? | open, built |
| FILT-05 | Each line: choose the operator | Filter line, second popup | SQL; Redis ?; Mongo ? | open, built |
| FILT-06 | Each line: type the value | Filter line, text field | SQL; Redis ?; Mongo ? | open, built |
| FILT-07 | Apply one line | Button "Apply" on the line; Return in its field | SQL; Redis ?; Mongo ? | open, built |
| FILT-08 | Mark a line that is in effect | The button of the line reads "Applied" | SQL; Redis ?; Mongo ? | open, built |
| FILT-09 | Add a line by cloning the current one | Button + on the line; ⌘I | SQL; Redis ?; Mongo ? | open, partly: The + button clones the line but Command-I adds a table row instead |
| FILT-10 | Remove a line | Button − on the line; ⇧⌘I | SQL; Redis ?; Mongo ? | open, partly: The - button removes the line but Shift-Command-I does not |
| FILT-11 | Move between lines | ⌘↑ and ⌘↓ | SQL; Redis ?; Mongo ? | open, not built: Command-Up and Command-Down do not move between filter lines |
| FILT-12 | Open the column popup or the operator popup from the keyboard | ⌘← and ⌘→ | SQL; Redis ?; Mongo ? | open, not built: Command-Left and Command-Right do not open the column or operator popup |
| FILT-13 | Apply all checked lines joined with AND | Button "Apply All"; ⌘↩; its menu "Apply All Checked Filters with AND - Default" | SQL; Redis ?; Mongo ? | open, partly: The Apply All button and Command-Return work but the button has no menu with the AND entry |
| FILT-14 | Apply all checked lines joined with OR | Menu of "Apply All" > "Apply All Checked Filters with OR"; ⇧⌘↩ | SQL; Redis ?; Mongo ? | open, not built: Lines can only be joined with AND; there is no OR entry and no Shift-Command-Return |
| FILT-15 | Remove the filter and reload the table | Button "Clear" | SQL; Redis ?; Mongo ? | open, built |
| FILT-16 | Show the query that the filter produces, for the current line and for all checked lines | Button "SQL" > popover | SQL; Redis ?; Mongo ? | open, partly: The SQL popover shows the queries of all checked lines only and not of the current line alone |
| FILT-17 | Export the rows that match the filter | Button "Export" in the filter bar | SQL; Redis ?; Mongo ? | open, built |
| FILT-18 | Leave the filter bar and go back to the grid | Esc | SQL; Redis ?; Mongo ? | open, built |
| FILT-19 | Show a line of key hints under the filter lines | Filter bar | SQL; Redis ?; Mongo ? | open, built |
| FILT-20 | Limit the number of filter lines in the trial | Filter bar | all | left out (licence screens) |

### Operators

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| FILT-21 | Equal, not equal | Operator popup: `=`, `<>` | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-22 | Less than, greater than, at most, at least | Operator popup: `<`, `>`, `<=`, `>=` | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-23 | In a list, not in a list | Operator popup: "IN", "NOT IN" | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-24 | Is null, is not null | Operator popup: "IS NULL", "IS NOT NULL" | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-25 | Between two values, not between | Operator popup: "BETWEEN", "NOT BETWEEN" | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-26 | Pattern match written by the user | Operator popup: "LIKE" | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-27 | Contains, does not contain | Operator popup: "Contains", "Not contains" | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-28 | Starts with, ends with | Operator popup: "Has prefix", "Has suffix" | PG, SQLite; MySQL ?; Redis ?; Mongo ? | open, built |
| FILT-29 | Pattern match without regard to case | Operator popup: "ILIKE" | PG | open, not built: The operator popup has LIKE and NOT LIKE but no ILIKE |
| FILT-30 | Contains, does not contain, starts with, ends with, each without regard to case | Operator popup: entries marked as case insensitive | PG | open, not built: There are no case insensitive Contains or prefix or suffix operators |

### Filter settings

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| FILT-31 | Order of the columns in the column popup: by name or by position in the table | Filter settings button > "Default Filter Column Sort" > "By Name", "By Ordinal Position" | SQL; Redis ?; Mongo ? | open, built |
| FILT-32 | Column a new line starts with: the primary key if there is one, any column, or raw SQL | Filter settings button > "Default Filter Column" > "Primary key (if exist)", "Any column", "Raw SQL" | SQL; Redis ?; Mongo ? | open, built |
| FILT-33 | Operator a new line starts with: equal or contains | Filter settings button > "Default Filter Operator" > "=", "Contains" | SQL; Redis ?; Mongo ? | open, built |
| FILT-34 | Whether the bar is shown when a table opens: as it was last time, always, never | Filter settings button > "Default Filter State" > "Remember the last state", "Always show", "Always hide" | SQL; Redis ?; Mongo ? | open, built |
| FILT-35 | Keep the filter lines of a table between sessions ? | ? | SQL; Redis ?; Mongo ? | open, not built: Filter lines are kept only while the tab is open; nothing is saved between sessions |
| FILT-36 | How a table is sorted when it opens: not at all, or by its primary key ascending or descending | Filter settings button > "Default Table Sort" > "Do not sort", "Sort Primary Columns in Ascending Order", "Sort Primary Columns in Descending Order" | SQL; Redis ?; Mongo ? | open, built |

## Editing data (EDIT)

Changes made in a grid are kept as pending changes until they are committed.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| EDIT-01 | Edit a cell in place | Double-click the cell; Return on the selected cell | SQL; Redis ?; Mongo ? | open, built |
| EDIT-02 | Finish the edit and go to the next cell | Tab | SQL; Redis ?; Mongo ? | open, partly: Tab finishes the edit but the keyboard goes back to the table and the next cell is not opened |
| EDIT-03 | Pick the value of an enum or boolean column from a popup (also inside the grid cell ?) | Popup of the field in the row detail sidebar | PG, MySQL; SQLite ? | open, not built: There is no popup for enum or boolean values in the grid or in the row detail |
| EDIT-04 | Set a cell to a special value from a menu (entries per column type ?) | Right-click > "Set Value" > "EMPTY", "NULL", "DEFAULT"; ⌥↩; ⌥-click the cell | SQL; Redis ?; Mongo ? | open, partly: Set Value has EMPTY and NULL and DEFAULT but Option-Return and Option-click do not open it |
| EDIT-05 | Load the content of a file into a cell | Right-click > "Set Value > Add a file..." | SQL; Redis ?; Mongo ? | open, built |
| EDIT-06 | Set a date or time cell to the current time ? | Right-click > "Set Value > NOW()" ? | SQL | open, not built: Set Value has no NOW() entry |
| EDIT-07 | Pick a date and time in a calendar popover ? | Right-click > "Set Value > Date Picker..." ? | SQL | open, not built: There is no date picker |
| EDIT-08 | Save the content of a binary cell to a file, or edit it as hex ? | Right-click > "Set Value > Save as...", "Edit hex..." ? | SQL | open, not built: Set Value has no Save as or Edit hex for binary cells |
| EDIT-09 | Add a new empty row at the end | Bottom bar "+ Row"; ⌘I; right-click > "Add Row"; double-click the empty area under the last row | SQL; Redis ?; Mongo ? | open, partly: The + Row button and Command-I and Add Row work but a double-click under the last row adds nothing |
| EDIT-10 | Duplicate the selected rows as new rows | Right-click > "Duplicate"; ⌘D | SQL; Redis ?; Mongo ? | open, built |
| EDIT-11 | Mark the selected rows for deletion | Right-click > "Delete"; Delete key | SQL; Redis ?; Mongo ? | open, built |
| EDIT-12 | Paste copied rows as new rows (accepted clipboard formats ?) | Right-click > "Paste"; ⌘V | SQL; Redis ?; Mongo ? | open, built |
| EDIT-13 | Paste the clipboard over the selected cells | Right-click > "Paste to Selected Cells"; ⇧⌘V | SQL; Redis ?; Mongo ? | open, built |
| EDIT-14 | Say which cells were skipped when a paste does not fit the selection | Message after ⇧⌘V | SQL; Redis ?; Mongo ? | open, built |
| EDIT-15 | Show pending changes with their own background: one colour each for changed cells, new rows and rows to delete | Grid, before commit | SQL; Redis ?; Mongo ? | open, built |
| EDIT-16 | Undo and redo pending edits step by step | ⌘Z and ⇧⌘Z | SQL; Redis ?; Mongo ? | open, not built: Pending edits in the grid cannot be undone or redone; nothing in the grid answers Undo |
| EDIT-17 | Commit: send all pending changes to the server | ⌘S; toolbar commit button; menu "Edit > Commit" | SQL; Redis ?; Mongo ? | open, built |
| EDIT-18 | Preview: show the statements that a commit would send | ⇧⌘P; toolbar preview button; menu "Edit > Preview" | SQL; Redis ?; Mongo ? | open, built |
| EDIT-19 | Preview popover: commit or discard from there, or open the preview in a separate window | Preview popover: "Commit", "Discard", "Open in Window"; Esc closes | SQL; Redis ?; Mongo ? | open, partly: The preview is a sheet with Copy and Close and Commit; it has no Discard and no Open in Window |
| EDIT-20 | Discard: drop all pending changes after a confirmation and reload the tab | ⇧⌘⌫; toolbar discard button; menu "Edit > Discard" | SQL; Redis ?; Mongo ? | open, partly: Discard drops the changes at once with no confirmation and does not reload the tab |
| EDIT-21 | When a commit fails, show the error and say whether everything was undone or a part was saved | Commit with an error | SQL; Redis ?; Mongo ? | open, built |
| EDIT-22 | Table without a primary key: when a change would hit several identical rows, save nothing, say how many rows would change, and offer to save again by the physical place of the row so that only one row changes (which engines ?) | Commit; alert button "Save Again with Row Identity" | ? | open, partly: A table without a primary key is always changed by row identity (ctid or rowid or LIMIT 1) in the first commit; there is no message with the count and no Save Again with Row Identity button |
| EDIT-23 | Do not allow edits in the rows of a view | Open a view | SQL | open, built |
| EDIT-24 | Ask for confirmation before the commit when the connection is in an alert or safe mode | Commit; see SAFE | SQL; Redis ?; Mongo ? | open, built |
| EDIT-25 | Warn before an UPDATE or DELETE that has no WHERE part, when that setting is on | Run or commit such a statement; see SAFE | SQL | open, built |
| EDIT-26 | Edit several selected rows at once in the row detail sidebar | Select rows, then edit a field in the sidebar; see DET | SQL; Redis ?; Mongo ? | open, not built: The row detail sidebar only shows the first selected row and cannot be edited |

## Row detail sidebar (DET)

The right sidebar. Its first tab, "Details", shows the selected row as a form. The second tab, "Assistant", is the AI chat (see Extras).

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| DET-01 | Show or hide the sidebar | Space (when no text field has focus); toolbar "Panels" second part; menu "View > Toggle sidebars > Toggle Right Sidebar" | all | open, partly: The toolbar button and the menu item toggle the sidebar but the Space key does nothing |
| DET-02 | Show the fields of the selected row one under the other, each with its column name and type | Right sidebar > "Details" | SQL; Redis ?; Mongo ? | open, built |
| DET-03 | Show a hint when no row is selected | Right sidebar > "Details" | SQL; Redis ?; Mongo ? | open, built |
| DET-04 | Edit a field; the change joins the pending changes of the grid | Type in the field | SQL; Redis ?; Mongo ? | open, not built: Fields in the row detail are read only |
| DET-05 | Set a field to empty, NULL or the column default (other entries per type ?) | Menu button of the field > "EMPTY", "NULL", "DEFAULT" | SQL; Redis ?; Mongo ? | open, not built: Fields have no menu button |
| DET-06 | Set a date or time field to the current time ? | Menu button of the field > "NOW()" ? | SQL | open, not built: Fields have no menu button and no NOW() |
| DET-07 | Pick enum and boolean values from a popup | Field of an enum or boolean column | PG, MySQL; SQLite ? | open, not built: There is no popup for enum or boolean fields |
| DET-08 | Pretty print or minify JSON text in a field | Buttons "PRETTY" and "MINIFY" of the field | SQL; Redis ?; Mongo ? | open, not built: Fields have no PRETTY and MINIFY buttons |
| DET-09 | Pretty print JSON fields automatically | Sidebar settings button > "Auto Pretty JSON" | SQL; Redis ?; Mongo ? | open, not built: The sidebar has no settings button and no Auto Pretty JSON |
| DET-10 | Load a file into a field | Menu button of the field > "Add a file..." | SQL; Redis ?; Mongo ? | open, not built: Fields have no Add a file entry |
| DET-11 | Copy the value of a field | Copy button of the field | SQL; Redis ?; Mongo ? | open, not built: Fields have no copy button; the text can only be selected |
| DET-12 | Show a binary field with its kind and size, and as a picture when it holds an image | Field of a binary column | SQL; Redis ?; Mongo ? | open, not built: A binary field shows its hex text only; no kind or size or picture |
| DET-13 | Find a field by name | Field "Search for field..." at the top | SQL; Redis ?; Mongo ? | open, not built: The sidebar has no search field |
| DET-14 | Find a field by its value | Type `>` and then the text in the search field | SQL; Redis ?; Mongo ? | open, not built: The sidebar has no search field |
| DET-15 | Go to the next and previous match | Return and ⇧↩ in the search field | SQL; Redis ?; Mongo ? | open, not built: The sidebar has no search field |
| DET-16 | Search options: match case, whole word, regular expression; loose (default) or contains matching | Magnifier menu of the search field | SQL; Redis ?; Mongo ? | open, not built: The sidebar has no search field |
| DET-17 | Edit several selected rows at once: a value typed in a field goes to all of them (how differing values are shown ?) | Select several rows, edit a field | SQL; Redis ?; Mongo ? | open, not built: The sidebar shows the first selected row only and cannot be edited |
| DET-18 | Show the form of a column, index or other structure row when the structure view has focus | Space in the structure view | SQL | open, not built: The structure view has no sidebar form |
| DET-19 | Turn the AI chat tab on or off (see Extras) | Sidebar settings button > "Enable LLM Chat" | all | open, not built: There is no AI chat tab and no sidebar settings button |

## Quick Look and value editors (QL)

The popover that shows one value in full, and the editors inside it.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| QL-01 | Open Quick Look on the selected cell | ⌘↩; middle-click the cell; right-click > "Quick Look Editor" | SQL; Redis ?; Mongo ? | open, built |
| QL-02 | Close Quick Look | Esc | SQL; Redis ?; Mongo ? | open, built |
| QL-03 | Move Quick Look into its own window | Button "Open in Window" | SQL; Redis ?; Mongo ? | open, built |
| QL-04 | Show and edit the value as text, with a line and column counter | Quick Look tab "Text" | SQL; Redis ?; Mongo ? | open, built |
| QL-05 | Show the value as a picture | Quick Look tab "Image" | SQL; Redis ?; Mongo ? | open, built |
| QL-06 | Show the value as a PDF | Quick Look tab "Pdf" | SQL; Redis ?; Mongo ? | open, built |
| QL-07 | Other views of the value (what "Raw" and "Table" show, and which tab opens first ?) | Quick Look tabs "Raw", "Table" | SQL; Redis ?; Mongo ? | open, partly: Raw exists for JSON text and binary has a Bytes tab but there is no Table tab |
| QL-08 | Show a geometry value on a map, with or without pins | Quick Look "Map", checkbox "Show pins" | PG; MySQL ? | open, not built: There is no map for geometry values |
| QL-09 | JSON value: edit as text with pretty print and minify | JSON editor tab "Raw", buttons "PRETTY", "MINIFY" | SQL; Redis ?; Mongo ? | open, built |
| QL-10 | JSON value: browse and edit as a tree of keys and values | JSON editor tab "Tree" | SQL; Redis ?; Mongo ? | open, built |
| QL-11 | JSON tree: change the type of a value to string, boolean, number or null | Type menu of a tree row: "String", "Boolean", "Number", "Null" | SQL; Redis ?; Mongo ? | open, built |
| QL-12 | JSON tree: remove a key | Type menu of a tree row > "REMOVE" | SQL; Redis ?; Mongo ? | open, built |
| QL-13 | JSON tree: add a row | Add button; ⌘I | SQL; Redis ?; Mongo ? | open, built |
| QL-14 | Write the edited value back to the cell as a pending change | Edit the value in Quick Look | SQL; Redis ?; Mongo ? | open, built |
| QL-15 | Open Quick Look on rows of other grids: item overview, process list, query result | Their context menus > "Quick Look Editor"; ⌘↩ | SQL | open, partly: Item overview and query results use the same grid and have it but the process list has no Quick Look Editor |

## Structure (STRUC)

The Structure and Index views of a table, and the definition views of other objects. All changes are pending until committed with ⌘S.

### Columns

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| STRUC-01 | Open the structure of the current table | Bottom bar "Structure"; ⌃⌘]; item list context menu "Open structure" | SQL | open, built |
| STRUC-02 | List the columns, one row per column, with their attributes in cells (exact attribute columns per engine ?) | Structure view | SQL | open, built |
| STRUC-03 | Rename the table by editing its name | Field "Table name" at the top of the structure view | SQL | open, built |
| STRUC-04 | Set the primary key by listing its columns as tokens | Field "Primary" at the top of the structure view | SQL | open, partly: The Primary field only shows the key columns; the key of an existing table cannot be changed and there are no tokens |
| STRUC-05 | Find a column by name | Field "Search for column..."; ⌘F | SQL | open, partly: The search field is there but Command-F does not go to it |
| STRUC-06 | Add a column | Button "+ Column"; ⌘I; right-click > "New Column" | SQL | open, built |
| STRUC-07 | Rename a column | Edit its name cell | SQL | open, built |
| STRUC-08 | Change the data type from a list of types (list per engine ?) | Data type cell; ⌥↩ | SQL | open, partly: The type cell has a list of types and takes typed text but Option-Return does not open the list |
| STRUC-09 | Allow or forbid NULL | Nullable cell of the column | SQL | open, built |
| STRUC-10 | Set the default value from a menu (entries ?) | Default cell menu | SQL | open, partly: The default is one plain text field; there is no menu of defaults |
| STRUC-11 | Set the default as a text constant | Default cell menu > advanced entry > popover tab "String" | SQL | open, partly: The default is typed in one plain field; there is no popover with a String tab |
| STRUC-12 | Set the default as an expression | Default cell menu > advanced entry > popover tab "Expression" | SQL | open, partly: The default is typed in one plain field; there is no popover with an Expression tab |
| STRUC-13 | Set the default from a sequence, creating the sequence when it does not exist | Default cell menu > advanced entry > popover tab "Sequence", checkbox "Create sequence if not exists" | PG | open, not built: There is no Sequence tab and no Create sequence if not exists |
| STRUC-14 | Duplicate a column | Right-click > "Duplicate" | SQL | open, built |
| STRUC-15 | Delete a column | Right-click > "Delete" | SQL | open, built |
| STRUC-16 | Move a column to another position by dragging its row | Drag the row in the structure view | MySQL | open, not built: Column rows cannot be dragged to another position |
| STRUC-17 | Copy structure rows, as plain text, JSON, HTML, Markdown table, CSV or CSV with header | Right-click > "Copy Rows", "Copy Rows As" | SQL | open, not built: The structure row menu has only Copy name; no Copy Rows or Copy Rows As |
| STRUC-18 | Copy selected structure cells, in the same formats | Right-click > "Copy Selected Cells", "Copy Selected Cells As" | SQL | open, not built: The structure grid has no cell selection and no Copy Selected Cells |
| STRUC-19 | Paste rows or paste into selected cells of the structure grid | Right-click > "Paste", "Paste to Selected Cells" ⇧⌘V | SQL | open, not built: The structure grid has no Paste or Paste to Selected Cells |
| STRUC-20 | Edit a column as a form in the right sidebar | Space with a structure row selected | SQL | open, not built: There is no column form in the right sidebar |
| STRUC-21 | Preview the ALTER statements before commit, and commit or discard them | ⇧⌘P, ⌘S, ⇧⌘⌫ | SQL | open, built |
| STRUC-22 | Reset the auto increment counter of a table to a given value (where it is offered ?) | ? | ? | open, not built: There is no Reset auto increment command |

### Foreign keys

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| STRUC-23 | Open the foreign key popover for a column (exact gesture ?) | Foreign key cell of the column | SQL | open, built |
| STRUC-24 | Foreign key: choose the referenced table (and schema) and the referenced columns | Popover fields "Referenced Table", "Referenced Columns" | SQL | open, built |
| STRUC-25 | Foreign key: list the local columns that take part | Popover field "Columns" | SQL | open, built |
| STRUC-26 | Foreign key: choose what happens on update and on delete (full list ?) | Popover popups "On Update", "On Delete": "CASCADE", "RESTRICT", "NO ACTION" | SQL | open, built |
| STRUC-27 | Foreign key: accept the popover, or delete the foreign key | Popover buttons "OK", "Delete" | SQL | open, built |
| STRUC-28 | Limit of this engine: a foreign key cannot be added to or removed from an existing table (how the app says so ?) | Structure view of an existing table | SQLite | open, built |

### Indexes

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| STRUC-29 | Open the index list of the table | Structure view, segment "Index" | SQL | open, built |
| STRUC-30 | List the indexes with name, unique flag and columns (other attributes per engine ?) | Index view | SQL | open, built |
| STRUC-31 | Find an index by name | Field "Search for index..."; ⌘F | SQL | open, partly: The search field is there but Command-F does not go to it |
| STRUC-32 | Add an index | Button "+ Index"; ⌘I; right-click > "New Index" | SQL | open, built |
| STRUC-33 | Change the name, the columns or the unique flag of an index | Edit its cells | SQL | open, built |
| STRUC-34 | Duplicate an index | Right-click > "Duplicate" | SQL | open, built |
| STRUC-35 | Delete an index | Right-click > "Delete" | SQL | open, built |
| STRUC-36 | Copy and paste index rows and cells like in the structure grid | Right-click menu of the index grid | SQL | open, not built: The index row menu has only Copy name; no copy or paste of rows and cells |

### Checks

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| STRUC-37 | Open the list of check constraints of the table | Index view, button "Checks" | PG, MySQL (8.0.16 and later), MariaDB (10.2.1 and later) | open, not built: Check constraints are not read or shown or changed anywhere |
| STRUC-38 | Add a check | Checks popover, button "+ Check"; right-click > "New Check" | PG, MySQL | open, not built: Check constraints are not read or shown or changed anywhere |
| STRUC-39 | Edit the name and the expression of a check | Edit its cells | PG, MySQL | open, not built: Check constraints are not read or shown or changed anywhere |
| STRUC-40 | Duplicate or delete a check | Right-click > "Duplicate", "Delete" | PG, MySQL | open, not built: Check constraints are not read or shown or changed anywhere |
| STRUC-41 | Find a check by name | Field "Search for check..."; ⌘F | PG, MySQL | open, not built: Check constraints are not read or shown or changed anywhere |
| STRUC-42 | Say that a check cannot be added to or dropped from an existing table on this engine | Message on commit | SQLite | open, not built: Check constraints are not handled so there is no such message |

### Triggers

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| STRUC-43 | Open the triggers of the table: a list on one side, the trigger text on the other | Structure view, button "Triggers" | PG, MySQL; SQLite ? | open, built |
| STRUC-44 | Add a trigger | Triggers popover, button "+ Trigger"; ⌘I | PG, MySQL; SQLite ? | open, built |
| STRUC-45 | Edit the text of a trigger and commit it | Triggers popover editor; ⌘S | PG, MySQL; SQLite ? | open, built |
| STRUC-46 | Delete or rename a trigger (how ?) | ? | PG, MySQL; SQLite ? | open, built |

### Definition

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| STRUC-47 | Show the CREATE statement of the table | Structure view, button "DDL" > popover | SQL | open, not built: The structure view has no DDL button; the CREATE statement is only copied by Copy Script As > Creation |
| STRUC-48 | Show row count, size and creation date of the table under the statement | DDL popover, info line | SQL | open, not built: There is no DDL popover and so no info line |
| STRUC-49 | Change the look of the statement text (editor settings) | DDL popover, settings button | SQL | open, not built: There is no DDL popover and so no settings button |

### Views

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| STRUC-50 | Show the data of a view like a table, read only | Open the view; segment "Data" | SQL | open, built |
| STRUC-51 | Show the columns of a view with a search field | Segment "Structure"; field "Search for column..."; ⌘F | SQL | open, partly: The columns of a view are shown read only with the search field but Command-F does not go to it |
| STRUC-52 | Copy rows and cells of the column list of a view | Right-click > "Copy Rows", "Copy Rows As", "Copy Selected Cells", "Copy Selected Cells As" | SQL | open, not built: The structure row menu has only Copy name |
| STRUC-53 | Show the definition of a view in an editor | Segment "DDL" | SQL | open, partly: The definition opens in its own tab from the item menu Edit Definition; a view tab has no DDL segment |
| STRUC-54 | Change the definition of a view and commit it (on every engine ?) | Edit in the "DDL" segment; ⌘S | PG; MySQL ?; SQLite ? | open, partly: The definition is changed and saved with Command-S on all three engines but in the Edit Definition tab; there is no DDL segment |
| STRUC-55 | Rename a view by editing its name ? | Field "View name" | ? | open, not built: The name field of a view is disabled because the structure of a view is read only |
| STRUC-56 | Show the definition of a materialized view read only | Segment "DDL" of a materialized view | PG | open, partly: A materialized view's definition is shown in the Edit Definition tab but it can be edited and saved there and there is no DDL segment |

## Object management (OBJ)

Creating, copying and removing tables and other objects.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| OBJ-01 | Create a table: a new structure tab opens; type the name, add columns, commit | Sidebar "+" button; + arrow menu "New Table"; right-click > "New > Table" | SQL | open, built |
| OBJ-02 | Create a view (how the editor starts ?) | + arrow menu "New View"; right-click > "New > View"; ⌘S creates it | SQL | open, built |
| OBJ-03 | Create a materialized view (how the editor starts ?) | + arrow menu "New Materialized View"; right-click > "New > Materialized View"; ⌘S creates it | PG | open, built |
| OBJ-04 | Create a function or procedure by writing its CREATE statement | + arrow menu "New Function/Procedure"; right-click > "New > Function/Procedure"; ⌘S creates it | PG, MySQL | open, built |
| OBJ-05 | Open a function or procedure to read and change its definition | Click it in the item list; edit; ⌘S | PG, MySQL | open, built |
| OBJ-06 | Show the name of the function or procedure above its definition | Function tab, field "Name" | PG, MySQL | open, built |
| OBJ-07 | Create a schema by name | + arrow menu "New Schema..."; small window with the schema name | PG; MySQL ?; SQLite ? | open, not built: There is no New Schema... entry or window |
| OBJ-08 | Clone a table under a new name, with or without its rows (what else is copied ?) | Right-click > "Clone..."; window with "Clone name" and "Duplicate table content" | SQL | open, built |
| OBJ-09 | Truncate one or more tables, with options (which option on which engine ?) | Right-click > "Truncate..."; ⌥⌫; window with "Cascade" and "Restart identity" | SQL | open, partly: One table at a time and Option Delete is not bound |
| OBJ-10 | Delete one or more tables, with options (which option on which engine ?) | Right-click > "Delete..."; ⌘⌫; Delete key; window with "Cascade" and "Ignore foreign key checks" | SQL | open, partly: One table at a time and Command Delete does not reach the item list |
| OBJ-11 | Delete a view, function or procedure | Right-click > "Delete..."; ⌘⌫; Delete key | SQL | open, partly: A view can be deleted but a function or procedure cannot |
| OBJ-12 | Keep a deletion pending until commit, so it can still be discarded (also a truncation ?) | After the window: ⌘S commits, ⇧⌘⌫ discards | SQL | open, built |
| OBJ-13 | Copy the create, drop or truncate statement of an item, or a select of its first 100 rows | Right-click > "Copy Script As" | SQL | open, partly: Drop and Truncate and Select top 100 and Creation work but Creation is greyed out for a PostgreSQL table |
| OBJ-14 | Open a sequence: name, owner, comment, current value, minimum, maximum, start, increment, cache size, and a field labelled "Tables" | Click the sequence in the item list | PG | open, not built: Sequences are not listed and have no tab |
| OBJ-15 | Show the definition of a sequence | Sequence tab, segment "DDL" | PG | open, not built: Sequences have no tab |
| OBJ-16 | Change, create or delete a sequence ? | ? | PG | open, not built: Nothing changes or creates or deletes a sequence |
| OBJ-17 | Open a user defined type: name, kind, owner, comment and its values or attributes | Click the type in the item list | PG | open, not built: User defined types are not listed and have no tab |
| OBJ-18 | Add a value or an attribute to a type | Type tab, add button; right-click > "New Value" | PG | open, not built: There is no type tab |
| OBJ-19 | Delete a value or attribute, within what the server allows | Type tab, right-click > "Delete" | PG | open, not built: There is no type tab |
| OBJ-20 | Copy rows or cells of the value list | Type tab, right-click > "Copy Rows", "Copy Selected Cells" | PG | open, not built: There is no type tab |
| OBJ-21 | Show the definition of a type | Type tab, segment "DDL" | PG | open, not built: There is no type tab |
| OBJ-22 | Create a new type, or change its kind ? | ? | PG | open, not built: Nothing creates or changes a type |
| OBJ-23 | Item overview: one grid with all items of the database and their details | Right-click an item > "Item overview" | SQL; Redis ?; Mongo ? | open, built |
| OBJ-24 | Item overview: Quick Look, copy rows and cells in the usual formats, copy a whole column, export the page | Right-click in the overview grid | SQL; Redis ?; Mongo ? | open, built |

## SQL editor (SQL)

A tab with a text editor on top and a result pane below. Menus are quoted from the query editor nib.

### Opening and running

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SQL-01 | Open a SQL editor tab | ⌘E; toolbar "SQL File"; ⌘T when the setting says so | all | open, built |
| SQL-02 | Reopen the last query text when an editor tab is opened, according to the auto save setting | Open the editor; setting "Auto Save SQL Query Tab" | all | open, not built: Query text is not kept between runs of the app and there is no Auto Save SQL Query Tab setting |
| SQL-03 | Run the statement at the caret, or the selected text (how the statement is bounded ?) | ⌘↩; menu "Connection > Run Current Query"; run button menu "Run Current" | all | open, built |
| SQL-04 | Run all statements | ⇧⌘↩; menu "Connection > Run All Queries"; run button menu "Run All" | all | open, built |
| SQL-05 | Run with the main button; its label shows the default action and its key | Run button in the bar under the editor | all | open, built |
| SQL-06 | Choose which action the main run button does: run current or run all | Run button menu > "Default > Run Current" or "Run All" | all | open, built |
| SQL-07 | Go to the key settings for the run shortcuts | Run button menu > "Default > Change Shortcut Keys..." | all | open, not built: The run button menu has no Change Shortcut Keys item |
| SQL-08 | Stop a running query: while it runs the run button turns into a cancel button | Click the button while a query runs | all | open, built |
| SQL-09 | Open the running queries sheet, where a query can be stopped | ⌘.; menu "Tools > Process List" | PG, MySQL | open, built |
| SQL-10 | Limit how many rows a query returns: no limit, 100, 500, 1,000, 5,000, 10,000, 50,000, 100,000 or 500,000; remembered per connection | Row limit menu button in the bar under the editor | SQL; Redis ? | open, partly: The row limit list is there but the choice is kept per editor tab only and is not remembered per connection |
| SQL-11 | Stop at the first failing statement, or go on with the next ones | Editor settings button > "Return on Error" | all | open, built |
| SQL-12 | A command to explain the current query ? | ? | ? | open, built |

### Text editing

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SQL-13 | Colour the text by syntax, following the theme | Editor | all | open, built |
| SQL-14 | Show the caret position as line, column and offset | Status text under the editor | all | open, built |
| SQL-15 | Fold and unfold blocks of text | Gutter at the left of the editor | all | open, not built: The editor has no gutter and no folding |
| SQL-16 | Highlight the statement that ⌘↩ would run | Editor settings button > "Highlight current Query" | all | open, not built: The statement at the caret is not highlighted and there is no such setting |
| SQL-17 | Show spaces, tabs and line ends | Editor settings button > "Show invisible Characters" | all | open, not built: There is no option to show spaces tabs and line ends |
| SQL-18 | Wrap long lines | Editor settings button > "Wrap lines to Editor Width" | all | open, built |
| SQL-19 | Set the font size from a list: 9, 10, 11, 12, 13, 14, 15, 16, 18, 24, 28, 34, 48 | Editor settings button > "Font Size" | all | open, built |
| SQL-20 | Make the font bigger or smaller with keys | ⌘= and ⌘-; menu "Edit > Increase Font Size", "Decrease Font Size" | all | open, built |
| SQL-21 | Comment or uncomment the current lines | ⌘/; menu "Edit > Toggle Line Comment" | all | open, built |
| SQL-22 | Wrap or unwrap the selection in a block comment | ⌥⌘/; menu "Edit > Toggle Block Comment" | all | open, built |
| SQL-23 | Find in the text | ⌘F; ⌘G next; ⇧⌘G previous | all | open, built |
| SQL-24 | Find and replace in the text | ⌥⌘F | all | open, built |
| SQL-25 | Use the selection as the search text; scroll to the selection | Menu "Edit > Find > Use Selection for Find"; ⌘J | all | open, built |
| SQL-26 | Add a caret at another place | ⌘-click | all | open, not built: Command-click does not add a caret |
| SQL-27 | Add carets in a column | ⌥-drag; ⌃⇧↑ and ⌃⇧↓ | all | open, not built: No column carets: neither Option-drag carets nor Control-Shift-Up and Down are handled by the editor |
| SQL-28 | Select the next occurrence of the current word and add a caret there | ⌘D | all | open, not built: Command-D does not select the next occurrence in the editor (it is Duplicate Rows) |
| SQL-29 | Select all occurrences of the current word | ⌃⌘G; menu "Edit > Select all Words" | all | open, built |
| SQL-30 | Go back to one caret | Esc | all | open, not built: Esc opens or closes the suggestion list and does not go back to one caret |
| SQL-31 | Select the word at the caret | Menu "Edit > Select Word" | all | open, built |
| SQL-32 | Change the case of the selection: upper, lower, capitalized | Menu "Edit > Transformations" | all | open, built |
| SQL-33 | Insert the closing bracket or quote automatically | Setting "Automatically insert closing braces and quotes" | all | open, not built: Closing brackets and quotes are not inserted and there is no such setting |
| SQL-34 | Indent with tabs or spaces, 2, 4, 6 or 8 wide | Beautify menu > "Indent with", "Indent width"; Settings > Editor | all | open, not built: There is no indent with tabs or spaces setting and no indent width; Beautify always indents with two spaces |
| SQL-35 | Key binding: Sublime style (default) or Vim (supported Vim commands ?) | Editor settings button > "Key binding" > "Sublime (Default)", "Vim" | all | open, not built: There is no key binding choice and no Vim mode |
| SQL-36 | Context menu of the editor text (items ?) | Right-click in the editor | all | open, unsure: The editor has no context menu of its own; only the standard text menu of macOS shows |
| SQL-37 | Show or hide the result pane | `` ⌃` ``; menu "View > Toggle sidebars > Toggle Query Results Pane" | all | open, built |

### Formatting

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SQL-38 | Reformat the SQL so it is easy to read | Button "Beautify"; ⌘I | SQL; Redis ?; Mongo ? | open, built |
| SQL-39 | Squeeze the SQL onto as few characters as possible | Beautify menu > "Uglify"; ⇧⌘I | SQL; Redis ?; Mongo ? | open, built |
| SQL-40 | Formatting style: standard, or keywords lined up in a column, left or right aligned | Beautify menu > "Indent type" > "Standard", "Tabular Left", "Tabular Right" | SQL; Redis ?; Mongo ? | open, not built: The Beautify menu has no Indent type; only one layout exists |
| SQL-41 | Write keywords in upper case automatically | Editor settings button > "Autocomplete options > Automatically uppercase keywords"; Settings > Editor | SQL | open, not built: Keywords are not put in upper case while typing and there is no such setting (only Beautify writes them in capitals) |
| SQL-42 | Say when the text cannot be formatted | Message after ⌘I on text that cannot be parsed | SQL | open, built |

### Autocomplete

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SQL-43 | Suggest names while typing: databases, schemas, tables, views, columns, functions, procedures, keywords | Type in the editor | SQL; Mongo; Redis ? | open, partly: Tables views columns functions and keywords are suggested for SQL; databases and schemas are not and nothing is suggested on MongoDB or Redis |
| SQL-44 | Suggest the columns of the tables named in the statement, also through table aliases | Type after a table or alias name and a dot | SQL | open, built |
| SQL-45 | Suggest saved queries by their keywords | Type a keyword set in the saved query window | SQL; Mongo; Redis ? | open, not built: Saved queries have no keywords and are not suggested |
| SQL-46 | Suggest collections and shell methods | Type in the editor | Mongo | open, not built: Suggestions are off when the editor is not SQL so no collections or shell methods are suggested |
| SQL-47 | Open or close the suggestion list by hand | Esc | SQL; Mongo; Redis ? | open, built |
| SQL-48 | Move in the suggestion list | ⌃N and ⌃P | SQL; Mongo; Redis ? | open, built |
| SQL-49 | Accept a suggestion with Return, Tab or either, as set | Return or Tab; Settings > Editor > "Complete Key" | SQL; Mongo; Redis ? | open, partly: Return and Tab both accept a suggestion but there is no Complete Key setting to choose one of them |
| SQL-50 | Choose what is suggested: tables, functions, keywords; or nothing at all | Editor settings button > "Autocomplete options" > "Tables", "Functions", "Keywords", "Disable all suggestions" | SQL; Mongo; Redis ? | open, built |
| SQL-51 | Add a space after an accepted suggestion | Editor settings button > "Autocomplete options > Automatically add a whitespace" | SQL; Mongo; Redis ? | open, built |
| SQL-52 | Put the schema name before suggested tables | Editor settings button > "Autocomplete options > Automatically prefix schemas" | PG | open, not built: There is no option to put the schema name before suggested tables |

### Query parameters

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SQL-53 | Find named parameters in a statement and ask for their values before it runs | Run a statement that has parameters; editor settings button > "Query params options > Enable query params" | SQL; Redis ?; Mongo ? | open, not built: Named parameters are not found and no values are asked before a statement runs |
| SQL-54 | Variables window: one line per parameter; apply, cancel, or clear the remembered values | Window "Variables": "Apply" ⌘↩, "Cancel", "Cleanup" | SQL; Redis ?; Mongo ? | open, not built: There is no Variables window |
| SQL-55 | Remember the last value of each parameter | Variables window | SQL; Redis ?; Mongo ? | open, not built: Parameter values are not remembered as there are no parameters |
| SQL-56 | Parameter format: colon `:name`, percent `%name%`, question mark `?`, dollar braces `${name}`, dollar `$name`, double braces `{{name}}` | Editor settings button > "Query params options > Change query params format"; Settings > Editor > "Variable format" | SQL; Redis ?; Mongo ? | open, not built: There is no parameter format setting |
| SQL-57 | Show an example statement for the chosen format | Query params options window; Settings > Editor > "Example" | SQL; Redis ?; Mongo ? | open, not built: There is no example statement for a parameter format |
| SQL-58 | Also look for parameters inside quoted text, on or off (off by default) | Editor settings button > "Query params options > Allow searching for variables in Quoted String" | SQL; Redis ?; Mongo ? | open, not built: There is no option to look for parameters inside quoted text |

### Files and saving

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SQL-59 | Open a `.sql` file in an editor tab | ⌘O; menu "File > Open..."; double-click a `.sql` file with the app as opener | all | open, partly: Command-O opens a .sql file in an editor tab but a .sql file opened from Finder is taken as a connection file and not opened in an editor |
| SQL-60 | Reopen a recent file | Menu "File > Open Recent" | all | open, not built: The Open Recent menu holds only Clear Menu; opened files are never added to it |
| SQL-61 | Save the editor text to a file | ⇧⌘S; menu "File > Save As..."; run button menu "Save SQL as..." | all | open, built |
| SQL-62 | Save the editor text as a saved query | Run button menu > "Add to Queries" | all | open, built |
| SQL-63 | Which editor tabs keep their text for next time: none, only the first one (default), or all | Editor settings button > "Auto Save SQL Query Tab" | all | open, not built: Editor tabs do not keep their text for next time and there is no setting for it |
| SQL-64 | Save query files automatically after running, formatting or closing the tab (setting), with a notice that explains it | Settings > Editor > "Automatically save queries while editing"; Queries tab + menu > "Settings > Auto save Queries" | all | open, not built: Query files are not saved automatically and there is no such setting or notice |
| SQL-65 | When the open file changed on disk, ask whether to load it again or to overwrite it | Prompt when the file changes outside the app | all | open, not built: A change of the open file on disk is not watched so nothing is asked |
| SQL-66 | When the open file was deleted on disk, ask whether to save it again | Prompt when the file is removed outside the app | all | open, not built: The removal of the open file on disk is not watched so nothing is asked |
| SQL-67 | Ask before closing an editor tab whose file has unsaved changes | Close the tab | all | open, built |

## Query results (RES)

The pane under the editor.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| RES-01 | Show the rows a statement returned in a grid | Result pane, segment "Data" | all | open, built |
| RES-02 | Show the message the statement produced, such as an error | Result pane, segment "Message" | all | open, built |
| RES-03 | Draw a chart from the result (see Extras) | Result pane, segment "Chart" | SQL | open, not built: There is no Chart segment and no chart code |
| RES-04 | Show the number of rows and how long the statement took, network time included | Result pane, status text | all | open, built |
| RES-05 | One result tab per statement when several statements run | Editor settings button > "Result view mode > Split results into Tabs" | all | open, built |
| RES-06 | Name result tabs Query 1, Query 2 and so on, or by a comment written before the statement (comment syntax ?) | Run several statements | all | open, partly: Result tabs are named Result 1 Result 2 and so on; a comment before the statement does not name the tab |
| RES-07 | Put all results into one tab when more than 100 statements run | Run more than 100 statements | all | open, not built: More than 100 statements still get one tab each |
| RES-08 | Show all results one under the other in a single list, each under its statement | Editor settings button > "Result view mode > Append all results in one Tab" | all | open, not built: There is no Result view mode and no append mode that lists all results in one tab |
| RES-09 | Keep a result tab when the next query runs | Pin button of the result tab | all | open, not built: Result tabs cannot be pinned; every run clears the results |
| RES-10 | Load the next block of rows when the row limit cut the result | Button "Load more" | all | open, not built: There is no Load more button; a cut result only says it was cut at the row limit |
| RES-11 | Search inside the result: any column or one column; contains, does not contain, has prefix, has suffix; match case | Magnifier button of the result pane > search bar | all | open, not built: The result pane has no search bar |
| RES-12 | Replace inside the result: one by one or all | Result search bar: "Replace", "All" | all | open, not built: There is no replace inside a result |
| RES-13 | Close the result search bar | Button "Done" | all | open, not built: There is no result search bar so no Done button |
| RES-14 | Export the current result | Result pane "Export..." > "Export Result"; right-click > "Export result..." | all | open, partly: A result can be exported only through the grid context menu item Export current page (CSV or JSON); there is no Export button in the result pane and no Export result item |
| RES-15 | Export the results of all tabs at once | Result pane "Export..." > "Export Results from All Tabs"; in append mode "Export All..." | all | open, not built: There is no export of the results of all tabs at once |
| RES-16 | Copy rows, as plain text, JSON, HTML, Markdown table, CSV, CSV with field names, or INSERT statements | Right-click > "Copy Rows" ⌘C, "Copy Rows As" | all | open, partly: Copy Rows and Copy Rows As work on a result except INSERT Statement which is refused for query results |
| RES-17 | Copy selected cells, in the same formats | Right-click > "Copy Selected Cells" ⇧⌘C, "Copy Selected Cells As" | all | open, partly: Copy Selected Cells and its formats work on a result except INSERT Statement which is refused for query results |
| RES-18 | Copy every value of the clicked column | Right-click > "Copy All Column Values" | all | open, built |
| RES-19 | Open Quick Look on a result cell | Right-click > "Quick Look Editor"; ⌘↩ | all | open, built |
| RES-20 | Edit result rows: set value, paste, duplicate, delete (conditions ?) | Right-click > "Set Value", "Paste", "Paste to Selected Cells", "Duplicate", "Delete" | SQL; Redis ?; Mongo ? | open, not built: A query result is read only: Set Value Paste Duplicate and Delete are disabled on it |
| RES-21 | Sort a result by clicking a column header ? | ? | all | open, built |
| RES-22 | Show line numbers in results (setting) | Settings > Table > "Show line numbers in query results" | all | open, not built: There is no line number column in results and no such setting |
| RES-23 | Show the selected result row in the row detail sidebar ? | Space ? | all | open, not built: The row detail sidebar reads only the grid of a table tab so it shows nothing for a result row |

## Import and export (IMEX)

Windows are quoted from the export and import wizard nibs.

### Export several tables

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| IMEX-01 | Open the export window for the selected tables | Menu "File > Export > Export Tables..."; ⇧⌘E; item list context menu | SQL; Redis ?; Mongo ? | open, built |
| IMEX-02 | Tick which items are exported in a list of all items | Export window, list "Items" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-03 | Per item, choose what goes into the file: structure, a drop statement, data (for which formats ?) | Export window, columns "Structure", "Drop", "Data" | SQL; Redis ?; Mongo ? | open, not built: The export window has no Structure Drop and Data columns; only rows are written |
| IMEX-04 | Choose the format: CSV, JSON, SQL or Excel | Export window, tabs "CSV", "JSON", "SQL", "EXCEL" | SQL; Redis ?; Mongo ? | open, partly: CSV JSON and SQL are there; Excel is missing |
| IMEX-05 | CSV: field delimiter comma, semicolon, tab or a custom one | CSV tab, popup "Delimiter" with "Custom delimiter..." | SQL; Redis ?; Mongo ? | open, built |
| IMEX-06 | CSV: quote character double quote, single quote, space, or quote only when needed | CSV tab, popup "Swap" | SQL; Redis ?; Mongo ? | open, partly: Double quote single quote and quote if needed are there; the space quote is missing |
| IMEX-07 | CSV: line break LF, CRLF or CR | CSV tab, popup "Line break" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-08 | CSV: decimal mark point or comma | CSV tab, popup "Decimal" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-09 | CSV: write NULL as an empty field | CSV tab, checkbox "Convert NULL to EMPTY" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-10 | CSV: turn line breaks inside values into spaces | CSV tab, checkbox "Convert line break to space" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-11 | CSV: write the field names as the first line | CSV tab, checkbox "Put field names in the first row" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-12 | CSV: refuse the same character as delimiter and as decimal mark | Message on "Export..." | SQL; Redis ?; Mongo ? | open, built |
| IMEX-13 | JSON and Excel export (options and output shape ?) | Tabs "JSON" and "EXCEL" | SQL; Redis ?; Mongo ? | open, partly: JSON export is there (one array of objects); Excel export is missing |
| IMEX-14 | SQL: compress the file with gzip | SQL tab, checkbox "Compress the file using Gzip" | SQL | open, not built: There is no gzip option for a SQL export |
| IMEX-15 | SQL: start the file with a comment block that names the database and the time | Exported `.sql` file | SQL | open, built |
| IMEX-16 | Set the file name from a pattern | Export window, "File name:" and button "Customize" | SQL; Redis ?; Mongo ? | open, not built: The file name is fixed (table or database name); there is no pattern field and no Customize button in the export windows |
| IMEX-17 | File name pattern window: build the name from tokens (connection name, database name, schema name, table name, tag, year, month, month as a word, day, hour, minute, second) and separators (hyphen, underscore, slash, space) | Window "Customize file name": "Patterns", "Available patterns", preview, "OK" | SQL; Redis ?; Mongo ? | open, not built: There is no Customize file name window with tokens |
| IMEX-18 | Start the export, or leave the window | Buttons "Export..." and "Cancel" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-19 | Say so when no table is ticked | Message on "Export..." | SQL; Redis ?; Mongo ? | open, built |
| IMEX-20 | Run the export in the background and show its progress under the toolbar bell | Toolbar bell | SQL; Redis ?; Mongo ? | open, built |
| IMEX-21 | When the export is done, offer to open its folder; the offer can be turned off | Popup after export with "Open containing folder" and "Don't show this again"; Settings > Table | SQL; Redis ?; Mongo ? | open, partly: The export window offers Open containing folder when done but there is no Don't show this again and no setting to turn the offer off |
| IMEX-22 | Say so when an export stopped before the end | Notice after a failed export | SQL; Redis ?; Mongo ? | open, built |

### Export one table, a result or a filter

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| IMEX-23 | Export the current table with a choice of fields | Menu "File > Export > Export this Table with Column Selection..."; field "Select fields to export" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-24 | One-table SQL export: add a drop statement, the table structure, the table content | SQL tab: "Drop table if exists", "Include table structure", "Include table content" | SQL | open, not built: The one-table SQL export writes only INSERT statements; there are no options for drop table and table structure |
| IMEX-25 | Tell the user that a SQL export does not cover every database feature and that a backup does | SQL tab, note | SQL | open, built |
| IMEX-26 | Export a query result with a choice of fields | Result pane "Export..." > "Export Result"; window "Export result" | SQL; Redis ?; Mongo ? | open, partly: A result is exported with a choice of fields only through the grid context menu item Export current page; there is no Export button in the result pane and the window is not titled Export result |
| IMEX-27 | Export the results of all result tabs | Result pane "Export..." > "Export Results from All Tabs"; window "Export multiple results" | SQL; Redis ?; Mongo ? | open, not built: There is no export of the results of all result tabs |
| IMEX-28 | Export the rows that match the current filter; the window shows the condition | Filter bar button "Export"; window "Export filter result" with "Conditions" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-29 | Export the rows of the current page | Grid context menu > "Export current page..." | SQL; Redis ?; Mongo ? | open, built |
| IMEX-30 | The same format tabs and CSV options in each of these windows | Export windows | SQL; Redis ?; Mongo ? | open, built |

### Import CSV

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| IMEX-31 | Pick a CSV file and open the import wizard; the title shows the file name and size | Menu "File > Import > From CSV..."; item list and grid context menus | SQL; Redis ?; Mongo ? | open, built |
| IMEX-32 | Choose the target table | Wizard popup "Table" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-33 | Create a new table from the file: detect the column types, or make every column text (how the table is named ?) | Wizard checkbox "Create new table" | SQL; Redis ?; Mongo ? | open, partly: Create new table detects the column types but there is no choice to make every column text |
| IMEX-34 | Delimiter: comma, semicolon, tab or custom | Wizard popup "Delimiter" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-35 | Quote: double quote, single quote, space or custom | Wizard popup "Quote" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-36 | File encoding: UTF-8, Windows CP1252 or Mac OS Roman | Wizard popup "Encoding" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-37 | Treat the first line as the header | Wizard checkbox "First line is header" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-38 | Match file columns to table columns by name and order, by name, or by order; name matching with or without regard to case | Wizard matching popup (five entries) | SQL; Redis ?; Mongo ? | open, built |
| IMEX-39 | Change the target of each file column by hand, or skip a column | Wizard mapping list; entry "Do not import" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-40 | Show a status text about the column matching | Wizard status text | SQL; Redis ?; Mongo ? | open, built |
| IMEX-41 | Preview the first 100 rows of the file | Wizard preview grid | SQL; Redis ?; Mongo ? | open, built |
| IMEX-42 | On a duplicate key: stop, replace the row, or update it | Wizard popup "Insert option": "STOP ON ERROR", "REPLACE", "UPDATE ON DUPLICATE" | PG, MySQL (REPLACE: MySQL only); SQLite ? | open, built |
| IMEX-43 | Start the import, or leave the wizard | Buttons "Import" and "Cancel" | SQL; Redis ?; Mongo ? | open, built |
| IMEX-44 | Run the import in the background with progress under the toolbar bell | Toolbar bell | SQL; Redis ?; Mongo ? | open, built |
| IMEX-45 | Say so when the file ends in the middle of a row and point to the encoding | Error message | SQL; Redis ?; Mongo ? | open, built |

### Import JSON

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| IMEX-46 | Pick a JSON file and open the import wizard | Menu "File > Import > From JSON..."; item list and grid context menus | SQL; Redis ?; Mongo ? | open, built |
| IMEX-47 | The same choices as the CSV wizard except delimiter, quote and header: table or new table, encoding, matching, mapping, insert option, preview of the first 100 rows | JSON import wizard | SQL; Redis ?; Mongo ? | open, built |

### Import SQL dump

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| IMEX-48 | Pick a SQL file and open the import wizard; the title shows the file name and size | Menu "File > Import > From SQL Dump..."; item list and grid context menus | SQL | open, built |
| IMEX-49 | File encoding: UTF-8, Windows CP1252 or Mac OS Roman | Wizard popup "Encoding" | SQL | open, built |
| IMEX-50 | Preview the first 100,000 characters of the file | Wizard text view | SQL | open, built |
| IMEX-51 | Go on after a failing statement instead of stopping | Wizard checkbox "Ignore errors and continue" | SQL | open, built |
| IMEX-52 | Start the import, or leave the wizard | Buttons "Import" and "Cancel" | SQL | open, built |
| IMEX-53 | Say so when the import finished with errors | Alert after the import | SQL | open, built |
| IMEX-54 | When the file cannot be read in the chosen encoding, say so and point to the restore function for dump tool files | Error message | SQL | open, built |
| IMEX-55 | Say that client meta commands of the command line tool are not supported in a dump | Error message | PG | open, built |
| IMEX-56 | Say so when a statement is larger than the server accepts | Error message | MySQL | open, not built: There is no message of its own for a statement larger than the server accepts; only the server's error text is shown |

## Backup and restore (BAK)

The legacy windows that run the dump and restore tools shipped inside the app. Sync Database and scheduled backups are under Extras.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| BAK-01 | Open the backup window | Menu "Tools > Backup database (Legacy)..."; welcome window "Sync database" button; Open Anything command (menu place ?) | PG, MySQL | open, built |
| BAK-02 | Backup: pick the connection in a list with a search field | Backup window, left list | PG, MySQL | open, built |
| BAK-03 | Backup: pick the database in a list with a search field | Backup window, middle list | PG, MySQL | open, built |
| BAK-04 | Backup: choose the version of the dump tool | Backup window, popup "Choose version" | PG, MySQL | open, built |
| BAK-05 | Backup: add command line options of the dump tool as tokens (full option list ?) | Backup window, options field and menu "Add option..." | PG, MySQL | open, built |
| BAK-06 | Backup: compress the file with gzip | Backup window, checkbox "Compress file using Gzip" | PG, MySQL | open, built |
| BAK-07 | Backup: advise the custom format instead of gzip where the tool has one | Message in the backup window | PG | open, built |
| BAK-08 | Backup: set the file name from a pattern | Backup window, "File name:" and "Customize" | PG, MySQL | open, partly: The file name pattern is a text field with four parts (database connection date time); there is no Customize button or window |
| BAK-09 | Backup: start it (what follows ?) | Button "Start backup..." | PG, MySQL | open, built |
| BAK-10 | Open the restore window | Menu "Tools > Restore database (Legacy)..."; welcome window "Sync database" button; Open Anything command (menu place ?) | PG, MySQL | open, built |
| BAK-11 | Restore: pick the connection and the target database, each with a search field | Restore window, lists | PG, MySQL | open, built |
| BAK-12 | Restore: create a new database as the target | Restore window, button "New database" | PG, MySQL | open, built |
| BAK-13 | Restore: choose the version of the restore tool | Restore window, popup "Choose version" | PG, MySQL | open, built |
| BAK-14 | Restore: add command line options as tokens (full option list ?) | Restore window, options field and menu "Add option..." | PG, MySQL | open, built |
| BAK-15 | Restore: start it and pick the dump file (what follows ?) | Button "Start restore..." | PG, MySQL | open, built |
| BAK-16 | Ship the dump and restore tools for the supported server versions inside the app | App bundle | PG, MySQL | open, not built: The dump and restore tools are not in the app; they are looked for in Homebrew and system folders of the Mac |

## Users and privileges (USER)

One window per engine, opened for the connection in front.

### PostgreSQL

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| USER-01 | Open user management | Menu "Tools > User Management"; optional toolbar item "User"; Open Anything command | PG | open, built |
| USER-02 | List the roles of the server | User window, left list | PG | open, built |
| USER-03 | Add a role | User window, right-click the list > "New" | PG | open, built |
| USER-04 | Delete a role | User window, right-click > "Delete" | PG | open, built |
| USER-05 | Show a hint when no role is selected | User window, right side | PG | open, built |
| USER-06 | Set the name and the password of a role | Tab "General": "Username", "Password" | PG | open, built |
| USER-07 | Role may create databases | Tab "Global Privileges": "Can create databases" | PG | open, built |
| USER-08 | Role is a superuser | Tab "Global Privileges": "User is a superuser" | PG | open, built |
| USER-09 | Role may start streaming replication and switch backup mode | Tab "Global Privileges": checkbox about streaming replication | PG | open, built |
| USER-10 | Role bypasses row level security | Tab "Global Privileges": "User bypasses every row level security policy" | PG | open, built |
| USER-11 | Grant and revoke privileges on tables by moving them between an available list and a granted list (exact steps ?) | Tab "Table Privileges": "Available Privileges", "Granted Privileges" | PG | open, built |
| USER-12 | Apply all changes, or close without applying | Buttons "Apply" and "Cancel" | PG | open, built |

### MySQL and MariaDB

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| USER-13 | Open user management | Menu "Tools > User Management"; optional toolbar item "User"; Open Anything command | MySQL | open, built |
| USER-14 | List the users, each with its host entries | User window, left list | MySQL | open, built |
| USER-15 | Find a user | Field "Search for users..." | MySQL | open, built |
| USER-16 | Add a user or a host entry | User window, right-click the list > "New" | MySQL | open, built |
| USER-17 | Delete a user or a host entry | User window, right-click > "Delete" | MySQL | open, built |
| USER-18 | Set the name, the host and the password | Tab "General": "Username", "Domain", "Password" | MySQL | open, built |
| USER-19 | Global privileges on databases and tables: Alter, Create, Delete, Drop, Index, Insert, References, Select, Trigger, Update | Tab "Global Privileges", group "Database and Tables" | MySQL | open, built |
| USER-20 | Global privileges on views and procedures: Alter routine, Create routine, Create view, Execute, Show view | Tab "Global Privileges", group "Views and Procedures" | MySQL | open, built |
| USER-21 | Global replication privileges: Replication client, Replication slave | Tab "Global Privileges", group "Replication" | MySQL | open, built |
| USER-22 | Global admin privileges: Create tablespace, Create temp table, Create users, Event, File, Grant, Lock tables, Process, Reload, Show databases, Shutdown, Super | Tab "Global Privileges", group "Admin" | MySQL | open, built |
| USER-23 | Tick or clear all global privileges at once | Tab "Global Privileges": "Check all", "Uncheck all" | MySQL | open, built |
| USER-24 | Grant and revoke privileges per database (exact steps ?) | Tab "Database Privileges": "Databases", "Available Privileges", "Granted Privileges" | MySQL | open, built |
| USER-25 | Resource limits: maximum connections, questions and updates | Tab "Resource": "Max connections", "Max questions", "Max updates" | MySQL | open, built |
| USER-26 | Apply all changes, or close without applying | Buttons "Apply" and "Cancel" | MySQL | open, built |

## Process list (PROC)

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PROC-01 | Open a sheet titled "Running queries" that lists what the server is doing | Menu "Tools > Process List"; ⌘.; Open Anything command "Cancel Running Queries"; cancel button of the editor | PG, MySQL | open, partly: Tools > Process List and Command . open it but Open Anything names it Process List and the editor's cancel button cancels the query without the sheet |
| PROC-02 | Show the processes in a grid (columns per engine ?) | Process list sheet | PG, MySQL | open, built |
| PROC-03 | Narrow the list to one database, with a search field for the database list | Process list sheet, left list | MySQL; PG ? | open, built |
| PROC-04 | Load the list again | Button "Refresh" | PG, MySQL | open, built |
| PROC-05 | Stop the selected processes | Button "Kill" | PG, MySQL | open, built |
| PROC-06 | Close the sheet | Button "Dismiss"; Esc | PG, MySQL | open, built |
| PROC-07 | Quick Look on a process row | Right-click > "Quick Look Editor"; ⌘↩ | PG, MySQL | open, not built: A process row has no Quick Look |
| PROC-08 | Copy rows and cells in the usual formats; copy a whole column | Right-click > "Copy Rows", "Copy Rows As", "Copy Selected Cells", "Copy Selected Cells As", "Copy All Column Values" | PG, MySQL | open, partly: The row menu has only Copy Query and Copy Row and no formats or cells or column copy |
| PROC-09 | Export the listed rows | Right-click > "Export current page..." | PG, MySQL | open, not built: The process rows cannot be exported |

## Safe mode and alert mode (SAFE)

Five levels per connection. The level names are quoted from the toolbar menu.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SAFE-01 | Level "Silent Mode": send everything without asking (default) | Connection form popup "Safe Mode"; toolbar "Safe Mode" menu | all | open, built |
| SAFE-02 | Level "Alert Mode 1": show the statements and ask before anything is sent | Same two places | all | open, built |
| SAFE-03 | Level "Alert Mode 2": the same, but SELECT, EXPLAIN and SHOW go through without asking | Same two places | all | open, built |
| SAFE-04 | Level "Safe Mode 1": ask for the password before anything is sent (password prompt per driver ?) | Same two places | PG, MySQL; SQLite ?; Redis ?; Mongo ? | open, built |
| SAFE-05 | Level "Safe Mode 2": the same, but SELECT, EXPLAIN and SHOW go through without asking | Same two places | PG, MySQL; SQLite ?; Redis ?; Mongo ? | open, built |
| SAFE-06 | Show the current level on the toolbar button | Toolbar "Safe Mode" button | all | open, partly: The toolbar button always reads Safe Mode and the level shows only as the check mark in its menu |
| SAFE-07 | Change the level of the open connection | Toolbar "Safe Mode" menu | all | open, built |
| SAFE-08 | Ask for the password before the level is lowered from a safe mode | Toolbar "Safe Mode" menu while a safe mode is on | PG, MySQL; SQLite ?; Redis ?; Mongo ? | open, built |
| SAFE-09 | Alert window: title that alert mode is on, the statements in a read-only viewer, send or cancel | Window with "Send" and "Cancel" | all | open, built |
| SAFE-10 | Safe window: title that safe mode is on, the statements in a read-only viewer, password entry, send or cancel | Window with "Send" and "Cancel" | PG, MySQL; SQLite ?; Redis ?; Mongo ? | open, built |
| SAFE-11 | Safe window: unlock with Touch ID instead of typing the password, when the setting is on | Safe window; Settings > Security > "Unlock Safe Mode with Touch ID" | PG, MySQL; SQLite ?; Redis ?; Mongo ? | open, not built: There is no Touch ID unlock and no setting for it |
| SAFE-12 | Safe window: tell the user that Touch ID can be turned on in the settings | Safe window hint | PG, MySQL; SQLite ?; Redis ?; Mongo ? | open, not built: The safe window has no hint about Touch ID |
| SAFE-13 | Ask in the same way before a commit of grid or structure changes | ⌘S while a level other than Silent Mode is on | all | open, built |
| SAFE-14 | Which other actions ask (imports, deleting objects, reloads) ? | ? | all | open, unsure: The row does not say which actions and here imports and item delete or truncate or clone and definitions and database create or drop and Kill ask while a reload does not |
| SAFE-15 | Default level for new connections | Settings > Security > "Default Safe Mode for new connection" | all | open, built |
| SAFE-16 | Warn before an UPDATE or DELETE that has no WHERE part, with a text that says what it would change | Sheet before the statement is sent; Settings > Security > "Warn before UPDATE or DELETE without WHERE" | SQL | open, built |
| SAFE-17 | In Silent Mode, say that the warning comes from that setting | Text in the warning sheet | SQL | open, partly: The warning shows in Silent Mode but its text does not say that it comes from the setting |

## Redis screens (REDIS)

Redis and Valkey. The connection form is in CONN. Most rows here carry a question mark: the app has no docs page for Redis, so only the driver commands and the page about the Json and Tree views could be used.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| REDIS-01 | Choose one of the numbered databases of the server (where, and how they are listed ?) | ⌘K ? | Redis | open, built |
| REDIS-02 | Show how many keys each database holds ? | ? | Redis | open, built |
| REDIS-03 | What the item list shows for a Redis database (keys, key groups by prefix, or one entry) ? | ? | Redis | open, built |
| REDIS-04 | List keys in a grid with the columns key, value, type and ttl (order and look ?) | Open the database ? | Redis | open, built |
| REDIS-05 | Load keys step by step with the scan command instead of all at once (page size and paging controls ?) | Grid paging ? | Redis | open, built |
| REDIS-06 | Find keys by a match pattern (which filter operators ?) | Filter bar ? | Redis | open, built |
| REDIS-07 | Read a string key | Grid ? | Redis | open, built |
| REDIS-08 | Read a list key with its elements | Grid ? | Redis | open, built |
| REDIS-09 | Read a set key with its members | Grid ? | Redis | open, built |
| REDIS-10 | Read a sorted set key with members and scores | Grid ? | Redis | open, built |
| REDIS-11 | Read a hash key with its fields | Grid ? | Redis | open, built |
| REDIS-12 | Read a stream key with its entries | Grid ? | Redis | open, built |
| REDIS-13 | Read a JSON key (RedisJSON type) | Grid ? | Redis | open, built |
| REDIS-14 | Switch a table tab between the views Data, Json and Tree | Bottom bar: "Json" and "Tree" next to "Data" | Redis | open, not built: The bottom bar has only Data Structure and Index; there are no Json and Tree views of a tab |
| REDIS-15 | Json and Tree views of a key (see the Json and Tree rows in MONGO) | Bottom bar "Json", "Tree" | Redis | open, not built: There are no Json and Tree views of a key (only Quick Look shows one cell as a tree) |
| REDIS-16 | Structure and Index views of a Redis table tab (shown at all ?) | ? | Redis | open, not built: Redis has no structure reader so the Structure and Index segments show but are disabled |
| REDIS-17 | Change the value of a string key (steps ?) | ? | Redis | open, built |
| REDIS-18 | Change or add fields of a hash (steps ?) | ? | Redis | open, built |
| REDIS-19 | Change an element of a list; add elements at the head, at the tail or next to another element (steps ?) | ? | Redis | open, built |
| REDIS-20 | Add a member to a set (steps ?) | ? | Redis | open, built |
| REDIS-21 | Change a JSON value (steps ?) | ? | Redis | open, built |
| REDIS-22 | Change sorted sets and streams ? | ? | Redis | open, partly: Sorted sets can be changed through the value cell; changing a stream is refused with a pointer to XADD and XDEL in a query tab |
| REDIS-23 | Set the time to live of a key, and remove it so the key never expires (steps ?) | ttl cell ? | Redis | open, built |
| REDIS-24 | Rename a key; refuse when the new name already exists (steps ?) | key cell ? | Redis | open, built |
| REDIS-25 | Delete keys (steps ?) | Delete key or context menu ? | Redis | open, built |
| REDIS-26 | Add a new key (steps, and how its type is chosen ?) | "+ Row" ? | Redis | open, built |
| REDIS-27 | Keep changes pending and send them on commit, as for SQL tables ? | ⌘S ? | Redis | open, built |
| REDIS-28 | Run Redis commands in the editor and show the reply (reply layout ?) | ⌘E, then ⌘↩ ? | Redis | open, built |
| REDIS-29 | Name the client connection after the app on the server | Automatic at connect | Redis | open, not built: No CLIENT SETNAME is sent at connect |

## MongoDB screens (MONGO)

The connection form is in CONN. The Json and Tree views are documented; the rest of the MongoDB screens is not.

### Browsing and managing

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MONGO-01 | List the collections of the database in the item list (sections and other objects ?) | Left sidebar > "Items" ? | Mongo | open, built |
| MONGO-02 | List and switch databases ? | ⌘K ? | Mongo | open, built |
| MONGO-03 | Show documents in a grid, one column per top level field (how nested values and missing fields look ?) | Bottom bar "Data" ? | Mongo | open, built |
| MONGO-04 | Switch a collection tab between the views Data, Json and Tree | Bottom bar: "Json" and "Tree" next to "Data" | Mongo | open, not built: The bottom bar has no Json and Tree views |
| MONGO-05 | Filter documents (which operators ?) | Filter bar ? | Mongo | open, built |
| MONGO-06 | Create, rename and drop a collection (steps ?) | Item list ? | Mongo | open, partly: Collections are created renamed and dropped only by shell statements in the editor; the item list has no such commands for MongoDB |
| MONGO-07 | Create and drop a database ? | ⌘K ? | Mongo | open, partly: db.dropDatabase() runs in the editor; the database picker cannot create or drop a MongoDB database |
| MONGO-08 | List, create and drop indexes of a collection (which view ?) | Segment "Index" ? | Mongo | open, partly: Indexes are listed created and dropped only by shell statements (getIndexes createIndex dropIndex); there is no Index view for a collection |
| MONGO-09 | Structure view of a collection ? | Segment "Structure" ? | Mongo | open, not built: A collection has no Structure view; the segment is disabled |
| MONGO-10 | Tell the user to switch the dialect when the server is older than 4.2 | Error message at connect | Mongo | open, not built: There is no message about switching the dialect for a server older than 4.2 |

### Json and Tree views

The docs describe these two views for MongoDB and Redis together (and for two engines that are out of scope).

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MONGO-11 | Json view: one numbered box per document or row, with its content as JSON text | Bottom bar "Json" | Mongo, Redis | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-12 | Json view: fold and unfold parts of the text | Json view | Mongo, Redis | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-13 | Json view: edit the text; the row is updated about a second after typing stops and then waits for commit | Type in a box; ⌘S commits | Mongo, Redis | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-14 | Json view: mark a box whose text is not valid JSON by a red number, and do not keep the change until it is fixed | Json view | Mongo, Redis | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-15 | Json view: add an empty document and put the caret in it (on Redis ?) | Bottom bar "+ Row" | Mongo; Redis ? | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-16 | Json view: delete the selected documents (on Redis ?) | Delete key; right-click > "Delete" | Mongo; Redis ? | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-17 | Json view: copy the selected documents as a JSON array | ⌘C | Mongo, Redis | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-18 | Tree view: show each document or row as a tree that opens and closes | Bottom bar "Tree" | Mongo, Redis | open, not built: There is no Tree view of a collection or key tab |
| MONGO-19 | Tree view: edit the selected value in the right sidebar | Select a value, edit in the sidebar | Mongo, Redis | open, not built: There is no Tree view of a collection or key tab |
| MONGO-20 | Tree view: open or close all nodes | Button left of the search field: "Expand All" / "Collapse All" | Mongo, Redis | open, not built: There is no Tree view of a collection or key tab |
| MONGO-21 | Tree view: delete a node (on Redis ?) | Delete key; right-click > "Delete" | Mongo; Redis ? | open, not built: There is no Tree view of a collection or key tab |
| MONGO-22 | Json and Tree views: find a key or a value; the Tree view opens the nodes that match | Field "Search for key or value..."; ⌘F | Mongo, Redis | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-23 | Json and Tree views: add and remove keys of a document | Edit the text or the tree | Mongo | open, not built: There is no Json view and no Tree view of a collection or key tab |
| MONGO-24 | Json and Tree views: refuse adding or removing a key, with a message | Edit the text or the tree | Redis | open, not built: There is no Json view and no Tree view of a collection or key tab |

### Editor

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| MONGO-25 | Choose the editor syntax: shell style JavaScript or a command document | Syntax menu under the editor: "Mongo Shell (Javascript)", "Mongo Command" | Mongo | open, partly: Both syntaxes are accepted (text starting with a brace is a command document) but there is no syntax menu under the editor |
| MONGO-26 | Run a command document (input form and result layout ?) | Syntax "Mongo Command", then ⌘↩ | Mongo | open, built |
| MONGO-27 | Suggest collection names and shell methods while typing | Type in the editor | Mongo | open, not built: Suggestions are off when the editor is not SQL |
| MONGO-28 | Shell: read with find, findOne, aggregate, count, distinct, estimatedDocumentCount ? | Editor, shell syntax | Mongo | open, built |
| MONGO-29 | Shell: cursor helpers sort, limit, skip, hint, pretty, explain ? | Editor, shell syntax | Mongo | open, partly: sort limit skip and pretty are handled; hint and explain are refused as not known |
| MONGO-30 | Shell: write with updateOne, updateMany, replaceOne, deleteOne, deleteMany, bulkWrite ? | Editor, shell syntax | Mongo | open, partly: updateOne updateMany replaceOne deleteOne and deleteMany are handled; bulkWrite is not |
| MONGO-31 | Shell: manage with createCollection, renameCollection, createIndexes, dropIndexes, dropDatabase, createUser, dropUser ? | Editor, shell syntax | Mongo | open, partly: createCollection renameCollection createIndex dropIndex and dropDatabase are handled; createIndexes dropIndexes createUser and dropUser are not |
| MONGO-32 | Shell: helpers use, show, print, printjson, version ? | Editor, shell syntax | Mongo | open, partly: show and db.version() work; use is refused with a pointer to Command-K; print and printjson are not known |
| MONGO-33 | Shell: value constructors ObjectId, ISODate, NumberLong, NumberInt, NumberDecimal, UUID, BinData, Timestamp ? | Editor, shell syntax | Mongo | open, built |
| MONGO-34 | Show the result of a query in the result pane (grid, JSON, or both ?) | Result pane | Mongo | open, built |

## Appearance and themes (THEME)

How TablePlus lets the user change its look. TableGlass has its own look, so these rows are about the functions, not the pixels.

### Choosing a theme

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| THEME-01 | Follow the macOS light or dark appearance automatically | Theme menu > "Auto"; Settings > Fonts & Themes | all | open, partly: Windows always follow macOS light or dark, with one light and one dark style; there is no Auto entry because it cannot be turned off |
| THEME-02 | Use the plain system light or dark theme | Theme menu > "Light", "Dark" | all | open, not built: Nothing forces light or dark against macOS (outside a debug launch flag), and there is no plain system theme |
| THEME-03 | Use one of the built-in themes: Silver Dark, Jade Dark, Polaris Dark, Sunset Dark, Sunset Light | Theme menu; Settings > Fonts & Themes | all | open, partly: Ten own built-in styles are in the Theme menu and in Settings; the five named themes are not among them |
| THEME-04 | Use a theme that was imported from a file or a Git repository | Theme menu > "More themes"; Settings > Fonts & Themes | all | open, not built: No theme import |
| THEME-05 | Exact content and order of the Theme menu and of the theme list ? | ? | all | open, unsure: The reference content is not known; TableGlass's Theme menu lists five light styles, five dark styles and Theme Settings |
| THEME-06 | Choose which theme Auto uses for light and which for dark | Settings > Fonts & Themes, right-click a theme > "Make default (for Auto theme)" | all | open, built |
| THEME-07 | Open the theme settings from the menu bar | Menu "Theme > Theme Settings" | all | open, partly: Theme > Theme Settings opens Preferences, but on the pane shown last, not on Fonts & Themes |
| THEME-08 | Give one connection its own theme (choices and storage ?) | Connection info popover, popup "Theme" | all | open, built |
| THEME-09 | Give each connection a status colour that tints its status area | Connection form; connection info popover | all | open, built |

### Managing themes

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| THEME-10 | Duplicate a theme to make a custom one (name and base theme ?) | Settings > Fonts & Themes, right-click a theme > "Duplicate" | all | open, not built: No custom themes, so no Duplicate |
| THEME-11 | Delete a custom theme | Right-click a theme > "Delete" | all | open, not built: No custom themes |
| THEME-12 | Export one theme to a file | Right-click a theme > "Export this theme" | all | open, not built: No theme export |
| THEME-13 | Export all themes; each becomes its own JSON file in a themes folder | Right-click a theme > "Export all themes" | all | open, not built: No theme export |
| THEME-14 | Import themes from a file or a folder | Button "Add theme…" > "File or folder…"; right-click > "Import themes…"; menu "Theme > Import themes from file or folder…" | all | open, not built: No theme import |
| THEME-15 | Read a theme file in JSON with a name, a base theme, a version, an author and a list of colours | Theme file | all | open, not built: No theme files are read |
| THEME-16 | Install the themes of a Git repository: URL and what to pull (default branch, a branch, a tag) | Button "Add theme…" > "Git…"; menu "Theme > Import theme from Git…"; sheet with "Git repository", "Pull from", "Install", "Cancel" | all | open, not built: No Git install of themes |
| THEME-17 | Show progress while the repository is cloned, and allow cancelling | Git sheet | all | open, not built: No Git install of themes |
| THEME-18 | Say what went wrong when the repository cannot be used (no Git installed, bad URL, bad branch or tag, time-out, local changes, no upstream) | Message in the Git sheet or the pane | all | open, not built: No Git install of themes |
| THEME-19 | Show a repository as its own section with buttons to update, to show information and to delete | Settings > Fonts & Themes, repository row | all | open, not built: No theme repositories |
| THEME-20 | Show whether an update of a repository is available | Repository row | all | open, not built: No theme repositories |
| THEME-21 | Update a repository | Repository row, update button | all | open, not built: No theme repositories |
| THEME-22 | Repository information: where it comes from, the author, a button to open its page, and what to pull (default branch, branch, tag, or a pinned revision) | Repository row, info button > "Repository", "Author", "Visit", "Pull from", "Apply & Update" | all | open, not built: No theme repositories |
| THEME-23 | Delete a repository with all its themes (it goes to the Trash), after a confirmation | Repository row, delete button | all | open, not built: No theme repositories |
| THEME-24 | Put the colours of the system, built-in and Git themes, the Auto defaults and all fonts and spacing back to their defaults; custom themes keep their colours | Button "Restore Defaults", then confirm | all | open, partly: Reset to standard puts back the two styles, opacity and blur; there are no theme colours, fonts or spacing to restore, and no confirmation |

### Fonts

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| THEME-25 | SQL editor font: the default monospaced system font or any installed font | Settings > Fonts & Themes, tab "SQL Editor", popup "Font" | all | open, not built: The editor font cannot be chosen; only its size |
| THEME-26 | SQL editor font size (range ?) | Tab "SQL Editor", size field and stepper | all | open, built |
| THEME-27 | SQL editor line height (range ?) | Tab "SQL Editor", "Line Height" | all | open, not built: No line height setting |
| THEME-28 | Preview of the editor look with sample queries | Tab "SQL Editor", sample text | all | open, not built: No preview of the editor in Settings |
| THEME-29 | Data table font and font size (range ?) | Tab "Data Table", popup "Font", size field | all | open, not built: No data table font or font size setting |
| THEME-30 | Data table row padding (range ?) | Tab "Data Table", "Padding" | all | open, not built: No row padding setting |
| THEME-31 | Left sidebar font, font size and row padding (range ?) | Fonts & Themes, group "Left Sidebar": "Font", size, "Padding" | all | open, not built: No sidebar font, size or padding setting |

### Colours

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| THEME-32 | Change any colour of the current theme: a colour well, a hex value that can be typed, and a reset per colour | Colour list in each tab: swatch, hex button, "Reset" | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-33 | Editor colours: Comment text, Number text, Single quoted text, Double quoted text, Backtick quoted text, Bracket quoted text, Keyword text, Identifier text, Function text, Default editor text, JSON key text | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-34 | Editor colours: Current query background, Selection background, Error background, Matching bracket background, Invisible characters | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-35 | Grid colours: Grid & Ruler Separator, Odd row background, Even row background, Row numbers and handles, Column header background, Column header text | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-36 | Grid colours: Default cell text, Placeholder text, Dropdown text, Date and time text, Foreign key text, Icon cell text, Row detail text, Inactive selection text, Cell arrows and chevrons | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-37 | Grid colours: Cell selection border, Cell selection background, Deleted content background, Modified content background, Inserted content background | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-38 | Application colours: Window background, Content background, Sidebar background, Section separator, Control border, Control background, Welcome button background | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-39 | Application colours: Valid input background, Invalid input background, Success notification, Warning notification, Error notification, Command log text, Query message text, Search result count | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-40 | Application colour: Plugin update text | Fonts & Themes, colour lists | all | left out (plugin system) |
| THEME-41 | Application colours: Status border, Default status background, Error status background, Disconnected background, Reconnecting background | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-42 | Application colours: Selected tab background, Selected background (window inactive), Tab background, Tab hover background, Selected text (bar inactive), Selected text (window inactive), Unselected tab text, Tab button hover background | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-43 | The five preset status colours: Connection color 1 to 5 | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-44 | Chart colours 1 to 5 (see Extras) | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-45 | Map colours: Geometry outline, Polygon fill 1 to 3 | Fonts & Themes, colour lists | all | open, not built: The colours of a style are fixed in code; no colour can be changed |
| THEME-46 | In which tab each colour is listed ? | ? | all | open, not built: There are no colour lists |

## Preferences (PREF)

The settings window (⌘,). Panes: General, Table, Editor, Fonts & Themes, Security, Connections, Keymap, AI Agent, MCP, License, About. Fonts & Themes is in THEME, the passcode part of Security is in SEC.

### Window

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-01 | Open the settings window | ⌘,; application menu; Open Anything command "Settings" | all | open, built |
| PREF-02 | Switch between the panes | Pane list of the settings window | all | open, built |
| PREF-03 | Find a setting by typing; show a text when nothing matches | Search field of the settings window | all | open, built |
| PREF-04 | Order and grouping of the options inside each pane ? | ? | all | open, unsure: The row itself is an open question about the reference app; there is nothing to compare against |

### General

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-05 | Reopen the workspaces that were open when the app was closed | General > "Reopen closed workspaces at startup" | all | open, not built: No setting or code to reopen workspaces at startup |
| PREF-06 | What ⌘T opens: a SQL editor tab or an empty tab | General > "Command + T to open": "SQL Query Editor tab", "Empty tab" | all | open, built |
| PREF-07 | App language: follow the system; a button explains how to change it in the macOS settings (see Extras) | General > "Language", "Change Language..." | all | open, not built: No Language setting or Change Language button |
| PREF-08 | Send crash reports, on or off (see Extras) | General > "Report crashes" | all | open, not built: No Report crashes setting |
| PREF-09 | Default CSV delimiter | General > "CSV default" > "Delimiter" | all | open, not built: No default CSV delimiter setting in Preferences |
| PREF-10 | Default CSV quote character | General > "CSV default" > "Swap" | all | open, not built: No default CSV quote setting in Preferences |
| PREF-11 | Default CSV line break | General > "CSV default" > "Line break" | all | open, not built: No default CSV line break setting in Preferences |
| PREF-12 | Default CSV decimal mark | General > "CSV default" > "Decimal" | all | open, not built: No default CSV decimal setting in Preferences |
| PREF-13 | Query time-out in seconds (300 when not changed) | General > "Query time out" | all | open, not built: No Query time out setting |
| PREF-14 | Keep connections alive with a ping every 30 seconds, on or off (on when not changed) | General > "Keep connection alive" | all | open, not built: No Keep connection alive setting |

### Table

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-15 | Hide the scroll bars of grids until scrolling | Table > "Auto hide table scrollers" | all | open, not built: No setting; grid scrollers always auto-hide (hard-coded) |
| PREF-16 | Shade every second row | Table > "Alternating row background colors" | all | open, not built: No setting; alternating row colours are always off (hard-coded) |
| PREF-17 | Estimate the row count instead of counting when a table has more rows than a given number (default number ?) | Table > "Estimate count when table has more than" | all | open, not built: No estimate-count setting |
| PREF-18 | Warn that turning an option off can slow down the loading of rows (which option ?) | Message when the option is turned off | all | open, not built: No such warning; the option it belongs to does not exist |
| PREF-19 | Show PostGIS geometry as readable text | Table > "Automatically convert PostGIS geometry to WKT" | PG | open, not built: No PostGIS to WKT setting |
| PREF-20 | Show line numbers in table data | Table > "Show line numbers in table view" | all | open, not built: No line number setting for table data |
| PREF-21 | Show line numbers in query results | Table > "Show line numbers in query results" | all | open, not built: No line number setting for query results |
| PREF-22 | Offer to open the folder after an export | Table > "Show open containing folder popup after exporting data" | all | open, not built: No setting; the export windows always offer Open containing folder themselves |

### Editor

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-23 | Save query files automatically while editing | Editor > "Automatically save queries while editing" | all | open, not built: No auto-save setting for query files |
| PREF-24 | Write keywords in upper case automatically | Editor > "Automatically UPPERCASE keywords" | all | open, not built: No automatic UPPERCASE keywords setting (only Beautify uppercases) |
| PREF-25 | Insert closing brackets and quotes automatically | Editor > "Automatically insert closing braces and quotes" | all | open, not built: No setting or code for automatic closing brackets and quotes |
| PREF-26 | Key that accepts a suggestion: Enter or Tab, Enter only, Tab only | Editor > "Complete Key" | all | open, not built: No Complete Key setting; Return and Tab both always accept |
| PREF-27 | Indent with spaces or tabs | Editor > "Indent with": "Spaces", "Tabs" | all | open, not built: No Indent with setting |
| PREF-28 | Indent width: 2, 4, 6 or 8 spaces | Editor > indent width popup | all | open, not built: No indent width setting |
| PREF-29 | Formatting style: Standard, Tabular Left, Tabular Right; a note says the tabular styles use a fixed width and ignore the indent settings | Editor > "Indent type" | all | open, not built: No Indent type (formatting style) setting |
| PREF-30 | Key binding: Sublime (default) or Vim | Editor > "Key binding" | all | open, not built: No Key binding setting and no Vim mode |
| PREF-31 | Query parameters on or off | Editor > "Query params" > "Enable query params" | all | open, not built: No query params feature or setting |
| PREF-32 | Look for parameters inside quoted text | Editor > "Query params" > "Allow searching for variables in quoted strings" | all | open, not built: No query params feature or setting |
| PREF-33 | Parameter format, one of six, with an example line | Editor > "Variable format", "Example" | all | open, not built: No variable format setting |

### Security pane (settings that are not the passcode)

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-34 | Default safe mode level for new connections | Security > "Default Safe Mode for new connection" | all | open, built |
| PREF-35 | Allow Touch ID in the safe mode prompt | Security > "Unlock Safe Mode with Touch ID" | all | open, not built: No Touch ID unlock for Safe Mode (no LocalAuthentication code) |
| PREF-36 | Warn before UPDATE or DELETE without WHERE | Security > "Warn before UPDATE or DELETE without WHERE" | SQL | open, built |

### Connections pane

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-37 | Folder where connections and groups are stored | Connections > "Connections" path | all | open, not built: No Connections pane and no folder setting for connections |
| PREF-38 | Folder where saved queries and history are stored | Connections > "Queries/History" path | all | open, not built: No folder setting for queries and history |
| PREF-39 | Folder for other data: filters, column positions and widths, temporary files | Connections > "Others" path | all | open, not built: No folder setting for other data |
| PREF-40 | Put the folders back to their defaults | Connections > "Restore Defaults" | all | open, not built: No Connections pane, so no Restore Defaults for folders |
| PREF-41 | Connection sources: add, name and remove folders of shared connections (see Extras) | Connections > "Connection Sources": "This Mac", "Add", "Name", "Folder", "Remove" | all | open, not built: No connection sources |

### Keymap pane

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-42 | List the shortcuts that can be changed, in the groups Navigate, Table grid and SQL Editor | Settings > Keymap | all | open, built |
| PREF-43 | Changeable in Navigate: Select Next Pane, Select Previous Pane, Select Next Tab, Select Previous Tab, Select Next Workspace, Select Previous Workspace | Keymap > "Navigate" | all | open, built |
| PREF-44 | Changeable in Table grid: Show table data, Show table structure, Jump to Column or Row | Keymap > "Table grid" | all | open, built |
| PREF-45 | Changeable in SQL Editor: Toggle Line Comment, Toggle Block Comment, Increase Font Size, Decrease Font Size, Run Current Query, Run All Queries | Keymap > "SQL Editor" | all | open, built |
| PREF-46 | Record a new shortcut: click it, then press the keys | Keymap, click a shortcut | all | open, built |
| PREF-47 | Accept only shortcuts with ⌘ or ⌃, or a function key | Keymap, while recording; message when the keys do not qualify | all | open, built |
| PREF-48 | Refuse ⌘Tab | Keymap, while recording | all | open, built |
| PREF-49 | Refuse a shortcut already used by another changeable action or by a menu item, and name the one that uses it | Keymap, while recording | all | open, built |
| PREF-50 | Clear a shortcut; it then reads "Not Set" | Delete while recording | all | open, built |
| PREF-51 | Leave recording without a change | Esc while recording | all | open, built |
| PREF-52 | Put one shortcut back to its default | Keymap, reset button of the row | all | open, built |
| PREF-53 | Put all shortcuts back to their defaults | Keymap > "Restore Defaults" | all | open, built |

### Other panes

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| PREF-54 | AI Agent pane (see Extras) | Settings > AI Agent | all | open, not built: No AI Agent pane |
| PREF-55 | MCP pane (see Extras) | Settings > MCP | all | open, not built: No MCP pane |
| PREF-56 | License pane | Settings > License | all | left out (licence screens) |
| PREF-57 | About pane: version and build | Settings > About | all | open, built |
| PREF-58 | About pane: copy the version information | About > "Copy Version Info" | all | open, built |
| PREF-59 | About pane: links to the web site, the issue tracker and social accounts | About > "Website", "Report an issue", "Follow us" | all | open, partly: Only one link to the GitHub repository; no Report an issue link and no Follow us links in the About pane |
| PREF-60 | About pane: list of acknowledgements with the licences of the libraries used | About > "Acknowledgements" | all | open, not built: No Acknowledgements list |
| PREF-61 | About pane: check for updates, receive beta updates, turn off automatic updates | About > "Check for Updates...", "Receive Beta Updates", "Turn off auto update and update notification" | all | left out (update windows) |

## Security (SEC)

The app passcode and the handling of secrets. Safe mode has its own area.

| ID | Function | How you reach it | Engines | Status |
| --- | --- | --- | --- | --- |
| SEC-01 | Turn on a passcode for the app | Settings > Security > "Enable Passcode" | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-02 | Set the passcode: type it twice | Window with "New Passcode" and "Re-enter new Passcode", "OK", "Cancel" | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-03 | Warn that a forgotten passcode can only be reset by removing all connections | Text in the new passcode window | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-04 | Allow Touch ID instead of the passcode | New passcode window and Settings > Security: "Unlock Passcode with Touch ID" | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-05 | Change the passcode | Settings > Security > "Change Passcode..." | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-06 | Lock the app after it was away for 1 minute, 5 minutes, 1 hour or 5 hours | Settings > Security > "Auto lock if away for" | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-07 | Ask for the passcode when the app starts and after the lock time (what stays visible while locked ?) | Passcode window | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-08 | Passcode window: type the passcode and unlock, or use Touch ID | Passcode window: "Passcode", "Unlock" | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-09 | Passcode window: give up | Passcode window: "Cancel" | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-10 | Passcode window: reset the passcode, which removes all saved connections | Passcode window: "Reset…" | all | open, not built: No passcode, Touch ID or lock code anywhere in the app |
| SEC-11 | Store database and SSH passwords in the macOS Keychain | Password mode "Store in keychain" | all | open, built |
| SEC-12 | Never write SSH or SSL private keys into an export file | Export connections | all | open, built |
| SEC-13 | Protect an export file with a password | Export connections window | all | open, built |
| SEC-14 | Confirm before a connection URL with its password is copied from a connection in a safe mode | Right-click a connection > "Copy as URL" | all | open, built |

## Full keyboard shortcut table (KEY)

Every default shortcut found, with where it was confirmed: "menu nib" means the key equivalent stored with the menu item in the main menu nib of 27.5.0; "nib" means a context menu, button title or tooltip in another nib; "docs" means the documentation only. Several keys do different things depending on what has focus; each meaning has its own row.

### Application, File and Window

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-01 | Open settings | ⌘, | Everywhere | menu nib, docs | open, built |
| KEY-02 | Hide the app | ⌘H | Everywhere | menu nib | open, built |
| KEY-03 | Hide other apps | ⌥⌘H | Everywhere | menu nib | open, built |
| KEY-04 | Quit | ⌘Q | Everywhere | menu nib | open, built |
| KEY-05 | Minimize the window | ⌘M | Everywhere | menu nib | open, built |
| KEY-06 | Enter or leave full screen | ⌃⌘F | Everywhere | menu nib | open, built |
| KEY-07 | Open the issue tracker | ⌘? | Everywhere | menu nib | open, partly: Help > Report bug & feedback opens the issue tracker but the item has no key |
| KEY-08 | Open a file | ⌘O | Everywhere | menu nib, docs | open, built |
| KEY-09 | Save the editor text as a file | ⇧⌘S | SQL editor | menu nib, nib (run menu), docs | open, built |
| KEY-10 | New workspace: connection list for a new window | ⌘N | Everywhere | menu nib, nib (toolbar menu), docs | open, built |
| KEY-11 | New SQL Viewer | ⇧⌘O | Everywhere | menu nib | open, built |
| KEY-12 | Export tables | ⇧⌘E | Workspace | menu nib, nib (item list menu), docs | open, built |
| KEY-13 | Search connections | ⌘F | Welcome window | nib (search field), docs | open, partly: The welcome window has the search field but Cmd-F does not put the caret in it |

### Edit menu

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-14 | Undo | ⌘Z | Everywhere | menu nib | open, built |
| KEY-15 | Redo | ⇧⌘Z | Everywhere | menu nib | open, built |
| KEY-16 | Commit pending changes | ⌘S | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-17 | Discard pending changes | ⇧⌘⌫ | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-18 | Preview pending changes | ⇧⌘P | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-19 | Add a row | ⌘I | Data grid | menu nib, nib (tooltip), docs | open, built |
| KEY-20 | Duplicate rows | ⌘D | Data grid | menu nib, nib (context menu), docs | open, built |
| KEY-21 | Cut | ⌘X | Text fields and editor | menu nib | open, built |
| KEY-22 | Copy (rows in a grid) | ⌘C | Everywhere | menu nib, nib (context menu) | open, built |
| KEY-23 | Copy selected cells | ⇧⌘C | Grids | menu nib, nib (context menu) | open, built |
| KEY-24 | Paste | ⌘V | Everywhere | menu nib, nib (context menu) | open, built |
| KEY-25 | Paste to selected cells | ⇧⌘V | Grids | menu nib, nib (context menu) | open, built |
| KEY-26 | Select all occurrences of the word | ⌃⌘G | SQL editor | menu nib, docs | open, built |
| KEY-27 | Delete | ⌘⌫ | Everywhere | menu nib, nib (item list menu) | open, partly: Cmd-Backspace deletes selected text and grid rows, not the selected items of the item list |
| KEY-28 | Select all | ⌘A | Everywhere | menu nib | open, built |
| KEY-29 | Toggle line comment | ⌘/ | SQL editor | menu nib, docs | open, built |
| KEY-30 | Toggle block comment | ⌥⌘/ | SQL editor | menu nib, docs | open, built |
| KEY-31 | Increase font size | ⌘= | SQL editor | menu nib | open, built |
| KEY-32 | Decrease font size | ⌘- | SQL editor | menu nib | open, built |
| KEY-33 | Find | ⌘F | SQL editor | menu nib | open, built |
| KEY-34 | Find and replace | ⌥⌘F | SQL editor | menu nib | open, built |
| KEY-35 | Find next | ⌘G | SQL editor | menu nib | open, built |
| KEY-36 | Find previous | ⇧⌘G | SQL editor | menu nib | open, built |
| KEY-37 | Jump to selection | ⌘J | SQL editor | menu nib | open, built |
| KEY-38 | Focus the search field of the left sidebar | ⇧⌘F | Workspace | menu nib, docs | open, built |

### View, Tools and Connection menus

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-39 | Toggle left sidebar | ⌘0 | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-40 | Toggle right sidebar (row detail) | Space | Workspace, when no text is being typed | menu nib, nib (toolbar tooltip), docs | open, partly: The Toggle Right Sidebar item works from the menu and toolbar, but no code handles the Space key |
| KEY-41 | Toggle bottom sidebar (console log) | ⌃⌘C | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-42 | Toggle query results pane | `` ⌃` `` | SQL editor | menu nib | open, built |
| KEY-43 | Process list; cancel running queries | ⌘. | Workspace | menu nib, docs | open, built |
| KEY-44 | Open a database | ⌘K | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-45 | Open a connection | ⇧⌘K | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-46 | Run current query | ⌘↩ | SQL editor | menu nib, nib (run button), docs | open, built |
| KEY-47 | Run all queries | ⇧⌘↩ | SQL editor | menu nib, nib (run menu), docs | open, built |
| KEY-48 | Reload workspace | ⌘R | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-49 | Reload current tab | ⌥⌘R | Workspace | menu nib, nib (grid context menu "Refresh") | open, built |
| KEY-50 | Reconnect | ⇧⌘R | Workspace | menu nib, docs | open, built |
| KEY-51 | Disconnect | ⌥⌘. | Workspace | menu nib | open, built |

### Navigate menu and toolbar

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-52 | Open Anything | ⌘P | Workspace | menu nib, nib (toolbar tooltip), docs | open, built |
| KEY-53 | Jump bar | ⌘L | Data grid | menu nib, docs | open, built |
| KEY-54 | Jump bar (second key) | ⌃G | Data grid | menu nib (hidden alias item) | open, partly: The jump bar opens with Cmd-L only; Ctrl-G is not bound |
| KEY-55 | New tab | ⌘T | Workspace | menu nib, docs | open, built |
| KEY-56 | Close tab | ⌘W | Workspace | menu nib, docs | open, built |
| KEY-57 | Show table data | ⌃⌘[ | Table tab | menu nib, nib (tooltip) | open, built |
| KEY-58 | Show table structure | ⌃⌘] | Table tab | menu nib, nib (tooltip) | open, built |
| KEY-59 | Select next pane | ⌥⌘] | Workspace | menu nib | open, not built: Nothing implements selectNextPane |
| KEY-60 | Select previous pane | ⌥⌘[ | Workspace | menu nib | open, not built: Nothing implements selectPreviousPane |
| KEY-61 | Go back | ⌃⌘← | Workspace | menu nib | open, built |
| KEY-62 | Go forward | ⌃⌘→ | Workspace | menu nib | open, built |
| KEY-63 | Select next tab | ⌘] | Workspace | menu nib, docs | open, built |
| KEY-64 | Select previous tab | ⌘[ | Workspace | menu nib, docs | open, built |
| KEY-65 | Select tab 1 to 9 | ⌘1 to ⌘9 | Workspace | menu nib | open, built |
| KEY-66 | Select next workspace | ⇧⌘] | Workspace | menu nib | open, built |
| KEY-67 | Select previous workspace | ⇧⌘[ | Workspace | menu nib | open, built |
| KEY-68 | Split pane right | ⇧⌘D | Workspace | menu nib | open, not built: Nothing implements splitPaneRight |
| KEY-69 | Open the SQL editor | ⌘E | Workspace | nib (toolbar tooltip), docs | open, built |
| KEY-70 | Show all workspaces | ⇧⌘\ (backslash) | Workspace | nib (toolbar tooltip), docs | open, not built: No Show all workspaces command or Shift-Cmd-backslash key |

### Item list

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-71 | Open the selected item | Space | Item list | docs | open, not built: No Space key handler in the item list (an item opens when it is selected) |
| KEY-72 | Delete the selected items | ⌘⌫ or Delete | Item list | nib (context menu) for ⌘⌫; docs for Delete | open, partly: The Delete key asks to delete the one selected item; Cmd-Backspace does not act on items |
| KEY-73 | Truncate the selected tables | ⌥⌫ | Item list | nib (context menu) | open, partly: Truncate is in the item's context menu but Option-Backspace is not bound |

### Data grid

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-74 | Next page | ⌘→ | Data grid | nib (tooltip), docs | open, built |
| KEY-75 | Previous page | ⌘← | Data grid | nib (tooltip), docs | open, built |
| KEY-76 | Show or hide the filter bar | ⌘F | Data grid | nib (tooltip), docs | open, built |
| KEY-77 | Quick Look | ⌘↩ | Grids | nib (context menu), docs | open, built |
| KEY-78 | Quick Look with the mouse | Middle-click | Data grid | docs | open, built |
| KEY-79 | Set Value menu | ⌥↩ | Data grid | nib (menu title), docs | open, partly: The Set Value submenu is in the cell's context menu but Option-Return does not open it |
| KEY-80 | Set Value menu with the mouse | ⌥-click | Data grid | docs | open, partly: The Set Value submenu is in the cell's context menu but Option-click does not open it |
| KEY-81 | Edit the selected cell | Return | Data grid | docs | open, built |
| KEY-82 | Finish the edit and go to the next cell | Tab | Data grid | docs | open, partly: Tab ends the edit and keeps the value, but the next cell is not opened for editing |
| KEY-83 | First row | ⌘↑ | Data grid | docs | open, built |
| KEY-84 | Last row | ⌘↓ | Data grid | docs | open, built |
| KEY-85 | Delete the selected rows | Delete | Data grid | nib (context menu), docs | open, built |
| KEY-86 | Clear the selection; close Quick Look | Esc | Data grid | docs | open, built |
| KEY-87 | Refresh | ⌥⌘R | Data grid | nib (context menu) | open, built |
| KEY-88 | Choose the columns to show | ⌥⌘F | Data grid | docs (in the menu nib the same key is Find and Replace) | open, partly: The Columns button opens the column chooser, but Option-Cmd-F does nothing on a grid |
| KEY-89 | Find in the Json and Tree views | ⌘F | Json and Tree views | nib (tooltip), docs | open, not built: Quick Look has no find in its Json and Tree views |
| KEY-90 | Add a row in the JSON editor of Quick Look | ⌘I | JSON editor | nib (tooltip) | open, built |

### Filter bar

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-91 | Add a filter line (clone the current one) | ⌘I | Filter bar | nib (hint line, tooltip), docs | open, partly: The plus button clones a filter line; Cmd-I is not bound in the filter bar (it goes to Edit > Add Row) |
| KEY-92 | Remove the filter line | ⇧⌘I | Filter bar | nib (hint line, tooltip), docs | open, partly: The minus button removes a filter line; Shift-Cmd-I is not bound in the filter bar |
| KEY-93 | Apply the current line | Return | Filter bar | nib (tooltip), docs | open, built |
| KEY-94 | Apply all checked lines with AND | ⌘↩ | Filter bar | nib (menu, hint line), docs | open, unsure: Apply All has the Cmd-Return shortcut in FilterBarView, but WorkspaceWindow.performKeyEquivalent takes Cmd-Return first for Run Current Query, so it may never reach the button; needs a run to settle |
| KEY-95 | Apply all checked lines with OR | ⇧⌘↩ | Filter bar | nib (menu), docs | open, not built: No apply with OR and no Shift-Cmd-Return in the filter bar |
| KEY-96 | Line above | ⌘↑ | Filter bar | nib (hint line), docs | open, not built: No key to move to the filter line above |
| KEY-97 | Line below | ⌘↓ | Filter bar | nib (hint line), docs | open, not built: No key to move to the filter line below |
| KEY-98 | Include or exclude the line | ⌘B | Filter bar | nib (hint line, tooltip), docs | open, partly: Each filter line has the include checkbox but Cmd-B is not bound |
| KEY-99 | Open the column popup | ⌘← | Filter bar | docs | open, not built: No key opens the column popup of a filter line |
| KEY-100 | Open the operator popup | ⌘→ | Filter bar | docs | open, not built: No key opens the operator popup of a filter line |
| KEY-101 | Leave the filter bar | Esc | Filter bar | nib (hint line), docs | open, built |

### Structure

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-102 | Add a column | ⌘I | Structure view | nib (tooltip), docs | open, built |
| KEY-103 | Find a column | ⌘F | Structure view | nib (tooltip) | open, partly: The structure view has a column search field, but Cmd-F does not focus it (it toggles the hidden grid's filter bar) |
| KEY-104 | Add an index | ⌘I | Index view | nib (tooltip) | open, built |
| KEY-105 | Find an index | ⌘F | Index view | nib (tooltip) | open, partly: The index view has a search field, but Cmd-F does not focus it |
| KEY-106 | Find a check | ⌘F | Check list | nib (tooltip) | open, not built: No check list with a search |
| KEY-107 | Add a trigger | ⌘I | Triggers popover | nib (tooltip) | open, built |
| KEY-108 | Open the type list of a column | ⌥↩ | Structure view | docs | open, not built: No Option-Return handler in the structure view |
| KEY-109 | Open the column form in the right sidebar | Space | Structure view | docs | open, not built: No Space handler in the structure view and no column form in the right sidebar |

### SQL editor

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-110 | Beautify | ⌘I | SQL editor | nib (button title), docs | open, built |
| KEY-111 | Uglify | ⇧⌘I | SQL editor | nib (menu), docs | open, built |
| KEY-112 | Open or close the suggestion list | Esc | SQL editor | docs | open, built |
| KEY-113 | Next and previous suggestion | ⌃N and ⌃P | Suggestion list | docs | open, built |
| KEY-114 | Accept a suggestion | Return or Tab (setting) | Suggestion list | docs | open, built |
| KEY-115 | Add a caret | ⌘-click | SQL editor | docs | open, not built: No Cmd-click to add a caret in the editor |
| KEY-116 | Add carets in a column | ⌥-drag; ⌃⇧↑ and ⌃⇧↓ | SQL editor | docs | open, not built: No column carets (Option-drag or Ctrl-Shift-arrows) |
| KEY-117 | Select the next occurrence of the word | ⌘D | SQL editor | docs | open, not built: Cmd-D in the editor does not select the next occurrence (only Select all Words exists) |
| KEY-118 | Back to one caret | Esc | SQL editor | docs | open, not built: No multi-caret mode to leave; Esc in the editor opens the suggestion list |
| KEY-119 | Apply in the Variables window | ⌘↩ | Variables window | nib (button title) | open, not built: No Variables window |
| KEY-120 | Save in the saved query window | ⌘S | Saved query window | docs | open, partly: Cmd-S writes an opened saved query from its editor tab; there is no separate saved query window |

### Open Anything, jump bar and other panels

| ID | Action | Default shortcut | Where it works | Confirmed by | Status |
| --- | --- | --- | --- | --- | --- |
| KEY-121 | Open the selected result | Return | Open Anything | docs | open, built |
| KEY-122 | Open the selected table in a new tab | ⌘↩ | Open Anything | docs | open, built |
| KEY-123 | Next and previous result | ↓ and ↑; ⌃N and ⌃P | Open Anything | docs | open, built |
| KEY-124 | Complete the text to the selected result | Tab | Open Anything | docs | open, built |
| KEY-125 | Close | Esc | Open Anything | docs | open, built |
| KEY-126 | Next and previous suggestion | ⌃N and ⌃P | Jump bar | docs | open, built |
| KEY-127 | Go to the suggestion | Return | Jump bar | docs | open, built |
| KEY-128 | Close | Esc | Jump bar | docs | open, built |
| KEY-129 | Replace the current match | Return | Search and replace within the table | docs | open, not built: No search and replace within the table |
| KEY-130 | Replace all matches | ⌘↩ | Search and replace within the table | docs | open, not built: No search and replace within the table |
| KEY-131 | Next and previous matching field | Return and ⇧↩ | Search field of the row detail sidebar | docs | open, not built: The row detail sidebar has no search field |
| KEY-132 | Leave Search in Database | Esc | Search in Database panel | docs | open, built |
| KEY-133 | Close the process list | Esc | Process list | docs | open, built |
| KEY-134 | Close the preview of pending changes | Esc | Preview popover | docs | open, built |
| KEY-135 | Focus rules when one key has several meanings ? | ⌘I, ⌘D, ⌘F, ⌘↩, Space, Esc ? | Workspace | menu nib, nib, docs | open, unsure: The row itself is an open question about the reference app's focus rules; nothing to compare against |

## Left out by decision

These parts of TablePlus are not built. Rows that belong to them are marked `left out` in the tables (MENU-02, MENU-03, MENU-66, MENU-67, MENU-105, WEL-36, CONN-55, FILT-20, THEME-40, PREF-56, PREF-61); most of their screens have no rows at all.

- **Licence, trial and account screens**: licence key entry, the License pane, licence manager, seats and devices, trial notices and trial limits (for example the limit on filter lines), the licence text and buttons in the welcome window and under the toolbar bell.
- **iCloud sync and team sharing**: keeping connections, queries or settings in step between Macs or people.
- **The JavaScript plugin system**: "Manage Plugins...", "Run Custom Script", plugin files and plugin updates.
- **iOS upsell, feedback and update windows**: the offer of the iOS app, "Private message...", "Check for Updates...", beta updates, the switches for automatic updates, update notices.
- **Engines other than the six**: SQL Server, Oracle, Cassandra, ClickHouse, CockroachDB, Greenplum, Amazon Redshift, Vertica, Snowflake, BigQuery, DynamoDB, DuckDB (with MotherDuck and Parquet files), LibSQL, Cloudflare D1, Elasticsearch, InfluxDB, Amazon Athena, and SingleStore (a dialect of the MySQL form).

## Extras

Large functions of TablePlus 27.5.0 that go beyond a classic database client. Alan decided on 2026-12-22 to include them: items 1 to 8 and 11 are in scope and are built in their own phase, after the Redis and MongoDB screens. Items 9 and 10 are still open, with a default written on each. Where the menu bar, the toolbar or a settings pane has an entry for one of them, that entry has a row above with status `open` and a pointer to this section. Their inner screens have no rows yet: each item gets its own area of rows, written from the running app, before it is built.

1. **AI chat ("Assistant")**. A second tab in the right sidebar where the user asks a language model to write or explain queries. It can take the structure of chosen tables as context, run read-only queries on its own and ask for approval before other queries. Providers: OpenAI, Anthropic, Google AI, OpenRouter, DeepSeek, Ollama, GitHub Copilot, the Codex and Claude command line tools, any OpenAI-compatible server, any agent that speaks the Agent Client Protocol. Screens: chat, context picker, chat history, approval popover, Settings > AI Agent. The Diagram and Metrics Board windows have the same Assistant button. About 30 functions.
2. **MCP server and integrations**. A local server inside the app that lets outside AI tools list and open saved connections and run queries. Settings > MCP: enable, port, remote access over TLS with a certificate export, access tokens with permissions (read only, read and write, full, per connection) and connection limits, one-click setup for coding agents, approval before risky queries. An "Integrations Activity" window logs every request with search, time range and token filters, CSV export, and a list of connected clients that can be disconnected. A helper command line tool is bundled. About 40 functions.
3. **Metrics Board**. A window (Tools > Show Metrics Board, toolbar "Metrics") with dashboards made of items placed on a canvas: data table, scoreboard, bar, line and pie chart, exporter, importer, input field, button, connection, dropdown. Items run queries, can refresh on a timer and can be connected to each other. Boards can be created, renamed, duplicated, deleted, imported, exported and locked. About 60 functions.
4. **Diagram window**. Tools > Show Diagram, and "Show Diagram" on an item: tables drawn as cards with their columns and foreign key lines. Toolbar: workspace, schema, add table, undo, redo, zoom in, zoom out, reset zoom, sort (by name or column count), rearrange, search, Assistant. Tables and keys can be edited on the canvas and committed; a diagram file can be opened. About 30 functions.
5. **Sync Database**. Tools > "Sync database..." and the button of the same name in the welcome window: copy structure and data from one database (or a folder of dump files) to another, for PostgreSQL and for MySQL and MariaDB. Pick source and target, tick databases and tables, create a new target database, back up the target first, set tool options, review, "Sync Now" or "Schedule...". About 25 functions.
6. **Scheduled tasks**. The clock button of the welcome window: backups and syncs that repeat (once, hourly, daily, weekly, monthly, or by hand), keep the last N files, compress, run scripts before and after, have a time-out, need approval for connections in a safe mode, can be tested, run now, turned on and off, and write a history with logs and notices. A setting starts the app for due tasks. About 30 functions.
7. **Chart tab of query results**. The third segment of the result pane: pick the x-axis and y-axis columns, line, bar or pie chart, styles (label count and rotation, grid lines, minimum value, colours, pie labels and percentages), reset, define a chart by a comment in the query, export the chart as a picture, and "Add to Metrics Board". About 15 functions.
8. **Shared connection sources and shared query folders**. Extra folders of connections next to "This Mac" in the welcome window (add, reload, show in Finder, remove, read-only and unavailable states, move connections between sources, ask before running a start-up script that came from a shared source), and "Add a shared Folder to Queries...". This may fall under the team sharing that is already left out. The three data folder paths in Settings > Connections (PREF) belong to the same question. About 15 functions.
9. **App languages**. TablePlus ships in English, German, French, Japanese, Russian, Vietnamese and Simplified Chinese, with a Language entry in Settings > General. Not decided. Default until Alan says otherwise: English only, with the Language entry present. 1 function, plus the translations.
10. **Crash reports**. Settings > General > "Report crashes" sends crash data to the vendor. Not decided. Default until Alan says otherwise: no crash data leaves the Mac, and the switch is left out. 1 function.
11. **MongoDB sign-in through an identity provider (OIDC)**. The app can open a browser sign-in for MongoDB servers that require it (row in CONN). In scope. About 3 functions.

## Not confirmed

Every `?` in the tables above, grouped by the question behind it. One answer often settles many rows. Until a question is answered, the rows stay `open` and the `?` stays in the table.

| IDs | What is not confirmed | What would settle it |
| --- | --- | --- |
| MENU-16 to MENU-19, MENU-62, MENU-85, MENU-88, MENU-89, SIDE-01 to SIDE-07, SIDE-09 to SIDE-13, SIDE-15 to SIDE-20, SIDE-26 to SIDE-28, SIDE-34 to SIDE-48, GRID-01 to GRID-42, GRID-44, GRID-46 to GRID-54, FILT-01 to FILT-03, FILT-05 to FILT-19, FILT-31 to FILT-36, EDIT-01, EDIT-02, EDIT-04, EDIT-05, EDIT-09 to EDIT-21, EDIT-24, EDIT-26, DET-02 to DET-05, DET-08 to DET-17, QL-01 to QL-07, QL-09 to QL-14, OBJ-23, OBJ-24 | The function is confirmed for SQL tables (docs, nib menus). Whether it is offered, and behaves the same, on a Redis and on a MongoDB connection is not confirmed. | Do the same operation in TablePlus 27.5.0 on a Redis and on a MongoDB test connection and note the result. |
| MENU-04 | The nib names the item "Preferences…"; the docs call the window "Settings". Which title the running app shows is not confirmed. | Open the TablePlus application menu and read the item. |
| MENU-14 | The docs say ⌘N shows the connection list and that a connection opened from it gets its own window. Whether that list is the welcome window or the picker sheet is not confirmed. | Choose File > New Workspace in TablePlus with one workspace open and with none. |
| WORK-100 | The SQL Viewer window has a path bar and an editor area in its nib. Whether the text can be edited and saved, and whether it can run queries, is not confirmed. | Open a .sql file with File > New SQL Viewer and try to edit, save and run. |
| MENU-21 | File > Close has no key in the nib, while ⌘W belongs to Navigate > Close Tab. What ⌘W does on the last tab and in windows without tabs is not confirmed. | Press ⌘W on the last tab of a workspace, in the welcome window and in the Settings window. |
| MENU-74, WORK-94 | The lists for MySQL and PostgreSQL were read from the running app. Not read yet: the lists on SQLite, Redis and MongoDB, whether the items are enabled, and what choosing one does. | Open Connection > View Using Encoding on each of those connections with TablePlus in front, and choose an encoding on a test database. |
| MENU-79, THEME-05 | The built-in theme entries and the "More themes" submenu are filled at run time. The bundle holds five theme files (Silver Dark, Jade Dark, Polaris Dark, Sunset Dark, Sunset Light) and the strings name Auto, Light and Dark; the exact order and grouping in the menu is not confirmed. | Open the Theme menu in TablePlus and copy it. |
| WEL-02 | How a user brings the welcome window back while a workspace is open is not confirmed (the workspace nib has a "show welcome screen" action, but its control is not identifiable). | In TablePlus, with a workspace open and the welcome window closed, try the Dock icon, the Window menu and the toolbar. |
| WEL-08 | Keyboard use of the connection list (Return to connect, Delete to delete, arrow keys) is not described in the docs and is not in the nib. | Select a connection in the welcome window and press Return, Delete and Space. |
| WEL-17, WEL-31 | Whether deleting a connection or a group asks for confirmation, and the wording of the choices, is not confirmed. | Delete a test connection and a test group in TablePlus. |
| WEL-14 | The docs say a group can hold other groups but do not say how a group is put inside another one. | In TablePlus, try dragging a group onto a group, and creating a group while a group is selected. |
| WEL-32 | The list cell in the nib has an icon, a name and an info line, and the list can be sorted by tag. Where the tag itself is drawn in a row is not confirmed. | Look at a tagged connection in the TablePlus welcome window. |
| WEL-25 | The export window sets a file password. How the import asks for it (and what happens on a wrong password) is not confirmed. | Export a test connection with a password and import the file again. |
| CONN-18 to CONN-29 | URL schemes with `+ssh` are registered for PostgreSQL, MySQL, MariaDB, Redis and MongoDB, so the SSH section applies to them. Whether the SQLite form shows the SSH section is not confirmed. | Open the SQLite connection form in TablePlus. |
| CONN-29 | The strings hold a warning for the case that the database host and the SSH server are the same address. Where and when it is shown is not confirmed. | Enter the same address as host and as SSH server in a TablePlus form and press Test. |
| CONN-27 | The SSH part nib lists two library versions (0.11 and 0.9.5); the bundle also ships a third library (0.12). The run-time list and its default are not confirmed. | Open the arrow menu of the SSH section in a connection form. |
| CONN-11 | How the result of "Test" is shown (coloured fields, message, alert) is not confirmed. The theme has colours named for valid and invalid input. | Press Test with correct and with wrong details in TablePlus. |
| CONN-12 | Whether "Connect" also saves a new or changed connection to the list is not confirmed. | Fill a new connection form, press Connect, then look at the connection list. |
| CONN-32 | The PostgreSQL form has one "Host/Socket" field. How a socket path is told apart from a host name is not confirmed. | Enter a socket directory in the field and connect to a local PostgreSQL. |
| CONN-84 | The MongoDB form nib shows a single URL field (no separate host, port, user or password fields). Whether user and password can be stored outside the URL, and how the password is kept, is not confirmed. | Open the MongoDB form in TablePlus and save a connection that has a password. |
| CONN-89 | The binary holds messages for a MongoDB sign-in through an identity provider (OIDC). The steps the user sees are not confirmed. | Connect to a MongoDB test server that requires OIDC, or decide that this is out of scope. |
| CONN-69 | The SQLite form has a "Passphrase" field with a raw hex key placeholder. Which encryption scheme and which key formats are accepted is not confirmed. | Open an encrypted SQLite test file with a text passphrase and with a raw hex key. |
| CONN-72 | The Redis form has a "Host/IP" or "Socket" switch. Which fields change when Socket is chosen is not confirmed. | Switch the Redis form to Socket in TablePlus. |
| CONN-83 | TablePlus 27.5.0 has no separate Valkey driver or form in its bundle. Using the Redis form for a Valkey server is the TableGlass decision; behaviour against a real Valkey server was not tested. | Connect the Redis form of TablePlus to a Valkey test server and repeat the Redis rows. |
| CONN-107 | The bundle registers the URL scheme `tableplus://` (and its bundle id as a scheme). What these links accept is not documented. | Search the docs and changelog for `tableplus://`, or try a link on a test Mac. |
| CONN-102 to CONN-105 | The docs show the table-opening URL options and `lazyload` with a PostgreSQL example only. Whether they work for the other five engines is not confirmed. | Open a URL with `table=` and a filter for a MySQL, SQLite, Redis and MongoDB test connection. |
| CONN-98, CONN-101 | The docs give only examples for `tLSMode` and `driverVersion` (a number), not the full list of values. | Set each SSL mode and dialect in the form, use "Copy as URL" and read the numbers. |
| CONN-06 | The "Add/remove tags..." entry of the Tag menu and the "NO TAG" entry come from the docs; they are not in the nib (added at run time). | Open the Tag menu of a connection form in TablePlus. |
| WORK-20 | The status area has a part with the tooltip "Network stats". What it shows and when is not confirmed. | Hover and click the status area of a TablePlus workspace during a slow query. |
| WORK-25, THEME-08 | The connection info popover has a "Theme" popup; its nib holds only the sample entries "Light" and "Dark". The real choices, and whether the choice is stored per connection, are not confirmed. | Open the popover in TablePlus, read the popup, pick a theme, reopen the connection. |
| WORK-26 | The popover nib lists two progress bar styles ("Progress Line", "Energy Squares"); the binary names two more (Energy Square Wave, Energy Square Burst). The run-time list is not confirmed. | Open the "Progress Bar style" popup in the connection info popover. |
| WORK-84 | The console log header has a segmented control (action name about changing the log) with no readable labels. What the segments filter is not confirmed. | Open the console log in TablePlus and read the segments. |
| WORK-36 | "Close all Tabs" is named in the docs only; the binary has "Close other Tabs" and "Close Tabs to the Right" but no such string. | Right-click a tab in TablePlus 27.5.0. |
| WORK-38 | Dragging tabs to reorder them, or out of the window, is not described in any source read. | Drag a tab in TablePlus. |
| WORK-48 | How a split pane is closed again, and whether more than two panes are possible, is not confirmed. | Use Navigate > Split Pane Right twice in TablePlus, then try to close a pane. |
| WORK-14 | The toolbar item "Workspaces" and the command "Workspace Overview" show all open workspaces (⇧⌘\ backslash). The layout of that overview and what can be done in it is not confirmed. | Press ⇧⌘\ in TablePlus with three workspaces open. |
| WORK-90 | The strings "Reconnect Workspace" and "Reconnect All Workspaces" exist. Where they are offered (alert, status bar menu) is not confirmed. | Stop the test database server while a TablePlus workspace is open. |
| WORK-52 to WORK-58, WORK-60 | The database switcher is confirmed for PostgreSQL and MySQL. What it lists for Redis (numbered databases), for MongoDB and for SQLite, and whether create, rename and drop are offered there, is not confirmed. | Press ⌘K on a Redis, a MongoDB and a SQLite connection in TablePlus. |
| WORK-54, WORK-63 | Keyboard use of the database switcher and the connection picker (Return, arrows), double-click in the database switcher, and what "Open in new Tab" of the connection picker does compared with a double-click, is not described. | Press ⌘K and ⇧⌘K in TablePlus and try the keys, a double-click and the context menu. |
| WORK-56 | The New Database window has Name, Encoding and Collation. Which of the two popups each engine shows, and their values, come from the server and were not read. | Open New... in the database switcher on PostgreSQL and on MySQL. |
| SIDE-25, SIDE-33, OBJ-07 | Schema controls are confirmed for PostgreSQL. Whether the schema popup and "New Schema..." are shown for MySQL and SQLite (which have no schemas inside a database) is not confirmed. | Look at the bottom of the item list and at the + menu on a MySQL and a SQLite connection. |
| SIDE-01 | The item list is split into sections; the settings name the recent, function, sequence and user defined type sections. The exact section titles and their order are not confirmed. | Open a PostgreSQL database that has every kind of object and read the section headers. |
| SIDE-19 | The truncate and delete windows speak of several tables, so several items can be selected. Which menu items work on a multiple selection is not confirmed. | Select three tables in the TablePlus item list and open the context menu. |
| SIDE-22 | The docs name two matching strategies for sidebar search (fuzzy, the default, and contains). Where the choice is made is not confirmed. | Click the magnifier of the item search field in TablePlus. |
| SIDE-73, SIDE-82 | The strings have a "Keep History" choice (1, 2 or 3 years, or for ever) and "Clear History Older Than"; older entries are moved to the Trash after a confirmation. The exact menus that hold these items and the default are not confirmed. | Open the settings button and the context menu of the History tab. |
| SIDE-69 | Which statements go into History (only changes made through the app, or also every query run in the editor) is not confirmed. | Run a SELECT in the editor and change a cell in a grid, then open the History tab. |
| SIDE-62, SIDE-77 | The context menus of the Queries and History tabs have an item "Import...". What it imports (a SQL file into the list, or a SQL file into the database) is not confirmed. | Choose Import... in both context menus in TablePlus. |
| SIDE-52 | Search options (match case, whole word, regular expression) are named in the strings for search fields. Which sidebar search fields offer them is not confirmed. | Click the magnifier of each sidebar search field in TablePlus. |
| GRID-22 to GRID-29 | The column header menu is built at run time. Its items are confirmed by the strings and the docs, but the exact order and separators are not. | Right-click a column header in TablePlus and copy the menu. |
| GRID-44 | The Quick Filter submenu has "IS NULL" and "Contains" in the nib and "Not contains", "Has prefix", "Has suffix" in the strings. The complete list at run time, and its order, is not confirmed. | Right-click a cell in TablePlus and open Quick Filter. |
| EDIT-04 to EDIT-08 | The Set Value menu has EMPTY, NULL, DEFAULT and "Add a file..." in the nib. The docs add NOW(), "Date Picker...", and for binary cells "Save as..." and "Edit hex...". Which entries show for which column type on each engine is not confirmed. | Open Set Value on a text, a date, a boolean and a binary cell on each SQL engine. |
| GRID-14 | How special values are drawn in a cell (NULL, empty, DEFAULT, binary, long text, JSON, booleans) is only partly described (theme colours exist for placeholder, date, foreign key and dropdown text). | Open a test table with one column of each type in TablePlus and take a screenshot. |
| EDIT-03, DET-07 | The row detail sidebar has popup cells for list and boolean values, and the theme has a colour for dropdown text. Whether the grid cell itself shows a popup, and which column types of each engine get one, is not confirmed. | Edit an enum and a boolean column in the grid and in the sidebar on PostgreSQL, MySQL and SQLite. |
| EDIT-12 | Pasting copied rows adds them as new rows. Which clipboard formats are accepted (TablePlus own copy, tab separated text from a spreadsheet, CSV) is not confirmed. | Copy rows in TablePlus and cells in a spreadsheet and paste each into a table. |
| EDIT-22 | The strings describe the case of a table without a primary key where a change would hit several identical rows (nothing is saved; a second try by row identity changes one row). On which engines the second try is offered, and what happens for deletes, is not confirmed. | Edit and delete one of two identical rows in a test table without a primary key on each SQL engine. |
| GRID-46 | The jump bar is described in the docs (column, row number, value search, up to 1,000 matches). The exact syntax for a row number against a column name is not confirmed. | Open the jump bar with ⌘L and try a number, a column name and a value. |
| QL-07, QL-08 | Quick Look has the tabs Text, Image, Pdf, Raw and Table and a map. Which tab is chosen for which value, and what Raw and Table show, is not confirmed. | Open Quick Look on a text, JSON, image, PDF, binary and geometry cell. |
| DET-05, DET-06 | The row detail field menu has EMPTY, NULL and DEFAULT in the nib; the docs add NOW() for date and time fields. Other entries per type are not confirmed. | Open the field menu in the row detail sidebar for each column type. |
| DET-17 | The docs say several selected rows can be edited at once in the sidebar. How differing values are shown is not confirmed. | Select three rows with different values and look at the sidebar. |
| FILT-21 to FILT-28, REDIS-06, MONGO-05 | The operator list is confirmed for SQLite and PostgreSQL from the docs. The lists for MySQL, Redis and MongoDB are not confirmed (the MongoDB driver turns filters into equal, not equal and regular expression matches; the Redis driver lists keys with a match pattern). | Open the operator popup of a filter line on a MySQL, a Redis and a MongoDB connection and copy the list. |
| FILT-04 | "Raw SQL" lets the user type the condition. What replaces it on Redis and MongoDB is not confirmed. | Open the column popup of a filter line on a Redis and a MongoDB connection. |
| FILT-35 | The docs say filters can be remembered per table ("Remember the last state"). Whether the filter lines themselves are kept between sessions is not confirmed. | Set two filters on a table, quit TablePlus, reopen the table. |
| STRUC-02 | The structure grid shows one row per column with attribute cells (name, data type, nullable, default, foreign key, check, comment and more). The exact attribute columns, their titles and order differ per engine and were not readable (built at run time). | Open the structure of the same test table on PostgreSQL, MySQL, MariaDB and SQLite and copy the header row. |
| STRUC-08 | The data type cell offers a list of types (opened with ⌥↩ like Set Value). The list per engine, and whether free text is accepted, is not confirmed. | Open the type list of a column on each SQL engine. |
| STRUC-10 | The default value cell has a menu with EMPTY, NULL, common defaults and an advanced entry that opens a popover with the tabs String, Expression and Sequence. The exact menu entries per engine are not confirmed. | Open the default menu of a column on each SQL engine. |
| STRUC-22 | The strings have "Reset auto increment" with a field for the next value. Where the command is offered, and for which engines, is not confirmed. | Search the context menus of a MySQL and a SQLite table in TablePlus for it. |
| STRUC-26 | The foreign key popover nib lists CASCADE, RESTRICT and NO ACTION for both actions; the docs also name SET NULL and SET DEFAULT. The run-time list per engine is not confirmed. | Open the On Update and On Delete popups of the foreign key popover on PostgreSQL and MySQL. |
| STRUC-28 | The docs say SQLite cannot add or remove a foreign key on an existing table. Whether the app hides the control, disables it or shows an error on commit is not confirmed. | Try to add a foreign key to an existing SQLite table in TablePlus. |
| STRUC-23 | How the foreign key popover is opened from the structure grid (click or double-click on the foreign key cell) is not confirmed in detail. | Click the foreign key cell of a column in the structure view. |
| STRUC-30 | The index grid has the name, a unique flag and the columns; the docs add algorithm, condition and comment where the engine supports them. The exact columns per engine are not confirmed. | Open the Index view of a table on each SQL engine and copy the header row. |
| STRUC-43 to STRUC-46 | The trigger popover has a list, an editor and an add button. How a trigger is renamed or deleted, and whether SQLite tables show the Triggers button, is not confirmed (the docs list MySQL, MariaDB and PostgreSQL). | Open Triggers on a table of each SQL engine; add, change and delete a trigger. |
| OBJ-09, OBJ-10, OBJ-12 | The truncate window has the options Cascade and Restart identity; the delete window has Cascade and Ignore foreign key checks. Which option is shown or enabled on which engine is not confirmed. The docs say a deletion waits for ⌘S; whether a truncation also waits is not confirmed. | Open both windows on PostgreSQL, MySQL and SQLite; truncate a test table and see whether ⌘S is needed. |
| OBJ-02, OBJ-03 | Creating a view or a materialized view opens an editor and ⌘S creates it. Whether the editor starts with a template and where the name is typed is not confirmed. | Choose New > View and New > Materialized View in TablePlus. |
| OBJ-16 | The sequence screen shows its values in text fields. Whether they can be changed and committed, and how a sequence is created or deleted from the item list, is not confirmed. | Open a sequence on PostgreSQL, change Increment, press ⌘S; look for New and Delete. |
| OBJ-22 | The type screen can add a value or an attribute. Which kinds of type can be created or changed, and how a new type is started, is not confirmed. | Open an enum and a composite type on PostgreSQL; look for a way to create a type. |
| OBJ-08 | Clone is confirmed for tables. Whether views or other items can be cloned, and whether indexes and keys are copied, is not confirmed. | Clone a table that has indexes and a foreign key; try Clone on a view. |
| SQL-36 | The context menu of the SQL editor text is built at run time and was not readable. | Right-click in the SQL editor of TablePlus and copy the menu. |
| SQL-12 | No command dedicated to explaining a query was found in the menus, the nibs or the docs. It may not exist. | Look for an explain command in the editor of TablePlus 27.5.0 on PostgreSQL and MySQL. |
| SQL-03 | The docs say Run Current runs the statement at the caret, or the selected text. How the current statement is bounded (separator, blank lines) is not confirmed in detail. | Run ⌘↩ with the caret inside the second of three statements, with and without a selection. |
| RES-06 | Result tabs are named Query 1, Query 2 and so on, or by a comment placed before the statement. The exact comment syntax was summarised from the docs and should be checked. | Read the docs page about splitting results into tabs again and try the comment forms. |
| RES-20 | The result grid menu has Set Value, Paste, Duplicate and Delete, so results can be edited. Under which conditions (one table, primary key in the result) is not confirmed. | Run a SELECT on one table and a JOIN in TablePlus and try to edit a cell. |
| RES-21, RES-23 | Whether clicking a column header of a result sorts the loaded rows, and whether the row detail sidebar follows the selected result row, is not confirmed. | Click a header of a query result in TablePlus; select a result row and press Space. |
| SQL-35 | Vim key binding is one setting. Which Vim commands are supported is not listed anywhere read. | Turn on Vim key binding in TablePlus and try the common motions, edits and modes. |
| SQL-10, SQL-38 to SQL-40, SQL-53 to SQL-58 | For MongoDB the editor swaps the row limit menu for a syntax menu. Which other editor functions (beautify, query params, row limit) apply to MongoDB and Redis is not confirmed. | Open the editor on a MongoDB and a Redis connection and go through the editor rows. |
| SQL-43, SQL-45, SQL-47 to SQL-51 | Autocomplete is confirmed for SQL (and for MongoDB collections and shell methods). What is suggested on Redis is not confirmed. | Type in the editor on a Redis connection. |
| STRUC-54, STRUC-55 | The docs say a view definition can be changed and committed with ⌘S, and that a materialized view definition is read-only. Whether a view definition is editable on every SQL engine, and whether the "View name" field renames the view, is not confirmed. | Change the definition and the name of a view on PostgreSQL, MySQL and SQLite. |
| IMEX-01 to IMEX-13, IMEX-16 to IMEX-23, IMEX-26 to IMEX-41, IMEX-43 to IMEX-47 | Export and import are confirmed for SQL tables. Which formats and windows are offered on Redis and MongoDB (for example no SQL tab, JSON documents) is not confirmed. | Open File > Export and File > Import on a Redis and a MongoDB connection in TablePlus. |
| IMEX-13 | The JSON and Excel tabs of the export windows show only a title in the nib. Whether they have options, and the exact shape of the JSON output, is not confirmed. | Export a small table as JSON and as Excel and read the files. |
| IMEX-03 | In the multi-table export each item has the switches Structure, Drop and Data under the title "Syntax includes:". Whether they apply to the SQL format only is not confirmed. | Open Export Tables..., switch between the format tabs and watch the three columns. |
| IMEX-33 | The import wizards can create a new table (detect column types, or make all columns text). The steps to name the new table are not confirmed. | Import a CSV file with "Create new table" ticked. |
| IMEX-42 | The insert option (stop on error, replace, update on duplicate) is documented for PostgreSQL, MySQL and MariaDB, with replace for MySQL and MariaDB only. What SQLite shows is not confirmed. | Open the CSV import wizard on a SQLite connection. |
| BAK-01, BAK-10 | The 27.5.0 menu nib has backup and restore under Tools as "(Legacy)" items. The docs and one export window text still point to File > Backup... and File > Restore.... Whether File gets those items at run time is not confirmed. | Open the File and Tools menus of TablePlus 27.5.0 with a PostgreSQL workspace in front. |
| BAK-05, BAK-14 | The option menus of the backup and restore windows are filled from the dump tool of the chosen version; the nib holds only two samples. The full lists were not read. | Open "Add option..." in both windows for PostgreSQL and for MySQL. |
| BAK-09, BAK-15 | What happens after "Start backup..." and "Start restore..." (file dialog, progress, result message, password prompts) is not confirmed in detail. | Back up and restore a small test database on PostgreSQL and MySQL. |
| USER-11 | The PostgreSQL user window has a table privileges tab with available and granted lists. How the schema, table or column is picked and how a privilege is moved between the lists is not confirmed in detail. | Grant and revoke a table privilege for a test role in TablePlus. |
| USER-24 | The MySQL user window has a database privileges tab with a database list and available and granted lists. The exact steps are not confirmed. | Grant and revoke a database privilege for a test user in TablePlus. |
| PROC-02, PROC-03 | The process grid shows what the server returns; its columns per engine, and what the database list on the left does on PostgreSQL, were not read. | Open the process list on PostgreSQL and on MySQL and copy the header row. |
| SAFE-04, SAFE-05, SAFE-08, SAFE-10 to SAFE-12 | Safe mode levels can be set on every connection form. How the password prompt works for drivers without a separate password field (MongoDB URL, SQLite) or with an optional password (Redis) is not confirmed. | Set Safe Mode 1 on a MongoDB, a SQLite and a Redis test connection and run a command. |
| SAFE-14 | The docs say the prompt covers queries sent to the server. Whether imports, object deletion and background reloads also ask is not confirmed. | In Safe Mode 1, run an import, drop a table and reload the workspace. |
| REDIS-01 to REDIS-13, REDIS-16, REDIS-28 | No docs page describes the Redis screens and the app was not launched. The commands inside the Redis driver show what can be read and written, but not what the item list shows, how keys are grouped, or the steps of each operation. | Go through a Redis test server in TablePlus 27.5.0: item list, database switcher, grid, each key type, add, edit, rename, expire, delete, filter and the editor. |
| REDIS-17 to REDIS-27, MONGO-15, MONGO-16, MONGO-21 | The Redis driver holds the write commands SET, HMSET, RPUSH, LPUSH, LSET, LINSERT, SADD, JSON.SET, EXPIRE, PERSIST, RENAMENX and DEL. No write command for sorted sets or streams was found. How each write is started in the screens is not confirmed. | Edit one key of each type on a Redis test server in TablePlus and read the console log. |
| MONGO-01 to MONGO-03, MONGO-05 to MONGO-09, MONGO-34 | MongoDB has no docs page of its own. The Json and Tree views are documented; the item list, the Data grid, the structure and index views, collection management and the filter operators were not confirmed. | Go through a MongoDB test server in TablePlus 27.5.0: item list, Data, Json, Tree, Structure, Index, create, rename and drop a collection, filter. |
| MONGO-28 to MONGO-33 | The MongoDB driver holds a subset of shell methods. The methods named in these rows were read from the driver; whether each one works in the editor as in the real shell is not confirmed. | Run each listed method against a MongoDB test server in the TablePlus editor. |
| MONGO-26 | The editor has a second syntax "Mongo Command". Its input form (a command document) and how results are shown is not confirmed. | Choose Mongo Command in the editor and run a command document. |
| THEME-05 | The theme list of the settings pane is grouped in sections; the strings name System, Built-in and Custom, and each Git repository gets its own section. The exact section order and which themes sit in each is not confirmed. | Open Settings > Fonts & Themes in TablePlus and copy the list. |
| THEME-10 | The strings have "Base on" with the choices system, dark and light theme, and a message asking for a unique theme name. Where a custom theme gets its name and base (on Duplicate, or in a field of the pane) is not confirmed. | Duplicate a theme in TablePlus and look for the name and base fields. |
| THEME-26, THEME-27, THEME-29 to THEME-31 | The font size and spacing ranges (size 9 to 100, default 12; line height 1.0 to 5.0; sidebar padding 0 to 5) come from the docs; the nib shows the defaults 12 and 1.0. The range of the data table padding is not confirmed. | Step each stepper of the pane to both ends in TablePlus. |
| THEME-46, PREF-04 | The settings window is built in code, not from a nib. Pane names and option labels come from the string tables and the docs; the order of options inside each pane and their grouping are not confirmed. | Open each settings pane in TablePlus 27.5.0 and take a screenshot. |
| PREF-17, PREF-18 | The setting to estimate the row count of big tables has a number field; its default value was not read. A warning text about slow loading of rows exists, but which option it belongs to is not confirmed. | Read the field in Settings > Table in TablePlus and turn each option of the pane off once. |
| SEC-07 | The docs say the passcode is asked at start and after the app was in the background for the chosen time. Whether open workspaces are hidden while locked, and how a wrong passcode is reported, is not confirmed. | Enable a passcode on a test Mac, wait for the lock, type a wrong passcode. |
| KEY-135 | Several keys do different things depending on what has focus (⌘I, ⌘D, ⌘F, ⌘↩, Space, Esc). The menu nib gives one action per key; the other meanings come from tooltips and the docs. The exact focus rules are not confirmed. | Press each key with the grid, the filter bar, the editor, the structure view and the item list in focus. |
