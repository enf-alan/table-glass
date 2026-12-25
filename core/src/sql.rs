//! The SQL engines behind one interface, and the object the app holds.

use std::future::Future;
use std::sync::Arc;
use std::time::{Duration, Instant};

use async_trait::async_trait;

use crate::config::ConnectionConfig;
use crate::engine::Engine;
use crate::error::{CoreError, Result};
use crate::log::{Log, StatementWatcher, quietly};
use crate::pg_objects::{self, SequenceInfo, TypeInfo};
use crate::sqlgen::{self, Dialect, Statement};
use crate::structure::{self, ItemOperation, StructureChange};
use crate::tunnel::Tunnel;
use crate::types::{
    ApplyResult, ColumnInfo, DatabaseInfo, DbObject, EditSet, Filter, ForeignKeyInfo, IndexInfo,
    Page, PageRequest, QueryRun, ResultSet, SchemaInfo, TableRef, TableStructure, TriggerInfo,
};
use crate::types::{ObjectKind, TableDetail, TableFacts, Value};

/// What every SQL engine can do. One value is one open connection.
#[async_trait]
pub(crate) trait SqlDriver: Send + Sync {
    fn dialect(&self) -> Dialect;

    /// Where the statements are told.
    fn log(&self) -> &Log;

    /// Reads text as this encoding instead of what the server converts to. SQLite has only UTF-8.
    async fn view_using(&self, _encoding: Option<&str>) -> Result<()> {
        Err(CoreError::not_supported(
            "The encoding cannot be chosen for this database.",
        ))
    }

    /// A short line such as "PostgreSQL 18.1".
    async fn server_version(&self) -> Result<String>;

    async fn list_databases(&self) -> Result<Vec<DatabaseInfo>>;
    async fn list_schemas(&self) -> Result<Vec<SchemaInfo>>;
    /// Tables, views, materialized views, functions and procedures.
    async fn list_objects(&self, schema: Option<String>) -> Result<Vec<DbObject>>;
    async fn table_structure(&self, table: &TableRef) -> Result<TableStructure>;

    /// Runs SQL as typed by the user: any number of statements. It stops at
    /// the first statement that fails and reports it in the result.
    async fn run(&self, sql: &str, max_rows: Option<u64>) -> QueryRun;

    /// One page of a table.
    async fn page(&self, request: &PageRequest) -> Result<ResultSet>;
    async fn count(&self, table: &TableRef, filters: &[Filter]) -> Result<u64>;

    /// Runs the statements in one transaction. Every statement must change
    /// exactly one row, or everything is rolled back. With `commit` false the
    /// transaction is rolled back at the end in any case.
    async fn apply(&self, statements: &[Statement], commit: bool) -> Result<Vec<u64>>;

    /// Stops the statement that is running now, if there is one.
    async fn cancel(&self) -> Result<()>;
    /// Asks the server for a sign of life. It must not wait for a statement that is running, and
    /// it must work inside a transaction that failed.
    async fn ping(&self) -> Result<()>;
    async fn close(&self);
}

/// An open connection to PostgreSQL, MySQL, MariaDB or SQLite.
#[derive(uniffi::Object)]
pub struct SqlConnection {
    engine: Engine,
    driver: Box<dyn SqlDriver>,
    /// Kept so the tunnel lives as long as the connection.
    _tunnel: Option<Tunnel>,
}

pub(crate) async fn open_driver(
    config: &ConnectionConfig,
) -> Result<(Box<dyn SqlDriver>, Option<Tunnel>)> {
    config.validate()?;
    let (config, tunnel) = crate::tunnel::through_tunnel(config).await?;
    let opened: Result<Box<dyn SqlDriver>> = match config.engine {
        Engine::Postgres => crate::postgres::PostgresDriver::connect(&config)
            .await
            .map(|d| Box::new(d) as Box<dyn SqlDriver>),
        Engine::Mysql | Engine::Mariadb => crate::mysql::MysqlDriver::connect(&config)
            .await
            .map(|d| Box::new(d) as Box<dyn SqlDriver>),
        Engine::Sqlite => crate::sqlite::SqliteDriver::connect(&config)
            .await
            .map(|d| Box::new(d) as Box<dyn SqlDriver>),
        other => Err(CoreError::invalid(format!(
            "{} is not a SQL database.",
            other.info().name
        ))),
    };
    let driver = crate::tunnel::name_target(&tunnel, opened)?;
    Ok((driver, tunnel))
}

/// Opens a connection to a SQL database.
#[uniffi::export(async_runtime = "tokio")]
pub async fn connect_sql(config: ConnectionConfig) -> Result<Arc<SqlConnection>> {
    let (driver, tunnel) = open_driver(&config).await?;
    Ok(Arc::new(SqlConnection {
        engine: config.engine,
        driver,
        _tunnel: tunnel,
    }))
}

/// A dead network does not say that it is dead: an answer that does not come is a lost connection.
pub(crate) async fn answered_in_time(ping: impl Future<Output = Result<()>>) -> Result<()> {
    tokio::time::timeout(Duration::from_secs(10), ping)
        .await
        .unwrap_or_else(|_| Err(CoreError::database("The server does not answer.")))
}

fn millis(started: Instant) -> f64 {
    started.elapsed().as_secs_f64() * 1000.0
}

#[uniffi::export(async_runtime = "tokio")]
impl SqlConnection {
    pub fn engine(&self) -> Engine {
        self.engine
    }

    /// A short line such as "PostgreSQL 18.1".
    pub async fn server_version(&self) -> Result<String> {
        self.driver.server_version().await
    }

    pub async fn list_databases(&self) -> Result<Vec<DatabaseInfo>> {
        self.driver.list_databases().await
    }

    /// The schemas of the current database. Empty for MySQL, MariaDB and
    /// SQLite, which have none.
    pub async fn list_schemas(&self) -> Result<Vec<SchemaInfo>> {
        self.driver.list_schemas().await
    }

    /// Tables, views, materialized views, functions and procedures of a
    /// schema (`None`: the current one).
    pub async fn list_objects(&self, schema: Option<String>) -> Result<Vec<DbObject>> {
        self.driver.list_objects(schema).await
    }

    /// Columns, indexes, foreign keys and triggers of a table or view.
    pub async fn table_structure(&self, table: TableRef) -> Result<TableStructure> {
        self.driver.table_structure(&table).await
    }

    pub async fn list_columns(&self, table: TableRef) -> Result<Vec<ColumnInfo>> {
        Ok(self.driver.table_structure(&table).await?.columns)
    }

    pub async fn list_indexes(&self, table: TableRef) -> Result<Vec<IndexInfo>> {
        Ok(self.driver.table_structure(&table).await?.indexes)
    }

    pub async fn list_foreign_keys(&self, table: TableRef) -> Result<Vec<ForeignKeyInfo>> {
        Ok(self.driver.table_structure(&table).await?.foreign_keys)
    }

    pub async fn list_triggers(&self, table: TableRef) -> Result<Vec<TriggerInfo>> {
        Ok(self.driver.table_structure(&table).await?.triggers)
    }

    /// Runs SQL as the user typed it. Each statement gets its own result.
    /// When a statement fails (or the query is cancelled) the results so far
    /// come back together with the failure. `max_rows` caps the rows kept per
    /// statement.
    pub async fn run_query(&self, sql: String, max_rows: Option<u64>) -> QueryRun {
        self.driver.run(&sql, max_rows).await
    }

    /// The same for a statement the app lists itself: the watcher is not told.
    pub async fn run_typed(&self, sql: String, max_rows: Option<u64>) -> QueryRun {
        quietly(self.driver.run(&sql, max_rows)).await
    }

    /// From now on every statement is told to `watcher`, also the ones the core sends on its own.
    /// Not told: `run_typed`, `apply_edits_typed` and signs of life.
    pub fn watch_statements(&self, watcher: Option<Arc<dyn StatementWatcher>>) {
        self.driver.log().watch(watcher);
    }

    /// Stops the query that is running on this connection. Safe to call when
    /// nothing is running.
    pub async fn cancel(&self) -> Result<()> {
        self.driver.cancel().await
    }

    /// One page of a table, filtered and sorted.
    pub async fn fetch_page(&self, request: PageRequest) -> Result<Page> {
        let started = Instant::now();
        let result = self.driver.page(&request).await?;
        Ok(Page {
            columns: result.columns,
            rows: result.rows,
            elapsed_ms: millis(started),
        })
    }

    /// Shows text as if it was kept in the given encoding (a name of MySQL or PostgreSQL), until
    /// `None` goes back to normal. The server then sends the bytes as they are stored.
    pub async fn view_using_encoding(&self, encoding: Option<String>) -> Result<()> {
        self.driver.view_using(encoding.as_deref()).await
    }

    /// How many rows of a table pass the filters.
    pub async fn count_rows(&self, table: TableRef, filters: Vec<Filter>) -> Result<u64> {
        self.driver.count(&table, &filters).await
    }

    /// Keeps the connection awake, and tells whether it is still there. A connection that is busy
    /// counts as there. A server that does not answer within ten seconds counts as gone.
    pub async fn ping(&self) -> Result<()> {
        answered_in_time(self.driver.ping()).await
    }

    /// How many rows the server believes a table has, from its statistics: quick, and not exact.
    /// `None` when it has no idea (SQLite, a view, a table that was never analyzed).
    pub async fn estimate_rows(&self, table: TableRef) -> Result<Option<u64>> {
        let dialect = self.driver.dialect();
        let text = |value: &str| {
            sqlgen::literal(
                dialect,
                &Value::Text {
                    value: value.into(),
                },
            )
        };
        let sql = match dialect {
            Dialect::Sqlite => return Ok(None),
            Dialect::Postgres => format!(
                "SELECT reltuples::bigint FROM pg_catalog.pg_class WHERE oid = to_regclass({}) AND relkind IN ('r', 'p', 'm') AND reltuples >= 0",
                text(&sqlgen::quote_table(dialect, &table))
            ),
            Dialect::Mysql => format!(
                "SELECT TABLE_ROWS FROM information_schema.TABLES WHERE TABLE_SCHEMA = {} AND TABLE_NAME = {} AND TABLE_ROWS IS NOT NULL",
                table
                    .schema
                    .as_deref()
                    .map(text)
                    .unwrap_or_else(|| "DATABASE()".into()),
                text(&table.name)
            ),
        };
        let rows = self.first_rows(&sql).await?;
        Ok(match rows.first().and_then(|r| r.first()) {
            Some(Value::Int { value }) => u64::try_from(*value).ok(),
            Some(Value::UInt { value }) => Some(*value),
            _ => None,
        })
    }

    /// The cipher of the TLS connection; empty when it is not encrypted.
    pub async fn tls_cipher(&self) -> Result<String> {
        let (sql, column) = match self.driver.dialect() {
            Dialect::Sqlite => return Ok(String::new()),
            Dialect::Postgres => (
                "SELECT cipher FROM pg_catalog.pg_stat_ssl WHERE pid = pg_backend_pid() AND ssl",
                0,
            ),
            Dialect::Mysql => ("SHOW SESSION STATUS LIKE 'Ssl_cipher'", 1),
        };
        let rows = self.first_rows(sql).await?;
        Ok(match rows.first().and_then(|r| r.get(column)) {
            Some(Value::Text { value }) => value.clone(),
            Some(Value::Bytes { value }) => String::from_utf8_lossy(value).into_owned(),
            _ => String::new(),
        })
    }

    /// The queries a page of a table comes from, with the values written in:
    /// the page itself, then the count of the rows that pass the filters.
    /// For showing to the user; nothing is run.
    pub fn preview_page(&self, request: PageRequest) -> Result<Vec<String>> {
        let dialect = self.driver.dialect();
        Ok(vec![
            sqlgen::page_query(dialect, &request, None)?.preview + ";",
            sqlgen::count_query(dialect, &request.table, &request.filters)?.preview + ";",
        ])
    }

    /// The SQL the edits turn into, one statement per edit, with the values
    /// written in. For showing to the user; nothing is run.
    pub fn preview_edits(&self, edits: EditSet) -> Result<Vec<String>> {
        Ok(sqlgen::edit_statements(self.driver.dialect(), &edits)?
            .into_iter()
            .map(|s| s.preview + ";")
            .collect())
    }

    /// Saves the edits in one transaction. If any edit fails, or does not
    /// change exactly one row, nothing is saved.
    pub async fn apply_edits(&self, edits: EditSet) -> Result<ApplyResult> {
        self.apply(edits, true).await
    }

    /// The same for a commit the app lists itself: the watcher is not told.
    pub async fn apply_edits_typed(&self, edits: EditSet) -> Result<ApplyResult> {
        quietly(self.apply(edits, true)).await
    }

    /// Runs the edits in a transaction and rolls it back: tells whether they
    /// would succeed without saving anything.
    pub async fn check_edits(&self, edits: EditSet) -> Result<ApplyResult> {
        self.apply(edits, false).await
    }

    /// The statements the structure changes turn into. Nothing is run.
    pub fn preview_structure(
        &self,
        table: TableRef,
        changes: Vec<StructureChange>,
    ) -> Result<Vec<String>> {
        Ok(
            structure::structure_statements(self.driver.dialect(), &table, &changes)?
                .into_iter()
                .map(|s| s + ";")
                .collect(),
        )
    }

    /// Makes the structure changes. On PostgreSQL and SQLite all of them are
    /// made or none; MySQL keeps the statements that ran before a failure,
    /// and the error says how many those were.
    pub async fn apply_structure(
        &self,
        table: TableRef,
        changes: Vec<StructureChange>,
    ) -> Result<()> {
        let statements = structure::structure_statements(self.driver.dialect(), &table, &changes)?;
        self.run_all(&statements).await
    }

    /// How a view, function or procedure is defined, as a statement that could
    /// be run again. Tables too on MySQL and SQLite, which keep their CREATE.
    pub async fn object_definition(&self, object: TableRef, kind: ObjectKind) -> Result<String> {
        let dialect = self.driver.dialect();
        let script = match kind {
            ObjectKind::Sequence => {
                let info = self.sequence(object.clone()).await?;
                Some(pg_objects::sequence_script(&object, &info))
            }
            ObjectKind::Type => {
                let info = self.user_type(object.clone()).await?;
                Some(pg_objects::type_script(&object, &info)?)
            }
            _ => None,
        };
        if let Some(script) = script {
            return Ok(script.join(";\n\n") + ";");
        }
        let (sql, column) = structure::definition_query(dialect, &object, kind)?;
        let run = self.driver.run(&sql, None).await;
        if let Some(failure) = run.failure {
            return Err(CoreError::database(failure.message));
        }
        let answers: Vec<String> = run
            .results
            .iter()
            .flat_map(|result| result.rows.iter())
            .filter_map(|row| match row.get(column) {
                Some(Value::Text { value }) => Some(value.clone()),
                Some(Value::Bytes { value }) => Some(String::from_utf8_lossy(value).into_owned()),
                _ => None,
            })
            .collect();
        let has_rows = run.results.iter().any(|result| !result.rows.is_empty());
        if answers.is_empty() && has_rows && dialect == Dialect::Mysql {
            // MySQL answers with an empty text when the user may not read the body.
            return Err(CoreError::database(format!(
                "The server does not show the definition of \"{}\" to this user. It shows it to the user who made it and to users with the SHOW_ROUTINE privilege.",
                object.name
            )));
        }
        if answers.is_empty() {
            return Err(CoreError::database(format!(
                "The database has no definition for \"{}\".",
                object.name
            )));
        }
        Ok(structure::definition_text(dialect, &object, kind, &answers))
    }

    /// One answer of a PostgreSQL catalog query.
    async fn catalog_rows(&self, sql: &str) -> Result<Vec<Vec<Value>>> {
        if self.engine != Engine::Postgres {
            return Err(CoreError::invalid(
                "Sequences and types are shown for PostgreSQL only.",
            ));
        }
        self.first_rows(sql).await
    }

    /// The rows of the first answer to a question of our own.
    async fn first_rows(&self, sql: &str) -> Result<Vec<Vec<Value>>> {
        let run = self.driver.run(sql, None).await;
        if let Some(failure) = run.failure {
            return Err(CoreError::database(failure.message));
        }
        Ok(run
            .results
            .into_iter()
            .next()
            .map(|r| r.rows)
            .unwrap_or_default())
    }

    /// A sequence of a PostgreSQL database.
    pub async fn sequence(&self, item: TableRef) -> Result<SequenceInfo> {
        let rows = self
            .catalog_rows(&pg_objects::sequence_query(&item))
            .await?;
        pg_objects::sequence_from(&item, &rows)
    }

    /// The statements that make a sequence (`from` is `None`) or change it. Nothing is run.
    pub fn preview_sequence(
        &self,
        schema: Option<String>,
        from: Option<SequenceInfo>,
        to: SequenceInfo,
    ) -> Result<Vec<String>> {
        let statements = pg_objects::sequence_changes(&schema, from.as_ref(), &to)?;
        Ok(statements.into_iter().map(|s| s + ";").collect())
    }

    /// Makes or changes a sequence, in one transaction.
    pub async fn save_sequence(
        &self,
        schema: Option<String>,
        from: Option<SequenceInfo>,
        to: SequenceInfo,
    ) -> Result<()> {
        self.run_all(&pg_objects::sequence_changes(&schema, from.as_ref(), &to)?)
            .await
    }

    /// A user defined type of a PostgreSQL database.
    pub async fn user_type(&self, item: TableRef) -> Result<TypeInfo> {
        let rows = self.catalog_rows(&pg_objects::type_query(&item)).await?;
        pg_objects::type_from(&item, &rows)
    }

    /// The statements that make a type (`from` is `None`) or change it. Nothing is run.
    pub fn preview_type(
        &self,
        schema: Option<String>,
        from: Option<TypeInfo>,
        to: TypeInfo,
    ) -> Result<Vec<String>> {
        let statements = pg_objects::type_changes(&schema, from.as_ref(), &to)?;
        Ok(statements.into_iter().map(|s| s + ";").collect())
    }

    /// Makes or changes a type, in one transaction.
    pub async fn save_type(
        &self,
        schema: Option<String>,
        from: Option<TypeInfo>,
        to: TypeInfo,
    ) -> Result<()> {
        self.run_all(&pg_objects::type_changes(&schema, from.as_ref(), &to)?)
            .await
    }

    /// How many rows the table has, how much room it takes and when it was made.
    pub async fn table_facts(&self, table: TableRef) -> Result<TableFacts> {
        let dialect = self.driver.dialect();
        let run = self
            .driver
            .run(&structure::facts_query(dialect, &table), None)
            .await;
        if let Some(failure) = run.failure {
            return Err(CoreError::database(failure.message));
        }
        let row = run.results.first().and_then(|r| r.rows.first());
        let number = |at: usize| match row.and_then(|r| r.get(at)) {
            Some(Value::Int { value }) => Some(*value),
            Some(Value::Text { value }) => value.parse().ok(),
            _ => None,
        };
        Ok(TableFacts {
            rows: number(0),
            rows_estimated: dialect != Dialect::Sqlite,
            size_bytes: number(1),
            created: match row.and_then(|r| r.get(2)) {
                Some(Value::Text { value }) => Some(value.clone()),
                _ => None,
            },
        })
    }

    /// What the server knows about a table or view, in the order to show it. Unknown and empty things are left out.
    pub async fn table_details(&self, table: TableRef) -> Result<Vec<TableDetail>> {
        let dialect = self.driver.dialect();
        let run = self
            .driver
            .run(&structure::details_query(dialect, &table), None)
            .await;
        if let Some(failure) = run.failure {
            return Err(CoreError::database(failure.message));
        }
        let Some(result) = run.results.first() else {
            return Ok(Vec::new());
        };
        let Some(row) = result.rows.first() else {
            return Err(CoreError::database(format!(
                "\"{}\" is not in this database any more.",
                table.name
            )));
        };
        Ok(result
            .columns
            .iter()
            .zip(row)
            .filter_map(|(column, value)| {
                let value = match value {
                    Value::Text { value } if !value.is_empty() => value.clone(),
                    Value::Int { value } => value.to_string(),
                    _ => return None,
                };
                Some(TableDetail {
                    key: column.name.clone(),
                    value,
                })
            })
            .collect())
    }

    /// The statements that would save this definition. Nothing is run.
    pub fn preview_definition(
        &self,
        object: TableRef,
        kind: ObjectKind,
        text: String,
        is_new: bool,
    ) -> Result<Vec<String>> {
        let save = structure::definition_save(
            self.driver.dialect(),
            &object,
            kind,
            &text,
            is_new,
            self.engine == Engine::Mariadb,
        )?;
        Ok(save
            .drop
            .into_iter()
            .chain(std::iter::once(save.create))
            .map(|s| s + ";")
            .collect())
    }

    /// Saves a definition: makes the item when `is_new`, else replaces it.
    /// Where the old item has to be dropped first and the new definition then
    /// fails, the old one is put back.
    pub async fn save_definition(
        &self,
        object: TableRef,
        kind: ObjectKind,
        text: String,
        is_new: bool,
    ) -> Result<()> {
        let save = structure::definition_save(
            self.driver.dialect(),
            &object,
            kind,
            &text,
            is_new,
            self.engine == Engine::Mariadb,
        )?;
        let Some(drop) = save.drop else {
            if self.driver.dialect() == Dialect::Sqlite {
                return self.save_sqlite_view(None, save.create, None).await;
            }
            let Err(first) = self.run_one(&save.create).await else {
                return Ok(());
            };
            // PostgreSQL replaces a view in place only while its columns stay as they
            // are. Then the view is dropped and made again, in one transaction, so a
            // definition that still fails leaves the old view.
            if self.engine == Engine::Postgres && kind == ObjectKind::View && !is_new {
                let drop = format!(
                    "DROP VIEW {}",
                    sqlgen::quote_table(self.driver.dialect(), &object)
                );
                if self.run_all(&[drop, save.create]).await.is_ok() {
                    return Ok(());
                }
            }
            return Err(first);
        };
        if self.driver.dialect() == Dialect::Sqlite {
            return self
                .save_sqlite_view(Some(drop), save.create, Some(object.name))
                .await;
        }
        if self.driver.dialect() != Dialect::Mysql {
            // One transaction: a definition that fails leaves the old item as it was.
            return self.run_all(&[drop, save.create]).await;
        }
        // MySQL cannot take a DROP back, so the old definition is kept to put it back by hand.
        let old = self
            .object_definition(object.clone(), kind)
            .await
            .map_err(|error| {
                CoreError::database(format!(
                    "\"{}\" was not changed: its present definition could not be read, so it could not be put back if the new one failed. {}",
                    object.name,
                    error.message()
                ))
            })?;
        self.run_one(&drop).await?;
        let Err(error) = self.run_one(&save.create).await else {
            return Ok(());
        };
        let old = old.trim().trim_end_matches(';').trim_end();
        Err(match self.run_one(old).await {
            Ok(()) => CoreError::database(format!(
                "{} The old definition was put back.",
                error.message()
            )),
            Err(restore) => CoreError::database(format!(
                "{} The old definition could NOT be put back ({}). \"{}\" is gone; its old definition was:\n{old}",
                error.message(),
                restore.message(),
                object.name
            )),
        })
    }

    /// The whole CREATE TRIGGER statement of one trigger of the table.
    pub async fn trigger_definition(&self, table: TableRef, name: String) -> Result<String> {
        let triggers = self.driver.table_structure(&table).await?.triggers;
        let Some(trigger) = triggers.iter().find(|t| t.name == name) else {
            return Err(CoreError::database(format!(
                "\"{}\" has no trigger named \"{name}\".",
                table.name
            )));
        };
        Ok(structure::trigger_statement(
            self.driver.dialect(),
            &table,
            trigger,
        ))
    }

    /// The statements `save_trigger` would run, as text. Nothing is run.
    pub fn preview_trigger(
        &self,
        table: TableRef,
        old_name: Option<String>,
        text: String,
    ) -> Result<Vec<String>> {
        let save =
            structure::trigger_save(self.driver.dialect(), &table, old_name.as_deref(), &text)?;
        Ok(save
            .drop
            .into_iter()
            .chain([save.create])
            .map(|s| s + ";")
            .collect())
    }

    /// Makes a trigger from its text, in place of `old_name` when that is given.
    /// A text the server refuses leaves the old trigger: PostgreSQL and SQLite
    /// take the drop back, and on MySQL the old trigger is made again.
    pub async fn save_trigger(
        &self,
        table: TableRef,
        old_name: Option<String>,
        text: String,
    ) -> Result<()> {
        let dialect = self.driver.dialect();
        let save = structure::trigger_save(dialect, &table, old_name.as_deref(), &text)?;
        let (Some(drop), Some(old_name)) = (save.drop, old_name) else {
            return self.run_one(&save.create).await;
        };
        if dialect != Dialect::Mysql {
            return self.run_all(&[drop, save.create]).await;
        }
        let old = self
            .trigger_definition(table.clone(), old_name.clone())
            .await
            .map_err(|error| {
                CoreError::database(format!(
                    "\"{old_name}\" was not changed: its present text could not be read, so it could not be put back if the new one failed. {}",
                    error.message()
                ))
            })?;
        self.run_one(&drop).await?;
        let Err(error) = self.run_one(&save.create).await else {
            return Ok(());
        };
        Err(match self.run_one(&old).await {
            Ok(()) => {
                CoreError::database(format!("{} The old trigger was put back.", error.message()))
            }
            Err(restore) => CoreError::database(format!(
                "{} The old trigger could NOT be put back ({}). \"{old_name}\" is gone; its text was:\n{old}",
                error.message(),
                restore.message()
            )),
        })
    }

    pub fn preview_trigger_drop(&self, table: TableRef, name: String) -> String {
        structure::trigger_drop(self.driver.dialect(), &table, &name) + ";"
    }

    pub async fn drop_trigger(&self, table: TableRef, name: String) -> Result<()> {
        self.run_one(&structure::trigger_drop(
            self.driver.dialect(),
            &table,
            &name,
        ))
        .await
    }

    /// SQLite takes a view over a table or column that is not there, and such a view
    /// then makes other changes to the file fail. So the views this save made are
    /// read once inside the transaction, and the save is taken back when one cannot be.
    async fn save_sqlite_view(
        &self,
        drop: Option<String>,
        create: String,
        own: Option<String>,
    ) -> Result<()> {
        // The right to write is taken at the start: SQLite does not wait for another
        // writer when a transaction that began with reading goes on to write.
        self.run_one("BEGIN IMMEDIATE").await?;
        let made = async {
            let before = self.sqlite_view_names().await?;
            if let Some(drop) = &drop {
                self.run_one(drop).await?;
            }
            self.run_one(&create).await?;
            for name in self.sqlite_view_names().await? {
                // Only what this save made: the other views are not its business.
                if before.contains(&name) && own.as_ref() != Some(&name) {
                    continue;
                }
                let read = format!("SELECT * FROM \"{}\" LIMIT 0", name.replace('"', "\"\""));
                let run = self.run_query(read, None).await;
                if let Some(failure) = run.failure {
                    return Err(CoreError::database(failure.message));
                }
            }
            Ok(())
        }
        .await;
        match made {
            Ok(()) => self.run_one("COMMIT").await,
            Err(error) => {
                let _ = self.run_one("ROLLBACK").await;
                Err(error)
            }
        }
    }

    async fn sqlite_view_names(&self) -> Result<Vec<String>> {
        let run = self
            .run_query(
                "SELECT name FROM sqlite_master WHERE type = 'view'".to_string(),
                None,
            )
            .await;
        if let Some(failure) = run.failure {
            return Err(CoreError::database(failure.message));
        }
        Ok(run
            .results
            .iter()
            .flat_map(|result| result.rows.iter())
            .filter_map(|row| match row.first() {
                Some(Value::Text { value }) => Some(value.clone()),
                _ => None,
            })
            .collect())
    }

    /// The statements that drop, empty or copy the items. Nothing is run.
    pub fn preview_item_operations(&self, operations: Vec<ItemOperation>) -> Result<Vec<String>> {
        Ok(
            structure::item_statements(self.driver.dialect(), &operations)?
                .into_iter()
                .map(|s| s + ";")
                .collect(),
        )
    }

    /// Drops, empties or copies the items, with the same all-or-none rule as
    /// `apply_structure`.
    pub async fn apply_item_operations(&self, operations: Vec<ItemOperation>) -> Result<()> {
        let statements = structure::item_statements(self.driver.dialect(), &operations)?;
        self.run_all(&statements).await
    }

    /// Closes the connection. The object cannot be used afterwards.
    pub async fn disconnect(&self) {
        self.driver.close().await;
    }
}

impl SqlConnection {
    /// Runs the statements: in one transaction where the engine can take
    /// structure changes back, one by one on MySQL.
    async fn run_all(&self, statements: &[String]) -> Result<()> {
        if statements.is_empty() {
            return Ok(());
        }
        let in_transaction = self.driver.dialect() != Dialect::Mysql;
        if in_transaction {
            self.run_one(if self.driver.dialect() == Dialect::Sqlite {
                "BEGIN IMMEDIATE"
            } else {
                "BEGIN"
            })
            .await?;
        }
        for (index, statement) in statements.iter().enumerate() {
            if let Err(error) = self.run_one(statement).await {
                if in_transaction {
                    let _ = self.run_one("ROLLBACK").await;
                    return Err(error);
                }
                // The checks are switched on again whatever happened.
                if statements.iter().any(|s| s == "SET FOREIGN_KEY_CHECKS = 0") {
                    let _ = self.run_one("SET FOREIGN_KEY_CHECKS = 1").await;
                }
                return Err(if index == 0 {
                    error
                } else {
                    CoreError::database(format!(
                        "{} The first {index} of {} statements were already run; MySQL cannot take them back.",
                        error.message(),
                        statements.len()
                    ))
                });
            }
        }
        if in_transaction {
            self.run_one("COMMIT").await?;
        }
        Ok(())
    }

    /// Runs one statement and gives its failure as an error.
    async fn run_one(&self, sql: &str) -> Result<()> {
        match self.driver.run(sql, Some(1)).await.failure {
            Some(failure) => Err(CoreError::database(failure.message)),
            None => Ok(()),
        }
    }

    async fn apply(&self, edits: EditSet, commit: bool) -> Result<ApplyResult> {
        let started = Instant::now();
        let statements = sqlgen::edit_statements(self.driver.dialect(), &edits)?;
        let rows_affected = self.driver.apply(&statements, commit).await?;
        Ok(ApplyResult {
            rows_affected,
            elapsed_ms: millis(started),
        })
    }
}

/// Helpers shared by the engines while they build a `QueryRun`.
pub(crate) mod run {
    use super::*;
    use crate::types::{QueryFailure, StatementResult};

    pub struct Collector {
        started: Instant,
        statement_started: Instant,
        pub results: Vec<StatementResult>,
    }

    impl Collector {
        pub fn new() -> Self {
            let now = Instant::now();
            Collector {
                started: now,
                statement_started: now,
                results: Vec::new(),
            }
        }

        /// Marks the start of the next statement, for its elapsed time.
        pub fn start_statement(&mut self) {
            self.statement_started = Instant::now();
        }

        pub fn push(&mut self, mut result: StatementResult) {
            result.elapsed_ms = millis(self.statement_started);
            self.results.push(result);
            self.statement_started = Instant::now();
        }

        pub fn finish(self, error: Option<(usize, CoreError)>) -> QueryRun {
            QueryRun {
                elapsed_ms: millis(self.started),
                failure: error.map(|(index, e)| QueryFailure {
                    message: e.message().to_string(),
                    statement_index: index as u32,
                    cancelled: e.is_cancelled(),
                }),
                results: self.results,
            }
        }
    }

    pub fn rows_result(
        columns: Vec<crate::types::ColumnMeta>,
        rows: Vec<Vec<crate::types::Value>>,
        truncated: bool,
    ) -> StatementResult {
        StatementResult {
            columns,
            rows,
            rows_affected: None,
            truncated,
            elapsed_ms: 0.0,
        }
    }

    pub fn affected_result(affected: u64) -> StatementResult {
        StatementResult {
            columns: Vec::new(),
            rows: Vec::new(),
            rows_affected: Some(affected),
            truncated: false,
            elapsed_ms: 0.0,
        }
    }
}
