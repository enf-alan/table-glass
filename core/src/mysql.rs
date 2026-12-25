//! MySQL and MariaDB (one driver serves both).

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};

use async_trait::async_trait;
use mysql_async::consts::{ColumnFlags, ColumnType};
use mysql_async::prelude::Queryable;
use mysql_async::{
    ClientIdentity, Column, Conn, Opts, OptsBuilder, Params, SslOpts, Value as MyValue,
};
use tokio::sync::Mutex;

use crate::config::{ConnectionConfig, TlsMode};
use crate::encoding::TextEncoding;
use crate::engine::Engine;
use crate::error::{CoreError, Result};
use crate::log::Log;
use crate::sql::SqlDriver;
use crate::sql::run::{Collector, affected_result, rows_result};
use crate::sqlgen::{self, Dialect, Statement};
use crate::tls::root_cause;
use crate::types::{
    CheckInfo, ColumnInfo, ColumnMeta, DatabaseInfo, DbObject, Filter, ForeignKeyInfo, IndexInfo,
    ObjectKind, PageRequest, QueryRun, ResultSet, SchemaInfo, TableRef, TableStructure,
    TriggerInfo, Value,
};

pub(crate) struct MysqlDriver {
    local_infile: bool,
    conn: Mutex<Option<Conn>>,
    /// To open a second connection that kills the running query.
    opts: Opts,
    connection_id: u32,
    /// Set by `cancel`, so a statement that ends quietly when killed (SLEEP
    /// does) is still reported as cancelled.
    cancel_requested: AtomicBool,
    is_mariadb: bool,
    old_server: bool,
    log: Log,
    encoding: TextEncoding,
}

fn engine_name(config: &ConnectionConfig) -> &'static str {
    if config.engine == Engine::Mariadb {
        "MariaDB"
    } else {
        "MySQL"
    }
}

fn map_err(e: mysql_async::Error) -> CoreError {
    match &e {
        mysql_async::Error::Server(server) => match server.code {
            1317 => CoreError::cancelled(),
            1153 | 1301 => too_large(&server.message),
            _ if server.message.contains("max_allowed_packet") => too_large(&server.message),
            code => CoreError::database(format!("{} (error {code})", server.message)),
        },
        mysql_async::Error::Io(_) => CoreError::database(format!(
            "The connection to the server was lost: {}",
            root_cause(&e)
        )),
        _ => CoreError::database(e.to_string()),
    }
}

/// What to do about a statement longer than the server takes.
fn too_large(why: &str) -> CoreError {
    CoreError::database(format!(
        "This statement is larger than the server accepts: {}. Split it into smaller statements, \
         or raise max_allowed_packet on the server and connect again.",
        why.trim_end_matches('.')
    ))
}

/// Refuses a statement the server would not take. A server that gets one closes the
/// connection, often before its reason can be read, so a long one is measured first.
async fn check_size(conn: &mut Conn, sql: &str) -> Result<()> {
    const SMALLEST_DEFAULT: usize = 1 << 20;
    if sql.len() < SMALLEST_DEFAULT {
        return Ok(());
    }
    let limit: Option<u64> = conn
        .query_first("SELECT @@max_allowed_packet")
        .await
        .map_err(map_err)?;
    match limit {
        // One byte of the packet names the command.
        Some(limit) if sql.len() as u64 + 1 > limit => Err(too_large(&format!(
            "it has {} bytes, and the server takes {limit}",
            sql.len()
        ))),
        _ => Ok(()),
    }
}

fn connect_error(e: mysql_async::Error, config: &ConnectionConfig) -> CoreError {
    let name = engine_name(config);
    let target = config.target();
    match &e {
        mysql_async::Error::Server(server) => match server.code {
            1045 | 1698 => CoreError::auth(format!(
                "{name} at {target} refused the user name or password for \"{}\": {}",
                config.user, server.message
            )),
            1049 => CoreError::unknown_database(format!(
                "The database \"{}\" does not exist on {target}.",
                config.database
            )),
            1044 => CoreError::unknown_database(format!(
                "The database \"{}\" does not exist on {target}, or the user \"{}\" may not open it.",
                config.database, config.user
            )),
            code => CoreError::database(format!("{} (error {code})", server.message)),
        },
        mysql_async::Error::Io(mysql_async::IoError::Tls(_)) => CoreError::tls(format!(
            "Could not set up an encrypted connection to {name} at {target}: {}",
            root_cause(&e)
        )),
        mysql_async::Error::Io(_) => CoreError::unreachable(format!(
            "Could not reach {name} at {target}: {}",
            root_cause(&e)
        )),
        mysql_async::Error::Driver(mysql_async::DriverError::NoClientSslFlagFromServer) => {
            CoreError::tls(format!(
                "{name} at {target} does not offer encrypted connections."
            ))
        }
        _ => CoreError::database(format!("Could not connect to {name} at {target}: {e}")),
    }
}

/// The values of "enum('a','b')", in their order; none for another type.
fn enum_values(column_type: &str) -> Vec<String> {
    let Some(mut rest) = column_type
        .strip_prefix("enum(")
        .and_then(|t| t.strip_suffix(')'))
    else {
        return Vec::new();
    };
    let mut values = Vec::new();
    while let Some(quoted) = rest.strip_prefix('\'') {
        let mut value = String::new();
        let mut chars = quoted.char_indices().peekable();
        let mut end = quoted.len();
        while let Some((at, c)) = chars.next() {
            if c != '\'' {
                value.push(c);
            } else if chars.peek().is_some_and(|(_, next)| *next == '\'') {
                chars.next();
                value.push('\'');
            } else {
                end = at + 1;
                break;
            }
        }
        values.push(value);
        rest = quoted[end..].trim_start_matches(',');
    }
    values
}

/// The file a LOAD DATA LOCAL INFILE statement names.
fn local_file(sql: &str) -> Option<String> {
    let mut words = sql.trim_start();
    for word in ["LOAD", "DATA"] {
        words = strip_word(words, word)?;
    }
    for word in ["LOW_PRIORITY", "CONCURRENT"] {
        words = strip_word(words, word).unwrap_or(words);
    }
    words = strip_word(words, "LOCAL")?;
    words = strip_word(words, "INFILE")?;
    let quote = words.chars().next().filter(|c| matches!(c, '\'' | '"'))?;
    let mut path = String::new();
    let mut chars = words[1..].chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\' {
            path.push(chars.next()?);
        } else if c == quote {
            if chars.peek() == Some(&quote) {
                chars.next();
                path.push(quote);
            } else {
                return Some(path);
            }
        } else {
            path.push(c);
        }
    }
    None
}

fn strip_word<'a>(text: &'a str, word: &str) -> Option<&'a str> {
    let head = text.get(..word.len())?;
    let rest = &text[word.len()..];
    (head.eq_ignore_ascii_case(word) && rest.starts_with(char::is_whitespace))
        .then(|| rest.trim_start())
}

fn build_opts(config: &ConnectionConfig, tls: bool) -> Result<Opts> {
    let mut builder = OptsBuilder::default()
        .user(Some(config.user.clone()))
        .pass(config.password.clone())
        .db_name(Some(config.database.clone()).filter(|d| !d.is_empty()))
        .prefer_socket(false)
        // Report rows matched, not rows changed, so saving a cell with the
        // value it already has still counts as one row.
        .client_found_rows(true)
        .enable_cleartext_plugin(config.cleartext_password)
        .secure_auth(!config.old_server);
    builder = match &config.socket_path {
        Some(socket) => builder.socket(Some(socket.clone())),
        None => builder
            .ip_or_hostname(config.host.clone())
            .tcp_port(config.port_or_default()),
    };
    if tls && config.socket_path.is_none() {
        let mut ssl = SslOpts::default();
        match config.tls {
            TlsMode::VerifyFull => {}
            TlsMode::VerifyCa => ssl = ssl.with_danger_skip_domain_validation(true),
            _ => ssl = ssl.with_danger_accept_invalid_certs(true),
        }
        if let Some(path) = &config.tls_ca_path {
            ssl = ssl.with_root_certs(vec![PathBuf::from(path).into()]);
        }
        if let Some(archive) = crate::tls::client_archive(config)? {
            ssl = ssl.with_client_identity(Some(
                ClientIdentity::new(archive.der.into()).with_password(archive.password),
            ));
        }
        if let Some(name) = config.tls_server_name.as_deref().map(str::trim)
            && !name.is_empty()
        {
            ssl = ssl.with_danger_tls_hostname_override(Some(name.to_string()));
        }
        builder = builder.ssl_opts(ssl);
    }
    Ok(builder.into())
}

async fn open(config: &ConnectionConfig, opts: Opts) -> Result<Conn> {
    match tokio::time::timeout(config.timeout(), Conn::new(opts)).await {
        Ok(result) => result.map_err(|e| connect_error(e, config)),
        Err(_) => Err(CoreError::unreachable(format!(
            "{} at {} did not answer within {} seconds.",
            engine_name(config),
            config.target(),
            config.timeout().as_secs()
        ))),
    }
}

fn type_name(column: &Column) -> String {
    let binary = column.character_set() == 63;
    let base = match column.column_type() {
        ColumnType::MYSQL_TYPE_TINY => "TINYINT",
        ColumnType::MYSQL_TYPE_SHORT => "SMALLINT",
        ColumnType::MYSQL_TYPE_INT24 => "MEDIUMINT",
        ColumnType::MYSQL_TYPE_LONG => "INT",
        ColumnType::MYSQL_TYPE_LONGLONG => "BIGINT",
        ColumnType::MYSQL_TYPE_DECIMAL | ColumnType::MYSQL_TYPE_NEWDECIMAL => "DECIMAL",
        ColumnType::MYSQL_TYPE_FLOAT => "FLOAT",
        ColumnType::MYSQL_TYPE_DOUBLE => "DOUBLE",
        ColumnType::MYSQL_TYPE_BIT => "BIT",
        ColumnType::MYSQL_TYPE_DATE | ColumnType::MYSQL_TYPE_NEWDATE => "DATE",
        ColumnType::MYSQL_TYPE_TIME | ColumnType::MYSQL_TYPE_TIME2 => "TIME",
        ColumnType::MYSQL_TYPE_DATETIME | ColumnType::MYSQL_TYPE_DATETIME2 => "DATETIME",
        ColumnType::MYSQL_TYPE_TIMESTAMP | ColumnType::MYSQL_TYPE_TIMESTAMP2 => "TIMESTAMP",
        ColumnType::MYSQL_TYPE_YEAR => "YEAR",
        ColumnType::MYSQL_TYPE_JSON => "JSON",
        ColumnType::MYSQL_TYPE_GEOMETRY => "GEOMETRY",
        ColumnType::MYSQL_TYPE_NULL => "NULL",
        ColumnType::MYSQL_TYPE_ENUM => "ENUM",
        ColumnType::MYSQL_TYPE_SET => "SET",
        ColumnType::MYSQL_TYPE_STRING => {
            if column.flags().contains(ColumnFlags::ENUM_FLAG) {
                "ENUM"
            } else if column.flags().contains(ColumnFlags::SET_FLAG) {
                "SET"
            } else if binary {
                "BINARY"
            } else {
                "CHAR"
            }
        }
        ColumnType::MYSQL_TYPE_VARCHAR | ColumnType::MYSQL_TYPE_VAR_STRING => {
            if binary {
                "VARBINARY"
            } else {
                "VARCHAR"
            }
        }
        ColumnType::MYSQL_TYPE_TINY_BLOB
        | ColumnType::MYSQL_TYPE_MEDIUM_BLOB
        | ColumnType::MYSQL_TYPE_LONG_BLOB
        | ColumnType::MYSQL_TYPE_BLOB => {
            if binary {
                "BLOB"
            } else {
                "TEXT"
            }
        }
        _ => "UNKNOWN",
    };
    if column.flags().contains(ColumnFlags::UNSIGNED_FLAG)
        && matches!(
            base,
            "TINYINT"
                | "SMALLINT"
                | "MEDIUMINT"
                | "INT"
                | "BIGINT"
                | "DECIMAL"
                | "FLOAT"
                | "DOUBLE"
        )
    {
        format!("{base} UNSIGNED")
    } else {
        base.to_string()
    }
}

fn columns_meta(columns: &[Column]) -> Vec<ColumnMeta> {
    columns
        .iter()
        .map(|c| ColumnMeta {
            name: c.name_str().into_owned(),
            type_name: type_name(c),
        })
        .collect()
}

fn fraction(micros: u32, decimals: u8) -> String {
    let digits = match decimals {
        1..=6 => decimals as usize,
        _ if micros != 0 => 6,
        _ => 0,
    };
    if digits == 0 {
        String::new()
    } else {
        format!(".{}", &format!("{micros:06}")[..digits])
    }
}

/// Types a cell. The text protocol sends everything as bytes and the binary
/// protocol sends numbers and dates in their own form; both end up the same.
fn convert(value: MyValue, column: &Column, encoding: &TextEncoding) -> Value {
    use ColumnType::*;
    let kind = column.column_type();
    let unsigned = column.flags().contains(ColumnFlags::UNSIGNED_FLAG);
    match value {
        MyValue::NULL => Value::Null,
        // An unsigned 64-bit column is always UInt, whichever way the driver
        // read the number; every other integer is Int.
        MyValue::Int(i) => match u64::try_from(i) {
            Ok(u) if kind == MYSQL_TYPE_LONGLONG && unsigned => Value::UInt { value: u },
            _ => Value::Int { value: i },
        },
        MyValue::UInt(u) => match i64::try_from(u) {
            Ok(i) if !(kind == MYSQL_TYPE_LONGLONG && unsigned) => Value::Int { value: i },
            _ => Value::UInt { value: u },
        },
        MyValue::Float(f) => Value::Float {
            value: f.to_string().parse().unwrap_or(f64::from(f)),
        },
        MyValue::Double(d) => Value::Float { value: d },
        MyValue::Date(year, month, day, hour, minute, second, micros) => {
            let date = format!("{year:04}-{month:02}-{day:02}");
            if matches!(kind, MYSQL_TYPE_DATE | MYSQL_TYPE_NEWDATE) {
                Value::Date { value: date }
            } else {
                Value::DateTime {
                    value: format!(
                        "{date} {hour:02}:{minute:02}:{second:02}{}",
                        fraction(micros, column.decimals())
                    ),
                }
            }
        }
        MyValue::Time(negative, days, hours, minutes, seconds, micros) => Value::Time {
            value: format!(
                "{}{:02}:{minutes:02}:{seconds:02}{}",
                if negative { "-" } else { "" },
                days * 24 + u32::from(hours),
                fraction(micros, column.decimals())
            ),
        },
        MyValue::Bytes(bytes) => {
            let text = || String::from_utf8_lossy(&bytes).into_owned();
            match kind {
                MYSQL_TYPE_TINY | MYSQL_TYPE_SHORT | MYSQL_TYPE_INT24 | MYSQL_TYPE_LONG
                | MYSQL_TYPE_YEAR => match text().parse() {
                    Ok(value) => Value::Int { value },
                    Err(_) => Value::Text { value: text() },
                },
                MYSQL_TYPE_LONGLONG if unsigned => match text().parse() {
                    Ok(value) => Value::UInt { value },
                    Err(_) => Value::Text { value: text() },
                },
                MYSQL_TYPE_LONGLONG => match text().parse() {
                    Ok(value) => Value::Int { value },
                    Err(_) => Value::Text { value: text() },
                },
                MYSQL_TYPE_DECIMAL | MYSQL_TYPE_NEWDECIMAL => Value::Decimal { value: text() },
                MYSQL_TYPE_FLOAT | MYSQL_TYPE_DOUBLE => match text().parse() {
                    Ok(value) => Value::Float { value },
                    Err(_) => Value::Text { value: text() },
                },
                MYSQL_TYPE_BIT => {
                    if bytes.len() <= 8 {
                        Value::UInt {
                            value: bytes.iter().fold(0u64, |n, b| (n << 8) | u64::from(*b)),
                        }
                    } else {
                        Value::Bytes { value: bytes }
                    }
                }
                MYSQL_TYPE_DATE | MYSQL_TYPE_NEWDATE => Value::Date { value: text() },
                MYSQL_TYPE_TIME | MYSQL_TYPE_TIME2 => Value::Time { value: text() },
                MYSQL_TYPE_DATETIME
                | MYSQL_TYPE_DATETIME2
                | MYSQL_TYPE_TIMESTAMP
                | MYSQL_TYPE_TIMESTAMP2 => Value::DateTime { value: text() },
                MYSQL_TYPE_JSON => Value::Json { value: text() },
                MYSQL_TYPE_GEOMETRY => Value::Bytes { value: bytes },
                _ if column.character_set() == 63 => Value::Bytes { value: bytes },
                _ => Value::Text {
                    value: encoding.read(&bytes),
                },
            }
        }
    }
}

fn to_param(value: &Value) -> MyValue {
    match value {
        Value::Null => MyValue::NULL,
        Value::Bool { value } => MyValue::Int(i64::from(*value)),
        Value::Int { value } => MyValue::Int(*value),
        Value::UInt { value } => MyValue::UInt(*value),
        Value::Float { value } if value.is_finite() => MyValue::Double(*value),
        Value::Bytes { value } => MyValue::Bytes(value.clone()),
        other => MyValue::Bytes(other.as_text().unwrap_or_default().into_bytes()),
    }
}

fn params_of(statement: &Statement) -> Params {
    if statement.params.is_empty() {
        Params::Empty
    } else {
        Params::Positional(statement.params.iter().map(to_param).collect())
    }
}

/// A cell of a metadata query as text.
fn text(value: &MyValue) -> Option<String> {
    match value {
        MyValue::NULL => None,
        MyValue::Bytes(b) => Some(String::from_utf8_lossy(b).into_owned()),
        MyValue::Int(i) => Some(i.to_string()),
        MyValue::UInt(u) => Some(u.to_string()),
        other => Some(other.as_sql(true).trim_matches('\'').to_string()),
    }
}

fn some_text(value: &MyValue) -> String {
    text(value).unwrap_or_default()
}

fn non_empty(value: &MyValue) -> Option<String> {
    text(value).filter(|t| !t.is_empty())
}

impl MysqlDriver {
    pub async fn connect(config: &ConnectionConfig) -> Result<Self> {
        let want_tls = config.tls != TlsMode::Disabled && config.socket_path.is_none();
        let mut opts = build_opts(config, want_tls)?;
        let mut conn = match open(config, opts.clone()).await {
            // "Preferred": the server has no TLS, so go on without it.
            Err(CoreError::Tls { .. }) if config.tls == TlsMode::Preferred => {
                opts = build_opts(config, false)?;
                open(config, opts.clone()).await?
            }
            other => other?,
        };
        let version: Option<String> = conn
            .query_first("SELECT VERSION()")
            .await
            .map_err(map_err)?;
        let is_mariadb = version.unwrap_or_default().contains("MariaDB");
        Ok(MysqlDriver {
            connection_id: conn.id(),
            conn: Mutex::new(Some(conn)),
            opts,
            cancel_requested: AtomicBool::new(false),
            is_mariadb,
            old_server: config.old_server,
            local_infile: config.local_infile,
            log: Log::default(),
            encoding: TextEncoding::default(),
        })
    }

    /// Runs a statement with parameters and returns its (first) rows.
    async fn query(&self, sql: &str, params: Params) -> Result<(Vec<Column>, Vec<Vec<MyValue>>)> {
        self.query_as(sql, sql, params).await
    }

    /// The same, listed as `shown`: with the values written in.
    async fn query_as(
        &self,
        shown: &str,
        sql: &str,
        params: Params,
    ) -> Result<(Vec<Column>, Vec<Vec<MyValue>>)> {
        let mut guard = self.conn.lock().await;
        let conn = guard
            .as_mut()
            .ok_or_else(|| CoreError::database("The connection is closed."))?;
        let sending = self.log.sending(shown);
        let mut result = conn.exec_iter(sql, params).await.map_err(map_err)?;
        let columns: Vec<Column> = result.columns().map(|c| c.to_vec()).unwrap_or_default();
        let mut rows = Vec::new();
        while let Some(row) = result.next().await.map_err(map_err)? {
            rows.push(row.unwrap());
        }
        result.drop_result().await.map_err(map_err)?;
        sending.done();
        Ok((columns, rows))
    }

    async fn query_typed(&self, statement: &Statement) -> Result<ResultSet> {
        let (columns, rows) = self
            .query_as(&statement.preview, &statement.sql, params_of(statement))
            .await?;
        Ok(ResultSet {
            columns: columns_meta(&columns),
            rows: rows
                .into_iter()
                .map(|row| {
                    row.into_iter()
                        .zip(&columns)
                        .map(|(value, column)| convert(value, column, &self.encoding))
                        .collect()
                })
                .collect(),
        })
    }

    /// A metadata query with the schema (database) and table as parameters.
    async fn meta(&self, sql: &str, table: &TableRef) -> Result<Vec<Vec<MyValue>>> {
        let schema = match table.schema.as_deref().filter(|s| !s.is_empty()) {
            Some(s) => MyValue::Bytes(s.as_bytes().to_vec()),
            None => MyValue::NULL,
        };
        let params =
            Params::Positional(vec![schema, MyValue::Bytes(table.name.as_bytes().to_vec())]);
        Ok(self.query(sql, params).await?.1)
    }

    async fn run_inner(&self, sql: &str, max_rows: Option<u64>, out: &mut Collector) -> Result<()> {
        let mut guard = self.conn.lock().await;
        let conn = guard
            .as_mut()
            .ok_or_else(|| CoreError::database("The connection is closed."))?;
        if let Some(path) = local_file(sql) {
            if !self.local_infile {
                return Err(CoreError::not_supported(
                    "LOAD DATA LOCAL INFILE is off for this connection. Turn it on under Other options of the connection.",
                ));
            }
            let data = tokio::fs::read(&path)
                .await
                .map_err(|e| CoreError::invalid(format!("Could not read {path}: {e}")))?;
            // The server names the file it wants, and a dishonest one could name
            // any. It gets the file of the statement whatever it asks for.
            conn.set_infile_handler(async move {
                Ok(futures_util::StreamExt::boxed(futures_util::stream::once(
                    async move { Ok(bytes::Bytes::from(data)) },
                )))
            });
        }
        check_size(conn, sql).await?;
        let sending = self.log.sending(sql);
        let mut result = conn.query_iter(sql).await.map_err(map_err)?;
        while let Some(columns) = result.columns() {
            let affected = result.affected_rows();
            let mut rows = Vec::new();
            let mut truncated = false;
            while let Some(row) = result.next().await.map_err(map_err)? {
                if max_rows.is_some_and(|max| rows.len() as u64 >= max) {
                    truncated = true;
                    continue;
                }
                rows.push(
                    row.unwrap()
                        .into_iter()
                        .zip(columns.iter())
                        .map(|(value, column)| convert(value, column, &self.encoding))
                        .collect(),
                );
            }
            if columns.is_empty() {
                out.push(affected_result(affected));
            } else {
                out.push(rows_result(columns_meta(&columns), rows, truncated));
            }
        }
        // When a later statement failed, the driver keeps the error until the
        // result is read once more.
        result.next().await.map_err(map_err)?;
        sending.done();
        Ok(())
    }
}

/// MySQL writes the condition with the backslashes and quotes of its texts escaped
/// once more, and with one pair of brackets around all of it.
fn check_expression(clause: &str) -> String {
    let mut out = String::new();
    let mut chars = clause.chars();
    while let Some(c) = chars.next() {
        match c {
            '\\' => out.extend(chars.next()),
            c => out.push(c),
        }
    }
    // The outer brackets go only when the first one is closed by the last one.
    let mut depth = 0;
    let mut quote = None;
    for (at, c) in out.char_indices() {
        match (quote, c) {
            (Some(q), c) if c == q => quote = None,
            (Some(_), _) => {}
            (None, '\'' | '"' | '`') => quote = Some(c),
            (None, '(') => depth += 1,
            (None, ')') => {
                depth -= 1;
                if depth == 0 && at + 1 < out.len() {
                    return out;
                }
            }
            _ => {}
        }
    }
    match out.strip_prefix('(').and_then(|t| t.strip_suffix(')')) {
        Some(inner) => inner.to_string(),
        None => out,
    }
}

#[async_trait]
impl SqlDriver for MysqlDriver {
    fn dialect(&self) -> Dialect {
        Dialect::Mysql
    }

    async fn view_using(&self, encoding: Option<&str>) -> Result<()> {
        let mut guard = self.conn.lock().await;
        let conn = guard
            .as_mut()
            .ok_or_else(|| CoreError::database("The connection is closed."))?;
        self.encoding.choose(encoding)?;
        // NULL: the bytes come as they are stored.
        let sql = match encoding {
            Some(_) => "SET character_set_results = NULL",
            None => "SET character_set_results = utf8mb4",
        };
        let sending = self.log.sending(sql);
        sending.ended(conn.query_drop(sql).await.map_err(map_err))
    }

    fn log(&self) -> &Log {
        &self.log
    }

    async fn server_version(&self) -> Result<String> {
        let (_, rows) = self.query("SELECT VERSION()", Params::Empty).await?;
        let version = rows
            .first()
            .and_then(|r| r.first())
            .and_then(text)
            .unwrap_or_default();
        let number: String = version
            .chars()
            .take_while(|c| c.is_ascii_digit() || *c == '.')
            .collect();
        let name = if version.contains("MariaDB") {
            "MariaDB"
        } else {
            "MySQL"
        };
        Ok(format!("{name} {number}"))
    }

    async fn list_databases(&self) -> Result<Vec<DatabaseInfo>> {
        let (_, rows) = self
            .query(
                "SELECT SCHEMA_NAME, SCHEMA_NAME <=> DATABASE() FROM information_schema.SCHEMATA \
                 ORDER BY SCHEMA_NAME",
                Params::Empty,
            )
            .await?;
        Ok(rows
            .iter()
            .map(|r| DatabaseInfo {
                name: some_text(&r[0]),
                is_current: some_text(&r[1]) == "1",
            })
            .collect())
    }

    async fn list_schemas(&self) -> Result<Vec<SchemaInfo>> {
        Ok(Vec::new())
    }

    async fn list_objects(&self, schema: Option<String>) -> Result<Vec<DbObject>> {
        let schema_param = || {
            Params::Positional(vec![match schema.as_deref().filter(|s| !s.is_empty()) {
                Some(s) => MyValue::Bytes(s.as_bytes().to_vec()),
                None => MyValue::NULL,
            }])
        };
        let mut objects = Vec::new();
        let (_, rows) = self
            .query(
                "SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE, TABLE_COMMENT \
                 FROM information_schema.TABLES \
                 WHERE TABLE_SCHEMA = COALESCE(?, DATABASE()) ORDER BY TABLE_NAME",
                schema_param(),
            )
            .await?;
        for r in &rows {
            let is_view = some_text(&r[2]).contains("VIEW");
            objects.push(DbObject {
                schema: text(&r[0]),
                name: some_text(&r[1]),
                kind: if is_view {
                    ObjectKind::View
                } else {
                    ObjectKind::Table
                },
                comment: non_empty(&r[3]).filter(|c| !(is_view && c == "VIEW")),
                arguments: None,
            });
        }
        // Servers before 5.5 have no list of parameters.
        let arguments = if self.old_server {
            "NULL"
        } else {
            "(SELECT GROUP_CONCAT(CONCAT_WS(' ', \
                        IF(r.ROUTINE_TYPE = 'PROCEDURE', p.PARAMETER_MODE, NULL), \
                        p.PARAMETER_NAME, p.DTD_IDENTIFIER) \
                     ORDER BY p.ORDINAL_POSITION SEPARATOR ', ') \
             FROM information_schema.PARAMETERS p \
             WHERE p.SPECIFIC_SCHEMA = r.ROUTINE_SCHEMA \
               AND p.SPECIFIC_NAME = r.SPECIFIC_NAME \
               AND p.ROUTINE_TYPE = r.ROUTINE_TYPE AND p.ORDINAL_POSITION > 0)"
        };
        let (_, rows) = self
            .query(
                &format!("SELECT r.ROUTINE_SCHEMA, r.ROUTINE_NAME, r.ROUTINE_TYPE, r.ROUTINE_COMMENT, {arguments} \
                 FROM information_schema.ROUTINES r \
                 WHERE r.ROUTINE_SCHEMA = COALESCE(?, DATABASE()) ORDER BY r.ROUTINE_NAME"),
                schema_param(),
            )
            .await?;
        for r in &rows {
            objects.push(DbObject {
                schema: text(&r[0]),
                name: some_text(&r[1]),
                kind: if some_text(&r[2]) == "PROCEDURE" {
                    ObjectKind::Procedure
                } else {
                    ObjectKind::Function
                },
                comment: non_empty(&r[3]),
                arguments: Some(some_text(&r[4])),
            });
        }
        Ok(objects)
    }

    async fn table_structure(&self, table: &TableRef) -> Result<TableStructure> {
        let rows = self
            .meta(
                "SELECT COLUMN_NAME, COLUMN_TYPE, IS_NULLABLE, COLUMN_DEFAULT, COLUMN_KEY, EXTRA, \
                        COLUMN_COMMENT, \
                        IF(COLLATION_NAME <> (SELECT TABLE_COLLATION FROM information_schema.TABLES T \
                           WHERE T.TABLE_SCHEMA = C.TABLE_SCHEMA AND T.TABLE_NAME = C.TABLE_NAME), COLLATION_NAME, NULL) \
                 FROM information_schema.COLUMNS C \
                 WHERE TABLE_SCHEMA = COALESCE(?, DATABASE()) AND TABLE_NAME = ? \
                 ORDER BY ORDINAL_POSITION",
                table,
            )
            .await?;
        if rows.is_empty() {
            return Err(CoreError::database(format!(
                "The table `{}` does not exist.",
                table.name
            )));
        }
        let is_mariadb = self.is_mariadb;
        let columns = rows
            .iter()
            .map(|r| {
                let nullable = some_text(&r[2]) == "YES";
                ColumnInfo {
                    name: some_text(&r[0]),
                    data_type: some_text(&r[1]),
                    enum_values: enum_values(&some_text(&r[1])),
                    nullable,
                    // MariaDB writes "NULL" for "no default" on a nullable column.
                    default_value: text(&r[3]).filter(|d| !(is_mariadb && nullable && d == "NULL")),
                    is_primary_key: some_text(&r[4]) == "PRI",
                    is_auto_increment: some_text(&r[5]).contains("auto_increment"),
                    comment: non_empty(&r[6]),
                    // A collation other than the table's is part of the column: a change would lose it.
                    extra: Some(
                        some_text(&r[5])
                            .split_whitespace()
                            .filter(|w| {
                                !w.eq_ignore_ascii_case("auto_increment")
                                    && !w.eq_ignore_ascii_case("DEFAULT_GENERATED")
                            })
                            .map(String::from)
                            .chain(
                                non_empty(&r[7])
                                    .map(|c| format!("{}{c}", crate::structure::COLLATE)),
                            )
                            .collect::<Vec<_>>()
                            .join(" "),
                    )
                    .filter(|e| !e.is_empty()),
                }
            })
            .collect();

        let rows = self
            .meta(
                "SELECT INDEX_NAME, NON_UNIQUE, COLUMN_NAME, INDEX_TYPE \
                 FROM information_schema.STATISTICS \
                 WHERE TABLE_SCHEMA = COALESCE(?, DATABASE()) AND TABLE_NAME = ? \
                 ORDER BY INDEX_NAME <> 'PRIMARY', INDEX_NAME, SEQ_IN_INDEX",
                table,
            )
            .await?;
        let mut indexes: Vec<IndexInfo> = Vec::new();
        for r in &rows {
            let name = some_text(&r[0]);
            if indexes.last().map(|i| i.name.as_str()) != Some(name.as_str()) {
                indexes.push(IndexInfo {
                    is_primary: name == "PRIMARY",
                    name,
                    columns: Vec::new(),
                    is_unique: some_text(&r[1]) == "0",
                    method: non_empty(&r[3]).map(|m| m.to_ascii_lowercase()),
                });
            }
            if let Some(index) = indexes.last_mut() {
                index
                    .columns
                    .push(text(&r[2]).unwrap_or_else(|| "(expression)".to_string()));
            }
        }

        let rows = self
            .meta(
                "SELECT k.CONSTRAINT_NAME, k.COLUMN_NAME, k.REFERENCED_TABLE_SCHEMA, \
                        k.REFERENCED_TABLE_NAME, k.REFERENCED_COLUMN_NAME, r.UPDATE_RULE, r.DELETE_RULE \
                 FROM information_schema.KEY_COLUMN_USAGE k \
                 JOIN information_schema.REFERENTIAL_CONSTRAINTS r \
                   ON r.CONSTRAINT_SCHEMA = k.CONSTRAINT_SCHEMA \
                  AND r.CONSTRAINT_NAME = k.CONSTRAINT_NAME AND r.TABLE_NAME = k.TABLE_NAME \
                 WHERE k.TABLE_SCHEMA = COALESCE(?, DATABASE()) AND k.TABLE_NAME = ? \
                   AND k.REFERENCED_TABLE_NAME IS NOT NULL \
                 ORDER BY k.CONSTRAINT_NAME, k.ORDINAL_POSITION",
                table,
            )
            .await?;
        let mut foreign_keys: Vec<ForeignKeyInfo> = Vec::new();
        for r in &rows {
            let name = some_text(&r[0]);
            if foreign_keys.last().map(|k| k.name.as_str()) != Some(name.as_str()) {
                foreign_keys.push(ForeignKeyInfo {
                    name,
                    columns: Vec::new(),
                    referenced_schema: text(&r[2]),
                    referenced_table: some_text(&r[3]),
                    referenced_columns: Vec::new(),
                    on_update: some_text(&r[5]),
                    on_delete: some_text(&r[6]),
                });
            }
            if let Some(key) = foreign_keys.last_mut() {
                key.columns.push(some_text(&r[1]));
                key.referenced_columns.push(some_text(&r[4]));
            }
        }

        let rows = self
            .meta(
                "SELECT TRIGGER_NAME, ACTION_TIMING, EVENT_MANIPULATION, ACTION_STATEMENT \
                 FROM information_schema.TRIGGERS \
                 WHERE EVENT_OBJECT_SCHEMA = COALESCE(?, DATABASE()) AND EVENT_OBJECT_TABLE = ? \
                 ORDER BY TRIGGER_NAME",
                table,
            )
            .await?;
        let triggers = rows
            .iter()
            .map(|r| TriggerInfo {
                name: some_text(&r[0]),
                timing: some_text(&r[1]),
                event: some_text(&r[2]),
                definition: some_text(&r[3]),
            })
            .collect();

        let rows = self
            .meta(
                "SELECT TABLE_COMMENT, TABLE_TYPE FROM information_schema.TABLES \
                 WHERE TABLE_SCHEMA = COALESCE(?, DATABASE()) AND TABLE_NAME = ?",
                table,
            )
            .await?;
        let comment = rows
            .first()
            .filter(|r| !some_text(&r[1]).contains("VIEW"))
            .and_then(|r| non_empty(&r[0]));

        // Servers before MySQL 8.0.16 and MariaDB 10.2.22 have no such list: no checks then.
        let rows = self
            .meta(
                if self.is_mariadb {
                    // A check written on a column (a json column has one) belongs to that column.
                    "SELECT CONSTRAINT_NAME, CHECK_CLAUSE, 'YES' FROM information_schema.CHECK_CONSTRAINTS \
                     WHERE CONSTRAINT_SCHEMA = COALESCE(?, DATABASE()) AND TABLE_NAME = ? \
                       AND LEVEL = 'Table' ORDER BY CONSTRAINT_NAME"
                } else {
                    "SELECT c.CONSTRAINT_NAME, c.CHECK_CLAUSE, t.ENFORCED \
                     FROM information_schema.TABLE_CONSTRAINTS t \
                     JOIN information_schema.CHECK_CONSTRAINTS c \
                       ON c.CONSTRAINT_SCHEMA = t.CONSTRAINT_SCHEMA \
                      AND c.CONSTRAINT_NAME = t.CONSTRAINT_NAME \
                     WHERE t.TABLE_SCHEMA = COALESCE(?, DATABASE()) AND t.TABLE_NAME = ? \
                       AND t.CONSTRAINT_TYPE = 'CHECK' ORDER BY c.CONSTRAINT_NAME"
                },
                table,
            )
            .await
            .unwrap_or_default();
        let checks = rows
            .iter()
            .map(|r| CheckInfo {
                name: some_text(&r[0]),
                expression: if is_mariadb {
                    some_text(&r[1])
                } else {
                    check_expression(&some_text(&r[1]))
                },
                options: if some_text(&r[2]) == "NO" {
                    "NOT ENFORCED".to_string()
                } else {
                    String::new()
                },
            })
            .collect();

        Ok(TableStructure {
            checks,
            columns,
            indexes,
            foreign_keys,
            triggers,
            comment,
        })
    }

    async fn run(&self, sql: &str, max_rows: Option<u64>) -> QueryRun {
        self.cancel_requested.store(false, Ordering::SeqCst);
        let mut out = Collector::new();
        if sql.trim().is_empty() {
            // The server answers an empty query with an error; here it is nothing.
            return out.finish(None);
        }
        let mut outcome = self.run_inner(sql, max_rows, &mut out).await;
        if self.cancel_requested.swap(false, Ordering::SeqCst) {
            if outcome.is_ok() {
                // A killed SLEEP ends quietly and returns 1: that is the
                // statement that was cancelled, not a result.
                out.results.pop();
            }
            outcome = Err(CoreError::cancelled());
        }
        let index = out.results.len();
        out.finish(outcome.err().map(|e| (index, e)))
    }

    async fn page(&self, request: &PageRequest) -> Result<ResultSet> {
        let statement = sqlgen::page_query(Dialect::Mysql, request, None)?;
        self.query_typed(&statement).await
    }

    async fn count(&self, table: &TableRef, filters: &[Filter]) -> Result<u64> {
        let statement = sqlgen::count_query(Dialect::Mysql, table, filters)?;
        let result = self.query_typed(&statement).await?;
        match result.rows.first().and_then(|r| r.first()) {
            Some(Value::Int { value }) => Ok(*value as u64),
            Some(Value::UInt { value }) => Ok(*value),
            _ => Err(CoreError::internal("COUNT(*) returned no number")),
        }
    }

    async fn apply(&self, statements: &[Statement], commit: bool) -> Result<Vec<u64>> {
        let mut guard = self.conn.lock().await;
        let conn = guard
            .as_mut()
            .ok_or_else(|| CoreError::database("The connection is closed."))?;
        conn.query_drop("START TRANSACTION")
            .await
            .map_err(map_err)?;
        let mut affected = Vec::with_capacity(statements.len());
        let mut outcome = Ok(());
        for (index, statement) in statements.iter().enumerate() {
            let sending = self.log.sending(&statement.preview);
            let result: Result<u64> = async {
                let result = conn
                    .exec_iter(statement.sql.as_str(), params_of(statement))
                    .await
                    .map_err(map_err)?;
                let n = result.affected_rows();
                result.drop_result().await.map_err(map_err)?;
                sqlgen::check_one_row(index, statement, n)?;
                Ok(n)
            }
            .await;
            match sending.ended(result) {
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
        let ended = conn.query_drop(end).await.map_err(map_err);
        outcome?;
        ended?;
        Ok(affected)
    }

    async fn ping(&self) -> Result<()> {
        // Taken: a statement is running on it.
        let Ok(mut guard) = self.conn.try_lock() else {
            return Ok(());
        };
        let conn = guard
            .as_mut()
            .ok_or_else(|| CoreError::database("The connection is closed."))?;
        conn.ping().await.map_err(map_err)
    }

    async fn cancel(&self) -> Result<()> {
        self.cancel_requested.store(true, Ordering::SeqCst);
        let mut killer = Conn::new(self.opts.clone())
            .await
            .map_err(|e| CoreError::database(format!("Could not cancel the query: {e}")))?;
        let killed = killer
            .query_drop(format!("KILL QUERY {}", self.connection_id))
            .await;
        let _ = killer.disconnect().await;
        killed.map_err(|e| CoreError::database(format!("Could not cancel the query: {e}")))
    }

    async fn close(&self) {
        if let Some(conn) = self.conn.lock().await.take() {
            let _ = conn.disconnect().await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_fractions_only_when_the_column_has_them() {
        assert_eq!(fraction(0, 0), "");
        assert_eq!(fraction(123456, 6), ".123456");
        assert_eq!(fraction(120000, 2), ".12");
        assert_eq!(fraction(500000, 0), ".500000");
        assert_eq!(fraction(0, 3), ".000");
    }
}

#[cfg(test)]
mod local_file_tests {
    use super::{enum_values, local_file};

    #[test]
    fn reads_the_values_of_an_enum() {
        assert_eq!(
            enum_values("enum('sad','it''s ok','a,b','')"),
            ["sad", "it's ok", "a,b", ""]
        );
        assert!(enum_values("varchar(20)").is_empty());
    }

    #[test]
    fn finds_the_file_of_the_statement() {
        assert_eq!(
            local_file("LOAD DATA LOCAL INFILE '/tmp/a b.csv' INTO TABLE t").as_deref(),
            Some("/tmp/a b.csv")
        );
        assert_eq!(
            local_file(" load data concurrent local infile \"/tmp/o''k\" into table t").as_deref(),
            Some("/tmp/o''k")
        );
        assert_eq!(
            local_file("load data local infile '/tmp/o''k' into table t").as_deref(),
            Some("/tmp/o'k")
        );
        assert_eq!(local_file("LOAD DATA INFILE '/tmp/x' INTO TABLE t"), None);
        assert_eq!(local_file("SELECT 'LOAD DATA LOCAL INFILE'"), None);
    }
}
