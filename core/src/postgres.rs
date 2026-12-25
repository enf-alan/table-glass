//! PostgreSQL.
//!
//! Values are read as text, the way the server writes them, and typed from
//! the column type. That covers every type the server has (money, ranges,
//! network addresses, enums, extensions) without a decoder for each.

use std::error::Error as StdError;
use std::sync::atomic::{AtomicBool, Ordering};

use async_trait::async_trait;
use bytes::BytesMut;
use futures_util::{StreamExt, pin_mut};
use postgres_native_tls::MakeTlsConnector;
use tokio::sync::{Mutex, RwLock, RwLockReadGuard};
use tokio_postgres::error::{DbError, SqlState};
use tokio_postgres::types::{Format, FromSql, IsNull, Kind, ToSql, Type, to_sql_checked};
use tokio_postgres::{CancelToken, Client, NoTls, SimpleQueryMessage};

use crate::config::{ConnectionConfig, TlsMode};
use crate::encoding::TextEncoding;
use crate::error::{CoreError, Result};
use crate::log::Log;
use crate::pg_cancel::Place;
use crate::split::split_statements;
use crate::sql::SqlDriver;
use crate::sql::run::{Collector, affected_result, rows_result};
use crate::sqlgen::{self, Dialect, Statement, quote_ident, quote_table};
use crate::tls::root_cause;
use crate::types::{
    CheckInfo, ColumnInfo, ColumnMeta, DatabaseInfo, DbObject, Filter, ForeignKeyInfo, IndexInfo,
    ObjectKind, PageRequest, QueryRun, ResultSet, SchemaInfo, TableRef, TableStructure,
    TriggerInfo, Value, unhex,
};

/// The bytes of a text value, whatever encoding they are in.
struct RawText<'a>(&'a [u8]);

impl<'a> FromSql<'a> for RawText<'a> {
    fn from_sql(
        _: &Type,
        raw: &'a [u8],
    ) -> std::result::Result<Self, Box<dyn std::error::Error + Sync + Send>> {
        Ok(RawText(raw))
    }

    fn accepts(ty: &Type) -> bool {
        <&str as FromSql>::accepts(ty)
    }
}

pub(crate) struct PostgresDriver {
    system_schemas: bool,
    client: Client,
    cancel: CancelToken,
    place: Place,
    /// Held while a cancel is on its way; the next statement waits for it.
    cancelling: Mutex<()>,
    /// Read by every statement while it runs.
    busy: RwLock<()>,
    tls: Option<MakeTlsConnector>,
    task: tokio::task::JoinHandle<()>,
    log: Log,
    encoding: TextEncoding,
    /// While text is viewed in an encoding, a server that keeps another one than UTF-8 would
    /// store our UTF-8 unconverted.
    ascii_only: AtomicBool,
}

/// A parameter sent as text, whatever type the server expects: the server
/// parses it the way it parses a literal.
#[derive(Debug)]
struct TextParam(Option<String>);

impl ToSql for TextParam {
    fn to_sql(
        &self,
        _ty: &Type,
        out: &mut BytesMut,
    ) -> std::result::Result<IsNull, Box<dyn StdError + Sync + Send>> {
        match &self.0 {
            None => Ok(IsNull::Yes),
            Some(text) => {
                out.extend_from_slice(text.as_bytes());
                Ok(IsNull::No)
            }
        }
    }

    fn accepts(_ty: &Type) -> bool {
        true
    }

    fn encode_format(&self, _ty: &Type) -> Format {
        Format::Text
    }

    to_sql_checked!();
}

fn text_params(statement: &Statement) -> Vec<TextParam> {
    statement
        .params
        .iter()
        .map(|v| TextParam(v.as_text()))
        .collect()
}

fn db_message(db: &DbError) -> String {
    let mut message = db.message().to_string();
    if let Some(detail) = db.detail() {
        message.push_str("\nDetail: ");
        message.push_str(detail);
    }
    if let Some(hint) = db.hint() {
        message.push_str("\nHint: ");
        message.push_str(hint);
    }
    message
}

fn map_err(e: tokio_postgres::Error) -> CoreError {
    if let Some(db) = e.as_db_error() {
        if *db.code() == SqlState::QUERY_CANCELED {
            return CoreError::cancelled();
        }
        return CoreError::database(db_message(db));
    }
    if e.is_closed() {
        return CoreError::database("The connection is closed.");
    }
    CoreError::database(e.to_string())
}

fn connect_error(e: tokio_postgres::Error, config: &ConnectionConfig) -> CoreError {
    let target = config.target();
    if let Some(db) = e.as_db_error() {
        let code = db.code();
        if *code == SqlState::INVALID_PASSWORD
            || *code == SqlState::INVALID_AUTHORIZATION_SPECIFICATION
        {
            return CoreError::auth(format!(
                "PostgreSQL at {target} refused the user name or password for \"{}\": {}",
                config.user,
                db.message()
            ));
        }
        if *code == SqlState::INVALID_CATALOG_NAME {
            return CoreError::unknown_database(format!(
                "The database \"{}\" does not exist on {target}.",
                config.database
            ));
        }
        return CoreError::database(db_message(db));
    }
    let text = e.to_string();
    let cause = root_cause(&e);
    if text.contains("password missing") {
        return CoreError::auth(format!(
            "PostgreSQL at {target} asks for a password, and none was given."
        ));
    }
    if text.starts_with("error performing TLS handshake") {
        return CoreError::tls(format!(
            "Could not set up an encrypted connection to PostgreSQL at {target}: {cause}"
        ));
    }
    if text.starts_with("error connecting to server") || text.contains("timeout") {
        return CoreError::unreachable(format!("Could not reach PostgreSQL at {target}: {cause}"));
    }
    CoreError::database(format!(
        "Could not connect to PostgreSQL at {target}: {text}"
    ))
}

impl PostgresDriver {
    pub async fn connect(config: &ConnectionConfig) -> Result<Self> {
        let mut pg = tokio_postgres::Config::new();
        match &config.socket_path {
            Some(socket) => pg.host_path(socket),
            None => pg.host(&config.host),
        };
        pg.port(config.port_or_default());
        if !config.user.is_empty() {
            pg.user(&config.user);
        }
        if let Some(password) = &config.password {
            pg.password(password);
        }
        pg.dbname(if config.database.is_empty() {
            "postgres"
        } else {
            &config.database
        });
        pg.application_name("TableGlass");
        pg.connect_timeout(config.timeout());

        if config.disable_channel_binding {
            pg.channel_binding(tokio_postgres::config::ChannelBinding::Disable);
        }

        let use_tls = config.tls != TlsMode::Disabled && config.socket_path.is_none();
        pg.ssl_mode(match (use_tls, config.tls) {
            (false, _) => tokio_postgres::config::SslMode::Disable,
            (true, TlsMode::Preferred) => tokio_postgres::config::SslMode::Prefer,
            (true, _) => tokio_postgres::config::SslMode::Require,
        });

        if use_tls && config.tls_direct {
            // Direct negotiation has no way to go on without encryption.
            pg.ssl_mode(tokio_postgres::config::SslMode::Require);
            pg.ssl_negotiation(tokio_postgres::config::SslNegotiation::Direct);
        }

        let (client, task, tls) = if use_tls {
            let connector = MakeTlsConnector::new(crate::tls::native_connector(config)?);
            let (client, connection) = pg
                .connect(connector.clone())
                .await
                .map_err(|e| connect_error(e, config))?;
            let task = tokio::spawn(async move {
                let _ = connection.await;
            });
            (client, task, Some(connector))
        } else {
            let (client, connection) = pg
                .connect(NoTls)
                .await
                .map_err(|e| connect_error(e, config))?;
            let task = tokio::spawn(async move {
                let _ = connection.await;
            });
            (client, task, None)
        };

        // Dates in ISO form whatever the server or user default is.
        let _ = client.batch_execute("SET DateStyle = 'ISO'").await;

        Ok(PostgresDriver {
            cancel: client.cancel_token(),
            place: Place::of(config),
            cancelling: Mutex::new(()),
            busy: RwLock::new(()),
            client,
            tls,
            task,
            system_schemas: config.system_schemas,
            log: Log::default(),
            encoding: TextEncoding::default(),
            ascii_only: AtomicBool::new(false),
        })
    }

    /// Waits until a cancel that is on its way has arrived, so it cannot stop what comes next.
    /// The answer is held while a statement runs, so that `ping` knows of it.
    async fn settled(&self) -> RwLockReadGuard<'_, ()> {
        drop(self.cancelling.lock().await);
        self.busy.read().await
    }

    /// A question of our own about names and structure.
    async fn ask(
        &self,
        sql: &str,
        params: &[&(dyn ToSql + Sync)],
    ) -> std::result::Result<Vec<tokio_postgres::Row>, tokio_postgres::Error> {
        let sending = self.log.sending(sql);
        sending.ended(self.client.query(sql, params).await)
    }

    fn check_sendable(&self, sql: &str) -> Result<()> {
        if self.ascii_only.load(Ordering::SeqCst) && !sql.is_ascii() {
            return Err(CoreError::not_supported(
                "Letters outside of ASCII cannot be sent while the text is viewed in another encoding. Choose Connection > View Using Encoding > Default first.",
            ));
        }
        Ok(())
    }

    /// Runs a statement with bound parameters whose result columns are all text.
    async fn query_text(&self, statement: &Statement) -> Result<Vec<Vec<Option<String>>>> {
        self.check_sendable(&statement.preview)?;
        let _busy = self.settled().await;
        let params = text_params(statement);
        let stream = self
            .client
            .query_raw(
                statement.sql.as_str(),
                params.iter().map(|p| p as &(dyn ToSql + Sync)),
            )
            .await
            .map_err(map_err)?;
        pin_mut!(stream);
        let mut rows = Vec::new();
        while let Some(row) = stream.next().await {
            let row = row.map_err(map_err)?;
            let mut cells = Vec::with_capacity(row.len());
            for i in 0..row.len() {
                cells.push(
                    row.try_get::<_, Option<RawText>>(i)
                        .map_err(|e| CoreError::internal(e.to_string()))?
                        .map(|raw| self.encoding.read(raw.0)),
                );
            }
            rows.push(cells);
        }
        Ok(rows)
    }

    /// The column types of a statement, without running it.
    async fn describe(&self, sql: &str) -> Option<Vec<Type>> {
        // Stop can be pressed during this question; asked once more, it is answered. Without the
        // types every value would be shown as text.
        let statement = match self.client.prepare(sql).await {
            Ok(statement) => statement,
            Err(e) if e.code() == Some(&SqlState::QUERY_CANCELED) => {
                self.client.prepare(sql).await.ok()?
            }
            Err(_) => return None,
        };
        Some(
            statement
                .columns()
                .iter()
                .map(|c| c.type_().clone())
                .collect(),
        )
    }

    async fn run_statement(
        &self,
        sql: &str,
        max_rows: Option<u64>,
        out: &mut Collector,
    ) -> Result<()> {
        struct RowSet {
            names: Vec<String>,
            rows: Vec<Vec<Option<String>>>,
            truncated: bool,
        }
        enum Outcome {
            Rows(RowSet),
            Affected(u64),
        }

        self.check_sendable(sql)?;
        let sending = self.log.sending(sql);
        let stream = self.client.simple_query_raw(sql).await.map_err(map_err)?;
        pin_mut!(stream);
        let mut open: Option<RowSet> = None;
        let mut outcomes = Vec::new();
        while let Some(message) = stream.next().await {
            match message.map_err(map_err)? {
                SimpleQueryMessage::RowDescription(columns) => {
                    open = Some(RowSet {
                        names: columns.iter().map(|c| c.name().to_string()).collect(),
                        rows: Vec::new(),
                        truncated: false,
                    });
                }
                SimpleQueryMessage::Row(row) => {
                    if let Some(set) = open.as_mut() {
                        if max_rows.is_some_and(|max| set.rows.len() as u64 >= max) {
                            set.truncated = true;
                        } else {
                            set.rows.push(
                                (0..row.len())
                                    .map(|i| row.get_bytes(i).map(|b| self.encoding.read(b)))
                                    .collect(),
                            );
                        }
                    }
                }
                SimpleQueryMessage::CommandComplete(count) => match open.take() {
                    Some(set) => outcomes.push(Outcome::Rows(set)),
                    None => outcomes.push(Outcome::Affected(count)),
                },
                _ => {}
            }
        }

        let returns_rows = outcomes.iter().any(|o| matches!(o, Outcome::Rows(_)));
        let types = if returns_rows {
            self.describe(sql).await
        } else {
            None
        };
        for outcome in outcomes {
            match outcome {
                Outcome::Affected(count) => out.push(affected_result(count)),
                Outcome::Rows(set) => {
                    let types: Vec<Type> = match &types {
                        Some(t) if t.len() == set.names.len() => t.clone(),
                        _ => vec![Type::TEXT; set.names.len()],
                    };
                    out.push(rows_result(
                        columns_meta(&set.names, &types),
                        typed_rows(set.rows, &types),
                        set.truncated,
                    ));
                }
            }
        }
        sending.done();
        Ok(())
    }

    async fn table_oid(&self, table: &TableRef) -> Result<(u32, Option<String>)> {
        let row = self
            .ask(
                "SELECT c.oid, obj_description(c.oid, 'pg_class') \
                 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
                 WHERE c.relname = $1::text AND n.nspname = COALESCE($2::text, current_schema())",
                &[&table.name, &table.schema],
            )
            .await
            .map_err(map_err)?
            .into_iter()
            .next()
            .ok_or_else(|| {
                CoreError::database(format!(
                    "The table {} does not exist.",
                    quote_table(Dialect::Postgres, table)
                ))
            })?;
        Ok((row.get(0), row.get(1)))
    }
}

fn columns_meta(names: &[String], types: &[Type]) -> Vec<ColumnMeta> {
    names
        .iter()
        .zip(types)
        .map(|(name, ty)| ColumnMeta {
            name: name.clone(),
            type_name: ty.name().to_string(),
        })
        .collect()
}

fn typed_rows(rows: Vec<Vec<Option<String>>>, types: &[Type]) -> Vec<Vec<Value>> {
    rows.into_iter()
        .map(|row| {
            row.into_iter()
                .zip(types)
                .map(|(cell, ty)| match cell {
                    None => Value::Null,
                    Some(text) => text_to_value(ty, text),
                })
                .collect()
        })
        .collect()
}

/// Types a value from the text the server wrote for it.
pub(crate) fn text_to_value(ty: &Type, text: String) -> Value {
    match *ty {
        Type::BOOL => Value::Bool {
            value: text == "t" || text == "true",
        },
        Type::INT2 | Type::INT4 | Type::INT8 | Type::OID => match text.parse() {
            Ok(value) => Value::Int { value },
            Err(_) => Value::Text { value: text },
        },
        Type::FLOAT4 | Type::FLOAT8 => match text.parse() {
            Ok(value) => Value::Float { value },
            Err(_) => Value::Text { value: text },
        },
        Type::NUMERIC => Value::Decimal { value: text },
        Type::BYTEA => match decode_bytea(&text) {
            Some(value) => Value::Bytes { value },
            None => Value::Text { value: text },
        },
        Type::DATE => Value::Date { value: text },
        Type::TIME | Type::TIMETZ => Value::Time { value: text },
        Type::TIMESTAMP => Value::DateTime { value: text },
        Type::TIMESTAMPTZ => Value::DateTimeTz { value: text },
        Type::UUID => Value::Uuid { value: text },
        Type::JSON | Type::JSONB => Value::Json { value: text },
        _ => match ty.kind() {
            Kind::Array(element) => match parse_array(&text, element) {
                Some(values) => Value::Array { values },
                None => Value::Text { value: text },
            },
            Kind::Domain(inner) => text_to_value(inner, text),
            _ => Value::Text { value: text },
        },
    }
}

/// `\xdeadbeef` (the default output) or the older escape form.
fn decode_bytea(text: &str) -> Option<Vec<u8>> {
    if let Some(hex) = text.strip_prefix("\\x") {
        return unhex(hex);
    }
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'\\' {
            out.push(bytes[i]);
            i += 1;
        } else if bytes.get(i + 1) == Some(&b'\\') {
            out.push(b'\\');
            i += 2;
        } else {
            let octal = std::str::from_utf8(bytes.get(i + 1..i + 4)?).ok()?;
            out.push(u8::from_str_radix(octal, 8).ok()?);
            i += 4;
        }
    }
    Some(out)
}

/// Reads an array as the server writes it: `{1,2,NULL}`, `{"a b","c\"d"}`,
/// `{{1,2},{3,4}}`, with an optional `[1:3]=` bounds prefix.
fn parse_array(text: &str, element: &Type) -> Option<Vec<Value>> {
    let chars: Vec<char> = text.chars().collect();
    let mut at = 0;
    if chars.first() == Some(&'[') {
        at = chars.iter().position(|c| *c == '=')? + 1;
    }
    let values = parse_array_level(&chars, &mut at, element)?;
    (at == chars.len()).then_some(values)
}

fn parse_array_level(chars: &[char], at: &mut usize, element: &Type) -> Option<Vec<Value>> {
    if chars.get(*at) != Some(&'{') {
        return None;
    }
    *at += 1;
    let mut values = Vec::new();
    loop {
        match chars.get(*at)? {
            '}' => {
                *at += 1;
                return Some(values);
            }
            ',' => *at += 1,
            '{' => values.push(Value::Array {
                values: parse_array_level(chars, at, element)?,
            }),
            '"' => {
                *at += 1;
                let mut item = String::new();
                loop {
                    match chars.get(*at)? {
                        '\\' => {
                            item.push(*chars.get(*at + 1)?);
                            *at += 2;
                        }
                        '"' => {
                            *at += 1;
                            break;
                        }
                        c => {
                            item.push(*c);
                            *at += 1;
                        }
                    }
                }
                values.push(text_to_value(element, item));
            }
            _ => {
                let start = *at;
                while !matches!(chars.get(*at)?, ',' | '}') {
                    *at += 1;
                }
                let item: String = chars[start..*at].iter().collect();
                values.push(if item.eq_ignore_ascii_case("NULL") {
                    Value::Null
                } else {
                    text_to_value(element, item)
                });
            }
        }
    }
}

fn action_name(code: &str) -> String {
    match code {
        "r" => "RESTRICT",
        "c" => "CASCADE",
        "n" => "SET NULL",
        "d" => "SET DEFAULT",
        _ => "NO ACTION",
    }
    .to_string()
}

#[async_trait]
impl SqlDriver for PostgresDriver {
    fn dialect(&self) -> Dialect {
        Dialect::Postgres
    }

    async fn view_using(&self, encoding: Option<&str>) -> Result<()> {
        let _busy = self.settled().await;
        let server: String = match encoding {
            Some(_) => self
                .ask("SELECT current_setting('server_encoding')", &[])
                .await
                .map_err(map_err)?
                .first()
                .map(|row| row.get(0))
                .unwrap_or_default(),
            None => String::new(),
        };
        self.encoding.choose(encoding)?;
        // SQL_ASCII: the server sends the bytes as they are stored, and takes ours as they are.
        let sql = match encoding {
            Some(_) => "SET client_encoding = 'SQL_ASCII'",
            None => "SET client_encoding = 'UTF8'",
        };
        let sending = self.log.sending(sql);
        sending.ended(self.client.batch_execute(sql).await.map_err(map_err))?;
        let ascii_only = !matches!(server.as_str(), "" | "UTF8" | "SQL_ASCII");
        self.ascii_only.store(ascii_only, Ordering::SeqCst);
        Ok(())
    }

    fn log(&self) -> &Log {
        &self.log
    }

    async fn server_version(&self) -> Result<String> {
        let rows = self
            .ask("SHOW server_version", &[])
            .await
            .map_err(map_err)?;
        let version: String = rows.first().map(|row| row.get(0)).unwrap_or_default();
        let number = version.split_whitespace().next().unwrap_or(&version);
        Ok(format!("PostgreSQL {number}"))
    }

    async fn list_databases(&self) -> Result<Vec<DatabaseInfo>> {
        let rows = self
            .ask(
                "SELECT datname::text, datname = current_database() FROM pg_database \
                 WHERE NOT datistemplate AND datallowconn ORDER BY datname",
                &[],
            )
            .await
            .map_err(map_err)?;
        Ok(rows
            .iter()
            .map(|r| DatabaseInfo {
                name: r.get(0),
                is_current: r.get(1),
            })
            .collect())
    }

    async fn list_schemas(&self) -> Result<Vec<SchemaInfo>> {
        let rows = self
            .ask(
                "SELECT nspname::text, COALESCE(nspname = current_schema(), false) \
                 FROM pg_namespace \
                 WHERE (nspname !~ '^pg_' AND nspname <> 'information_schema') \
                    OR ($1 AND nspname !~ '^pg_(temp|toast)') ORDER BY nspname",
                &[&self.system_schemas],
            )
            .await
            .map_err(map_err)?;
        Ok(rows
            .iter()
            .map(|r| SchemaInfo {
                name: r.get(0),
                is_default: r.get(1),
            })
            .collect())
    }

    async fn list_objects(&self, schema: Option<String>) -> Result<Vec<DbObject>> {
        let _busy = self.settled().await;
        let mut objects = Vec::new();
        let relations = self
            .ask(
                "SELECT n.nspname::text, c.relname::text, c.relkind::text, \
                        obj_description(c.oid, 'pg_class') \
                 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
                 WHERE c.relkind IN ('r', 'p', 'f', 'v', 'm') \
                   AND n.nspname = COALESCE($1::text, current_schema()) \
                 ORDER BY c.relname",
                &[&schema],
            )
            .await
            .map_err(map_err)?;
        for row in &relations {
            let kind: String = row.get(2);
            objects.push(DbObject {
                schema: Some(row.get(0)),
                name: row.get(1),
                kind: match kind.as_str() {
                    "v" => ObjectKind::View,
                    "m" => ObjectKind::MaterializedView,
                    _ => ObjectKind::Table,
                },
                comment: row.get(3),
                arguments: None,
            });
        }
        let routines = self
            .ask(
                "SELECT n.nspname::text, p.proname::text, p.prokind::text, \
                        pg_get_function_identity_arguments(p.oid), \
                        obj_description(p.oid, 'pg_proc') \
                 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace \
                 WHERE p.prokind IN ('f', 'p', 'w') \
                   AND n.nspname = COALESCE($1::text, current_schema()) \
                   AND NOT EXISTS (SELECT 1 FROM pg_depend d \
                                   WHERE d.objid = p.oid AND d.deptype IN ('e', 'i')) \
                 ORDER BY p.proname, 4",
                &[&schema],
            )
            .await
            .map_err(map_err)?;
        for row in &routines {
            let kind: String = row.get(2);
            objects.push(DbObject {
                schema: Some(row.get(0)),
                name: row.get(1),
                kind: if kind == "p" {
                    ObjectKind::Procedure
                } else {
                    ObjectKind::Function
                },
                comment: row.get(4),
                arguments: Some(row.get(3)),
            });
        }
        // Types that belong to an extension, and the row types of tables, are left out.
        let others = self
            .ask(
                "SELECT n.nspname::text, c.relname::text, true, obj_description(c.oid, 'pg_class') \
                 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
                 WHERE c.relkind = 'S' AND n.nspname = COALESCE($1::text, current_schema()) \
                 UNION ALL \
                 SELECT n.nspname::text, t.typname::text, false, obj_description(t.oid, 'pg_type') \
                 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace \
                 WHERE n.nspname = COALESCE($1::text, current_schema()) \
                   AND (t.typtype IN ('e', 'd', 'r') OR EXISTS (SELECT 1 FROM pg_class c \
                        WHERE c.oid = t.typrelid AND c.relkind = 'c')) \
                   AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_type'::regclass \
                                   AND d.objid = t.oid AND d.deptype = 'e') \
                 ORDER BY 3 DESC, 2",
                &[&schema],
            )
            .await
            .map_err(map_err)?;
        for row in &others {
            objects.push(DbObject {
                schema: Some(row.get(0)),
                name: row.get(1),
                kind: if row.get(2) {
                    ObjectKind::Sequence
                } else {
                    ObjectKind::Type
                },
                comment: row.get(3),
                arguments: None,
            });
        }
        Ok(objects)
    }

    async fn table_structure(&self, table: &TableRef) -> Result<TableStructure> {
        let _busy = self.settled().await;
        let (oid, comment) = self.table_oid(table).await?;

        let rows = self.ask(
                "SELECT a.attname::text, format_type(a.atttypid, a.atttypmod), NOT a.attnotnull, \
                        pg_get_expr(d.adbin, d.adrelid), \
                        EXISTS (SELECT 1 FROM pg_index i WHERE i.indrelid = a.attrelid \
                                AND i.indisprimary AND a.attnum = ANY (i.indkey)), \
                        (a.attidentity <> '' \
                         OR COALESCE(pg_get_expr(d.adbin, d.adrelid) LIKE 'nextval(%', false)), \
                        col_description(a.attrelid, a.attnum), \
                        ARRAY(SELECT e.enumlabel::text FROM pg_enum e WHERE e.enumtypid = a.atttypid \
                              ORDER BY e.enumsortorder) \
                 FROM pg_attribute a \
                 LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum \
                 WHERE a.attrelid = $1 AND a.attnum > 0 AND NOT a.attisdropped \
                 ORDER BY a.attnum",
                &[&oid],
            )
            .await
            .map_err(map_err)?;
        let columns = rows
            .iter()
            .map(|r| ColumnInfo {
                name: r.get(0),
                data_type: r.get(1),
                nullable: r.get(2),
                default_value: r.get(3),
                is_primary_key: r.get(4),
                is_auto_increment: r.get(5),
                comment: r.get(6),
                extra: None,
                enum_values: r.get(7),
            })
            .collect();

        let rows = self
            .ask(
                "SELECT ic.relname::text, i.indisunique, i.indisprimary, am.amname::text, \
                        ARRAY(SELECT COALESCE(a.attname::text, \
                                              pg_get_indexdef(i.indexrelid, s.n, true)) \
                              FROM generate_series(1, i.indnkeyatts::int) AS s(n) \
                              LEFT JOIN pg_attribute a ON a.attrelid = i.indrelid \
                                   AND a.attnum = i.indkey[s.n - 1] AND i.indkey[s.n - 1] <> 0 \
                              ORDER BY s.n) \
                 FROM pg_index i \
                 JOIN pg_class ic ON ic.oid = i.indexrelid \
                 JOIN pg_am am ON am.oid = ic.relam \
                 WHERE i.indrelid = $1 ORDER BY i.indisprimary DESC, ic.relname",
                &[&oid],
            )
            .await
            .map_err(map_err)?;
        let indexes = rows
            .iter()
            .map(|r| IndexInfo {
                name: r.get(0),
                is_unique: r.get(1),
                is_primary: r.get(2),
                method: Some(r.get(3)),
                columns: r.get(4),
            })
            .collect();

        let rows = self
            .ask(
                "SELECT con.conname::text, \
                        ARRAY(SELECT a.attname::text \
                              FROM unnest(con.conkey) WITH ORDINALITY AS k(attnum, ord) \
                              JOIN pg_attribute a ON a.attrelid = con.conrelid \
                                   AND a.attnum = k.attnum ORDER BY k.ord), \
                        fn.nspname::text, fc.relname::text, \
                        ARRAY(SELECT a.attname::text \
                              FROM unnest(con.confkey) WITH ORDINALITY AS k(attnum, ord) \
                              JOIN pg_attribute a ON a.attrelid = con.confrelid \
                                   AND a.attnum = k.attnum ORDER BY k.ord), \
                        con.confupdtype::text, con.confdeltype::text \
                 FROM pg_constraint con \
                 JOIN pg_class fc ON fc.oid = con.confrelid \
                 JOIN pg_namespace fn ON fn.oid = fc.relnamespace \
                 WHERE con.conrelid = $1 AND con.contype = 'f' ORDER BY con.conname",
                &[&oid],
            )
            .await
            .map_err(map_err)?;
        let foreign_keys = rows
            .iter()
            .map(|r| ForeignKeyInfo {
                name: r.get(0),
                columns: r.get(1),
                referenced_schema: Some(r.get(2)),
                referenced_table: r.get(3),
                referenced_columns: r.get(4),
                on_update: action_name(r.get::<_, String>(5).as_str()),
                on_delete: action_name(r.get::<_, String>(6).as_str()),
            })
            .collect();

        let rows = self
            .ask(
                "SELECT t.tgname::text, t.tgtype::int4, pg_get_triggerdef(t.oid, true) \
                 FROM pg_trigger t WHERE t.tgrelid = $1 AND NOT t.tgisinternal ORDER BY t.tgname",
                &[&oid],
            )
            .await
            .map_err(map_err)?;
        let triggers = rows
            .iter()
            .map(|r| {
                let bits: i32 = r.get(1);
                let timing = if bits & 64 != 0 {
                    "INSTEAD OF"
                } else if bits & 2 != 0 {
                    "BEFORE"
                } else {
                    "AFTER"
                };
                let events: Vec<&str> = [
                    (4, "INSERT"),
                    (16, "UPDATE"),
                    (8, "DELETE"),
                    (32, "TRUNCATE"),
                ]
                .iter()
                .filter(|(bit, _)| bits & bit != 0)
                .map(|(_, name)| *name)
                .collect();
                TriggerInfo {
                    name: r.get(0),
                    timing: timing.to_string(),
                    event: events.join(" OR "),
                    definition: r.get(2),
                }
            })
            .collect();

        let rows = self.ask(
                "SELECT con.conname::text, pg_get_expr(con.conbin, con.conrelid, true), \
                        concat_ws(' ', CASE WHEN con.connoinherit THEN 'NO INHERIT' END, \
                                  CASE WHEN to_jsonb(con)->>'conenforced' = 'false' THEN 'NOT ENFORCED' \
                                       WHEN NOT con.convalidated THEN 'NOT VALID' END) \
                 FROM pg_constraint con \
                 WHERE con.conrelid = $1 AND con.contype = 'c' ORDER BY con.conname",
                &[&oid],
            )
            .await
            .map_err(map_err)?;
        let checks = rows
            .iter()
            .map(|r| CheckInfo {
                name: r.get(0),
                expression: r.get(1),
                options: r.get(2),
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
        let _busy = self.settled().await;
        let mut out = Collector::new();
        for (index, statement) in split_statements(sql).iter().enumerate() {
            out.start_statement();
            if let Err(e) = self.run_statement(statement, max_rows, &mut out).await {
                return out.finish(Some((index, e)));
            }
        }
        out.finish(None)
    }

    async fn page(&self, request: &PageRequest) -> Result<ResultSet> {
        let _busy = self.settled().await;
        let table = quote_table(Dialect::Postgres, &request.table);
        let described = self
            .client
            .prepare(&format!("SELECT * FROM {table}"))
            .await
            .map_err(map_err)?;
        let names: Vec<String> = described
            .columns()
            .iter()
            .map(|c| c.name().to_string())
            .collect();
        let types: Vec<Type> = described
            .columns()
            .iter()
            .map(|c| c.type_().clone())
            .collect();
        if names.is_empty() {
            return Ok(ResultSet {
                columns: Vec::new(),
                rows: Vec::new(),
            });
        }
        // Every column is read as the text the server prints for it. format()
        // is used, not a cast to text, because a cast is not always the same
        // text (it adds "/32" to an inet and drops the padding of a char(n)).
        // The aliases keep ORDER BY on the real columns: a bare name there
        // would otherwise pick the text output of the same name and sort
        // numbers as text.
        let select_list = names
            .iter()
            .zip(&types)
            .enumerate()
            .map(|(i, (name, ty))| {
                let column = quote_ident(Dialect::Postgres, name);
                if matches!(*ty, Type::TEXT | Type::VARCHAR | Type::BPCHAR | Type::NAME) {
                    format!("{column} AS _tg_c{i}")
                } else {
                    format!(
                        "CASE WHEN {column} IS NULL THEN NULL ELSE format('%s', {column}) END AS _tg_c{i}"
                    )
                }
            })
            .collect::<Vec<_>>()
            .join(", ");
        let statement = sqlgen::page_query(Dialect::Postgres, request, Some(&select_list))?;
        // Listed in its readable form: the rows are the same.
        let sending = self
            .log
            .sending(&sqlgen::page_query(Dialect::Postgres, request, None)?.preview);
        let rows = sending.ended(self.query_text(&statement).await)?;
        Ok(ResultSet {
            columns: columns_meta(&names, &types),
            rows: typed_rows(rows, &types),
        })
    }

    async fn count(&self, table: &TableRef, filters: &[Filter]) -> Result<u64> {
        let mut statement = sqlgen::count_query(Dialect::Postgres, table, filters)?;
        statement.sql = statement
            .sql
            .replacen("SELECT COUNT(*)", "SELECT COUNT(*)::text", 1);
        let sending = self.log.sending(&statement.preview);
        let rows = sending.ended(self.query_text(&statement).await)?;
        rows.first()
            .and_then(|r| r.first())
            .and_then(|c| c.as_deref())
            .and_then(|c| c.parse().ok())
            .ok_or_else(|| CoreError::internal("COUNT(*) returned no number"))
    }

    async fn apply(&self, statements: &[Statement], commit: bool) -> Result<Vec<u64>> {
        let _busy = self.settled().await;
        // The values are UTF-8, whatever encoding the text is viewed in.
        self.client
            .batch_execute("BEGIN; SET LOCAL client_encoding = 'UTF8'")
            .await
            .map_err(map_err)?;
        let mut affected = Vec::with_capacity(statements.len());
        let mut outcome = Ok(());
        for (index, statement) in statements.iter().enumerate() {
            let params = text_params(statement);
            let sending = self.log.sending(&statement.preview);
            let result = self
                .client
                .execute_raw(
                    statement.sql.as_str(),
                    params.iter().map(|p| p as &(dyn ToSql + Sync)),
                )
                .await
                .map_err(map_err)
                .and_then(|n| sqlgen::check_one_row(index, statement, n).map(|_| n));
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
        let ended = self.client.batch_execute(end).await.map_err(map_err);
        outcome?;
        ended?;
        Ok(affected)
    }

    async fn ping(&self) -> Result<()> {
        // A statement that is still running would answer first: then there is a connection.
        let Ok(_idle) = self.busy.try_write() else {
            return Ok(());
        };
        self.client.batch_execute("").await.map_err(map_err)
    }

    async fn cancel(&self) -> Result<()> {
        let _on_its_way = self.cancelling.lock().await;
        crate::pg_cancel::cancel(&self.cancel, &self.place, self.tls.as_ref()).await
    }

    async fn close(&self) {
        self.task.abort();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn types_plain_values() {
        assert_eq!(
            text_to_value(&Type::BOOL, "t".into()),
            Value::Bool { value: true }
        );
        assert_eq!(text_to_value(&Type::INT8, "-42".into()), Value::int(-42));
        assert_eq!(
            text_to_value(&Type::FLOAT8, "Infinity".into()),
            Value::Float {
                value: f64::INFINITY
            }
        );
        assert!(matches!(
            text_to_value(&Type::FLOAT4, "NaN".into()),
            Value::Float { value } if value.is_nan()
        ));
        assert_eq!(
            text_to_value(&Type::NUMERIC, "12345.678900".into()),
            Value::Decimal {
                value: "12345.678900".into()
            }
        );
        assert_eq!(
            text_to_value(&Type::BYTEA, "\\xdeadbeef".into()),
            Value::Bytes {
                value: vec![0xde, 0xad, 0xbe, 0xef]
            }
        );
        assert_eq!(
            text_to_value(&Type::BYTEA, "\\x".into()),
            Value::Bytes { value: vec![] }
        );
        assert_eq!(text_to_value(&Type::TEXT, String::new()), Value::text(""));
    }

    #[test]
    fn reads_bytea_in_escape_form() {
        assert_eq!(
            decode_bytea("a\\\\b\\000\\377"),
            Some(vec![b'a', b'\\', b'b', 0, 255])
        );
    }

    #[test]
    fn reads_arrays() {
        assert_eq!(
            text_to_value(&Type::INT4_ARRAY, "{1,2,NULL}".into()),
            Value::Array {
                values: vec![Value::int(1), Value::int(2), Value::Null]
            }
        );
        assert_eq!(
            text_to_value(
                &Type::TEXT_ARRAY,
                r#"{one,"two words","with \"quote\"","NULL",""}"#.into()
            ),
            Value::Array {
                values: vec![
                    Value::text("one"),
                    Value::text("two words"),
                    Value::text("with \"quote\""),
                    Value::text("NULL"),
                    Value::text(""),
                ]
            }
        );
        assert_eq!(
            text_to_value(&Type::INT4_ARRAY, "{}".into()),
            Value::Array { values: vec![] }
        );
        assert_eq!(
            text_to_value(&Type::INT4_ARRAY, "[0:1]={{1,2},{3,4}}".into()),
            Value::Array {
                values: vec![
                    Value::Array {
                        values: vec![Value::int(1), Value::int(2)]
                    },
                    Value::Array {
                        values: vec![Value::int(3), Value::int(4)]
                    },
                ]
            }
        );
        // Not an array literal (int2vector writes "1 2"): kept as text.
        assert_eq!(
            text_to_value(&Type::INT2_VECTOR, "1 2".into()),
            Value::text("1 2")
        );
    }
}
