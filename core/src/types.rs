//! The plain data the core hands to the app: cell values, results, metadata.

/// One cell.
///
/// NULL is its own case, never an empty text. Numbers that do not fit a
/// 64-bit integer or a double without loss (NUMERIC, DECIMAL) travel as text
/// in `Decimal`. Dates and times travel as text in the form the server
/// writes them (ISO style), so nothing is lost to a conversion.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum Value {
    Null,
    Bool {
        value: bool,
    },
    Int {
        value: i64,
    },
    /// Only for unsigned 64-bit columns (MySQL `BIGINT UNSIGNED`).
    UInt {
        value: u64,
    },
    Float {
        value: f64,
    },
    Decimal {
        value: String,
    },
    Text {
        value: String,
    },
    Bytes {
        value: Vec<u8>,
    },
    /// `2026-12-22`
    Date {
        value: String,
    },
    /// `13:45:30`, with fraction and zone offset when the column has them.
    Time {
        value: String,
    },
    /// `2026-12-22 13:45:30`, no time zone.
    DateTime {
        value: String,
    },
    /// `2026-12-22 13:45:30+00`, with a zone offset.
    DateTimeTz {
        value: String,
    },
    Uuid {
        value: String,
    },
    /// JSON as the server wrote it.
    Json {
        value: String,
    },
    Array {
        values: Vec<Value>,
    },
}

impl Value {
    pub fn text(s: impl Into<String>) -> Value {
        Value::Text { value: s.into() }
    }
    pub fn int(i: i64) -> Value {
        Value::Int { value: i }
    }
    pub fn is_null(&self) -> bool {
        matches!(self, Value::Null)
    }

    /// The value as the text a server would accept for it, `None` for NULL.
    /// Bytes become `\x…` hex and arrays a PostgreSQL array literal; engines
    /// that need another form handle those two cases themselves.
    pub fn as_text(&self) -> Option<String> {
        Some(match self {
            Value::Null => return None,
            Value::Bool { value } => if *value { "true" } else { "false" }.to_string(),
            Value::Int { value } => value.to_string(),
            Value::UInt { value } => value.to_string(),
            Value::Float { value } => float_text(*value),
            Value::Decimal { value }
            | Value::Text { value }
            | Value::Date { value }
            | Value::Time { value }
            | Value::DateTime { value }
            | Value::DateTimeTz { value }
            | Value::Uuid { value }
            | Value::Json { value } => value.clone(),
            Value::Bytes { value } => format!("\\x{}", hex(value)),
            Value::Array { values } => pg_array_literal(values),
        })
    }
}

pub(crate) fn float_text(f: f64) -> String {
    if f.is_nan() {
        "NaN".to_string()
    } else if f.is_infinite() {
        if f > 0.0 { "Infinity" } else { "-Infinity" }.to_string()
    } else {
        f.to_string()
    }
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    const DIGITS: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes {
        out.push(DIGITS[(b >> 4) as usize] as char);
        out.push(DIGITS[(b & 15) as usize] as char);
    }
    out
}

pub(crate) fn unhex(text: &str) -> Option<Vec<u8>> {
    if !text.len().is_multiple_of(2) {
        return None;
    }
    (0..text.len())
        .step_by(2)
        .map(|i| u8::from_str_radix(text.get(i..i + 2)?, 16).ok())
        .collect()
}

/// `{1,2,"two words",NULL}`
pub(crate) fn pg_array_literal(values: &[Value]) -> String {
    let mut out = String::from("{");
    for (i, v) in values.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        match v {
            Value::Null => out.push_str("NULL"),
            Value::Array { values } => out.push_str(&pg_array_literal(values)),
            other => {
                // Quoted only where the server quotes, so the text is the
                // same as the one the server prints for the array.
                let text = other.as_text().unwrap_or_default();
                let quote = text.is_empty()
                    || text.eq_ignore_ascii_case("NULL")
                    || text.chars().any(|c| {
                        matches!(
                            c,
                            '"' | '\\'
                                | '{'
                                | '}'
                                | ','
                                | ' '
                                | '\t'
                                | '\n'
                                | '\r'
                                | '\x0b'
                                | '\x0c'
                        )
                    });
                if !quote {
                    out.push_str(&text);
                    continue;
                }
                out.push('"');
                for c in text.chars() {
                    if c == '"' || c == '\\' {
                        out.push('\\');
                    }
                    out.push(c);
                }
                out.push('"');
            }
        }
    }
    out.push('}');
    out
}

/// A column of a result.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ColumnMeta {
    pub name: String,
    /// The type as the engine names it ("int4", "VARCHAR", "TEXT"). Empty
    /// when the engine does not say (a SQLite expression).
    pub type_name: String,
}

/// Rows with their columns.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ResultSet {
    pub columns: Vec<ColumnMeta>,
    pub rows: Vec<Vec<Value>>,
}

/// What one statement of a query gave back.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct StatementResult {
    /// Empty for a statement that returns no rows.
    pub columns: Vec<ColumnMeta>,
    pub rows: Vec<Vec<Value>>,
    /// Rows changed, for a statement that changes rows.
    pub rows_affected: Option<u64>,
    /// `true` when more rows came than the limit asked for; the rest were dropped.
    pub truncated: bool,
    pub elapsed_ms: f64,
}

/// Why a query stopped early.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct QueryFailure {
    pub message: String,
    /// Which statement failed, counted from 0.
    pub statement_index: u32,
    pub cancelled: bool,
}

/// The outcome of running a piece of SQL: one result per statement that ran,
/// and the failure that stopped it, if one did.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct QueryRun {
    pub results: Vec<StatementResult>,
    pub failure: Option<QueryFailure>,
    pub elapsed_ms: f64,
}

// ---------------------------------------------------------------- metadata

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DatabaseInfo {
    pub name: String,
    /// `true` for the database this connection is using.
    pub is_current: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SchemaInfo {
    pub name: String,
    /// `true` for the schema that unqualified names go to.
    pub is_default: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, uniffi::Enum)]
pub enum ObjectKind {
    Table,
    View,
    MaterializedView,
    Function,
    Procedure,
    /// Sequences and user defined types are listed for PostgreSQL only.
    Sequence,
    Type,
}

/// A table, view, function or procedure in the sidebar.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DbObject {
    pub schema: Option<String>,
    pub name: String,
    pub kind: ObjectKind,
    pub comment: Option<String>,
    /// For functions and procedures: the argument list, as the engine writes it.
    pub arguments: Option<String>,
}

/// Names a table or view. `schema` is the schema in PostgreSQL, the database
/// in MySQL and MariaDB, and the attached database in SQLite; `None` means
/// the current one.
#[derive(Debug, Clone, PartialEq, Eq, Hash, uniffi::Record)]
pub struct TableRef {
    pub schema: Option<String>,
    pub name: String,
}

impl TableRef {
    pub fn new(name: impl Into<String>) -> Self {
        TableRef {
            schema: None,
            name: name.into(),
        }
    }
    pub fn in_schema(schema: impl Into<String>, name: impl Into<String>) -> Self {
        TableRef {
            schema: Some(schema.into()),
            name: name.into(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ColumnInfo {
    pub name: String,
    /// The full type as the engine writes it ("numeric(10,2)", "varchar(255)").
    pub data_type: String,
    pub nullable: bool,
    /// The default as SQL text, `None` when there is none.
    pub default_value: Option<String>,
    pub is_primary_key: bool,
    /// `true` when the server fills the column in (serial, identity, AUTO_INCREMENT).
    pub is_auto_increment: bool,
    pub comment: Option<String>,
    /// What else MySQL says about the column ("on update CURRENT_TIMESTAMP"); `None` elsewhere.
    pub extra: Option<String>,
    /// The values an enum column takes, in their order; empty for any other column.
    pub enum_values: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct IndexInfo {
    pub name: String,
    /// Column names in index order; an expression appears as its SQL text.
    pub columns: Vec<String>,
    pub is_unique: bool,
    pub is_primary: bool,
    /// "btree", "hash", "gin", …; `None` when the engine has only one kind.
    pub method: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ForeignKeyInfo {
    pub name: String,
    pub columns: Vec<String>,
    pub referenced_schema: Option<String>,
    pub referenced_table: String,
    pub referenced_columns: Vec<String>,
    /// "NO ACTION", "CASCADE", "SET NULL", "SET DEFAULT" or "RESTRICT".
    pub on_update: String,
    pub on_delete: String,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TriggerInfo {
    pub name: String,
    /// "BEFORE", "AFTER" or "INSTEAD OF".
    pub timing: String,
    /// "INSERT", "UPDATE", "DELETE", "TRUNCATE"; several joined with " OR ".
    pub event: String,
    /// The SQL that defines it, or its body.
    pub definition: String,
}

/// A check constraint of a table.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CheckInfo {
    /// Empty for a new check that the database names itself.
    pub name: String,
    /// The condition, without the word CHECK and the brackets around it.
    pub expression: String,
    /// What follows the condition: "NOT VALID", "NO INHERIT", "NOT ENFORCED"; else empty.
    pub options: String,
}

/// What the database knows about a whole table.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TableFacts {
    /// `None` when the server has not counted yet.
    pub rows: Option<i64>,
    /// Whether `rows` is the server's estimate and not a count.
    pub rows_estimated: bool,
    /// The bytes of the rows and the indexes together.
    pub size_bytes: Option<i64>,
    /// When the table was made, where the engine keeps that.
    pub created: Option<String>,
}

/// One thing the server knows about a table, for a list to read: "engine", "InnoDB".
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TableDetail {
    pub key: String,
    /// An estimated count starts with "~"; sizes ("..._bytes") are plain numbers.
    pub value: String,
}

/// Everything the structure view of a table shows.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct TableStructure {
    pub columns: Vec<ColumnInfo>,
    pub indexes: Vec<IndexInfo>,
    pub foreign_keys: Vec<ForeignKeyInfo>,
    pub triggers: Vec<TriggerInfo>,
    /// Empty on SQLite, which does not list the checks of a table.
    pub checks: Vec<CheckInfo>,
    pub comment: Option<String>,
}

// ------------------------------------------------------- paging and editing

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum FilterOperator {
    Equal,
    NotEqual,
    Less,
    LessOrEqual,
    Greater,
    GreaterOrEqual,
    /// `LIKE` with the pattern as given (`%` and `_` are wildcards).
    Like,
    NotLike,
    /// The same as `Like`, `NotLike`, `Contains`, `NotContains`, `HasPrefix` and
    /// `HasSuffix` without regard to case. PostgreSQL has ILIKE for it; the LIKE of
    /// the other engines is that way already.
    ILike,
    NotILike,
    IContains,
    NotIContains,
    HasIPrefix,
    HasISuffix,
    /// `LIKE '%value%'`, with wildcards in the value taken literally.
    Contains,
    /// The opposite of `Contains`.
    NotContains,
    /// `LIKE 'value%'`, with wildcards in the value taken literally.
    HasPrefix,
    /// `LIKE '%value'`, with wildcards in the value taken literally.
    HasSuffix,
    In,
    NotIn,
    IsNull,
    IsNotNull,
    /// Needs exactly two values.
    Between,
    /// The opposite of `Between`.
    NotBetween,
    /// `raw_sql` is used as the condition, as written.
    RawSql,
}

/// One condition on a table page. Conditions are joined with AND, or with OR where
/// one says so.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Filter {
    /// Ignored for `RawSql`.
    pub column: String,
    pub operator: FilterOperator,
    /// One value for the comparisons, two for `Between`, any number for `In`,
    /// none for `IsNull`, `IsNotNull` and `RawSql`.
    pub values: Vec<Value>,
    /// The condition for `RawSql`.
    pub raw_sql: Option<String>,
    /// "Any column": when not empty, `column` is ignored and the row passes when the
    /// comparison holds for one of these columns, each compared as text. For the
    /// negative operators (not equal, not like, not contains, not in, not between)
    /// it passes when the positive comparison holds for none of them.
    pub any_of: Vec<String>,
    /// Joined to the condition before it with OR instead of AND.
    pub or_previous: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct Sort {
    pub column: String,
    pub descending: bool,
}

/// Which rows of a table to fetch.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct PageRequest {
    pub table: TableRef,
    pub filters: Vec<Filter>,
    pub sorts: Vec<Sort>,
    pub limit: u32,
    pub offset: u64,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct Page {
    pub columns: Vec<ColumnMeta>,
    pub rows: Vec<Vec<Value>>,
    pub elapsed_ms: f64,
}

/// A column with a value.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CellValue {
    pub column: String,
    pub value: Value,
}

/// One pending change to a table.
///
/// `key` says which row: the primary-key columns with their current values,
/// or, for a table without a primary key, every column with its current
/// value (the change is then limited to one row).
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum RowEdit {
    Update {
        key: Vec<CellValue>,
        changes: Vec<CellValue>,
    },
    /// Columns left out get their default.
    Insert {
        values: Vec<CellValue>,
    },
    Delete {
        key: Vec<CellValue>,
    },
}

/// The pending changes of one table.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct EditSet {
    pub table: TableRef,
    /// `true` when `key` holds primary-key columns; `false` when the table
    /// has no primary key and `key` holds all columns.
    pub key_is_primary: bool,
    pub edits: Vec<RowEdit>,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct ApplyResult {
    /// Rows changed by each edit, in the order of the edits.
    pub rows_affected: Vec<u64>,
    pub elapsed_ms: f64,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hex_round_trips() {
        assert_eq!(hex(&[0xde, 0xad, 0x00]), "dead00");
        assert_eq!(unhex("DEAD00"), Some(vec![0xde, 0xad, 0x00]));
        assert_eq!(unhex("abc"), None);
        assert_eq!(unhex("zz"), None);
    }

    #[test]
    fn array_literal_quotes_what_needs_it() {
        let v = vec![
            Value::int(1),
            Value::Null,
            Value::text("with \"quote\" and \\"),
            Value::Array {
                values: vec![Value::text("")],
            },
        ];
        assert_eq!(
            pg_array_literal(&v),
            r#"{1,NULL,"with \"quote\" and \\",{""}}"#
        );
    }
}
