//! Changes to the structure of a table, written as the statements that make them.

use crate::error::{CoreError, Result};
use crate::pg_objects;
use crate::sqlgen::{Dialect, quote_ident, quote_table};
use crate::types::{CheckInfo, ColumnInfo, ForeignKeyInfo, ObjectKind, TableRef, TriggerInfo};

/// A column as the structure view edits it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ColumnSpec {
    pub name: String,
    /// The type as it is written in SQL ("varchar(255)").
    pub data_type: String,
    pub nullable: bool,
    /// The default: a number, a text or an expression. `None` for no default.
    pub default_value: Option<String>,
    pub comment: Option<String>,
    pub is_auto_increment: bool,
    /// What else MySQL says about the column ("on update CURRENT_TIMESTAMP").
    pub extra: Option<String>,
}

impl From<&ColumnInfo> for ColumnSpec {
    fn from(c: &ColumnInfo) -> Self {
        ColumnSpec {
            name: c.name.clone(),
            data_type: c.data_type.clone(),
            nullable: c.nullable,
            default_value: c.default_value.clone(),
            comment: c.comment.clone(),
            is_auto_increment: c.is_auto_increment,
            extra: c.extra.clone(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct IndexSpec {
    pub name: String,
    pub columns: Vec<String>,
    pub is_unique: bool,
}

/// One change to a table. They are written in the order given, except that
/// the new name of the table comes last.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum StructureChange {
    AddColumn {
        column: ColumnSpec,
    },
    /// `from` is the column as it is now.
    ChangeColumn {
        from: ColumnSpec,
        to: ColumnSpec,
    },
    DropColumn {
        name: String,
    },
    /// Puts a column behind another one, or first when `after` is `None` (MySQL).
    MoveColumn {
        column: ColumnSpec,
        after: Option<String>,
    },
    AddIndex {
        index: IndexSpec,
    },
    ChangeIndex {
        from: IndexSpec,
        to: IndexSpec,
    },
    DropIndex {
        name: String,
    },
    RenameTable {
        name: String,
    },
    /// A key with no name is named by the database.
    AddForeignKey {
        key: ForeignKeyInfo,
    },
    DropForeignKey {
        name: String,
    },
    /// A check with no name is named by the database.
    AddCheck {
        check: CheckInfo,
    },
    /// `from` is the check as it is now.
    ChangeCheck {
        from: CheckInfo,
        to: CheckInfo,
    },
    DropCheck {
        name: String,
    },
    /// Makes a sequence in the schema of the table, unless it is there (PostgreSQL).
    CreateSequence {
        name: String,
    },
    /// Puts a primary key on these columns in place of the present one.
    /// `old_name` is the constraint to remove; `None` when the table has no key.
    ChangePrimaryKey {
        old_name: Option<String>,
        columns: Vec<String>,
    },
    /// Makes the table itself; the table of the call is the new one.
    /// `primary_key` names the columns of the key, in order.
    CreateTable {
        columns: Vec<ColumnSpec>,
        primary_key: Vec<String>,
        indexes: Vec<IndexSpec>,
        foreign_keys: Vec<ForeignKeyInfo>,
        checks: Vec<CheckInfo>,
    },
}

/// What a foreign key can do when the row it points at changes or goes.
pub const FOREIGN_KEY_ACTIONS: [&str; 5] = [
    "NO ACTION",
    "RESTRICT",
    "CASCADE",
    "SET NULL",
    "SET DEFAULT",
];

/// `[CONSTRAINT name] FOREIGN KEY (a) REFERENCES t (b) [ON UPDATE x] [ON DELETE y]`.
/// A key that names no schema points into the schema of its own table.
fn foreign_key_clause(dialect: Dialect, table: &TableRef, key: &ForeignKeyInfo) -> Result<String> {
    let clean = |names: &[String]| -> Vec<String> {
        names
            .iter()
            .map(|n| n.trim().to_string())
            .filter(|n| !n.is_empty())
            .collect()
    };
    let columns = clean(&key.columns);
    let referenced = clean(&key.referenced_columns);
    if columns.is_empty() {
        return Err(CoreError::invalid(
            "A foreign key needs at least one column.",
        ));
    }
    if key.referenced_table.trim().is_empty() {
        return Err(CoreError::invalid(
            "Choose the table the foreign key points at.",
        ));
    }
    if referenced.is_empty() {
        return Err(CoreError::invalid(
            "Name the columns the foreign key points at.",
        ));
    }
    if referenced.len() != columns.len() {
        return Err(CoreError::invalid(format!(
            "The foreign key has {} of this table's columns but points at {}. The two counts must be the same.",
            columns.len(),
            referenced.len()
        )));
    }
    let action = |text: &str, what: &str| -> Result<Option<String>> {
        let wanted = text.trim().to_uppercase();
        if wanted.is_empty() || wanted == "NO ACTION" {
            return Ok(None);
        }
        if !FOREIGN_KEY_ACTIONS.contains(&wanted.as_str()) {
            return Err(CoreError::invalid(format!(
                "\"{}\" is not something a foreign key can do {what}.",
                text.trim()
            )));
        }
        if wanted == "SET DEFAULT" && dialect == Dialect::Mysql {
            return Err(CoreError::invalid(
                "MySQL has no SET DEFAULT for a foreign key.",
            ));
        }
        Ok(Some(wanted))
    };
    let list = |names: &[String]| -> String {
        names
            .iter()
            .map(|n| quote_ident(dialect, n))
            .collect::<Vec<_>>()
            .join(", ")
    };
    let target = TableRef {
        // SQLite takes no schema here: a key always points into its own database file.
        schema: if dialect == Dialect::Sqlite {
            None
        } else {
            key.referenced_schema
                .clone()
                .filter(|s| !s.trim().is_empty())
                .or_else(|| table.schema.clone())
        },
        name: key.referenced_table.trim().to_string(),
    };
    let mut out = String::new();
    if !key.name.trim().is_empty() {
        out.push_str(&format!(
            "CONSTRAINT {} ",
            quote_ident(dialect, key.name.trim())
        ));
    }
    out.push_str(&format!(
        "FOREIGN KEY ({}) REFERENCES {} ({})",
        list(&columns),
        quote_table(dialect, &target),
        list(&referenced)
    ));
    if let Some(a) = action(&key.on_update, "on update")? {
        out.push_str(&format!(" ON UPDATE {a}"));
    }
    if let Some(a) = action(&key.on_delete, "on delete")? {
        out.push_str(&format!(" ON DELETE {a}"));
    }
    Ok(out)
}

const SQLITE_NO_CHECK_CHANGE: &str = "SQLite cannot add or remove a check on a table that exists. Make a new table with the check and copy the rows.";

/// `[CONSTRAINT name] CHECK (condition) [options]`.
fn check_clause(dialect: Dialect, check: &CheckInfo) -> Result<String> {
    let expression = check.expression.trim();
    if expression.is_empty() {
        return Err(CoreError::invalid(if check.name.trim().is_empty() {
            "Write the condition of the check.".to_string()
        } else {
            format!(
                "Write the condition of the check \"{}\".",
                check.name.trim()
            )
        }));
    }
    let mut out = String::new();
    if !check.name.trim().is_empty() {
        out.push_str(&format!(
            "CONSTRAINT {} ",
            quote_ident(dialect, check.name.trim())
        ));
    }
    out.push_str(&format!("CHECK ({expression})"));
    if !check.options.trim().is_empty() {
        out.push(' ');
        out.push_str(check.options.trim());
    }
    Ok(out)
}

const SQLITE_NO_KEY_CHANGE: &str = "SQLite cannot add or remove a foreign key on a table that exists. Make a new table with the key and copy the rows.";

pub fn quote_text(dialect: Dialect, text: &str) -> String {
    let mut out = String::from("'");
    for c in text.chars() {
        match (dialect, c) {
            (_, '\'') => out.push_str("''"),
            (Dialect::Mysql, '\\') => out.push_str("\\\\"),
            (_, c) => out.push(c),
        }
    }
    out.push('\'');
    out
}

const DEFAULT_WORDS: &[&str] = &[
    "null",
    "true",
    "false",
    "current_timestamp",
    "current_date",
    "current_time",
    "current_user",
    "localtime",
    "localtimestamp",
];

/// The default as SQL. A number, a quoted text, a known word or anything with
/// brackets or a cast is taken as written; any other text becomes a string.
pub fn default_sql(dialect: Dialect, text: &str) -> String {
    let t = text.trim();
    let lower = t.to_ascii_lowercase();
    let as_written = (!t.is_empty() && t.parse::<f64>().is_ok())
        || t.starts_with('\'')
        || t.contains('(')
        || t.contains("::")
        || DEFAULT_WORDS.contains(&lower.as_str())
        || (lower.len() > 2 && (lower.starts_with("b'") || lower.starts_with("x'")));
    if as_written {
        t.to_string()
    } else {
        quote_text(dialect, text)
    }
}

fn check_column(dialect: Dialect, column: &ColumnSpec) -> Result<()> {
    if column.name.trim().is_empty() {
        return Err(CoreError::invalid("A column needs a name."));
    }
    if column.data_type.trim().is_empty() && dialect != Dialect::Sqlite {
        return Err(CoreError::invalid(format!(
            "The column \"{}\" needs a data type.",
            column.name
        )));
    }
    Ok(())
}

fn check_index(index: &IndexSpec) -> Result<()> {
    if index.name.trim().is_empty() {
        return Err(CoreError::invalid("An index needs a name."));
    }
    if index.columns.is_empty() {
        return Err(CoreError::invalid(format!(
            "The index \"{}\" needs at least one column.",
            index.name
        )));
    }
    Ok(())
}

/// In front of a collation of its own in the extras of a MySQL column.
pub const COLLATE: &str = "COLLATE ";

/// MySQL writes a changed column out in full, and what a computed one computes is not known here.
fn check_not_computed(dialect: Dialect, column: &ColumnSpec) -> Result<()> {
    let computed = column
        .extra
        .as_deref()
        .is_some_and(|e| e.to_ascii_uppercase().contains(" GENERATED"));
    if dialect == Dialect::Mysql && computed {
        return Err(CoreError::invalid(format!(
            "The column \"{}\" is computed from other columns and cannot be changed here. Use a statement in the SQL editor.",
            column.name
        )));
    }
    Ok(())
}

/// Whether values of this MySQL type are text, which has a collation.
fn has_collation(data_type: &str) -> bool {
    let name = data_type.trim().to_ascii_lowercase();
    let name = name.split(['(', ' ']).next().unwrap_or_default();
    name.ends_with("char") || name.ends_with("text") || name == "enum" || name == "set"
}

/// A column the way `CREATE TABLE` and `ADD COLUMN` write it.
fn column_definition(dialect: Dialect, c: &ColumnSpec) -> String {
    let mut out = quote_ident(dialect, c.name.trim());
    if !c.data_type.trim().is_empty() {
        out.push(' ');
        out.push_str(c.data_type.trim());
    }
    let (extra, collation) = match c.extra.as_deref() {
        Some(e) if dialect == Dialect::Mysql => match e.split_once(COLLATE) {
            Some((before, name)) => (before.trim(), Some(name.trim())),
            None => (e.trim(), None),
        },
        _ => ("", None),
    };
    if let Some(name) = collation.filter(|_| has_collation(&c.data_type)) {
        out.push_str(&format!(" COLLATE {name}"));
    }
    match (dialect, c.nullable) {
        (_, false) => out.push_str(" NOT NULL"),
        // MySQL makes some types NOT NULL unless told otherwise.
        (Dialect::Mysql, true) => out.push_str(" NULL"),
        _ => {}
    }
    if let Some(default) = &c.default_value {
        out.push_str(" DEFAULT ");
        out.push_str(&default_sql(dialect, default));
    }
    if dialect == Dialect::Mysql {
        if c.is_auto_increment {
            out.push_str(" AUTO_INCREMENT");
        }
        if !extra.is_empty() {
            out.push(' ');
            out.push_str(extra);
        }
        if let Some(comment) = c.comment.as_deref().filter(|t| !t.is_empty()) {
            out.push_str(" COMMENT ");
            out.push_str(&quote_text(dialect, comment));
        }
    }
    out
}

fn comment_statement(dialect: Dialect, table: &str, column: &str, comment: Option<&str>) -> String {
    format!(
        "COMMENT ON COLUMN {table}.{} IS {}",
        quote_ident(dialect, column),
        match comment.filter(|t| !t.is_empty()) {
            Some(text) => quote_text(dialect, text),
            None => "NULL".to_string(),
        }
    )
}

fn create_index(dialect: Dialect, table: &TableRef, index: &IndexSpec) -> String {
    // SQLite names the schema on the index and takes the table without one.
    let (name, on) = match dialect {
        Dialect::Sqlite => (
            quote_table(
                dialect,
                &TableRef {
                    schema: table.schema.clone(),
                    name: index.name.trim().to_string(),
                },
            ),
            quote_ident(dialect, &table.name),
        ),
        _ => (
            quote_ident(dialect, index.name.trim()),
            quote_table(dialect, table),
        ),
    };
    format!(
        "CREATE {}INDEX {name} ON {on} ({})",
        if index.is_unique { "UNIQUE " } else { "" },
        index
            .columns
            .iter()
            .map(|c| quote_ident(dialect, c))
            .collect::<Vec<_>>()
            .join(", ")
    )
}

fn drop_index(dialect: Dialect, table: &TableRef, name: &str) -> String {
    match dialect {
        Dialect::Mysql => format!(
            "DROP INDEX {} ON {}",
            quote_ident(dialect, name),
            quote_table(dialect, table)
        ),
        // The index lives in the schema of its table.
        Dialect::Postgres | Dialect::Sqlite => format!(
            "DROP INDEX {}",
            quote_table(
                dialect,
                &TableRef {
                    schema: table.schema.clone(),
                    name: name.to_string()
                }
            )
        ),
    }
}

fn none_if_empty(text: &Option<String>) -> Option<&str> {
    text.as_deref().filter(|t| !t.is_empty())
}

/// The statements that make the changes, without the closing semicolons.
pub fn structure_statements(
    dialect: Dialect,
    table: &TableRef,
    changes: &[StructureChange],
) -> Result<Vec<String>> {
    let t = quote_table(dialect, table);
    let mut out = Vec::new();
    let mut rename = None;
    for change in changes {
        match change {
            StructureChange::CreateTable {
                columns,
                primary_key,
                indexes,
                foreign_keys,
                checks,
            } => {
                if table.name.trim().is_empty() {
                    return Err(CoreError::invalid("The table needs a name."));
                }
                if columns.is_empty() {
                    return Err(CoreError::invalid("A table needs at least one column."));
                }
                let mut lines = Vec::new();
                let mut seen: Vec<String> = Vec::new();
                for column in columns {
                    check_column(dialect, column)?;
                    let name = column.name.trim().to_lowercase();
                    if seen.contains(&name) {
                        return Err(CoreError::invalid(format!(
                            "Two columns are named \"{}\".",
                            column.name.trim()
                        )));
                    }
                    seen.push(name);
                    lines.push(format!("  {}", column_definition(dialect, column)));
                }
                if !primary_key.is_empty() {
                    let key: Vec<String> = primary_key
                        .iter()
                        .map(|c| quote_ident(dialect, c.trim()))
                        .collect();
                    lines.push(format!("  PRIMARY KEY ({})", key.join(", ")));
                }
                for key in foreign_keys {
                    lines.push(format!("  {}", foreign_key_clause(dialect, table, key)?));
                }
                for check in checks {
                    lines.push(format!("  {}", check_clause(dialect, check)?));
                }
                out.push(format!("CREATE TABLE {t} (\n{}\n)", lines.join(",\n")));
                if dialect == Dialect::Postgres {
                    for column in columns {
                        if none_if_empty(&column.comment).is_some() {
                            out.push(comment_statement(
                                dialect,
                                &t,
                                column.name.trim(),
                                column.comment.as_deref(),
                            ));
                        }
                    }
                }
                for index in indexes {
                    check_index(index)?;
                    out.push(create_index(dialect, table, index));
                }
            }
            StructureChange::AddForeignKey { key } => {
                if dialect == Dialect::Sqlite {
                    return Err(CoreError::invalid(SQLITE_NO_KEY_CHANGE));
                }
                out.push(format!(
                    "ALTER TABLE {t} ADD {}",
                    foreign_key_clause(dialect, table, key)?
                ));
            }
            StructureChange::DropForeignKey { name } => {
                if dialect == Dialect::Sqlite {
                    return Err(CoreError::invalid(SQLITE_NO_KEY_CHANGE));
                }
                if name.trim().is_empty() {
                    return Err(CoreError::invalid(
                        "This foreign key has no name, so it cannot be removed here.",
                    ));
                }
                out.push(format!(
                    "ALTER TABLE {t} DROP {} {}",
                    if dialect == Dialect::Mysql {
                        "FOREIGN KEY"
                    } else {
                        "CONSTRAINT"
                    },
                    quote_ident(dialect, name.trim())
                ));
            }
            StructureChange::AddCheck { .. }
            | StructureChange::ChangeCheck { .. }
            | StructureChange::DropCheck { .. }
                if dialect == Dialect::Sqlite =>
            {
                return Err(CoreError::invalid(SQLITE_NO_CHECK_CHANGE));
            }
            StructureChange::CreateSequence { name } => {
                if dialect != Dialect::Postgres {
                    return Err(CoreError::invalid("Only PostgreSQL has sequences here."));
                }
                if name.trim().is_empty() {
                    return Err(CoreError::invalid("The sequence needs a name."));
                }
                out.push(format!(
                    "CREATE SEQUENCE IF NOT EXISTS {}",
                    quote_table(
                        dialect,
                        &TableRef {
                            schema: table.schema.clone(),
                            name: name.trim().to_string(),
                        }
                    )
                ));
            }
            StructureChange::ChangePrimaryKey { old_name, columns } => {
                if dialect == Dialect::Sqlite {
                    return Err(CoreError::invalid(
                        "SQLite cannot change the primary key of a table that exists. Make a new table with the key and copy the rows.",
                    ));
                }
                let mut parts = Vec::new();
                if let Some(old) = old_name {
                    parts.push(if dialect == Dialect::Mysql {
                        "DROP PRIMARY KEY".to_string()
                    } else {
                        format!("DROP CONSTRAINT {}", quote_ident(dialect, old))
                    });
                }
                if !columns.is_empty() {
                    let key: Vec<String> = columns
                        .iter()
                        .map(|c| quote_ident(dialect, c.trim()))
                        .collect();
                    parts.push(format!("ADD PRIMARY KEY ({})", key.join(", ")));
                }
                if !parts.is_empty() {
                    out.push(format!("ALTER TABLE {t} {}", parts.join(", ")));
                }
            }
            StructureChange::AddCheck { check } => out.push(format!(
                "ALTER TABLE {t} ADD {}",
                check_clause(dialect, check)?
            )),
            StructureChange::ChangeCheck { from, to } => {
                let clause = check_clause(dialect, to)?;
                let old = quote_ident(dialect, &from.name);
                let same_rest = from.expression == to.expression && from.options == to.options;
                if same_rest && from.name == to.name.trim() {
                    continue;
                }
                if same_rest && dialect == Dialect::Postgres && !to.name.trim().is_empty() {
                    // The rows are not checked again for a new name.
                    out.push(format!(
                        "ALTER TABLE {t} RENAME CONSTRAINT {old} TO {}",
                        quote_ident(dialect, to.name.trim())
                    ));
                } else {
                    // One statement, so a condition the rows do not meet leaves the old check.
                    out.push(format!(
                        "ALTER TABLE {t} DROP CONSTRAINT {old}, ADD {clause}"
                    ));
                }
            }
            StructureChange::DropCheck { name } => out.push(format!(
                "ALTER TABLE {t} DROP CONSTRAINT {}",
                quote_ident(dialect, name.trim())
            )),
            StructureChange::AddColumn { column } => {
                check_column(dialect, column)?;
                out.push(format!(
                    "ALTER TABLE {t} ADD COLUMN {}",
                    column_definition(dialect, column)
                ));
                if dialect == Dialect::Postgres && none_if_empty(&column.comment).is_some() {
                    out.push(comment_statement(
                        dialect,
                        &t,
                        column.name.trim(),
                        column.comment.as_deref(),
                    ));
                }
            }
            StructureChange::ChangeColumn { from, to } => {
                check_column(dialect, to)?;
                let old = quote_ident(dialect, &from.name);
                let new = quote_ident(dialect, to.name.trim());
                let renamed = from.name != to.name.trim();
                let rest_changed = from.data_type.trim() != to.data_type.trim()
                    || from.nullable != to.nullable
                    || from.default_value != to.default_value
                    || none_if_empty(&from.comment) != none_if_empty(&to.comment);
                match dialect {
                    Dialect::Mysql => {
                        if rest_changed {
                            check_not_computed(dialect, from)?;
                            out.push(format!(
                                "ALTER TABLE {t} CHANGE COLUMN {old} {}",
                                column_definition(dialect, to)
                            ));
                        } else if renamed {
                            out.push(format!("ALTER TABLE {t} RENAME COLUMN {old} TO {new}"));
                        }
                    }
                    Dialect::Sqlite => {
                        if from.data_type.trim() != to.data_type.trim()
                            || from.nullable != to.nullable
                            || from.default_value != to.default_value
                        {
                            return Err(CoreError::invalid(format!(
                                "SQLite cannot change the type, the NULL rule or the default of the column \"{}\". Only its name can be changed.",
                                from.name
                            )));
                        }
                        if renamed {
                            out.push(format!("ALTER TABLE {t} RENAME COLUMN {old} TO {new}"));
                        }
                    }
                    Dialect::Postgres => {
                        if renamed {
                            out.push(format!("ALTER TABLE {t} RENAME COLUMN {old} TO {new}"));
                        }
                        if from.data_type.trim() != to.data_type.trim() {
                            let ty = to.data_type.trim();
                            out.push(format!(
                                "ALTER TABLE {t} ALTER COLUMN {new} TYPE {ty} USING {new}::{ty}"
                            ));
                        }
                        if from.default_value != to.default_value {
                            out.push(match &to.default_value {
                                Some(d) => format!(
                                    "ALTER TABLE {t} ALTER COLUMN {new} SET DEFAULT {}",
                                    default_sql(dialect, d)
                                ),
                                None => format!("ALTER TABLE {t} ALTER COLUMN {new} DROP DEFAULT"),
                            });
                        }
                        if from.nullable != to.nullable {
                            out.push(format!(
                                "ALTER TABLE {t} ALTER COLUMN {new} {} NOT NULL",
                                if to.nullable { "DROP" } else { "SET" }
                            ));
                        }
                        if none_if_empty(&from.comment) != none_if_empty(&to.comment) {
                            out.push(comment_statement(
                                dialect,
                                &t,
                                to.name.trim(),
                                to.comment.as_deref(),
                            ));
                        }
                    }
                }
            }
            StructureChange::DropColumn { name } => {
                out.push(format!(
                    "ALTER TABLE {t} DROP COLUMN {}",
                    quote_ident(dialect, name)
                ));
            }
            StructureChange::MoveColumn { column, after } => {
                if dialect != Dialect::Mysql {
                    return Err(CoreError::invalid(
                        "Only MySQL and MariaDB can put a column in another place.",
                    ));
                }
                check_column(dialect, column)?;
                check_not_computed(dialect, column)?;
                out.push(format!(
                    "ALTER TABLE {t} MODIFY COLUMN {} {}",
                    column_definition(dialect, column),
                    match after {
                        Some(name) => format!("AFTER {}", quote_ident(dialect, name.trim())),
                        None => "FIRST".to_string(),
                    }
                ));
            }
            StructureChange::AddIndex { index } => {
                check_index(index)?;
                out.push(create_index(dialect, table, index));
            }
            StructureChange::ChangeIndex { from, to } => {
                check_index(to)?;
                let same_rest = from.columns == to.columns && from.is_unique == to.is_unique;
                if same_rest && from.name == to.name.trim() {
                    continue;
                }
                match (dialect, same_rest) {
                    (Dialect::Postgres, true) => out.push(format!(
                        "ALTER INDEX {} RENAME TO {}",
                        quote_table(
                            dialect,
                            &TableRef {
                                schema: table.schema.clone(),
                                name: from.name.clone()
                            }
                        ),
                        quote_ident(dialect, to.name.trim())
                    )),
                    (Dialect::Mysql, true) => out.push(format!(
                        "ALTER TABLE {t} RENAME INDEX {} TO {}",
                        quote_ident(dialect, &from.name),
                        quote_ident(dialect, to.name.trim())
                    )),
                    _ => {
                        out.push(drop_index(dialect, table, &from.name));
                        out.push(create_index(dialect, table, to));
                    }
                }
            }
            StructureChange::DropIndex { name } => out.push(drop_index(dialect, table, name)),
            StructureChange::RenameTable { name } => {
                if name.trim().is_empty() {
                    return Err(CoreError::invalid("A table needs a name."));
                }
                if name.trim() != table.name {
                    let new = TableRef {
                        schema: table.schema.clone(),
                        name: name.trim().to_string(),
                    };
                    rename = Some(if dialect == Dialect::Mysql {
                        // Works on views too, which ALTER TABLE does not on MySQL.
                        format!("RENAME TABLE {t} TO {}", quote_table(dialect, &new))
                    } else {
                        format!(
                            "ALTER TABLE {t} RENAME TO {}",
                            quote_ident(dialect, name.trim())
                        )
                    });
                }
            }
        }
    }
    out.extend(rename);
    Ok(out)
}

/// What an item of the list is, as far as dropping it goes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ItemType {
    Table,
    View,
    MaterializedView,
    Function,
    Procedure,
    Sequence,
    Type,
}

/// Something done to a whole table or view.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ItemChange {
    /// `cascade` also drops what depends on the item (PostgreSQL).
    /// `ignore_foreign_keys` switches the foreign key checks off for the statement (MySQL).
    Drop {
        item_type: ItemType,
        cascade: bool,
        ignore_foreign_keys: bool,
    },
    /// Removes all rows. `cascade` and `restart_identity` are PostgreSQL's.
    Truncate {
        cascade: bool,
        restart_identity: bool,
    },
    /// A new table with the same columns, and the same rows when `with_rows` is set.
    Clone { name: String, with_rows: bool },
    /// The value the next new row gets in this column, which the server counts up.
    ResetAutoIncrement { column: String, next: u64 },
}

/// One item and what is done to it.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ItemOperation {
    pub item: TableRef,
    /// The arguments of a PostgreSQL function or procedure: several can share one name.
    pub arguments: Option<String>,
    pub change: ItemChange,
}

/// The statements for the operations, in their order, without the closing semicolons.
pub fn item_statements(dialect: Dialect, operations: &[ItemOperation]) -> Result<Vec<String>> {
    let mut out = Vec::new();
    for operation in operations {
        let t = quote_table(dialect, &operation.item);
        match &operation.change {
            ItemChange::Drop {
                item_type,
                cascade,
                ignore_foreign_keys,
            } => {
                let what = match item_type {
                    ItemType::Table => "TABLE",
                    ItemType::View => "VIEW",
                    ItemType::MaterializedView if dialect == Dialect::Postgres => {
                        "MATERIALIZED VIEW"
                    }
                    ItemType::MaterializedView => "VIEW",
                    ItemType::Function => "FUNCTION",
                    ItemType::Procedure => "PROCEDURE",
                    ItemType::Sequence => "SEQUENCE",
                    ItemType::Type => "TYPE",
                };
                let routine = matches!(item_type, ItemType::Function | ItemType::Procedure);
                let arguments = match &operation.arguments {
                    Some(arguments) if routine && dialect == Dialect::Postgres => {
                        format!("({arguments})")
                    }
                    _ => String::new(),
                };
                let cascade = if *cascade && dialect == Dialect::Postgres {
                    " CASCADE"
                } else {
                    ""
                };
                let unchecked = *ignore_foreign_keys && dialect == Dialect::Mysql;
                if unchecked {
                    out.push("SET FOREIGN_KEY_CHECKS = 0".to_string());
                }
                out.push(format!("DROP {what} {t}{arguments}{cascade}"));
                if unchecked {
                    out.push("SET FOREIGN_KEY_CHECKS = 1".to_string());
                }
            }
            ItemChange::Truncate {
                cascade,
                restart_identity,
            } => out.push(match dialect {
                Dialect::Postgres => format!(
                    "TRUNCATE TABLE {t}{}{}",
                    if *restart_identity {
                        " RESTART IDENTITY"
                    } else {
                        ""
                    },
                    if *cascade { " CASCADE" } else { "" }
                ),
                Dialect::Mysql => format!("TRUNCATE TABLE {t}"),
                // SQLite has no TRUNCATE.
                Dialect::Sqlite => format!("DELETE FROM {t}"),
            }),
            ItemChange::ResetAutoIncrement { column, next } => match dialect {
                Dialect::Mysql => out.push(format!("ALTER TABLE {t} AUTO_INCREMENT = {next}")),
                Dialect::Postgres => out.push(format!(
                    "SELECT setval(pg_get_serial_sequence({}, {}), {next}, false)",
                    quote_text(dialect, &t),
                    quote_text(dialect, column)
                )),
                Dialect::Sqlite => {
                    // The counter holds the last value given; it has no line before the first row.
                    let last = next.saturating_sub(1);
                    let counters = match &operation.item.schema {
                        Some(schema) => {
                            format!("{}.sqlite_sequence", quote_ident(dialect, schema))
                        }
                        None => "sqlite_sequence".to_string(),
                    };
                    let name = quote_text(dialect, &operation.item.name);
                    out.push(format!("DELETE FROM {counters} WHERE name = {name}"));
                    out.push(format!(
                        "INSERT INTO {counters} (name, seq) VALUES ({name}, {last})"
                    ));
                }
            },
            ItemChange::Clone { name, with_rows } => {
                let name = name.trim();
                if name.is_empty() {
                    return Err(CoreError::invalid("The copy needs a name."));
                }
                if name == operation.item.name {
                    return Err(CoreError::invalid(
                        "The copy needs a name of its own, different from the table's.",
                    ));
                }
                let new = quote_table(
                    dialect,
                    &TableRef {
                        schema: operation.item.schema.clone(),
                        name: name.to_string(),
                    },
                );
                match dialect {
                    Dialect::Postgres => {
                        out.push(format!("CREATE TABLE {new} (LIKE {t} INCLUDING ALL)"));
                        if *with_rows {
                            out.push(format!("INSERT INTO {new} SELECT * FROM {t}"));
                        }
                    }
                    Dialect::Mysql => {
                        out.push(format!("CREATE TABLE {new} LIKE {t}"));
                        if *with_rows {
                            out.push(format!("INSERT INTO {new} SELECT * FROM {t}"));
                        }
                    }
                    // Columns and rows only: SQLite cannot copy keys and indexes in one statement.
                    Dialect::Sqlite => out.push(format!(
                        "CREATE TABLE {new} AS SELECT * FROM {t}{}",
                        if *with_rows { "" } else { " WHERE 0" }
                    )),
                }
            }
        }
    }
    Ok(out)
}

/// The query that reads how an item is defined, and the column of its answer
/// that holds the text. PostgreSQL gives a view's SELECT only; `definition_text`
/// puts the CREATE line in front.
pub fn definition_query(
    dialect: Dialect,
    object: &TableRef,
    kind: ObjectKind,
) -> Result<(String, usize)> {
    let name = quote_text(dialect, &object.name);
    let t = quote_table(dialect, object);
    Ok(match dialect {
        Dialect::Postgres => {
            let schema = match &object.schema {
                Some(schema) => format!("n.nspname = {}", quote_text(dialect, schema)),
                None => "n.nspname = current_schema()".to_string(),
            };
            match kind {
                ObjectKind::Function | ObjectKind::Procedure => (
                    format!(
                        "SELECT pg_get_functiondef(p.oid) FROM pg_proc p \
                         JOIN pg_namespace n ON n.oid = p.pronamespace \
                         WHERE p.proname = {name} AND {schema} AND p.prokind IN ('f', 'p') \
                         ORDER BY p.oid"
                    ),
                    0,
                ),
                ObjectKind::View | ObjectKind::MaterializedView => (
                    format!(
                        "SELECT pg_get_viewdef(c.oid, true) FROM pg_class c \
                         JOIN pg_namespace n ON n.oid = c.relnamespace \
                         WHERE c.relname = {name} AND {schema} AND c.relkind IN ('v', 'm')"
                    ),
                    0,
                ),
                ObjectKind::Table => (postgres_table_script(&name, &schema), 0),
                // These two are written out in pg_objects.rs.
                ObjectKind::Sequence => (pg_objects::sequence_query(object), 0),
                ObjectKind::Type => (pg_objects::type_query(object), 0),
            }
        }
        Dialect::Mysql => match kind {
            ObjectKind::Function => (format!("SHOW CREATE FUNCTION {t}"), 2),
            ObjectKind::Procedure => (format!("SHOW CREATE PROCEDURE {t}"), 2),
            ObjectKind::View | ObjectKind::MaterializedView => (format!("SHOW CREATE VIEW {t}"), 1),
            ObjectKind::Table | ObjectKind::Sequence | ObjectKind::Type => {
                (format!("SHOW CREATE TABLE {t}"), 1)
            }
        },
        Dialect::Sqlite => {
            let master = match &object.schema {
                Some(schema) => format!("{}.sqlite_master", quote_ident(dialect, schema)),
                None => "sqlite_master".to_string(),
            };
            (
                format!(
                    "SELECT sql FROM {master} WHERE sql IS NOT NULL \
                     AND ((name = {name} AND type IN ('table', 'view')) \
                     OR (tbl_name = {name} AND type = 'index')) ORDER BY type = 'index', name"
                ),
                0,
            )
        }
    })
}

/// The statements that make a table again, one per row, put together from the catalog:
/// PostgreSQL has no command for it. `name` is a quoted text and `schema` a condition on `n`.
/// The newer catalog columns are read through `to_jsonb`, so older servers simply have none.
fn postgres_table_script(name: &str, schema: &str) -> String {
    format!(
        "WITH t AS ( \
           SELECT c.oid, c.relkind, c.relpersistence, c.relispartition, c.relpartbound, \
                  format('%I.%I', n.nspname, c.relname) AS full_name \
           FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
           WHERE c.relname = {name} AND {schema} AND c.relkind IN ('r', 'p') \
         ), parents AS ( \
           SELECT string_agg(format('%I.%I', n.nspname, p.relname), ', ' ORDER BY i.inhseqno) AS names \
           FROM t JOIN pg_inherits i ON i.inhrelid = t.oid \
           JOIN pg_class p ON p.oid = i.inhparent JOIN pg_namespace n ON n.oid = p.relnamespace \
         ), lines AS ( \
           SELECT 0 AS part, a.attnum::int AS place, ''::text AS label, \
                  '  ' || quote_ident(a.attname) || ' ' || format_type(a.atttypid, a.atttypmod) \
                  || CASE WHEN a.attcollation <> 0 AND a.attcollation <> ty.typcollation \
                          THEN (SELECT format(' COLLATE %I.%I', cn.nspname, co.collname) \
                                FROM pg_collation co JOIN pg_namespace cn ON cn.oid = co.collnamespace \
                                WHERE co.oid = a.attcollation) ELSE '' END \
                  || CASE WHEN COALESCE(to_jsonb(a)->>'attgenerated', '') <> '' \
                          THEN ' GENERATED ALWAYS AS (' || pg_get_expr(d.adbin, d.adrelid) || ')' \
                               || CASE to_jsonb(a)->>'attgenerated' WHEN 's' THEN ' STORED' ELSE ' VIRTUAL' END \
                          WHEN a.attidentity = 'a' THEN ' GENERATED ALWAYS AS IDENTITY' \
                          WHEN a.attidentity = 'd' THEN ' GENERATED BY DEFAULT AS IDENTITY' \
                          WHEN d.adbin IS NOT NULL THEN ' DEFAULT ' || pg_get_expr(d.adbin, d.adrelid) \
                          ELSE '' END \
                  || CASE WHEN a.attnotnull THEN ' NOT NULL' ELSE '' END AS line \
           FROM t JOIN pg_attribute a ON a.attrelid = t.oid \
           JOIN pg_type ty ON ty.oid = a.atttypid \
           LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum \
           WHERE a.attnum > 0 AND NOT a.attisdropped AND a.attislocal \
           UNION ALL \
           SELECT 1, position(con.contype::text IN 'pucxf'), con.conname::text, \
                  '  CONSTRAINT ' || quote_ident(con.conname) || ' ' || pg_get_constraintdef(con.oid) \
           FROM t JOIN pg_constraint con ON con.conrelid = t.oid \
           WHERE con.contype IN ('p', 'u', 'c', 'x', 'f') AND con.conislocal \
         ), script AS ( \
           SELECT 0 AS step, sc.relname::text AS label, \
                  format('CREATE SEQUENCE IF NOT EXISTS %I.%I', sn.nspname, sc.relname) \
                  || CASE WHEN s.seqtypid <> 'bigint'::regtype \
                          THEN ' AS ' || format_type(s.seqtypid, NULL) ELSE '' END AS line \
           FROM t JOIN pg_depend dep ON dep.refobjid = t.oid AND dep.refclassid = 'pg_class'::regclass \
                AND dep.classid = 'pg_class'::regclass AND dep.deptype = 'a' \
           JOIN pg_class sc ON sc.oid = dep.objid AND sc.relkind = 'S' \
           JOIN pg_namespace sn ON sn.oid = sc.relnamespace \
           JOIN pg_sequence s ON s.seqrelid = sc.oid \
           UNION ALL \
           SELECT 1, '', 'CREATE ' || CASE t.relpersistence WHEN 'u' THEN 'UNLOGGED ' WHEN 't' THEN 'TEMPORARY ' ELSE '' END \
                  || 'TABLE ' || t.full_name \
                  || CASE WHEN t.relispartition \
                          THEN ' PARTITION OF ' || (SELECT names FROM parents) || E'\\n' || pg_get_expr(t.relpartbound, t.oid) \
                          ELSE E' (\\n' || COALESCE((SELECT string_agg(line, E',\\n' ORDER BY part, place, label) FROM lines) || E'\\n', '') || ')' \
                               || COALESCE(E'\\nINHERITS (' || (SELECT names FROM parents) || ')', '') END \
                  || CASE WHEN t.relkind = 'p' THEN E'\\nPARTITION BY ' || pg_get_partkeydef(t.oid) ELSE '' END \
           FROM t \
           UNION ALL \
           SELECT 2, sc.relname::text, format('ALTER SEQUENCE %I.%I OWNED BY %s.%I', sn.nspname, sc.relname, t.full_name, a.attname) \
           FROM t JOIN pg_depend dep ON dep.refobjid = t.oid AND dep.refclassid = 'pg_class'::regclass \
                AND dep.classid = 'pg_class'::regclass AND dep.deptype = 'a' \
           JOIN pg_class sc ON sc.oid = dep.objid AND sc.relkind = 'S' \
           JOIN pg_namespace sn ON sn.oid = sc.relnamespace \
           JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = dep.refobjsubid \
           UNION ALL \
           SELECT 3, ic.relname::text, pg_get_indexdef(i.indexrelid) \
           FROM t JOIN pg_index i ON i.indrelid = t.oid JOIN pg_class ic ON ic.oid = i.indexrelid \
           WHERE NOT EXISTS (SELECT 1 FROM pg_constraint con WHERE con.conindid = i.indexrelid AND con.contype IN ('p', 'u', 'x')) \
             AND NOT EXISTS (SELECT 1 FROM pg_inherits h WHERE h.inhrelid = i.indexrelid) \
           UNION ALL \
           SELECT 4, '', 'COMMENT ON TABLE ' || t.full_name || ' IS ' || quote_literal(obj_description(t.oid, 'pg_class')) \
           FROM t WHERE obj_description(t.oid, 'pg_class') IS NOT NULL \
           UNION ALL \
           SELECT 5, lpad(a.attnum::text, 5, '0'), 'COMMENT ON COLUMN ' || t.full_name || '.' || quote_ident(a.attname) \
                  || ' IS ' || quote_literal(col_description(t.oid, a.attnum)) \
           FROM t JOIN pg_attribute a ON a.attrelid = t.oid \
           WHERE a.attnum > 0 AND NOT a.attisdropped AND col_description(t.oid, a.attnum) IS NOT NULL \
         ) SELECT line FROM script ORDER BY step, label"
    )
}

/// The query that reads the facts of a table: rows, size in bytes, day it was made.
pub fn facts_query(dialect: Dialect, table: &TableRef) -> String {
    let name = quote_text(dialect, &table.name);
    match dialect {
        // Partitions hold the rows of a partitioned table, so they are added up.
        Dialect::Postgres => format!(
            "WITH RECURSIVE parts AS ( \
               SELECT c.oid, c.reltuples, c.relkind FROM pg_class c \
               JOIN pg_namespace n ON n.oid = c.relnamespace \
               WHERE c.relname = {name} AND n.nspname = {} AND c.relkind IN ('r', 'p', 'm', 'f') \
               UNION ALL \
               SELECT c.oid, c.reltuples, c.relkind FROM parts JOIN pg_inherits i ON i.inhparent = parts.oid \
               JOIN pg_class c ON c.oid = i.inhrelid WHERE parts.relkind = 'p' \
             ) SELECT (CASE WHEN min(reltuples) FILTER (WHERE relkind <> 'p') < 0 THEN NULL \
                            ELSE sum(reltuples) FILTER (WHERE relkind <> 'p') END)::bigint, \
                      sum(pg_total_relation_size(oid))::bigint, NULL::text FROM parts",
            match &table.schema {
                Some(schema) => quote_text(dialect, schema),
                None => "current_schema()".to_string(),
            }
        ),
        Dialect::Mysql => format!(
            "SELECT CAST(TABLE_ROWS AS SIGNED), CAST(DATA_LENGTH + INDEX_LENGTH AS SIGNED), \
                    DATE_FORMAT(CREATE_TIME, '%Y-%m-%d %H:%i:%s') \
             FROM information_schema.TABLES WHERE TABLE_NAME = {name} AND TABLE_SCHEMA = {}",
            match &table.schema {
                Some(schema) => quote_text(dialect, schema),
                None => "DATABASE()".to_string(),
            }
        ),
        Dialect::Sqlite => {
            let schema = table.schema.as_deref().unwrap_or("main");
            format!(
                "SELECT (SELECT count(*) FROM {}), \
                        (SELECT sum(pgsize) FROM dbstat({}) WHERE aggregate = 1 AND name IN \
                          (SELECT name FROM {}.sqlite_master WHERE tbl_name = {name})), NULL",
                quote_table(dialect, table),
                quote_text(dialect, schema),
                quote_ident(dialect, schema)
            )
        }
    }
}

/// One row about a table or view; the names of the columns are the keys of `TableDetail`.
pub fn details_query(dialect: Dialect, table: &TableRef) -> String {
    let name = quote_text(dialect, &table.name);
    match dialect {
        // Partitions hold the rows of a partitioned table, so they are added up.
        Dialect::Postgres => format!(
            "WITH RECURSIVE parts AS ( \
               SELECT c.oid, c.reltuples, c.relkind FROM pg_class c \
               JOIN pg_namespace n ON n.oid = c.relnamespace \
               WHERE c.relname = {name} AND n.nspname = {} AND c.relkind IN ('r', 'p', 'm', 'f', 'v') \
               UNION ALL \
               SELECT c.oid, c.reltuples, c.relkind FROM parts JOIN pg_inherits i ON i.inhparent = parts.oid \
               JOIN pg_class c ON c.oid = i.inhrelid WHERE parts.relkind = 'p' \
             ), sums AS ( \
               SELECT CASE WHEN min(reltuples) FILTER (WHERE relkind <> 'p') >= 0 \
                           THEN sum(reltuples) FILTER (WHERE relkind <> 'p') END::bigint AS rows, \
                      sum(pg_table_size(oid)) AS data, sum(pg_indexes_size(oid)) AS indexes FROM parts \
             ) SELECT CASE c.relkind WHEN 'v' THEN 'View' WHEN 'm' THEN 'Materialized view' WHEN 'f' THEN 'Foreign table' \
                                     WHEN 'p' THEN 'Partitioned table' ELSE 'Table' END AS kind, \
                      n.nspname::text AS schema, \
                      pg_get_userbyid(c.relowner)::text AS owner, \
                      CASE WHEN c.relkind <> 'v' THEN '~' || s.rows END AS rows, \
                      CASE WHEN c.relkind NOT IN ('v', 'f') THEN s.data::text END AS data_bytes, \
                      CASE WHEN c.relkind NOT IN ('v', 'f') THEN s.indexes::text END AS index_bytes, \
                      CASE WHEN c.relkind NOT IN ('v', 'f') THEN (s.data + s.indexes)::text END AS total_bytes, \
                      (SELECT count(*) FROM pg_attribute a \
                       WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped)::text AS columns, \
                      t.spcname::text AS tablespace, \
                      obj_description(c.oid, 'pg_class') AS comment \
               FROM sums s, pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
               LEFT JOIN pg_tablespace t ON t.oid = c.reltablespace \
               WHERE c.oid = (SELECT oid FROM parts LIMIT 1)",
            match &table.schema {
                Some(schema) => quote_text(dialect, schema),
                None => "current_schema()".to_string(),
            }
        ),
        Dialect::Mysql => format!(
            "SELECT CASE t.TABLE_TYPE WHEN 'VIEW' THEN 'View' WHEN 'SYSTEM VIEW' THEN 'System view' ELSE 'Table' END AS `kind`, \
                    t.ENGINE AS `engine`, \
                    CONCAT('~', t.TABLE_ROWS) AS `rows`, \
                    CAST(t.DATA_LENGTH AS CHAR) AS `data_bytes`, \
                    CAST(t.INDEX_LENGTH AS CHAR) AS `index_bytes`, \
                    CAST(t.DATA_LENGTH + t.INDEX_LENGTH AS CHAR) AS `total_bytes`, \
                    CAST((SELECT COUNT(*) FROM information_schema.COLUMNS c \
                          WHERE c.TABLE_SCHEMA = t.TABLE_SCHEMA AND c.TABLE_NAME = t.TABLE_NAME) AS CHAR) AS `columns`, \
                    CAST(t.AUTO_INCREMENT AS CHAR) AS `auto_increment`, \
                    t.ROW_FORMAT AS `row_format`, \
                    SUBSTRING_INDEX(t.TABLE_COLLATION, '_', 1) AS `encoding`, \
                    t.TABLE_COLLATION AS `collation`, \
                    DATE_FORMAT(t.CREATE_TIME, '%Y-%m-%d %H:%i:%s') AS `created`, \
                    DATE_FORMAT(t.UPDATE_TIME, '%Y-%m-%d %H:%i:%s') AS `updated`, \
                    CASE t.TABLE_TYPE WHEN 'VIEW' THEN NULL ELSE t.TABLE_COMMENT END AS `comment` \
             FROM information_schema.TABLES t WHERE t.TABLE_NAME = {name} AND t.TABLE_SCHEMA = {}",
            match &table.schema {
                Some(schema) => quote_text(dialect, schema),
                None => "DATABASE()".to_string(),
            }
        ),
        Dialect::Sqlite => {
            let schema = table.schema.as_deref().unwrap_or("main");
            let place = quote_text(dialect, schema);
            format!(
                "SELECT CASE type WHEN 'view' THEN 'View' ELSE 'Table' END AS kind, \
                        CASE type WHEN 'table' THEN CAST((SELECT count(*) FROM {}) AS TEXT) END AS rows, \
                        CAST((SELECT count(*) FROM pragma_table_info({name}, {place})) AS TEXT) AS columns, \
                        CASE type WHEN 'table' THEN CAST((SELECT count(*) FROM pragma_index_list({name}, {place})) AS TEXT) END AS indexes, \
                        CASE type WHEN 'table' THEN CAST((SELECT count(*) FROM {schema_name}.sqlite_master \
                          WHERE type = 'trigger' AND tbl_name = {name}) AS TEXT) END AS triggers \
                 FROM {schema_name}.sqlite_master WHERE type IN ('table', 'view') AND name = {name}",
                quote_table(dialect, table),
                schema_name = quote_ident(dialect, schema)
            )
        }
    }
}

/// The definition as it is shown: what the database answered, made into a
/// statement that could be run again.
pub fn definition_text(
    dialect: Dialect,
    object: &TableRef,
    kind: ObjectKind,
    answers: &[String],
) -> String {
    let body = answers
        .iter()
        .map(|text| text.trim().trim_end_matches(';').trim_end())
        .filter(|text| !text.is_empty())
        .collect::<Vec<_>>();
    let t = quote_table(dialect, object);
    let text = match (dialect, kind) {
        (Dialect::Postgres, ObjectKind::View) => {
            format!("CREATE OR REPLACE VIEW {t} AS\n{}", body.join("\n"))
        }
        (Dialect::Postgres, ObjectKind::MaterializedView) => {
            format!("CREATE MATERIALIZED VIEW {t} AS\n{}", body.join("\n"))
        }
        // One function name can have several bodies (overloads).
        _ => body.join(";\n\n"),
    };
    format!("{text};")
}

/// How a changed definition takes the place of the old one.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DefinitionSave {
    /// The statement that removes the old item first, where the engine cannot replace it in one step.
    pub drop: Option<String>,
    /// The definition itself.
    pub create: String,
}

/// Works out the statements that save a definition. `is_new` makes the item;
/// otherwise it replaces `object`. `mariadb` is true on MariaDB, which can
/// replace a routine in one statement where MySQL cannot.
pub fn definition_save(
    dialect: Dialect,
    object: &TableRef,
    kind: ObjectKind,
    text: &str,
    is_new: bool,
    mariadb: bool,
) -> Result<DefinitionSave> {
    let text = text.trim().trim_end_matches(';').trim_end();
    if text.is_empty() {
        return Err(CoreError::invalid("Write the definition first."));
    }
    let upper = text.to_uppercase();
    if !upper.starts_with("CREATE") || !upper[6..].starts_with(char::is_whitespace) {
        return Err(CoreError::invalid(
            "A definition starts with CREATE. To run other statements, use a SQL query tab.",
        ));
    }
    if is_new {
        return Ok(DefinitionSave {
            drop: None,
            create: text.to_string(),
        });
    }
    let replaces = upper[6..].trim_start().starts_with("OR REPLACE");
    let replacing = || {
        if replaces {
            text.to_string()
        } else {
            format!("CREATE OR REPLACE{}", &text[6..])
        }
    };
    let t = quote_table(dialect, object);
    let dropping = |what: &str| DefinitionSave {
        drop: Some(format!("DROP {what} {t}")),
        create: text.to_string(),
    };
    let in_place = || DefinitionSave {
        drop: None,
        create: replacing(),
    };
    Ok(match (dialect, kind) {
        (_, ObjectKind::Table) => {
            return Err(CoreError::invalid(
                "A table is changed in its structure view.",
            ));
        }
        (_, ObjectKind::Sequence | ObjectKind::Type) => {
            return Err(CoreError::invalid("It is changed in its own tab."));
        }
        (Dialect::Postgres, ObjectKind::MaterializedView) => dropping("MATERIALIZED VIEW"),
        (Dialect::Postgres, _) => in_place(),
        (Dialect::Mysql, ObjectKind::View | ObjectKind::MaterializedView) => in_place(),
        (Dialect::Mysql, _) if mariadb => in_place(),
        (Dialect::Mysql, ObjectKind::Procedure) => dropping("PROCEDURE"),
        (Dialect::Mysql, _) => dropping("FUNCTION"),
        (Dialect::Sqlite, ObjectKind::View | ObjectKind::MaterializedView) => dropping("VIEW"),
        (Dialect::Sqlite, _) => {
            return Err(CoreError::invalid("SQLite keeps no functions."));
        }
    })
}

/// The whole CREATE TRIGGER statement of a trigger. PostgreSQL and SQLite keep
/// it; MySQL keeps only the body, so the head is written from its parts.
pub fn trigger_statement(dialect: Dialect, table: &TableRef, trigger: &TriggerInfo) -> String {
    let text = trigger.definition.trim().trim_end_matches(';').trim_end();
    if dialect != Dialect::Mysql {
        return text.to_string();
    }
    format!(
        "CREATE TRIGGER {} {} {} ON {}\nFOR EACH ROW\n{text}",
        quote_ident(dialect, &trigger.name),
        trigger.timing,
        trigger.event,
        quote_ident(dialect, &table.name)
    )
}

/// The statement that removes a trigger of `table`.
pub fn trigger_drop(dialect: Dialect, table: &TableRef, name: &str) -> String {
    let n = quote_ident(dialect, name);
    match (dialect, &table.schema) {
        (Dialect::Postgres, _) => format!("DROP TRIGGER {n} ON {}", quote_table(dialect, table)),
        (_, Some(schema)) => format!("DROP TRIGGER {}.{n}", quote_ident(dialect, schema)),
        (_, None) => format!("DROP TRIGGER {n}"),
    }
}

/// The statements that save a trigger: the text as written, after the drop of
/// the trigger it takes the place of (`old`), if any.
pub fn trigger_save(
    dialect: Dialect,
    table: &TableRef,
    old: Option<&str>,
    text: &str,
) -> Result<DefinitionSave> {
    let text = text.trim().trim_end_matches(';').trim_end();
    if text.is_empty() {
        return Err(CoreError::invalid("Write the trigger first."));
    }
    // CREATE [OR REPLACE] [CONSTRAINT | TEMP | TEMPORARY | DEFINER = ...] TRIGGER
    let mut words = text.split_whitespace().map(str::to_uppercase);
    let starts = words.next().as_deref() == Some("CREATE");
    if !starts || !words.take(6).any(|word| word == "TRIGGER") {
        return Err(CoreError::invalid(
            "A trigger starts with CREATE TRIGGER. To run other statements, use a SQL query tab.",
        ));
    }
    Ok(DefinitionSave {
        drop: old.map(|name| trigger_drop(dialect, table, name)),
        create: text.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn saving_a_trigger() {
        let orders = TableRef::in_schema("public", "orders");
        let plain = TableRef {
            schema: None,
            name: "orders".into(),
        };
        assert_eq!(
            trigger_drop(Dialect::Postgres, &orders, "t"),
            "DROP TRIGGER \"t\" ON \"public\".\"orders\""
        );
        assert_eq!(
            trigger_drop(Dialect::Mysql, &plain, "t`x"),
            "DROP TRIGGER `t``x`"
        );
        assert_eq!(
            trigger_drop(Dialect::Sqlite, &TableRef::in_schema("main", "orders"), "t"),
            "DROP TRIGGER \"main\".\"t\""
        );
        let made = trigger_save(
            Dialect::Postgres,
            &orders,
            None,
            " create trigger t BEFORE UPDATE ON orders FOR EACH ROW EXECUTE FUNCTION f(); ",
        )
        .unwrap();
        assert_eq!(made.drop, None);
        assert_eq!(
            made.create,
            "create trigger t BEFORE UPDATE ON orders FOR EACH ROW EXECUTE FUNCTION f()"
        );
        let changed = trigger_save(
            Dialect::Mysql,
            &plain,
            Some("t"),
            "CREATE DEFINER=`a`@`%` TRIGGER t BEFORE INSERT ON orders FOR EACH ROW SET NEW.a = 1",
        )
        .unwrap();
        assert_eq!(changed.drop.as_deref(), Some("DROP TRIGGER `t`"));
        for wrong in [
            "",
            " ; ",
            "DROP TRIGGER t",
            "CREATE TABLE trigger_log (id int)",
            "CREATE VIEW v AS SELECT 1",
        ] {
            assert!(
                trigger_save(Dialect::Postgres, &orders, None, wrong).is_err(),
                "{wrong}"
            );
        }
        // MySQL keeps the body only; the head is written out again.
        let kept = TriggerInfo {
            name: "trim".into(),
            timing: "BEFORE".into(),
            event: "INSERT".into(),
            definition: "SET NEW.email = TRIM(NEW.email)".into(),
        };
        assert_eq!(
            trigger_statement(Dialect::Mysql, &plain, &kept),
            "CREATE TRIGGER `trim` BEFORE INSERT ON `orders`\nFOR EACH ROW\nSET NEW.email = TRIM(NEW.email)"
        );
        let whole = TriggerInfo {
            definition: "CREATE TRIGGER t AFTER UPDATE ON orders BEGIN SELECT 1; END;".into(),
            ..kept
        };
        assert_eq!(
            trigger_statement(Dialect::Sqlite, &plain, &whole),
            "CREATE TRIGGER t AFTER UPDATE ON orders BEGIN SELECT 1; END"
        );
    }

    #[test]
    fn saving_a_definition() {
        let view = TableRef::in_schema("public", "v");
        let save = |dialect, kind, text: &str, is_new, mariadb| {
            definition_save(dialect, &view, kind, text, is_new, mariadb)
        };
        // A new item is run as written, without the last semicolon.
        let made = save(
            Dialect::Mysql,
            ObjectKind::View,
            " CREATE VIEW v AS select 1 ; ",
            true,
            false,
        )
        .unwrap();
        assert_eq!(
            made,
            DefinitionSave {
                drop: None,
                create: "CREATE VIEW v AS select 1".into()
            }
        );
        // PostgreSQL replaces views and functions in place.
        let pg = save(
            Dialect::Postgres,
            ObjectKind::View,
            "create view v as select 1",
            false,
            false,
        )
        .unwrap();
        assert_eq!(pg.drop, None);
        assert_eq!(pg.create, "CREATE OR REPLACE view v as select 1");
        let kept = save(
            Dialect::Postgres,
            ObjectKind::Function,
            "CREATE  OR REPLACE FUNCTION f() ...",
            false,
            false,
        )
        .unwrap();
        assert_eq!(kept.create, "CREATE  OR REPLACE FUNCTION f() ...");
        // A materialized view is dropped and made again.
        let mat = save(
            Dialect::Postgres,
            ObjectKind::MaterializedView,
            "CREATE MATERIALIZED VIEW v AS select 1",
            false,
            false,
        )
        .unwrap();
        assert_eq!(
            mat.drop.as_deref(),
            Some("DROP MATERIALIZED VIEW \"public\".\"v\"")
        );
        // MySQL: a view in place, a routine dropped first; MariaDB replaces a routine in place.
        let my = save(
            Dialect::Mysql,
            ObjectKind::View,
            "CREATE ALGORITHM=UNDEFINED VIEW `v` AS select 1",
            false,
            false,
        )
        .unwrap();
        assert_eq!(
            my.create,
            "CREATE OR REPLACE ALGORITHM=UNDEFINED VIEW `v` AS select 1"
        );
        let routine = save(
            Dialect::Mysql,
            ObjectKind::Procedure,
            "CREATE PROCEDURE v() BEGIN END",
            false,
            false,
        )
        .unwrap();
        assert_eq!(routine.drop.as_deref(), Some("DROP PROCEDURE `public`.`v`"));
        assert_eq!(routine.create, "CREATE PROCEDURE v() BEGIN END");
        let function = save(
            Dialect::Mysql,
            ObjectKind::Function,
            "CREATE FUNCTION v() RETURNS int RETURN 1",
            false,
            false,
        )
        .unwrap();
        assert_eq!(function.drop.as_deref(), Some("DROP FUNCTION `public`.`v`"));
        let maria = save(
            Dialect::Mysql,
            ObjectKind::Function,
            "CREATE FUNCTION v() RETURNS int RETURN 1",
            false,
            true,
        )
        .unwrap();
        assert_eq!(maria.drop, None);
        assert!(maria.create.starts_with("CREATE OR REPLACE FUNCTION"));
        // SQLite drops the view first (inside one transaction).
        let lite = save(
            Dialect::Sqlite,
            ObjectKind::View,
            "CREATE VIEW v AS select 1",
            false,
            false,
        )
        .unwrap();
        assert_eq!(lite.drop.as_deref(), Some("DROP VIEW \"public\".\"v\""));
        // What is refused.
        let refused = |dialect, kind, text: &str| {
            save(dialect, kind, text, false, false)
                .unwrap_err()
                .to_string()
        };
        assert!(
            refused(Dialect::Postgres, ObjectKind::View, " ; ")
                .contains("Write the definition first")
        );
        assert!(
            refused(Dialect::Postgres, ObjectKind::View, "DROP TABLE t")
                .contains("starts with CREATE")
        );
        assert!(
            refused(Dialect::Postgres, ObjectKind::View, "CREATEVIEW v")
                .contains("starts with CREATE")
        );
        assert!(
            refused(
                Dialect::Postgres,
                ObjectKind::Table,
                "CREATE TABLE t (a int)"
            )
            .contains("structure view")
        );
        assert!(
            refused(Dialect::Sqlite, ObjectKind::Function, "CREATE FUNCTION f()")
                .contains("no functions")
        );
    }

    fn col(name: &str, ty: &str) -> ColumnSpec {
        ColumnSpec {
            name: name.into(),
            data_type: ty.into(),
            nullable: true,
            default_value: None,
            comment: None,
            is_auto_increment: false,
            extra: None,
        }
    }

    fn one(dialect: Dialect, change: StructureChange) -> Vec<String> {
        structure_statements(dialect, &TableRef::new("t"), &[change]).unwrap()
    }

    #[test]
    fn defaults_are_quoted_only_when_they_are_plain_text() {
        let d = Dialect::Postgres;
        assert_eq!(default_sql(d, "0"), "0");
        assert_eq!(default_sql(d, "-1.5"), "-1.5");
        assert_eq!(default_sql(d, "pending"), "'pending'");
        assert_eq!(default_sql(d, "it's"), "'it''s'");
        assert_eq!(default_sql(d, "'pending'::text"), "'pending'::text");
        assert_eq!(default_sql(d, "now()"), "now()");
        assert_eq!(default_sql(d, "CURRENT_TIMESTAMP"), "CURRENT_TIMESTAMP");
        assert_eq!(default_sql(d, "NULL"), "NULL");
        assert_eq!(default_sql(d, ""), "''");
    }

    #[test]
    fn add_column() {
        let mut c = col("note", "varchar(20)");
        c.nullable = false;
        c.default_value = Some("new".into());
        c.comment = Some("a note".into());
        assert_eq!(
            one(
                Dialect::Postgres,
                StructureChange::AddColumn { column: c.clone() }
            ),
            vec![
                "ALTER TABLE \"t\" ADD COLUMN \"note\" varchar(20) NOT NULL DEFAULT 'new'",
                "COMMENT ON COLUMN \"t\".\"note\" IS 'a note'"
            ]
        );
        assert_eq!(
            one(
                Dialect::Mysql,
                StructureChange::AddColumn { column: c.clone() }
            ),
            vec![
                "ALTER TABLE `t` ADD COLUMN `note` varchar(20) NOT NULL DEFAULT 'new' COMMENT 'a note'"
            ]
        );
        assert_eq!(
            one(Dialect::Sqlite, StructureChange::AddColumn { column: c }),
            vec!["ALTER TABLE \"t\" ADD COLUMN \"note\" varchar(20) NOT NULL DEFAULT 'new'"]
        );
    }

    #[test]
    fn change_column_on_postgres_is_one_statement_per_attribute() {
        let from = col("a", "integer");
        let mut to = col("b", "bigint");
        to.nullable = false;
        to.default_value = Some("0".into());
        assert_eq!(
            one(
                Dialect::Postgres,
                StructureChange::ChangeColumn { from, to }
            ),
            vec![
                "ALTER TABLE \"t\" RENAME COLUMN \"a\" TO \"b\"",
                "ALTER TABLE \"t\" ALTER COLUMN \"b\" TYPE bigint USING \"b\"::bigint",
                "ALTER TABLE \"t\" ALTER COLUMN \"b\" SET DEFAULT 0",
                "ALTER TABLE \"t\" ALTER COLUMN \"b\" SET NOT NULL",
            ]
        );
    }

    #[test]
    fn change_column_on_mysql_keeps_what_was_not_changed() {
        let mut from = col("updated_at", "timestamp");
        from.nullable = false;
        from.default_value = Some("CURRENT_TIMESTAMP".into());
        from.extra = Some("on update CURRENT_TIMESTAMP".into());
        let mut to = from.clone();
        to.name = "changed_at".into();
        assert_eq!(
            one(
                Dialect::Mysql,
                StructureChange::ChangeColumn {
                    from: from.clone(),
                    to: to.clone()
                }
            ),
            vec!["ALTER TABLE `t` RENAME COLUMN `updated_at` TO `changed_at`"]
        );
        to.comment = Some("when".into());
        assert_eq!(
            one(Dialect::Mysql, StructureChange::ChangeColumn { from, to }),
            vec![
                "ALTER TABLE `t` CHANGE COLUMN `updated_at` `changed_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP on update CURRENT_TIMESTAMP COMMENT 'when'"
            ]
        );
    }

    #[test]
    fn sqlite_renames_but_does_not_retype() {
        assert_eq!(
            one(
                Dialect::Sqlite,
                StructureChange::ChangeColumn {
                    from: col("a", "text"),
                    to: col("b", "text")
                }
            ),
            vec!["ALTER TABLE \"t\" RENAME COLUMN \"a\" TO \"b\""]
        );
        let error = structure_statements(
            Dialect::Sqlite,
            &TableRef::new("t"),
            &[StructureChange::ChangeColumn {
                from: col("a", "text"),
                to: col("a", "integer"),
            }],
        )
        .unwrap_err();
        assert!(
            error.message().contains("SQLite cannot change"),
            "{}",
            error.message()
        );
    }

    #[test]
    fn indexes_and_rename_last() {
        let index = IndexSpec {
            name: "t_a".into(),
            columns: vec!["a".into(), "b".into()],
            is_unique: true,
        };
        let table = TableRef::in_schema("app", "t");
        let made = structure_statements(
            Dialect::Postgres,
            &table,
            &[
                StructureChange::RenameTable { name: "t2".into() },
                StructureChange::AddIndex {
                    index: index.clone(),
                },
                StructureChange::DropIndex { name: "old".into() },
                StructureChange::DropColumn { name: "x".into() },
            ],
        )
        .unwrap();
        assert_eq!(
            made,
            vec![
                "CREATE UNIQUE INDEX \"t_a\" ON \"app\".\"t\" (\"a\", \"b\")",
                "DROP INDEX \"app\".\"old\"",
                "ALTER TABLE \"app\".\"t\" DROP COLUMN \"x\"",
                "ALTER TABLE \"app\".\"t\" RENAME TO \"t2\"",
            ]
        );
        let mut renamed = index.clone();
        renamed.name = "t_ab".into();
        assert_eq!(
            one(
                Dialect::Mysql,
                StructureChange::ChangeIndex {
                    from: index.clone(),
                    to: renamed.clone()
                }
            ),
            vec!["ALTER TABLE `t` RENAME INDEX `t_a` TO `t_ab`"]
        );
        renamed.is_unique = false;
        assert_eq!(
            one(
                Dialect::Mysql,
                StructureChange::ChangeIndex {
                    from: index,
                    to: renamed
                }
            ),
            vec![
                "DROP INDEX `t_a` ON `t`",
                "CREATE INDEX `t_ab` ON `t` (`a`, `b`)"
            ]
        );
    }

    #[test]
    fn sqlite_puts_the_schema_on_the_index() {
        let index = IndexSpec {
            name: "t_a".into(),
            columns: vec!["a".into()],
            is_unique: false,
        };
        let made = structure_statements(
            Dialect::Sqlite,
            &TableRef::in_schema("main", "t"),
            &[
                StructureChange::AddIndex {
                    index: index.clone(),
                },
                StructureChange::DropIndex { name: "t_a".into() },
            ],
        )
        .unwrap();
        assert_eq!(
            made,
            vec![
                "CREATE INDEX \"main\".\"t_a\" ON \"t\" (\"a\")",
                "DROP INDEX \"main\".\"t_a\""
            ]
        );
    }

    #[test]
    fn foreign_keys() {
        let key = |name: &str, on_update: &str, on_delete: &str| ForeignKeyInfo {
            name: name.into(),
            columns: vec!["customer_id".into()],
            referenced_schema: None,
            referenced_table: "customers".into(),
            referenced_columns: vec!["id".into()],
            on_update: on_update.into(),
            on_delete: on_delete.into(),
        };
        let orders = TableRef::in_schema("public", "orders");
        let one = |dialect: Dialect, change: StructureChange| {
            structure_statements(dialect, &orders, &[change])
                .unwrap()
                .join("\n")
        };
        let add = |key: ForeignKeyInfo| StructureChange::AddForeignKey { key };
        assert_eq!(
            one(
                Dialect::Postgres,
                add(key("orders_customer_fk", "NO ACTION", "CASCADE"))
            ),
            "ALTER TABLE \"public\".\"orders\" ADD CONSTRAINT \"orders_customer_fk\" FOREIGN KEY (\"customer_id\") REFERENCES \"public\".\"customers\" (\"id\") ON DELETE CASCADE"
        );
        assert_eq!(
            one(Dialect::Mysql, add(key("", "cascade", "set null"))),
            "ALTER TABLE `public`.`orders` ADD FOREIGN KEY (`customer_id`) REFERENCES `public`.`customers` (`id`) ON UPDATE CASCADE ON DELETE SET NULL"
        );
        // Another schema, two columns.
        let mut wide = key("k", "", "");
        wide.referenced_schema = Some("crm".into());
        wide.columns = vec!["a".into(), " b ".into()];
        wide.referenced_columns = vec!["x".into(), "y".into()];
        assert_eq!(
            one(Dialect::Postgres, add(wide.clone())),
            "ALTER TABLE \"public\".\"orders\" ADD CONSTRAINT \"k\" FOREIGN KEY (\"a\", \"b\") REFERENCES \"crm\".\"customers\" (\"x\", \"y\")"
        );
        let drop = |name: &str| StructureChange::DropForeignKey { name: name.into() };
        assert_eq!(
            one(Dialect::Postgres, drop("k")),
            "ALTER TABLE \"public\".\"orders\" DROP CONSTRAINT \"k\""
        );
        assert_eq!(
            one(Dialect::Mysql, drop("k")),
            "ALTER TABLE `public`.`orders` DROP FOREIGN KEY `k`"
        );
        // What is refused, with the reason.
        let refused = |dialect: Dialect, change: StructureChange| {
            structure_statements(dialect, &orders, &[change])
                .unwrap_err()
                .to_string()
        };
        assert!(
            refused(Dialect::Sqlite, add(key("k", "", ""))).contains("SQLite cannot add or remove")
        );
        assert!(refused(Dialect::Sqlite, drop("k")).contains("SQLite cannot add or remove"));
        assert!(refused(Dialect::Postgres, drop(" ")).contains("no name"));
        assert!(
            refused(Dialect::Mysql, add(key("k", "", "SET DEFAULT"))).contains("no SET DEFAULT")
        );
        assert!(refused(Dialect::Postgres, add(key("k", "EXPLODE", ""))).contains("EXPLODE"));
        wide.referenced_columns = vec!["x".into()];
        assert!(refused(Dialect::Postgres, add(wide.clone())).contains("counts must be the same"));
        wide.columns = vec![" ".into()];
        assert!(refused(Dialect::Postgres, add(wide.clone())).contains("at least one column"));
        let mut nowhere = key("k", "", "");
        nowhere.referenced_table = " ".into();
        assert!(refused(Dialect::Postgres, add(nowhere)).contains("Choose the table"));
        let mut blind = key("k", "", "");
        blind.referenced_columns = vec![];
        assert!(refused(Dialect::Postgres, add(blind)).contains("Name the columns"));
        // A new table carries its keys in CREATE TABLE, also on SQLite.
        let create = StructureChange::CreateTable {
            columns: vec![ColumnSpec {
                name: "customer_id".into(),
                data_type: "INTEGER".into(),
                nullable: true,
                default_value: None,
                comment: None,
                is_auto_increment: false,
                extra: None,
            }],
            primary_key: vec![],
            indexes: vec![],
            foreign_keys: vec![key("", "", "CASCADE")],
            checks: vec![],
        };
        assert_eq!(
            one(Dialect::Sqlite, create),
            "CREATE TABLE \"public\".\"orders\" (\n  \"customer_id\" INTEGER,\n  FOREIGN KEY (\"customer_id\") REFERENCES \"customers\" (\"id\") ON DELETE CASCADE\n)"
        );
    }

    #[test]
    fn create_table() {
        let column = |name: &str, data_type: &str, nullable: bool| ColumnSpec {
            name: name.into(),
            data_type: data_type.into(),
            nullable,
            default_value: None,
            comment: None,
            is_auto_increment: false,
            extra: None,
        };
        let mut id = column("id", "int", false);
        id.is_auto_increment = true;
        let mut title = column("title", "varchar(50)", true);
        title.default_value = Some("none".into());
        title.comment = Some("shown".into());
        let create = |columns: Vec<ColumnSpec>, key: Vec<&str>, indexes: Vec<IndexSpec>| {
            StructureChange::CreateTable {
                columns,
                primary_key: key.into_iter().map(String::from).collect(),
                indexes,
                foreign_keys: Vec::new(),
                checks: vec![],
            }
        };
        let index = IndexSpec {
            name: "t_title".into(),
            columns: vec!["title".into()],
            is_unique: true,
        };
        assert_eq!(
            one(
                Dialect::Mysql,
                create(
                    vec![id.clone(), title.clone()],
                    vec!["id"],
                    vec![index.clone()]
                )
            ),
            vec![
                "CREATE TABLE `t` (\n  `id` int NOT NULL AUTO_INCREMENT,\n  `title` varchar(50) NULL DEFAULT 'none' COMMENT 'shown',\n  PRIMARY KEY (`id`)\n)",
                "CREATE UNIQUE INDEX `t_title` ON `t` (`title`)",
            ]
        );
        assert_eq!(
            one(
                Dialect::Postgres,
                create(
                    vec![column("id", "serial", false), title.clone()],
                    vec!["id"],
                    vec![]
                )
            ),
            vec![
                "CREATE TABLE \"t\" (\n  \"id\" serial NOT NULL,\n  \"title\" varchar(50) DEFAULT 'none',\n  PRIMARY KEY (\"id\")\n)",
                "COMMENT ON COLUMN \"t\".\"title\" IS 'shown'",
            ]
        );
        assert_eq!(
            one(
                Dialect::Sqlite,
                create(
                    vec![column("a", "INTEGER", true), column("b", "", true)],
                    vec!["a", "b"],
                    vec![]
                )
            ),
            vec![
                "CREATE TABLE \"t\" (\n  \"a\" INTEGER,\n  \"b\",\n  PRIMARY KEY (\"a\", \"b\")\n)"
            ]
        );
        let fails = |table: &str, change| {
            structure_statements(Dialect::Postgres, &TableRef::new(table), &[change])
                .unwrap_err()
                .message()
                .to_string()
        };
        assert_eq!(
            fails(" ", create(vec![title.clone()], vec![], vec![])),
            "The table needs a name."
        );
        assert_eq!(
            fails("t", create(vec![], vec![], vec![])),
            "A table needs at least one column."
        );
        assert_eq!(
            fails(
                "t",
                create(
                    vec![title.clone(), column("Title", "text", true)],
                    vec![],
                    vec![]
                )
            ),
            "Two columns are named \"Title\"."
        );
    }

    #[test]
    fn primary_keys_and_sequences() {
        let t = TableRef::in_schema("s", "t");
        let change = |old: Option<&str>, columns: &[&str]| StructureChange::ChangePrimaryKey {
            old_name: old.map(String::from),
            columns: columns.iter().map(|c| c.to_string()).collect(),
        };
        let changes = [change(Some("t_pkey"), &["a", "b"]), change(None, &["a"])];
        assert_eq!(
            structure_statements(Dialect::Postgres, &t, &changes).unwrap(),
            vec![
                "ALTER TABLE \"s\".\"t\" DROP CONSTRAINT \"t_pkey\", ADD PRIMARY KEY (\"a\", \"b\")",
                "ALTER TABLE \"s\".\"t\" ADD PRIMARY KEY (\"a\")",
            ]
        );
        assert_eq!(
            structure_statements(Dialect::Mysql, &t, &[change(Some("PRIMARY"), &[])]).unwrap(),
            vec!["ALTER TABLE `s`.`t` DROP PRIMARY KEY"]
        );
        assert!(structure_statements(Dialect::Sqlite, &t, &changes).is_err());
        let sequence = [StructureChange::CreateSequence { name: "n".into() }];
        assert_eq!(
            structure_statements(Dialect::Postgres, &t, &sequence).unwrap(),
            vec!["CREATE SEQUENCE IF NOT EXISTS \"s\".\"n\""]
        );
        assert!(structure_statements(Dialect::Mysql, &t, &sequence).is_err());
    }

    #[test]
    fn moving_a_column_and_resetting_the_counter() {
        let to = |after: Option<&str>| StructureChange::MoveColumn {
            column: col("city", "varchar(50)"),
            after: after.map(String::from),
        };
        assert_eq!(
            one(Dialect::Mysql, to(None)),
            vec!["ALTER TABLE `t` MODIFY COLUMN `city` varchar(50) NULL FIRST"]
        );
        assert_eq!(
            one(Dialect::Mysql, to(Some("id"))),
            vec!["ALTER TABLE `t` MODIFY COLUMN `city` varchar(50) NULL AFTER `id`"]
        );
        assert!(structure_statements(Dialect::Postgres, &TableRef::new("t"), &[to(None)]).is_err());
        // A collation of its own stays with a text column; a computed column is left alone.
        let with = |data_type: &str, extra: &str| {
            let mut column = col("city", data_type);
            column.extra = Some(extra.into());
            let change = StructureChange::MoveColumn {
                column,
                after: None,
            };
            structure_statements(Dialect::Mysql, &TableRef::new("t"), &[change])
        };
        assert_eq!(
            with("varchar(50)", "COLLATE utf8mb4_bin").unwrap(),
            vec!["ALTER TABLE `t` MODIFY COLUMN `city` varchar(50) COLLATE utf8mb4_bin NULL FIRST"]
        );
        assert_eq!(
            with("int", "COLLATE utf8mb4_bin").unwrap(),
            vec!["ALTER TABLE `t` MODIFY COLUMN `city` int NULL FIRST"]
        );
        assert!(with("int", "VIRTUAL GENERATED").is_err());
        let reset = |dialect| {
            item_statements(
                dialect,
                &[ItemOperation {
                    item: TableRef::new("t"),
                    arguments: None,
                    change: ItemChange::ResetAutoIncrement {
                        column: "id".into(),
                        next: 50,
                    },
                }],
            )
            .unwrap()
        };
        assert_eq!(
            reset(Dialect::Mysql),
            vec!["ALTER TABLE `t` AUTO_INCREMENT = 50"]
        );
        assert_eq!(
            reset(Dialect::Postgres),
            vec!["SELECT setval(pg_get_serial_sequence('\"t\"', 'id'), 50, false)"]
        );
        assert_eq!(
            reset(Dialect::Sqlite),
            vec![
                "DELETE FROM sqlite_sequence WHERE name = 't'",
                "INSERT INTO sqlite_sequence (name, seq) VALUES ('t', 49)"
            ]
        );
    }

    #[test]
    fn dropping_routines() {
        let drop = |item_type| ItemOperation {
            item: TableRef::new("f"),
            arguments: Some("a integer".into()),
            change: ItemChange::Drop {
                item_type,
                cascade: true,
                ignore_foreign_keys: false,
            },
        };
        let one = |dialect, item_type| item_statements(dialect, &[drop(item_type)]).unwrap();
        assert_eq!(
            one(Dialect::Postgres, ItemType::Function),
            vec!["DROP FUNCTION \"f\"(a integer) CASCADE"]
        );
        // MySQL has one function of a name and takes no arguments here.
        assert_eq!(
            one(Dialect::Mysql, ItemType::Procedure),
            vec!["DROP PROCEDURE `f`"]
        );
    }

    #[test]
    fn checks() {
        let t = TableRef::new("t");
        let check = |name: &str, expression: &str| CheckInfo {
            name: name.into(),
            expression: expression.into(),
            options: String::new(),
        };
        let change = |to| StructureChange::ChangeCheck {
            from: check("c", "a > 0"),
            to,
        };
        let changes = [
            StructureChange::AddCheck {
                check: check("", "a > 0"),
            },
            change(check("d", "a > 0")),
            change(check("c", "a > 1")),
            change(check("c", "a > 0")),
            StructureChange::DropCheck { name: "c".into() },
        ];
        assert_eq!(
            structure_statements(Dialect::Postgres, &t, &changes).unwrap(),
            vec![
                "ALTER TABLE \"t\" ADD CHECK (a > 0)",
                "ALTER TABLE \"t\" RENAME CONSTRAINT \"c\" TO \"d\"",
                "ALTER TABLE \"t\" DROP CONSTRAINT \"c\", ADD CONSTRAINT \"c\" CHECK (a > 1)",
                "ALTER TABLE \"t\" DROP CONSTRAINT \"c\"",
            ]
        );
        assert_eq!(
            structure_statements(Dialect::Mysql, &t, &changes[1..2]).unwrap(),
            vec!["ALTER TABLE `t` DROP CONSTRAINT `c`, ADD CONSTRAINT `d` CHECK (a > 0)"]
        );
        for change in &changes {
            let error = structure_statements(Dialect::Sqlite, &t, std::slice::from_ref(change));
            assert!(error.unwrap_err().message().contains("SQLite cannot add"));
        }
        let empty = StructureChange::AddCheck {
            check: check("c", " "),
        };
        assert_eq!(
            structure_statements(Dialect::Postgres, &t, &[empty])
                .unwrap_err()
                .message(),
            "Write the condition of the check \"c\"."
        );
    }

    #[test]
    fn definitions() {
        let t = TableRef {
            schema: Some("s".into()),
            name: "it's".into(),
        };
        let (sql, column) = definition_query(Dialect::Postgres, &t, ObjectKind::Function).unwrap();
        assert!(sql.contains("p.proname = 'it''s' AND n.nspname = 's'"));
        assert_eq!(column, 0);
        assert!(
            definition_query(Dialect::Postgres, &TableRef::new("v"), ObjectKind::View)
                .unwrap()
                .0
                .contains("n.nspname = current_schema()")
        );
        assert!(
            definition_query(Dialect::Postgres, &t, ObjectKind::Table)
                .unwrap()
                .0
                .contains("c.relname = 'it''s' AND n.nspname = 's'")
        );
        assert_eq!(
            definition_query(Dialect::Mysql, &TableRef::new("f"), ObjectKind::Procedure).unwrap(),
            ("SHOW CREATE PROCEDURE `f`".to_string(), 2)
        );
        assert_eq!(
            definition_query(Dialect::Mysql, &TableRef::new("v"), ObjectKind::View).unwrap(),
            ("SHOW CREATE VIEW `v`".to_string(), 1)
        );
        assert_eq!(
            definition_query(Dialect::Sqlite, &t, ObjectKind::View)
                .unwrap()
                .0,
            "SELECT sql FROM \"s\".sqlite_master WHERE sql IS NOT NULL \
             AND ((name = 'it''s' AND type IN ('table', 'view')) \
             OR (tbl_name = 'it''s' AND type = 'index')) ORDER BY type = 'index', name"
        );
        let v = TableRef::new("v");
        assert_eq!(
            definition_text(
                Dialect::Postgres,
                &v,
                ObjectKind::View,
                &[" SELECT 1;\n".into()]
            ),
            "CREATE OR REPLACE VIEW \"v\" AS\nSELECT 1;"
        );
        assert_eq!(
            definition_text(
                Dialect::Postgres,
                &v,
                ObjectKind::MaterializedView,
                &["SELECT 1".into()]
            ),
            "CREATE MATERIALIZED VIEW \"v\" AS\nSELECT 1;"
        );
        assert_eq!(
            definition_text(
                Dialect::Postgres,
                &v,
                ObjectKind::Function,
                &["CREATE A".into(), "CREATE B\n".into()]
            ),
            "CREATE A;\n\nCREATE B;"
        );
    }

    #[test]
    fn item_operations() {
        let op = |change| ItemOperation {
            item: TableRef::new("t"),
            arguments: None,
            change,
        };
        let drop = |item_type| ItemChange::Drop {
            item_type,
            cascade: true,
            ignore_foreign_keys: true,
        };
        assert_eq!(
            item_statements(
                Dialect::Postgres,
                &[
                    op(drop(ItemType::Table)),
                    op(drop(ItemType::MaterializedView)),
                    op(ItemChange::Truncate {
                        cascade: true,
                        restart_identity: true
                    }),
                    op(ItemChange::Clone {
                        name: "t2".into(),
                        with_rows: true
                    }),
                ]
            )
            .unwrap(),
            vec![
                "DROP TABLE \"t\" CASCADE",
                "DROP MATERIALIZED VIEW \"t\" CASCADE",
                "TRUNCATE TABLE \"t\" RESTART IDENTITY CASCADE",
                "CREATE TABLE \"t2\" (LIKE \"t\" INCLUDING ALL)",
                "INSERT INTO \"t2\" SELECT * FROM \"t\"",
            ]
        );
        assert_eq!(
            item_statements(
                Dialect::Mysql,
                &[
                    op(drop(ItemType::View)),
                    op(ItemChange::Truncate {
                        cascade: true,
                        restart_identity: true
                    }),
                    op(ItemChange::Clone {
                        name: "t2".into(),
                        with_rows: false
                    }),
                ]
            )
            .unwrap(),
            vec![
                "SET FOREIGN_KEY_CHECKS = 0",
                "DROP VIEW `t`",
                "SET FOREIGN_KEY_CHECKS = 1",
                "TRUNCATE TABLE `t`",
                "CREATE TABLE `t2` LIKE `t`",
            ]
        );
        assert_eq!(
            item_statements(
                Dialect::Sqlite,
                &[
                    op(drop(ItemType::Table)),
                    op(ItemChange::Truncate {
                        cascade: false,
                        restart_identity: false
                    }),
                    op(ItemChange::Clone {
                        name: "t2".into(),
                        with_rows: false
                    }),
                ]
            )
            .unwrap(),
            vec![
                "DROP TABLE \"t\"",
                "DELETE FROM \"t\"",
                "CREATE TABLE \"t2\" AS SELECT * FROM \"t\" WHERE 0"
            ]
        );
        for name in ["", " t "] {
            assert!(
                item_statements(
                    Dialect::Postgres,
                    &[op(ItemChange::Clone {
                        name: name.into(),
                        with_rows: true
                    })]
                )
                .is_err()
            );
        }
    }

    #[test]
    fn wrong_input_is_named() {
        let table = TableRef::new("t");
        for (change, text) in [
            (
                StructureChange::AddColumn {
                    column: col(" ", "int"),
                },
                "needs a name",
            ),
            (
                StructureChange::AddColumn {
                    column: col("a", ""),
                },
                "needs a data type",
            ),
            (
                StructureChange::AddIndex {
                    index: IndexSpec {
                        name: "i".into(),
                        columns: vec![],
                        is_unique: false,
                    },
                },
                "at least one column",
            ),
            (
                StructureChange::RenameTable { name: "".into() },
                "table needs a name",
            ),
        ] {
            let error = structure_statements(Dialect::Postgres, &table, &[change]).unwrap_err();
            assert!(error.message().contains(text), "{}", error.message());
        }
    }
}
