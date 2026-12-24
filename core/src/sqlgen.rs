//! Builds the SQL for table pages and edits, per engine.
//!
//! Identifiers are always quoted and values always travel as parameters. The
//! same statement can also be written out with the values inlined, for the
//! preview the app shows before it applies edits.

use crate::error::{CoreError, Result};
use crate::types::{
    CellValue, EditSet, Filter, FilterOperator, PageRequest, RowEdit, Sort, TableRef, Value, hex,
};

/// The three SQL flavours. MariaDB writes SQL the way MySQL does.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Dialect {
    Postgres,
    Mysql,
    Sqlite,
}

/// A statement with its values kept apart.
#[derive(Debug, Clone, PartialEq)]
pub struct Statement {
    /// The SQL with placeholders: `$1`, `$2` for PostgreSQL, `?` for the others.
    pub sql: String,
    pub params: Vec<Value>,
    /// The same SQL with the values written in, for showing to the user.
    pub preview: String,
}

pub fn quote_ident(dialect: Dialect, name: &str) -> String {
    match dialect {
        Dialect::Mysql => format!("`{}`", name.replace('`', "``")),
        Dialect::Postgres | Dialect::Sqlite => format!("\"{}\"", name.replace('"', "\"\"")),
    }
}

pub fn quote_table(dialect: Dialect, table: &TableRef) -> String {
    match table.schema.as_deref().filter(|s| !s.is_empty()) {
        Some(schema) => format!(
            "{}.{}",
            quote_ident(dialect, schema),
            quote_ident(dialect, &table.name)
        ),
        None => quote_ident(dialect, &table.name),
    }
}

/// A value written as a literal of the dialect.
pub fn literal(dialect: Dialect, value: &Value) -> String {
    match value {
        Value::Null => "NULL".to_string(),
        Value::Bool { value } => match (dialect, value) {
            (Dialect::Postgres, true) => "TRUE".to_string(),
            (Dialect::Postgres, false) => "FALSE".to_string(),
            (_, true) => "1".to_string(),
            (_, false) => "0".to_string(),
        },
        Value::Int { value } => value.to_string(),
        Value::UInt { value } => value.to_string(),
        Value::Float { value } if value.is_finite() => value.to_string(),
        Value::Decimal { value } if looks_numeric(value) => value.clone(),
        Value::Bytes { value } => match dialect {
            Dialect::Postgres => format!("'\\x{}'", hex(value)),
            Dialect::Mysql | Dialect::Sqlite => format!("X'{}'", hex(value)),
        },
        other => quote_string(dialect, &other.as_text().unwrap_or_default()),
    }
}

fn looks_numeric(text: &str) -> bool {
    let digits = text.strip_prefix(['-', '+']).unwrap_or(text);
    !digits.is_empty()
        && digits.chars().any(|c| c.is_ascii_digit())
        && digits.chars().filter(|c| *c == '.').count() <= 1
        && digits.chars().all(|c| c.is_ascii_digit() || c == '.')
}

fn quote_string(dialect: Dialect, text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('\'');
    for c in text.chars() {
        match (dialect, c) {
            (_, '\'') => out.push_str("''"),
            // MySQL reads a backslash inside a string as an escape.
            (Dialect::Mysql, '\\') => out.push_str("\\\\"),
            (Dialect::Mysql, '\0') => out.push_str("\\0"),
            (_, c) => out.push(c),
        }
    }
    out.push('\'');
    out
}

/// Collects SQL text and parameters side by side.
struct Builder {
    dialect: Dialect,
    /// Inside an "any column" condition: columns are compared as text.
    as_text: bool,
    sql: String,
    preview: String,
    params: Vec<Value>,
}

impl Builder {
    fn new(dialect: Dialect) -> Self {
        Builder {
            dialect,
            as_text: false,
            sql: String::new(),
            preview: String::new(),
            params: Vec::new(),
        }
    }

    fn push(&mut self, text: &str) {
        self.sql.push_str(text);
        self.preview.push_str(text);
    }

    fn ident(&mut self, name: &str) {
        let quoted = quote_ident(self.dialect, name);
        self.push(&quoted);
    }

    fn param(&mut self, value: &Value) {
        self.params.push(value.clone());
        match self.dialect {
            Dialect::Postgres => self.sql.push_str(&format!("${}", self.params.len())),
            Dialect::Mysql | Dialect::Sqlite => self.sql.push('?'),
        }
        self.preview.push_str(&literal(self.dialect, value));
    }

    fn finish(self) -> Statement {
        Statement {
            sql: self.sql,
            params: self.params,
            preview: self.preview,
        }
    }
}

fn need_values(filter: &Filter, count: usize) -> Result<()> {
    if filter.values.len() == count {
        Ok(())
    } else {
        Err(CoreError::invalid(format!(
            "The filter on \"{}\" needs {} value{}, but has {}.",
            filter.column,
            count,
            if count == 1 { "" } else { "s" },
            filter.values.len()
        )))
    }
}

/// The column as the left side of LIKE. PostgreSQL has no LIKE for numbers
/// and dates, so there the column is compared as text.
fn like_target(b: &mut Builder, column: &str) {
    b.ident(column);
    if b.dialect == Dialect::Postgres {
        b.push("::text");
    }
}

/// The column as the left side of a comparison. In an "any column" condition
/// PostgreSQL compares it as text: a date or a number cannot be compared with
/// any typed text, and the other engines convert by themselves.
fn target(b: &mut Builder, column: &str) {
    b.ident(column);
    if b.as_text && b.dialect == Dialect::Postgres {
        b.push("::text");
    }
}

/// "Any column": the comparison for each column, joined with OR. A negative
/// operator is the positive one for no column; a column that is NULL does not match.
fn push_any(b: &mut Builder, filter: &Filter) -> Result<()> {
    use FilterOperator::*;
    let (operator, negated) = match filter.operator {
        NotEqual => (Equal, true),
        NotLike => (Like, true),
        NotContains => (Contains, true),
        NotILike => (ILike, true),
        NotIContains => (IContains, true),
        NotIn => (In, true),
        NotBetween => (Between, true),
        other => (other, false),
    };
    b.push(if negated { "NOT (" } else { "(" });
    let outer = b.as_text;
    b.as_text = true;
    for (i, column) in filter.any_of.iter().enumerate() {
        if i > 0 {
            b.push(" OR ");
        }
        let one = Filter {
            column: column.clone(),
            operator,
            values: filter.values.clone(),
            raw_sql: None,
            any_of: Vec::new(),
            or_previous: false,
        };
        if negated {
            b.push("COALESCE(");
        }
        let pushed = push_filter(b, &one);
        if pushed.is_err() {
            b.as_text = outer;
            return pushed;
        }
        if negated {
            b.push(", FALSE)");
        }
    }
    b.as_text = outer;
    b.push(")");
    Ok(())
}

/// LIKE or ILIKE, with NOT for the negative operators.
fn push_like(b: &mut Builder, operator: FilterOperator) {
    use FilterOperator::*;
    let any_case = matches!(
        operator,
        ILike | NotILike | IContains | NotIContains | HasIPrefix | HasISuffix
    );
    if matches!(operator, NotLike | NotContains | NotILike | NotIContains) {
        b.push(" NOT");
    }
    b.push(if any_case && b.dialect == Dialect::Postgres {
        " ILIKE "
    } else {
        " LIKE "
    });
}

fn push_filter(b: &mut Builder, filter: &Filter) -> Result<()> {
    use FilterOperator::*;
    if filter.operator != RawSql && !filter.any_of.is_empty() {
        return push_any(b, filter);
    }
    if filter.operator != RawSql && filter.column.is_empty() {
        return Err(CoreError::invalid("A filter has no column."));
    }
    match filter.operator {
        Equal | NotEqual => {
            need_values(filter, 1)?;
            target(b, &filter.column);
            match (&filter.values[0], filter.operator) {
                (Value::Null, Equal) => b.push(" IS NULL"),
                (Value::Null, _) => b.push(" IS NOT NULL"),
                (value, op) => {
                    b.push(if op == Equal { " = " } else { " <> " });
                    b.param(value);
                }
            }
        }
        Less | LessOrEqual | Greater | GreaterOrEqual => {
            need_values(filter, 1)?;
            target(b, &filter.column);
            b.push(match filter.operator {
                Less => " < ",
                LessOrEqual => " <= ",
                Greater => " > ",
                _ => " >= ",
            });
            b.param(&filter.values[0]);
        }
        Like | NotLike | ILike | NotILike => {
            need_values(filter, 1)?;
            like_target(b, &filter.column);
            push_like(b, filter.operator);
            b.param(&filter.values[0]);
        }
        Contains | NotContains | HasPrefix | HasSuffix | IContains | NotIContains | HasIPrefix
        | HasISuffix => {
            need_values(filter, 1)?;
            let needle = filter.values[0].as_text().unwrap_or_default();
            let mut pattern = String::new();
            if !matches!(filter.operator, HasPrefix | HasIPrefix) {
                pattern.push('%');
            }
            for c in needle.chars() {
                if matches!(c, '%' | '_' | '!') {
                    pattern.push('!');
                }
                pattern.push(c);
            }
            if !matches!(filter.operator, HasSuffix | HasISuffix) {
                pattern.push('%');
            }
            like_target(b, &filter.column);
            push_like(b, filter.operator);
            b.param(&Value::text(pattern));
            b.push(" ESCAPE '!'");
        }
        In | NotIn => {
            let values: Vec<&Value> = filter.values.iter().filter(|v| !v.is_null()).collect();
            if values.is_empty() {
                // IN () is not SQL; an empty list matches nothing.
                b.push(if filter.operator == In {
                    "1 = 0"
                } else {
                    "1 = 1"
                });
            } else {
                target(b, &filter.column);
                b.push(if filter.operator == In {
                    " IN ("
                } else {
                    " NOT IN ("
                });
                for (i, value) in values.iter().enumerate() {
                    if i > 0 {
                        b.push(", ");
                    }
                    b.param(value);
                }
                b.push(")");
            }
        }
        IsNull | IsNotNull => {
            need_values(filter, 0)?;
            target(b, &filter.column);
            b.push(if filter.operator == IsNull {
                " IS NULL"
            } else {
                " IS NOT NULL"
            });
        }
        Between | NotBetween => {
            need_values(filter, 2)?;
            target(b, &filter.column);
            b.push(if filter.operator == Between {
                " BETWEEN "
            } else {
                " NOT BETWEEN "
            });
            b.param(&filter.values[0]);
            b.push(" AND ");
            b.param(&filter.values[1]);
        }
        RawSql => {
            let raw = filter.raw_sql.as_deref().unwrap_or("").trim();
            if raw.is_empty() {
                return Err(CoreError::invalid("A raw SQL filter is empty."));
            }
            b.push("(");
            b.push(raw);
            b.push(")");
        }
    }
    Ok(())
}

fn push_where(b: &mut Builder, filters: &[Filter]) -> Result<()> {
    for (i, filter) in filters.iter().enumerate() {
        b.push(match (i, filter.or_previous) {
            (0, _) => " WHERE ",
            (_, true) => " OR ",
            _ => " AND ",
        });
        push_filter(b, filter)?;
    }
    Ok(())
}

fn push_order(b: &mut Builder, sorts: &[Sort]) {
    for (i, sort) in sorts.iter().enumerate() {
        b.push(if i == 0 { " ORDER BY " } else { ", " });
        b.ident(&sort.column);
        if sort.descending {
            b.push(" DESC");
        }
    }
}

/// `SELECT … FROM table WHERE … ORDER BY … LIMIT … OFFSET …`.
///
/// `select_list` is what goes between SELECT and FROM, `*` when `None`.
pub fn page_query(
    dialect: Dialect,
    request: &PageRequest,
    select_list: Option<&str>,
) -> Result<Statement> {
    let mut b = Builder::new(dialect);
    b.push("SELECT ");
    b.push(select_list.unwrap_or("*"));
    b.push(" FROM ");
    b.push(&quote_table(dialect, &request.table));
    push_where(&mut b, &request.filters)?;
    push_order(&mut b, &request.sorts);
    b.push(&format!(
        " LIMIT {} OFFSET {}",
        request.limit, request.offset
    ));
    Ok(b.finish())
}

/// `SELECT COUNT(*) FROM table WHERE …`.
pub fn count_query(dialect: Dialect, table: &TableRef, filters: &[Filter]) -> Result<Statement> {
    let mut b = Builder::new(dialect);
    b.push("SELECT COUNT(*) FROM ");
    b.push(&quote_table(dialect, table));
    push_where(&mut b, filters)?;
    Ok(b.finish())
}

/// `a = ? AND b IS NULL`: finds a row by its primary key.
fn push_primary_key(b: &mut Builder, key: &[CellValue]) {
    for (i, cell) in key.iter().enumerate() {
        if i > 0 {
            b.push(" AND ");
        }
        b.ident(&cell.column);
        if cell.value.is_null() {
            b.push(" IS NULL");
        } else {
            b.push(" = ");
            b.param(&cell.value);
        }
    }
}

/// Finds rows by the value of every column, treating NULL as equal to NULL.
fn push_all_columns(b: &mut Builder, key: &[CellValue]) {
    for (i, cell) in key.iter().enumerate() {
        if i > 0 {
            b.push(" AND ");
        }
        b.ident(&cell.column);
        match b.dialect {
            Dialect::Mysql => {
                b.push(" <=> ");
                b.param(&cell.value);
            }
            Dialect::Sqlite => {
                b.push(" IS ");
                b.param(&cell.value);
            }
            Dialect::Postgres => {
                // Several PostgreSQL types (json, xml, point) have no "=", so
                // everything that is not a plain number is compared as text.
                let typed = matches!(
                    cell.value,
                    Value::Null
                        | Value::Bool { .. }
                        | Value::Int { .. }
                        | Value::UInt { .. }
                        | Value::Float { .. }
                        | Value::Decimal { .. }
                );
                if cell.value.is_null() {
                    b.push(" IS NULL");
                } else if typed {
                    b.push(" IS NOT DISTINCT FROM ");
                    b.param(&cell.value);
                } else {
                    // format() gives the text the server prints, which is
                    // what the app read; a cast to text can differ from it.
                    b.push(" IS NOT NULL AND format('%s', ");
                    b.ident(&cell.column);
                    b.push(") = ");
                    b.param(&cell.value);
                }
            }
        }
    }
}

/// The WHERE clause of an UPDATE or DELETE that must hit exactly one row.
fn push_row_match(
    b: &mut Builder,
    table: &str,
    key: &[CellValue],
    key_is_primary: bool,
) -> Result<()> {
    if key.is_empty() {
        return Err(CoreError::invalid(
            "An edit does not say which row it changes.",
        ));
    }
    b.push(" WHERE ");
    if key_is_primary {
        push_primary_key(b, key);
        return Ok(());
    }
    match b.dialect {
        Dialect::Mysql => {
            push_all_columns(b, key);
            b.push(" LIMIT 1");
        }
        Dialect::Sqlite => {
            b.push(&format!("rowid = (SELECT rowid FROM {table} WHERE "));
            push_all_columns(b, key);
            b.push(" LIMIT 1)");
        }
        Dialect::Postgres => {
            b.push(&format!("ctid = (SELECT ctid FROM {table} WHERE "));
            push_all_columns(b, key);
            b.push(" LIMIT 1)");
        }
    }
    Ok(())
}

/// One statement per edit, in the order of the edits.
pub fn edit_statements(dialect: Dialect, edits: &EditSet) -> Result<Vec<Statement>> {
    let table = quote_table(dialect, &edits.table);
    let mut statements = Vec::with_capacity(edits.edits.len());
    for edit in &edits.edits {
        let mut b = Builder::new(dialect);
        match edit {
            RowEdit::Update { key, changes } => {
                if changes.is_empty() {
                    return Err(CoreError::invalid("An update changes no column."));
                }
                b.push(&format!("UPDATE {table} SET "));
                for (i, cell) in changes.iter().enumerate() {
                    if i > 0 {
                        b.push(", ");
                    }
                    b.ident(&cell.column);
                    b.push(" = ");
                    b.param(&cell.value);
                }
                push_row_match(&mut b, &table, key, edits.key_is_primary)?;
            }
            RowEdit::Delete { key } => {
                b.push(&format!("DELETE FROM {table}"));
                push_row_match(&mut b, &table, key, edits.key_is_primary)?;
            }
            RowEdit::Insert { values } => {
                b.push(&format!("INSERT INTO {table}"));
                if values.is_empty() {
                    b.push(match dialect {
                        Dialect::Mysql => " () VALUES ()",
                        Dialect::Postgres | Dialect::Sqlite => " DEFAULT VALUES",
                    });
                } else {
                    b.push(" (");
                    for (i, cell) in values.iter().enumerate() {
                        if i > 0 {
                            b.push(", ");
                        }
                        b.ident(&cell.column);
                    }
                    b.push(") VALUES (");
                    for (i, cell) in values.iter().enumerate() {
                        if i > 0 {
                            b.push(", ");
                        }
                        b.param(&cell.value);
                    }
                    b.push(")");
                }
            }
        }
        statements.push(b.finish());
    }
    Ok(statements)
}

/// Used by the engines while they apply edits: every edit must change one row.
pub fn check_one_row(index: usize, statement: &Statement, affected: u64) -> Result<()> {
    if affected == 1 {
        return Ok(());
    }
    let what = if affected == 0 {
        "matched no row. The row may have been changed or deleted by someone else".to_string()
    } else {
        format!("would change {affected} rows instead of one")
    };
    Err(CoreError::database(format!(
        "Edit {} {what}. Nothing was saved.\n{}",
        index + 1,
        statement.preview
    )))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cell(column: &str, value: Value) -> CellValue {
        CellValue {
            column: column.to_string(),
            value,
        }
    }

    fn filter(column: &str, operator: FilterOperator, values: Vec<Value>) -> Filter {
        Filter {
            column: column.to_string(),
            operator,
            values,
            raw_sql: None,
            any_of: Vec::new(),
            or_previous: false,
        }
    }

    #[test]
    fn quotes_identifiers_per_engine() {
        assert_eq!(
            quote_ident(Dialect::Postgres, "quote\"inside"),
            "\"quote\"\"inside\""
        );
        assert_eq!(
            quote_ident(Dialect::Sqlite, "Weird Table"),
            "\"Weird Table\""
        );
        assert_eq!(quote_ident(Dialect::Mysql, "back`tick"), "`back``tick`");
        assert_eq!(
            quote_table(Dialect::Postgres, &TableRef::in_schema("sales", "regions")),
            "\"sales\".\"regions\""
        );
        assert_eq!(
            quote_table(Dialect::Mysql, &TableRef::new("select")),
            "`select`"
        );
    }

    #[test]
    fn writes_literals_per_engine() {
        let text = Value::text("O'Brien \\ x");
        assert_eq!(literal(Dialect::Postgres, &text), "'O''Brien \\ x'");
        assert_eq!(literal(Dialect::Mysql, &text), "'O''Brien \\\\ x'");
        let bytes = Value::Bytes {
            value: vec![0xde, 0xad],
        };
        assert_eq!(literal(Dialect::Postgres, &bytes), "'\\xdead'");
        assert_eq!(literal(Dialect::Sqlite, &bytes), "X'dead'");
        assert_eq!(
            literal(Dialect::Postgres, &Value::Bool { value: true }),
            "TRUE"
        );
        assert_eq!(literal(Dialect::Mysql, &Value::Bool { value: true }), "1");
        assert_eq!(literal(Dialect::Mysql, &Value::Null), "NULL");
        assert_eq!(
            literal(Dialect::Postgres, &Value::Float { value: f64::NAN }),
            "'NaN'"
        );
        assert_eq!(
            literal(
                Dialect::Postgres,
                &Value::Decimal {
                    value: "-12.50".into()
                }
            ),
            "-12.50"
        );
        // A "decimal" that is not a number must not reach the SQL unquoted.
        assert_eq!(
            literal(
                Dialect::Postgres,
                &Value::Decimal {
                    value: "1; DROP TABLE x".into()
                }
            ),
            "'1; DROP TABLE x'"
        );
    }

    #[test]
    fn page_query_binds_every_value() {
        let request = PageRequest {
            table: TableRef::new("Weird Table"),
            filters: vec![
                filter("Id", FilterOperator::GreaterOrEqual, vec![Value::int(1)]),
                filter(
                    "select",
                    FilterOperator::Contains,
                    vec![Value::text("50%_off!")],
                ),
                filter(
                    "quote\"inside",
                    FilterOperator::In,
                    vec![Value::text("a"), Value::Null, Value::text("b")],
                ),
                filter("Column With Space", FilterOperator::IsNull, vec![]),
                filter(
                    "Id",
                    FilterOperator::Between,
                    vec![Value::int(1), Value::int(9)],
                ),
                Filter {
                    column: String::new(),
                    operator: FilterOperator::RawSql,
                    values: vec![],
                    raw_sql: Some("\"Id\" % 2 = 0".into()),
                    any_of: Vec::new(),
                    or_previous: false,
                },
            ],
            sorts: vec![
                Sort {
                    column: "select".into(),
                    descending: true,
                },
                Sort {
                    column: "Id".into(),
                    descending: false,
                },
            ],
            limit: 50,
            offset: 100,
        };
        let pg = page_query(Dialect::Postgres, &request, None).unwrap();
        assert_eq!(
            pg.sql,
            "SELECT * FROM \"Weird Table\" WHERE \"Id\" >= $1 AND \"select\"::text LIKE $2 ESCAPE '!' \
             AND \"quote\"\"inside\" IN ($3, $4) AND \"Column With Space\" IS NULL AND \"Id\" BETWEEN $5 AND $6 \
             AND (\"Id\" % 2 = 0) ORDER BY \"select\" DESC, \"Id\" LIMIT 50 OFFSET 100"
        );
        assert_eq!(pg.params.len(), 6);
        assert_eq!(pg.params[1], Value::text("%50!%!_off!!%"));
        let my = page_query(Dialect::Mysql, &request, None).unwrap();
        assert!(my.sql.starts_with(
            "SELECT * FROM `Weird Table` WHERE `Id` >= ? AND `select` LIKE ? ESCAPE '!'"
        ));
        assert!(my.preview.contains("`quote\"inside` IN ('a', 'b')"));
    }

    #[test]
    fn any_column_filters() {
        let any = |operator, values: Vec<Value>| Filter {
            column: String::new(),
            operator,
            values,
            raw_sql: None,
            any_of: vec!["a".into(), "b".into()],
            or_previous: false,
        };
        let request = |filters| PageRequest {
            table: TableRef {
                schema: None,
                name: "t".into(),
            },
            filters,
            sorts: vec![],
            limit: 10,
            offset: 0,
        };
        let filters = vec![
            any(FilterOperator::Contains, vec![Value::text("x")]),
            any(FilterOperator::Equal, vec![Value::text("5")]),
            any(FilterOperator::NotContains, vec![Value::text("y")]),
            filter("c", FilterOperator::Equal, vec![Value::int(1)]),
        ];
        let pg = page_query(Dialect::Postgres, &request(filters.clone()), None).unwrap();
        assert!(pg.preview.contains(
            "WHERE (\"a\"::text LIKE '%x%' ESCAPE '!' OR \"b\"::text LIKE '%x%' ESCAPE '!') \
             AND (\"a\"::text = '5' OR \"b\"::text = '5') \
             AND NOT (COALESCE(\"a\"::text LIKE '%y%' ESCAPE '!', FALSE) OR COALESCE(\"b\"::text LIKE '%y%' ESCAPE '!', FALSE)) \
             AND \"c\" = 1"
        ), "{}", pg.preview);
        let my = page_query(Dialect::Mysql, &request(filters), None).unwrap();
        assert!(
            my.preview.contains("(`a` = '5' OR `b` = '5')"),
            "{}",
            my.preview
        );
        // A column list without values is refused like any other comparison.
        assert!(
            page_query(
                Dialect::Sqlite,
                &request(vec![any(FilterOperator::Contains, vec![])]),
                None
            )
            .is_err()
        );
    }

    #[test]
    fn prefix_suffix_and_negated_filters() {
        let request = PageRequest {
            table: TableRef {
                schema: None,
                name: "t".into(),
            },
            filters: vec![
                filter("a", FilterOperator::NotContains, vec![Value::text("50%")]),
                filter("b", FilterOperator::HasPrefix, vec![Value::text("a_b")]),
                filter("c", FilterOperator::HasSuffix, vec![Value::text("z")]),
                filter(
                    "d",
                    FilterOperator::NotBetween,
                    vec![Value::int(1), Value::int(5)],
                ),
            ],
            sorts: vec![],
            limit: 10,
            offset: 0,
        };
        let statement = page_query(Dialect::Postgres, &request, None).unwrap();
        assert!(statement.preview.contains(
            "\"a\"::text NOT LIKE '%50!%%' ESCAPE '!' AND \"b\"::text LIKE 'a!_b%' ESCAPE '!' AND \"c\"::text LIKE '%z' ESCAPE '!' AND \"d\" NOT BETWEEN 1 AND 5"
        ), "{}", statement.preview);
    }

    #[test]
    fn equal_to_null_becomes_is_null() {
        let request = PageRequest {
            table: TableRef::new("t"),
            filters: vec![
                filter("a", FilterOperator::Equal, vec![Value::Null]),
                filter("b", FilterOperator::NotEqual, vec![Value::Null]),
                filter("c", FilterOperator::In, vec![]),
            ],
            sorts: vec![],
            limit: 1,
            offset: 0,
        };
        let s = page_query(Dialect::Sqlite, &request, None).unwrap();
        assert_eq!(
            s.sql,
            "SELECT * FROM \"t\" WHERE \"a\" IS NULL AND \"b\" IS NOT NULL AND 1 = 0 LIMIT 1 OFFSET 0"
        );
        assert!(s.params.is_empty());
    }

    #[test]
    fn filters_with_the_wrong_number_of_values_are_refused() {
        for bad in [
            filter("a", FilterOperator::Equal, vec![]),
            filter("a", FilterOperator::Between, vec![Value::int(1)]),
            filter("a", FilterOperator::IsNull, vec![Value::int(1)]),
            filter("", FilterOperator::Equal, vec![Value::int(1)]),
            filter("", FilterOperator::RawSql, vec![]),
        ] {
            assert!(count_query(Dialect::Postgres, &TableRef::new("t"), &[bad]).is_err());
        }
    }

    #[test]
    fn edits_by_primary_key() {
        let edits = EditSet {
            table: TableRef::new("customers"),
            key_is_primary: true,
            edits: vec![
                RowEdit::Update {
                    key: vec![cell("id", Value::int(7))],
                    changes: vec![
                        cell("name", Value::text("O'Neil")),
                        cell("notes", Value::Null),
                    ],
                },
                RowEdit::Insert {
                    values: vec![
                        cell("name", Value::text("New")),
                        cell("is_active", Value::Bool { value: true }),
                    ],
                },
                RowEdit::Insert { values: vec![] },
                RowEdit::Delete {
                    key: vec![cell("id", Value::int(9))],
                },
            ],
        };
        let pg = edit_statements(Dialect::Postgres, &edits).unwrap();
        assert_eq!(
            pg[0].sql,
            "UPDATE \"customers\" SET \"name\" = $1, \"notes\" = $2 WHERE \"id\" = $3"
        );
        assert_eq!(
            pg[0].preview,
            "UPDATE \"customers\" SET \"name\" = 'O''Neil', \"notes\" = NULL WHERE \"id\" = 7"
        );
        assert_eq!(
            pg[1].preview,
            "INSERT INTO \"customers\" (\"name\", \"is_active\") VALUES ('New', TRUE)"
        );
        assert_eq!(pg[2].sql, "INSERT INTO \"customers\" DEFAULT VALUES");
        assert_eq!(pg[3].sql, "DELETE FROM \"customers\" WHERE \"id\" = $1");
        let my = edit_statements(Dialect::Mysql, &edits).unwrap();
        assert_eq!(
            my[0].sql,
            "UPDATE `customers` SET `name` = ?, `notes` = ? WHERE `id` = ?"
        );
        assert_eq!(my[2].sql, "INSERT INTO `customers` () VALUES ()");
    }

    #[test]
    fn edits_without_a_primary_key_touch_one_row() {
        let edits = EditSet {
            table: TableRef::new("no_primary_key"),
            key_is_primary: false,
            edits: vec![RowEdit::Delete {
                key: vec![
                    cell("label", Value::text("same")),
                    cell("amount", Value::int(1)),
                ],
            }],
        };
        assert_eq!(
            edit_statements(Dialect::Mysql, &edits).unwrap()[0].sql,
            "DELETE FROM `no_primary_key` WHERE `label` <=> ? AND `amount` <=> ? LIMIT 1"
        );
        assert_eq!(
            edit_statements(Dialect::Sqlite, &edits).unwrap()[0].sql,
            "DELETE FROM \"no_primary_key\" WHERE rowid = (SELECT rowid FROM \"no_primary_key\" \
             WHERE \"label\" IS ? AND \"amount\" IS ? LIMIT 1)"
        );
        assert_eq!(
            edit_statements(Dialect::Postgres, &edits).unwrap()[0].sql,
            "DELETE FROM \"no_primary_key\" WHERE ctid = (SELECT ctid FROM \"no_primary_key\" \
             WHERE \"label\" IS NOT NULL AND format('%s', \"label\") = $1 \
             AND \"amount\" IS NOT DISTINCT FROM $2 LIMIT 1)"
        );
    }

    #[test]
    fn edits_that_make_no_sense_are_refused() {
        let mut edits = EditSet {
            table: TableRef::new("t"),
            key_is_primary: true,
            edits: vec![RowEdit::Delete { key: vec![] }],
        };
        assert!(edit_statements(Dialect::Postgres, &edits).is_err());
        edits.edits = vec![RowEdit::Update {
            key: vec![cell("id", Value::int(1))],
            changes: vec![],
        }];
        assert!(edit_statements(Dialect::Postgres, &edits).is_err());
    }

    #[test]
    fn conditions_joined_with_or_and_without_regard_to_case() {
        let one = |operator, value: &str, or_previous| Filter {
            column: "label".into(),
            operator,
            values: vec![Value::text(value)],
            raw_sql: None,
            any_of: Vec::new(),
            or_previous,
        };
        let filters = [
            one(FilterOperator::ILike, "a%", false),
            one(FilterOperator::NotIContains, "b", true),
            one(FilterOperator::HasIPrefix, "c", true),
        ];
        let mut b = Builder::new(Dialect::Postgres);
        push_where(&mut b, &filters).unwrap();
        let pg = b.sql.clone();
        assert!(
            pg.contains(" ILIKE ") && pg.contains(" NOT ILIKE ") && pg.contains(" OR "),
            "{pg}"
        );
        assert!(!pg.contains(" AND "), "{pg}");
        let mut b = Builder::new(Dialect::Mysql);
        push_where(&mut b, &filters).unwrap();
        assert!(
            !b.sql.contains("ILIKE") && b.sql.contains(" NOT LIKE "),
            "{}",
            b.sql
        );
    }
}
