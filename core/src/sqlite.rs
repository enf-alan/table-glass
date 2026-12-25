//! SQLite. The library is built into the core; calls run on blocking threads.

use std::path::Path;
use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use fallible_iterator::FallibleIterator;
use rusqlite::types::{Value as SqlValue, ValueRef};
use rusqlite::{Batch, Connection, InterruptHandle, OpenFlags};

use crate::config::ConnectionConfig;
use crate::error::{CoreError, Result};
use crate::log::Log;
use crate::sql::SqlDriver;
use crate::sql::run::{Collector, affected_result, rows_result};
use crate::sqlgen::{self, Dialect, Statement, quote_ident};
use crate::types::{
    ColumnInfo, ColumnMeta, DatabaseInfo, DbObject, Filter, ForeignKeyInfo, IndexInfo, ObjectKind,
    PageRequest, QueryRun, ResultSet, SchemaInfo, StatementResult, TableRef, TableStructure,
    TriggerInfo, Value,
};

pub(crate) struct SqliteDriver {
    conn: Arc<Mutex<Option<Connection>>>,
    interrupt: InterruptHandle,
    log: Log,
}

fn map_err(e: rusqlite::Error) -> CoreError {
    match &e {
        rusqlite::Error::SqliteFailure(failure, _)
            if failure.code == rusqlite::ErrorCode::OperationInterrupted =>
        {
            CoreError::cancelled()
        }
        rusqlite::Error::SqliteFailure(_, Some(message)) => CoreError::database(message.clone()),
        // The driver adds the whole SQL text to this one; the message is enough.
        rusqlite::Error::SqlInputError { msg, .. } => CoreError::database(msg.clone()),
        _ => CoreError::database(e.to_string()),
    }
}

/// Opens the file and reads from it, which is when a wrong passphrase shows.
fn open_file(path: &str, flags: OpenFlags, passphrase: Option<&str>) -> Result<Connection> {
    // A passphrase given for a file that is not encrypted is not needed.
    let is_plain = || {
        let mut start = [0u8; 16];
        std::fs::File::open(path)
            .and_then(|mut f| std::io::Read::read_exact(&mut f, &mut start))
            .is_ok()
            && &start == b"SQLite format 3\0"
    };
    let key = passphrase.filter(|p| !p.is_empty() && !is_plain());
    // Files made by older versions of SQLCipher are encrypted in other ways.
    let versions: &[Option<i64>] = match key {
        Some(_) => &[None, Some(3), Some(2), Some(1)],
        None => &[None],
    };
    for version in versions {
        let conn = Connection::open_with_flags(path, flags)
            .or_else(|_| {
                // A file we may not write to can still be read.
                Connection::open_with_flags(
                    path,
                    OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
                )
            })
            .map_err(|e| CoreError::database(format!("Could not open {path}: {e}")))?;
        conn.busy_timeout(std::time::Duration::from_secs(5))
            .map_err(map_err)?;
        if let Some(key) = key {
            conn.pragma_update(None, "key", key).map_err(map_err)?;
        }
        if let Some(version) = version {
            conn.pragma_update(None, "cipher_compatibility", version)
                .map_err(map_err)?;
        }
        match conn.query_row("SELECT count(*) FROM sqlite_master", [], |r| {
            r.get::<_, i64>(0)
        }) {
            Ok(_) => return Ok(conn),
            Err(rusqlite::Error::SqliteFailure(failure, _))
                if failure.code == rusqlite::ErrorCode::NotADatabase => {}
            Err(e) => {
                return Err(CoreError::database(format!(
                    "{path} could not be read: {}",
                    map_err(e).message()
                )));
            }
        }
    }
    Err(CoreError::auth(if key.is_some() {
        format!("The passphrase does not open {path}, or the file is not a SQLite database.")
    } else {
        format!("{path} is encrypted, or it is not a SQLite database.")
    }))
}

fn to_sql_value(value: &Value) -> SqlValue {
    match value {
        Value::Null => SqlValue::Null,
        Value::Bool { value } => SqlValue::Integer(i64::from(*value)),
        Value::Int { value } => SqlValue::Integer(*value),
        Value::UInt { value } => match i64::try_from(*value) {
            Ok(i) => SqlValue::Integer(i),
            Err(_) => SqlValue::Text(value.to_string()),
        },
        Value::Float { value } => SqlValue::Real(*value),
        Value::Decimal { value } => {
            if let Ok(i) = value.parse::<i64>() {
                SqlValue::Integer(i)
            } else if let Ok(f) = value.parse::<f64>() {
                SqlValue::Real(f)
            } else {
                SqlValue::Text(value.clone())
            }
        }
        Value::Bytes { value } => SqlValue::Blob(value.clone()),
        other => SqlValue::Text(other.as_text().unwrap_or_default()),
    }
}

/// SQLite types each value on its own; the declared column type only decides
/// how a text is labelled (a date, JSON) and whether 0/1 is a boolean.
fn from_sql_value(value: ValueRef<'_>, declared: &str) -> Value {
    match value {
        ValueRef::Null => Value::Null,
        ValueRef::Integer(i) => {
            if declared.contains("BOOL") && (i == 0 || i == 1) {
                Value::Bool { value: i == 1 }
            } else {
                Value::Int { value: i }
            }
        }
        ValueRef::Real(f) => Value::Float { value: f },
        ValueRef::Blob(b) => Value::Bytes { value: b.to_vec() },
        ValueRef::Text(t) => {
            let value = String::from_utf8_lossy(t).into_owned();
            if declared.contains("DATETIME") || declared.contains("TIMESTAMP") {
                Value::DateTime { value }
            } else if declared == "DATE" {
                Value::Date { value }
            } else if declared == "TIME" {
                Value::Time { value }
            } else if declared.contains("JSON") {
                Value::Json { value }
            } else {
                Value::Text { value }
            }
        }
    }
}

/// Runs a prepared statement to its end.
fn run_prepared(
    conn: &Connection,
    mut statement: rusqlite::Statement<'_>,
    params: &[Value],
    max_rows: Option<u64>,
) -> rusqlite::Result<StatementResult> {
    for (i, param) in params.iter().enumerate() {
        statement.raw_bind_parameter(i + 1, to_sql_value(param))?;
    }
    let count = statement.column_count();
    if count == 0 {
        let before = conn.total_changes();
        statement.raw_execute()?;
        // `changes()` keeps its old value after a statement that changes no
        // row (CREATE TABLE), so it is read only when something changed.
        let affected = if conn.total_changes() > before {
            conn.changes()
        } else {
            0
        };
        return Ok(affected_result(affected));
    }
    let declared: Vec<String> = statement
        .columns()
        .map(|c| c.decl_type().unwrap_or("").to_ascii_uppercase())
        .collect();
    let columns: Vec<ColumnMeta> = statement
        .columns()
        .zip(&declared)
        .map(|(c, declared)| ColumnMeta {
            name: c.name().to_string(),
            type_name: declared.clone(),
        })
        .collect();
    let mut rows = Vec::new();
    let mut truncated = false;
    let mut cursor = statement.raw_query();
    while let Some(row) = cursor.next()? {
        if max_rows.is_some_and(|max| rows.len() as u64 >= max) {
            truncated = true;
            break;
        }
        let mut cells = Vec::with_capacity(count);
        for (i, declared) in declared.iter().enumerate() {
            cells.push(from_sql_value(row.get_ref(i)?, declared));
        }
        rows.push(cells);
    }
    Ok(rows_result(columns, rows, truncated))
}

fn is_attach(sql: &str) -> bool {
    sql.get(..6)
        .is_some_and(|w| w.eq_ignore_ascii_case("attach"))
}

/// Next to a file made by the sqlite3 of macOS, which keeps some bytes of each
/// page free, SQLCipher takes an ATTACH without a key for one with an empty
/// key, and fails. Saying that there is no key makes it work.
fn attach_without_key(conn: &Connection, sql: &str) -> Option<StatementResult> {
    let sql = sql.trim_end().trim_end_matches(';');
    conn.execute_batch(&format!("{sql}\nKEY ''")).ok()?;
    Some(affected_result(0))
}

fn query(conn: &Connection, statement: &Statement) -> Result<ResultSet> {
    let prepared = conn.prepare(&statement.sql).map_err(map_err)?;
    let result = run_prepared(conn, prepared, &statement.params, None).map_err(map_err)?;
    Ok(ResultSet {
        columns: result.columns,
        rows: result.rows,
    })
}

fn schema_of(table: &TableRef) -> &str {
    table
        .schema
        .as_deref()
        .filter(|s| !s.is_empty())
        .unwrap_or("main")
}

fn squash(sql: &str) -> String {
    sql.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Timing and event of a trigger, read from its CREATE TRIGGER text.
fn trigger_head(sql: &str) -> (String, String) {
    let upper = format!(" {} ", squash(sql).to_ascii_uppercase());
    let head = match upper.find(" ON ") {
        Some(at) => &upper[..at + 1],
        None => upper.as_str(),
    };
    let timing = if head.contains(" INSTEAD OF ") {
        "INSTEAD OF"
    } else if head.contains(" BEFORE ") {
        "BEFORE"
    } else {
        "AFTER"
    };
    let event = ["INSERT", "UPDATE", "DELETE"]
        .into_iter()
        .filter_map(|e| head.find(&format!(" {e} ")).map(|at| (at, e)))
        .min()
        .map(|(_, e)| e)
        .unwrap_or("");
    (timing.to_string(), event.to_string())
}

fn structure(conn: &Connection, table: &TableRef) -> rusqlite::Result<TableStructure> {
    let schema = schema_of(table);
    let name = table.name.as_str();

    let mut statement = conn.prepare(
        "SELECT name, type, \"notnull\", dflt_value, pk, hidden FROM pragma_table_xinfo(?1, ?2) \
         WHERE hidden <> 1 ORDER BY cid",
    )?;
    let mut columns: Vec<ColumnInfo> = statement
        .query_map([name, schema], |r| {
            Ok(ColumnInfo {
                name: r.get(0)?,
                data_type: r.get(1)?,
                nullable: r.get::<_, i64>(2)? == 0 && r.get::<_, i64>(4)? == 0,
                default_value: r.get(3)?,
                is_primary_key: r.get::<_, i64>(4)? > 0,
                is_auto_increment: false,
                comment: None,
                extra: None,
                enum_values: Vec::new(),
            })
        })?
        .collect::<rusqlite::Result<_>>()?;
    // A single INTEGER PRIMARY KEY column is the row id: SQLite fills it in.
    let key_count = columns.iter().filter(|c| c.is_primary_key).count();
    for column in &mut columns {
        if column.is_primary_key
            && key_count == 1
            && column.data_type.eq_ignore_ascii_case("INTEGER")
        {
            column.is_auto_increment = true;
        }
    }

    let mut statement = conn.prepare(
        "SELECT name, \"unique\", origin FROM pragma_index_list(?1, ?2) ORDER BY origin = 'pk' DESC, name",
    )?;
    let listed: Vec<(String, bool, String)> = statement
        .query_map([name, schema], |r| {
            Ok((r.get(0)?, r.get::<_, i64>(1)? != 0, r.get(2)?))
        })?
        .collect::<rusqlite::Result<_>>()?;
    let mut indexes = Vec::new();
    for (index_name, is_unique, origin) in listed {
        let mut statement =
            conn.prepare("SELECT name FROM pragma_index_info(?1, ?2) ORDER BY seqno")?;
        let index_columns: Vec<String> = statement
            .query_map([index_name.as_str(), schema], |r| {
                Ok(r.get::<_, Option<String>>(0)?
                    .unwrap_or_else(|| "(expression)".to_string()))
            })?
            .collect::<rusqlite::Result<_>>()?;
        indexes.push(IndexInfo {
            name: index_name,
            columns: index_columns,
            is_unique,
            is_primary: origin == "pk",
            method: None,
        });
    }

    let mut statement = conn.prepare(
        "SELECT id, \"table\", \"from\", \"to\", on_update, on_delete \
         FROM pragma_foreign_key_list(?1, ?2) ORDER BY id, seq",
    )?;
    let mut foreign_keys: Vec<(i64, ForeignKeyInfo)> = Vec::new();
    let mut rows = statement.query([name, schema])?;
    while let Some(r) = rows.next()? {
        let id: i64 = r.get(0)?;
        let from: String = r.get(2)?;
        let to: Option<String> = r.get(3)?;
        if foreign_keys.last().map(|(last, _)| *last) != Some(id) {
            foreign_keys.push((
                id,
                ForeignKeyInfo {
                    name: String::new(),
                    columns: Vec::new(),
                    referenced_schema: None,
                    referenced_table: r.get(1)?,
                    referenced_columns: Vec::new(),
                    on_update: r.get(4)?,
                    on_delete: r.get(5)?,
                },
            ));
        }
        if let Some((_, key)) = foreign_keys.last_mut() {
            key.columns.push(from);
            if let Some(to) = to {
                key.referenced_columns.push(to);
            }
        }
    }

    let mut statement = conn.prepare(&format!(
        "SELECT name, sql FROM {}.sqlite_master WHERE type = 'trigger' AND tbl_name = ?1 ORDER BY name",
        quote_ident(Dialect::Sqlite, schema)
    ))?;
    let triggers = statement
        .query_map([name], |r| {
            let definition: String = r.get::<_, Option<String>>(1)?.unwrap_or_default();
            let (timing, event) = trigger_head(&definition);
            Ok(TriggerInfo {
                name: r.get(0)?,
                timing,
                event,
                definition,
            })
        })?
        .collect::<rusqlite::Result<_>>()?;

    Ok(TableStructure {
        checks: Vec::new(),
        columns,
        indexes,
        foreign_keys: foreign_keys.into_iter().map(|(_, key)| key).collect(),
        triggers,
        comment: None,
    })
}

impl SqliteDriver {
    pub async fn connect(config: &ConnectionConfig) -> Result<Self> {
        let path = config.file_path.clone().unwrap_or_default();
        let create = config.create_file;
        let passphrase = config.passphrase.clone();
        let conn = tokio::task::spawn_blocking(move || -> Result<Connection> {
            let exists = Path::new(&path).exists();
            if !exists && !create {
                return Err(CoreError::unknown_database(format!(
                    "The file {path} does not exist."
                )));
            }
            if Path::new(&path).is_dir() {
                return Err(CoreError::unknown_database(format!(
                    "{path} is a folder, not a database file."
                )));
            }
            let mut flags = OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX;
            if create {
                flags |= OpenFlags::SQLITE_OPEN_CREATE;
            }
            let conn = open_file(&path, flags, passphrase.as_deref())?;
            conn.execute_batch("PRAGMA foreign_keys = ON")
                .map_err(map_err)?;
            // A double-quoted name that matches no column is an error, as in
            // the sqlite3 shell. By default SQLite would quietly read it as a
            // text, and a filter on a misspelled column would match nothing.
            conn.set_db_config(rusqlite::config::DbConfig::SQLITE_DBCONFIG_DQS_DML, false)
                .map_err(map_err)?;
            Ok(conn)
        })
        .await??;
        let interrupt = conn.get_interrupt_handle();
        Ok(SqliteDriver {
            conn: Arc::new(Mutex::new(Some(conn))),
            interrupt,
            log: Log::default(),
        })
    }

    /// The same, told to the log as one statement.
    async fn sending<T, F>(&self, sql: &str, work: F) -> Result<T>
    where
        T: Send + 'static,
        F: FnOnce(&Connection) -> Result<T> + Send + 'static,
    {
        let sending = self.log.sending(sql);
        sending.ended(self.with_conn(work).await)
    }

    async fn with_conn<T, F>(&self, work: F) -> Result<T>
    where
        T: Send + 'static,
        F: FnOnce(&Connection) -> Result<T> + Send + 'static,
    {
        let shared = Arc::clone(&self.conn);
        tokio::task::spawn_blocking(move || {
            let guard = shared
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner());
            match guard.as_ref() {
                Some(conn) => work(conn),
                None => Err(CoreError::database("The connection is closed.")),
            }
        })
        .await?
    }
}

#[async_trait]
impl SqlDriver for SqliteDriver {
    fn dialect(&self) -> Dialect {
        Dialect::Sqlite
    }

    fn log(&self) -> &Log {
        &self.log
    }

    async fn server_version(&self) -> Result<String> {
        self.sending("SELECT sqlite_version()", |conn| {
            conn.query_row("SELECT sqlite_version()", [], |r| r.get::<_, String>(0))
                .map(|v| format!("SQLite {v}"))
                .map_err(map_err)
        })
        .await
    }

    async fn list_databases(&self) -> Result<Vec<DatabaseInfo>> {
        self.sending("PRAGMA database_list", |conn| {
            let mut statement = conn.prepare("PRAGMA database_list").map_err(map_err)?;
            statement
                .query_map([], |r| {
                    let name: String = r.get(1)?;
                    Ok(DatabaseInfo {
                        is_current: name == "main",
                        name,
                    })
                })
                .map_err(map_err)?
                .collect::<rusqlite::Result<_>>()
                .map_err(map_err)
        })
        .await
    }

    async fn list_schemas(&self) -> Result<Vec<SchemaInfo>> {
        Ok(Vec::new())
    }

    async fn list_objects(&self, schema: Option<String>) -> Result<Vec<DbObject>> {
        let schema = schema
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "main".into());
        let sql = format!(
            "SELECT name, type FROM {}.sqlite_master \
             WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite!_%' ESCAPE '!' \
             ORDER BY name",
            quote_ident(Dialect::Sqlite, &schema)
        );
        self.sending(&sql.clone(), move |conn| {
            let mut statement = conn.prepare(&sql).map_err(map_err)?;
            statement
                .query_map([], |r| {
                    let kind: String = r.get(1)?;
                    Ok(DbObject {
                        schema: Some(schema.clone()),
                        name: r.get(0)?,
                        kind: if kind == "view" {
                            ObjectKind::View
                        } else {
                            ObjectKind::Table
                        },
                        comment: None,
                        arguments: None,
                    })
                })
                .map_err(map_err)?
                .collect::<rusqlite::Result<_>>()
                .map_err(map_err)
        })
        .await
    }

    async fn table_structure(&self, table: &TableRef) -> Result<TableStructure> {
        let table = table.clone();
        // Five questions to the file that belong together.
        let name = quote_ident(Dialect::Sqlite, &table.name);
        let asked = format!(
            "PRAGMA table_xinfo({name}); PRAGMA index_list({name}); PRAGMA index_info(...); \
             PRAGMA foreign_key_list({name}); SELECT name, sql FROM sqlite_master WHERE type = 'trigger'"
        );
        self.sending(&asked, move |conn| {
            let found = structure(conn, &table).map_err(map_err)?;
            if found.columns.is_empty() {
                return Err(CoreError::database(format!(
                    "The table \"{}\" does not exist.",
                    table.name
                )));
            }
            Ok(found)
        })
        .await
    }

    async fn run(&self, sql: &str, max_rows: Option<u64>) -> QueryRun {
        let sql = sql.to_string();
        let sending = self.log.sending(&sql);
        let outcome = self
            .with_conn(move |conn| {
                let mut out = Collector::new();
                let mut batch = Batch::new(conn, &sql);
                let mut index = 0;
                loop {
                    out.start_statement();
                    let result = match batch.next() {
                        Ok(Some(statement)) => {
                            let text = statement.expanded_sql().filter(|t| is_attach(t));
                            run_prepared(conn, statement, &[], max_rows).or_else(|e| {
                                text.and_then(|t| attach_without_key(conn, &t)).ok_or(e)
                            })
                        }
                        Ok(None) => break,
                        Err(e) => Err(e),
                    };
                    match result {
                        Ok(result) => out.push(result),
                        Err(e) => return Ok(out.finish(Some((index, map_err(e))))),
                    }
                    index += 1;
                }
                Ok(out.finish(None))
            })
            .await;
        match outcome {
            Ok(run) => {
                if run.failure.is_none() {
                    sending.done();
                }
                run
            }
            Err(e) => Collector::new().finish(Some((0, e))),
        }
    }

    async fn page(&self, request: &PageRequest) -> Result<ResultSet> {
        let statement = sqlgen::page_query(Dialect::Sqlite, request, None)?;
        self.sending(&statement.preview.clone(), move |conn| {
            query(conn, &statement)
        })
        .await
    }

    async fn count(&self, table: &TableRef, filters: &[Filter]) -> Result<u64> {
        let statement = sqlgen::count_query(Dialect::Sqlite, table, filters)?;
        let result = self
            .sending(&statement.preview.clone(), move |conn| {
                query(conn, &statement)
            })
            .await?;
        match result.rows.first().and_then(|r| r.first()) {
            Some(Value::Int { value }) => Ok(*value as u64),
            _ => Err(CoreError::internal("COUNT(*) returned no number")),
        }
    }

    async fn apply(&self, statements: &[Statement], commit: bool) -> Result<Vec<u64>> {
        let statements = statements.to_vec();
        let shown: Vec<&str> = statements.iter().map(|s| s.preview.as_str()).collect();
        self.sending(&shown.join("; "), move |conn| {
            conn.execute_batch("BEGIN IMMEDIATE").map_err(map_err)?;
            let mut affected = Vec::with_capacity(statements.len());
            let mut outcome = Ok(());
            for (index, statement) in statements.iter().enumerate() {
                let result = conn
                    .prepare(&statement.sql)
                    .and_then(|prepared| run_prepared(conn, prepared, &statement.params, None))
                    .map_err(map_err)
                    .and_then(|r| {
                        let n = r.rows_affected.unwrap_or(0);
                        sqlgen::check_one_row(index, statement, n).map(|_| n)
                    });
                match result {
                    Ok(n) => affected.push(n),
                    Err(e) => {
                        outcome = Err(e);
                        break;
                    }
                }
            }
            let end = if outcome.is_ok() && commit {
                "COMMIT"
            } else {
                "ROLLBACK"
            };
            let ended = conn.execute_batch(end).map_err(map_err);
            outcome?;
            ended?;
            Ok(affected)
        })
        .await
    }

    async fn ping(&self) -> Result<()> {
        // A file does not hang up.
        Ok(())
    }

    async fn cancel(&self) -> Result<()> {
        self.interrupt.interrupt();
        Ok(())
    }

    async fn close(&self) {
        let shared = Arc::clone(&self.conn);
        let _ = tokio::task::spawn_blocking(move || {
            shared
                .lock()
                .unwrap_or_else(|poisoned| poisoned.into_inner())
                .take();
        })
        .await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_head_of_a_trigger() {
        assert_eq!(
            trigger_head(
                "CREATE TRIGGER t AFTER UPDATE OF status, total ON orders\nBEGIN UPDATE x SET a = 1; END"
            ),
            ("AFTER".to_string(), "UPDATE".to_string())
        );
        assert_eq!(
            trigger_head("create trigger t instead of\n delete on v begin select 1; end"),
            ("INSTEAD OF".to_string(), "DELETE".to_string())
        );
        assert_eq!(
            trigger_head("CREATE TRIGGER t INSERT ON x BEGIN DELETE FROM y; END"),
            ("AFTER".to_string(), "INSERT".to_string())
        );
    }

    #[test]
    fn labels_text_by_the_declared_type_only() {
        assert_eq!(
            from_sql_value(ValueRef::Integer(1), "BOOLEAN"),
            Value::Bool { value: true }
        );
        assert_eq!(
            from_sql_value(ValueRef::Integer(2), "BOOLEAN"),
            Value::int(2)
        );
        assert_eq!(
            from_sql_value(ValueRef::Text(b"maybe"), "BOOLEAN"),
            Value::text("maybe")
        );
        assert_eq!(
            from_sql_value(ValueRef::Text(b"2026-12-22"), "DATE"),
            Value::Date {
                value: "2026-12-22".into()
            }
        );
        assert_eq!(
            from_sql_value(ValueRef::Integer(20261222), "DATE"),
            Value::int(20261222)
        );
        assert_eq!(from_sql_value(ValueRef::Text(b""), "TEXT"), Value::text(""));
        assert_eq!(from_sql_value(ValueRef::Null, "TEXT"), Value::Null);
    }
}
