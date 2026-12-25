//! Shared by the integration tests: where the test databases are, how to
//! skip when one is not running, and the checks that are the same for every
//! SQL engine.
//!
//! The servers are the ones `scripts/testdb/up.sh` starts; the addresses come
//! from the same variables as `scripts/testdb/env.sh`, with the same defaults.
//! The seeded tables are shared with other people's tests, so nothing here
//! changes them for good: edits to seeded tables are rolled back, and tables
//! the tests need to change are temporary ones.
#![allow(dead_code)]

use std::sync::Arc;
use std::time::{Duration, Instant};

use tableglass_core::*;

pub fn env(name: &str, default: &str) -> String {
    std::env::var(name)
        .ok()
        .filter(|v| !v.is_empty())
        .unwrap_or_else(|| default.to_string())
}

pub fn user() -> String {
    env("TG_TEST_USER", "tableglass")
}
pub fn password() -> String {
    env("TG_TEST_PASSWORD", "tableglass-test")
}
pub fn database() -> String {
    env("TG_TEST_DATABASE", "tableglass")
}

/// The configuration of a test server, from `TG_TEST_<NAME>_HOST` and `_PORT`.
pub fn server_config(engine: Engine, name: &str, default_port: u16) -> ConnectionConfig {
    let mut config = default_connection_config(engine);
    config.host = env(&format!("TG_TEST_{name}_HOST"), "127.0.0.1");
    config.port = Some(
        env(&format!("TG_TEST_{name}_PORT"), &default_port.to_string())
            .parse()
            .expect("port"),
    );
    config.user = user();
    config.password = Some(password());
    config.database = database();
    config.tls = TlsMode::Disabled;
    config.connect_timeout_secs = 5;
    config
}

/// `true` when the server answers. When it does not, says so and returns
/// `false`, so the test can return early; with `TG_TEST_REQUIRE_SERVERS=1`
/// (CI) a missing server fails the test instead.
pub async fn available(what: &str, config: &ConnectionConfig) -> bool {
    let address = format!("{}:{}", config.host, config.port.unwrap_or(0));
    let up = matches!(
        tokio::time::timeout(
            Duration::from_secs(2),
            tokio::net::TcpStream::connect(&address)
        )
        .await,
        Ok(Ok(_))
    );
    if !up {
        skip(&format!(
            "{what} test server is not reachable at {address} (start it with scripts/testdb/up.sh)"
        ));
    }
    up
}

pub fn skip(why: &str) {
    if std::env::var("TG_TEST_REQUIRE_SERVERS").is_ok_and(|v| v == "1") {
        panic!("{why}, and TG_TEST_REQUIRE_SERVERS=1");
    }
    eprintln!("SKIPPED: {why}");
}

/// A port on this machine where nothing listens.
pub async fn closed_port() -> u16 {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    listener.local_addr().unwrap().port()
}

// ------------------------------------------------------------ small helpers

pub fn text(s: &str) -> Value {
    Value::Text {
        value: s.to_string(),
    }
}
pub fn int(i: i64) -> Value {
    Value::Int { value: i }
}
pub fn cell(column: &str, value: Value) -> CellValue {
    CellValue {
        column: column.to_string(),
        value,
    }
}
pub fn filter(column: &str, operator: FilterOperator, values: Vec<Value>) -> Filter {
    Filter {
        column: column.to_string(),
        operator,
        values,
        raw_sql: None,
        any_of: Vec::new(),
        or_previous: false,
    }
}
pub fn sort(column: &str, descending: bool) -> Sort {
    Sort {
        column: column.to_string(),
        descending,
    }
}
pub fn page_of(
    table: TableRef,
    filters: Vec<Filter>,
    sorts: Vec<Sort>,
    limit: u32,
    offset: u64,
) -> PageRequest {
    PageRequest {
        table,
        filters,
        sorts,
        limit,
        offset,
    }
}

/// A cell as a number, whatever numeric case the engine used.
pub fn number(value: &Value) -> f64 {
    match value {
        Value::Int { value } => *value as f64,
        Value::UInt { value } => *value as f64,
        Value::Float { value } => *value,
        Value::Decimal { value } => value.parse().expect("decimal"),
        Value::Bool { value } => f64::from(u8::from(*value)),
        other => panic!("not a number: {other:?}"),
    }
}

/// A cell as text, whatever text-like case the engine used.
pub fn string(value: &Value) -> String {
    value
        .as_text()
        .unwrap_or_else(|| panic!("NULL where text was expected"))
}

pub fn column_index(columns: &[ColumnMeta], name: &str) -> usize {
    columns
        .iter()
        .position(|c| c.name == name)
        .unwrap_or_else(|| panic!("no column {name} in {columns:?}"))
}

/// Runs SQL that must succeed and returns its results.
pub async fn run_ok(conn: &SqlConnection, sql: &str) -> Vec<StatementResult> {
    let run = conn.run_query(sql.to_string(), None).await;
    assert!(run.failure.is_none(), "{sql}\nfailed: {:?}", run.failure);
    run.results
}

pub async fn scalar(conn: &SqlConnection, sql: &str) -> Value {
    let results = run_ok(conn, sql).await;
    results
        .last()
        .and_then(|r| r.rows.first())
        .and_then(|r| r.first())
        .cloned()
        .unwrap_or_else(|| panic!("{sql} returned no value"))
}

// ------------------------------------------------- the same on every engine

/// What differs between the SQL engines, as far as the shared checks care.
pub struct Flavor {
    pub name: &'static str,
    pub config: ConnectionConfig,
    /// The schema the seeded tables are in, when the engine needs it named.
    pub schema: Option<&'static str>,
    /// The fourth column of "Weird Table" (it has the engine's own quote in it).
    pub weird_column: &'static str,
    /// `CREATE <this> TABLE` makes a table that lives only in this connection.
    pub temp_keyword: &'static str,
    /// The schema temporary tables are in, when they need it named.
    pub temp_schema: Option<&'static str>,
    /// A statement that runs for a long time and returns one row.
    pub slow_sql: &'static str,
    /// A type for an auto-numbered primary key column.
    pub serial: &'static str,
}

impl Flavor {
    pub fn table(&self, name: &str) -> TableRef {
        TableRef {
            schema: self.schema.map(str::to_string),
            name: name.to_string(),
        }
    }
    pub fn temp_table(&self, name: &str) -> TableRef {
        TableRef {
            schema: self.temp_schema.map(str::to_string),
            name: name.to_string(),
        }
    }
    pub async fn connect(&self) -> Arc<SqlConnection> {
        connect_sql(self.config.clone())
            .await
            .unwrap_or_else(|e| panic!("could not connect to {}: {e:?}", self.name))
    }
}

pub async fn check_test_connection(f: &Flavor) {
    let line = test_connection(f.config.clone(), None).await.unwrap();
    let (name, version) = line.split_once(' ').expect("name and version");
    assert_eq!(name, f.name, "{line}");
    assert!(
        version.split('.').count() >= 2 && version.chars().all(|c| c.is_ascii_digit() || c == '.'),
        "{line}"
    );
    let conn = f.connect().await;
    assert_eq!(conn.server_version().await.unwrap(), line);
    assert_eq!(conn.engine(), f.config.engine);
    conn.disconnect().await;
    // After disconnect the connection says so instead of hanging.
    let run = conn.run_query("SELECT 1".into(), None).await;
    assert!(run.failure.is_some());
}

pub async fn check_wrong_password(f: &Flavor) {
    let mut config = f.config.clone();
    config.password = Some("not the password".into());
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(error.message().contains(f.name), "{error:?}");
    assert!(error.message().contains("password"), "{error:?}");
}

pub async fn check_unreachable_host(f: &Flavor) {
    let mut config = f.config.clone();
    config.port = Some(closed_port().await);
    let started = Instant::now();
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
    assert!(
        error
            .message()
            .contains(&format!("{}:{}", config.host, config.port.unwrap())),
        "the message should name the address: {error:?}"
    );
    assert!(started.elapsed() < Duration::from_secs(10));
}

pub async fn check_unknown_database(f: &Flavor) {
    let mut config = f.config.clone();
    config.database = "no_such_database".into();
    let error = test_connection(config, None).await.unwrap_err();
    assert!(
        matches!(error, CoreError::UnknownDatabase { .. }),
        "{error:?}"
    );
    assert!(error.message().contains("no_such_database"), "{error:?}");
}

pub async fn check_empty_table(f: &Flavor) {
    let conn = f.connect().await;
    let table = f.table("empty_table");
    let page = conn
        .fetch_page(page_of(
            table.clone(),
            vec![],
            vec![sort("id", false)],
            50,
            0,
        ))
        .await
        .unwrap();
    assert!(page.rows.is_empty());
    assert_eq!(
        page.columns
            .iter()
            .map(|c| c.name.as_str())
            .collect::<Vec<_>>(),
        ["id", "name", "note"]
    );
    assert_eq!(conn.count_rows(table.clone(), vec![]).await.unwrap(), 0);

    let columns = conn.list_columns(table.clone()).await.unwrap();
    assert_eq!(columns.len(), 3);
    assert!(columns[0].is_primary_key && columns[0].is_auto_increment);
    assert!(!columns[1].nullable && !columns[1].is_primary_key);
    assert!(columns[2].nullable);
    assert!(
        columns[2]
            .default_value
            .as_deref()
            .unwrap_or("")
            .contains("default note"),
        "{:?}",
        columns[2]
    );

    let results = run_ok(&conn, "SELECT * FROM empty_table").await;
    assert_eq!(results.len(), 1);
    assert_eq!(results[0].columns.len(), 3);
    assert!(results[0].rows.is_empty());
    assert_eq!(results[0].rows_affected, None);
}

pub async fn check_no_primary_key(f: &Flavor) {
    let conn = f.connect().await;
    let table = f.table("no_primary_key");
    let columns = conn.list_columns(table.clone()).await.unwrap();
    assert!(columns.iter().all(|c| !c.is_primary_key));

    let page = conn
        .fetch_page(page_of(table.clone(), vec![], vec![], 50, 0))
        .await
        .unwrap();
    assert_eq!(page.rows.len(), 4);
    let nulls = page
        .rows
        .iter()
        .filter(|r| r[0].is_null() && r[1].is_null())
        .count();
    assert_eq!(nulls, 1, "one row is all NULL");

    // Two rows are identical. Changing "one of them" must change exactly one,
    // and so must deleting the all-NULL row.
    let edits = EditSet {
        table: table.clone(),
        key_is_primary: false,
        edits: vec![
            RowEdit::Update {
                key: vec![cell("label", text("same")), cell("amount", int(1))],
                changes: vec![cell("amount", int(99))],
            },
            RowEdit::Delete {
                key: vec![cell("label", Value::Null), cell("amount", Value::Null)],
            },
        ],
    };
    let preview = conn.preview_edits(edits.clone()).unwrap();
    assert_eq!(preview.len(), 2);
    assert!(
        preview[0].starts_with("UPDATE ") && preview[0].contains("'same'"),
        "{preview:?}"
    );
    assert!(preview[1].starts_with("DELETE FROM "), "{preview:?}");
    let applied = conn.check_edits(edits).await.unwrap();
    assert_eq!(applied.rows_affected, vec![1, 1]);

    // check_edits rolled back: the table is as it was.
    assert_eq!(conn.count_rows(table.clone(), vec![]).await.unwrap(), 4);
    let same = vec![
        filter("label", FilterOperator::Equal, vec![text("same")]),
        filter("amount", FilterOperator::Equal, vec![int(1)]),
    ];
    assert_eq!(conn.count_rows(table.clone(), same).await.unwrap(), 2);

    // A key that matches no row is an error, not a silent nothing.
    let missing = EditSet {
        table,
        key_is_primary: false,
        edits: vec![RowEdit::Delete {
            key: vec![cell("label", text("nobody")), cell("amount", int(1))],
        }],
    };
    let error = conn.check_edits(missing).await.unwrap_err();
    assert!(error.message().contains("matched no row"), "{error:?}");
}

pub async fn check_weird_table(f: &Flavor) {
    let conn = f.connect().await;
    let table = f.table("Weird Table");
    let names: Vec<String> = conn
        .list_columns(table.clone())
        .await
        .unwrap()
        .into_iter()
        .map(|c| c.name)
        .collect();
    assert_eq!(names, ["Id", "Column With Space", "select", f.weird_column]);

    let page = conn
        .fetch_page(page_of(
            table.clone(),
            vec![
                filter(
                    "Column With Space",
                    FilterOperator::Equal,
                    vec![text("spaces")],
                ),
                filter("select", FilterOperator::Like, vec![text("reserved%")]),
                filter(f.weird_column, FilterOperator::IsNotNull, vec![]),
            ],
            vec![sort("select", true), sort("Id", false)],
            10,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(page.rows.len(), 1);
    assert_eq!(number(&page.rows[0][0]), 1.0);
    assert_eq!(page.columns[3].name, f.weird_column);

    let nulls = conn
        .count_rows(
            table.clone(),
            vec![filter(f.weird_column, FilterOperator::IsNull, vec![])],
        )
        .await
        .unwrap();
    assert_eq!(nulls, 1);

    let edits = EditSet {
        table: table.clone(),
        key_is_primary: true,
        edits: vec![
            RowEdit::Update {
                key: vec![cell("Id", int(2))],
                changes: vec![
                    cell("Column With Space", text("it's \"quoted\" \\ here")),
                    cell(f.weird_column, text("x")),
                ],
            },
            RowEdit::Insert {
                values: vec![cell("Id", int(3)), cell("select", text("new"))],
            },
            RowEdit::Delete {
                key: vec![cell("Id", int(1))],
            },
        ],
    };
    assert_eq!(
        conn.check_edits(edits).await.unwrap().rows_affected,
        vec![1, 1, 1]
    );
    assert_eq!(
        conn.count_rows(table, vec![]).await.unwrap(),
        2,
        "rolled back"
    );

    let structure = conn.table_structure(f.table("Weird Table")).await.unwrap();
    assert!(structure.columns[0].is_primary_key);
}

pub async fn check_unicode(f: &Flavor) {
    let conn = f.connect().await;
    let customers = f.table("customers");

    // Unicode values in the seeded data, found by a bound parameter.
    let page = conn
        .fetch_page(page_of(
            customers.clone(),
            vec![filter(
                "name",
                FilterOperator::Equal,
                vec![text("山田太郎")],
            )],
            vec![],
            10,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(page.rows.len(), 1);
    let notes = column_index(&page.columns, "notes");
    assert_eq!(string(&page.rows[0][notes]), "日本語のメモ");

    let page = conn
        .fetch_page(page_of(
            customers.clone(),
            vec![filter("name", FilterOperator::Contains, vec![text("ë M")])],
            vec![],
            10,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(page.rows.len(), 1, "Zoë Müller");

    // Quotes, a newline and a tab come back as they went in.
    let page = conn
        .fetch_page(page_of(
            customers.clone(),
            vec![filter("id", FilterOperator::In, vec![int(4), int(5)])],
            vec![sort("id", false)],
            10,
            0,
        ))
        .await
        .unwrap();
    let name = column_index(&page.columns, "name");
    assert_eq!(string(&page.rows[0][name]), "Seán O'Brien");
    assert_eq!(string(&page.rows[1][name]), "Émile \"Quote\" Dupont");
    assert_eq!(string(&page.rows[1][notes]), "Line one\nLine two\tTab");

    // Unicode table and column names, in a table of our own.
    let table = f.temp_table("tg_tëst_表");
    let quoted = sqlgen_quote(f, &table.name);
    let col_a = sqlgen_quote(f, "名前");
    let col_b = sqlgen_quote(f, "größe €");
    run_ok(
        &conn,
        &format!(
            "CREATE {} TABLE {quoted} (id INTEGER PRIMARY KEY, {col_a} VARCHAR(50), {col_b} INTEGER)",
            f.temp_keyword
        ),
    )
    .await;
    let edits = EditSet {
        table: table.clone(),
        key_is_primary: true,
        edits: vec![
            RowEdit::Insert {
                values: vec![
                    cell("id", int(1)),
                    cell("名前", text("日本 🙂")),
                    cell("größe €", int(7)),
                ],
            },
            RowEdit::Insert {
                values: vec![
                    cell("id", int(2)),
                    cell("名前", text("")),
                    cell("größe €", Value::Null),
                ],
            },
            RowEdit::Update {
                key: vec![cell("id", int(1))],
                changes: vec![cell("größe €", int(8))],
            },
        ],
    };
    assert_eq!(
        conn.apply_edits(edits).await.unwrap().rows_affected,
        vec![1, 1, 1]
    );
    let page = conn
        .fetch_page(page_of(
            table.clone(),
            vec![filter(
                "名前",
                FilterOperator::NotEqual,
                vec![text("nobody")],
            )],
            vec![sort("größe €", true), sort("id", false)],
            10,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(
        page.columns
            .iter()
            .map(|c| c.name.as_str())
            .collect::<Vec<_>>(),
        ["id", "名前", "größe €"]
    );
    assert_eq!(page.rows.len(), 2);
    let first = page.rows.iter().find(|r| number(&r[0]) == 1.0).unwrap();
    assert_eq!(string(&first[1]), "日本 🙂");
    assert_eq!(number(&first[2]), 8.0);
    // An empty text is not NULL, and NULL is not an empty text.
    let second = page.rows.iter().find(|r| number(&r[0]) == 2.0).unwrap();
    assert_eq!(second[1], text(""));
    assert_eq!(second[2], Value::Null);

    let results = run_ok(
        &conn,
        &format!(
            "SELECT {col_a} AS {} FROM {quoted} WHERE id = 1",
            sqlgen_quote(f, "näme ✓")
        ),
    )
    .await;
    assert_eq!(results[0].columns[0].name, "näme ✓");
    assert_eq!(string(&results[0].rows[0][0]), "日本 🙂");
    run_ok(&conn, &format!("DROP TABLE {quoted}")).await;
}

fn sqlgen_quote(f: &Flavor, name: &str) -> String {
    if f.weird_column.contains('`') {
        format!("`{}`", name.replace('`', "``"))
    } else {
        format!("\"{}\"", name.replace('"', "\"\""))
    }
}

pub async fn check_big_table(f: &Flavor) {
    let conn = f.connect().await;
    let table = f.table("big_table");
    assert_eq!(
        conn.count_rows(table.clone(), vec![]).await.unwrap(),
        1_000_000
    );

    // The first page and the last, short one.
    let page = conn
        .fetch_page(page_of(
            table.clone(),
            vec![],
            vec![sort("id", false)],
            100,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(page.rows.len(), 100);
    assert_eq!(number(&page.rows[0][0]), 1.0);
    assert_eq!(number(&page.rows[99][0]), 100.0);
    assert_eq!(
        page.columns
            .iter()
            .map(|c| c.name.as_str())
            .collect::<Vec<_>>(),
        ["id", "group_id", "amount", "label", "created_at"]
    );
    assert_eq!(number(&page.rows[1][2]), 3.0);
    assert_eq!(string(&page.rows[1][3]), "row 2");
    assert!(string(&page.rows[1][4]).starts_with("2026-01-01 00:00:02"));

    let page = conn
        .fetch_page(page_of(
            table.clone(),
            vec![],
            vec![sort("id", false)],
            100,
            999_950,
        ))
        .await
        .unwrap();
    assert_eq!(page.rows.len(), 50);
    assert_eq!(number(&page.rows[49][0]), 1_000_000.0);

    // Past the end: no rows, no error.
    let page = conn
        .fetch_page(page_of(
            table.clone(),
            vec![],
            vec![sort("id", false)],
            100,
            2_000_000,
        ))
        .await
        .unwrap();
    assert!(page.rows.is_empty());
    assert_eq!(page.columns.len(), 5);

    // Filters, with every value as a parameter.
    let group = vec![filter("group_id", FilterOperator::Equal, vec![int(7)])];
    assert_eq!(
        conn.count_rows(table.clone(), group.clone()).await.unwrap(),
        1000
    );
    let page = conn
        .fetch_page(page_of(
            table.clone(),
            group.clone(),
            vec![sort("id", true)],
            3,
            1,
        ))
        .await
        .unwrap();
    assert_eq!(
        page.rows.iter().map(|r| number(&r[0])).collect::<Vec<_>>(),
        [998_007.0, 997_007.0, 996_007.0]
    );

    let cases: Vec<(Vec<Filter>, u64)> = vec![
        (
            vec![filter(
                "id",
                FilterOperator::Between,
                vec![int(10), int(19)],
            )],
            10,
        ),
        (
            vec![filter(
                "id",
                FilterOperator::In,
                vec![int(1), int(500_000), int(1_000_000), int(0)],
            )],
            3,
        ),
        (
            vec![
                filter("id", FilterOperator::NotIn, vec![int(1), int(2)]),
                filter("id", FilterOperator::LessOrEqual, vec![int(10)]),
            ],
            8,
        ),
        (
            vec![filter(
                "label",
                FilterOperator::Like,
                vec![text("row 99999%")],
            )],
            11,
        ),
        (
            vec![filter(
                "label",
                FilterOperator::Contains,
                vec![text("99999")],
            )],
            19,
        ),
        (
            vec![filter("id", FilterOperator::Like, vec![text("99999_")])],
            10,
        ),
        (
            vec![
                filter("label", FilterOperator::Equal, vec![text("row 123456")]),
                filter("group_id", FilterOperator::NotEqual, vec![int(0)]),
            ],
            1,
        ),
        (
            vec![
                filter("id", FilterOperator::Greater, vec![int(999_990)]),
                filter(
                    "amount",
                    FilterOperator::Less,
                    vec![Value::Decimal {
                        value: "1499997.00".into(),
                    }],
                ),
            ],
            7,
        ),
        (
            vec![filter(
                "id",
                FilterOperator::GreaterOrEqual,
                vec![int(999_999)],
            )],
            2,
        ),
        (vec![filter("label", FilterOperator::IsNull, vec![])], 0),
        (
            vec![Filter {
                column: String::new(),
                operator: FilterOperator::RawSql,
                values: vec![],
                raw_sql: Some("id % 250000 = 0 OR id = 1".into()),
                any_of: Vec::new(),
                or_previous: false,
            }],
            5,
        ),
        (
            vec![filter(
                "created_at",
                FilterOperator::Less,
                vec![text("2026-01-01 00:01:00")],
            )],
            59,
        ),
        (vec![filter("label", FilterOperator::In, vec![])], 0),
    ];
    for (filters, expected) in cases {
        let found = conn
            .count_rows(table.clone(), filters.clone())
            .await
            .unwrap();
        assert_eq!(found, expected, "{filters:?}");
        let page = conn
            .fetch_page(page_of(
                table.clone(),
                filters.clone(),
                vec![sort("id", false)],
                30,
                0,
            ))
            .await
            .unwrap();
        assert_eq!(page.rows.len() as u64, expected.min(30), "{filters:?}");
    }

    // A value that would be dangerous if it were pasted into the SQL.
    let hostile = vec![filter(
        "label",
        FilterOperator::Equal,
        vec![text("x' OR '1'='1")],
    )];
    assert_eq!(conn.count_rows(table.clone(), hostile).await.unwrap(), 0);

    // A filter that makes no sense is refused before anything is sent.
    let error = conn
        .count_rows(
            table.clone(),
            vec![filter("id", FilterOperator::Between, vec![int(1)])],
        )
        .await
        .unwrap_err();
    assert!(matches!(error, CoreError::InvalidInput { .. }), "{error:?}");

    // A column that does not exist is the server's error, passed on.
    let error = conn
        .fetch_page(page_of(
            table,
            vec![filter(
                "no_such_column",
                FilterOperator::Equal,
                vec![int(1)],
            )],
            vec![],
            1,
            0,
        ))
        .await
        .unwrap_err();
    assert!(matches!(error, CoreError::Database { .. }), "{error:?}");
    assert!(error.message().contains("no_such_column"), "{error:?}");
}

pub async fn check_cancel(f: &Flavor) {
    let conn = f.connect().await;
    let runner = Arc::clone(&conn);
    let sql = f.slow_sql.to_string();
    let started = Instant::now();
    let running = tokio::spawn(async move { runner.run_query(sql, None).await });
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert!(!running.is_finished(), "the slow query ended on its own");
    conn.cancel().await.unwrap();
    let run = tokio::time::timeout(Duration::from_secs(15), running)
        .await
        .expect("the query did not stop after cancel")
        .unwrap();
    assert!(started.elapsed() < Duration::from_secs(15));
    let failure = run.failure.expect("a cancelled query reports a failure");
    assert!(failure.cancelled, "{failure:?}");
    assert_eq!(failure.statement_index, 0);
    assert_eq!(failure.message, "The query was cancelled.");

    // The connection is still good, and cancel with nothing running is harmless.
    assert_eq!(number(&scalar(&conn, "SELECT 41 + 1").await), 42.0);
    conn.cancel().await.unwrap();
    assert_eq!(number(&scalar(&conn, "SELECT 1").await), 1.0);
}

/// A ping does not wait for a running statement, works between and after statements, and tells
/// when the server has hung up. `kill` ends the connection it is given the number of.
#[allow(dead_code)]
pub async fn check_ping(f: &Flavor, own_number: &str, kill: impl Fn(String) -> String) {
    let conn = f.connect().await;
    conn.ping().await.unwrap();
    let runner = Arc::clone(&conn);
    let slow_sql = f.slow_sql.to_string();
    let slow = tokio::spawn(async move { runner.run_query(slow_sql, None).await });
    tokio::time::sleep(Duration::from_millis(500)).await;
    let started = Instant::now();
    conn.ping().await.unwrap();
    assert!(
        started.elapsed() < Duration::from_secs(1),
        "the ping waited for the statement"
    );
    conn.cancel().await.unwrap();
    let _ = slow.await.unwrap();
    // A failed statement inside a transaction does not count as a lost connection.
    conn.run_query("BEGIN; SELECT * FROM tg_no_such_table".into(), None)
        .await;
    conn.ping().await.unwrap();
    conn.run_query("ROLLBACK".into(), None).await;

    let number = number(&scalar(&conn, own_number).await) as u64;
    let other = f.connect().await;
    let run = other.run_query(kill(number.to_string()), None).await;
    assert!(run.failure.is_none(), "{:?}", run.failure);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(conn.ping().await.is_err());
    other.ping().await.unwrap();
}

/// The server's own guess is near the truth for a table it has analyzed, and there is none for
/// a view or a table that does not exist.
#[allow(dead_code)]
pub async fn check_estimate(f: &Flavor, analyze: &str) {
    let conn = f.connect().await;
    let run = conn.run_query(analyze.to_string(), None).await;
    assert!(run.failure.is_none(), "{:?}", run.failure);
    let guess = conn
        .estimate_rows(f.table("big_table"))
        .await
        .unwrap()
        .unwrap();
    // The servers guess from a random sample (MySQL gave 1,351,646 for 1,000,000 rows), so only
    // the size of the number is checked.
    assert!((300_000..3_000_000).contains(&guess), "{guess}");
    assert!(
        conn.estimate_rows(f.table("Weird Table"))
            .await
            .unwrap()
            .is_none_or(|n| n < 1000)
    );
    for none in ["active_customers", "tg_no_such'table"] {
        assert_eq!(conn.estimate_rows(f.table(none)).await.unwrap(), None);
    }
}

/// Stop works on this PostgreSQL connection, and one that comes when the query has just ended
/// does not stop the next one.
#[allow(dead_code)]
pub async fn check_late_cancel(conn: Arc<SqlConnection>, rounds: usize) {
    let runner = Arc::clone(&conn);
    let slow = tokio::spawn(async move {
        runner
            .run_query("SELECT pg_sleep(20)".to_string(), None)
            .await
    });
    tokio::time::sleep(Duration::from_millis(500)).await;
    let started = Instant::now();
    conn.cancel().await.unwrap();
    assert!(slow.await.unwrap().failure.is_some_and(|f| f.cancelled));
    // Well under the limit after which a server that never hangs up is left alone.
    assert!(started.elapsed() < Duration::from_secs(5));
    for round in 0..rounds {
        conn.cancel().await.unwrap();
        let run = conn.run_query("SELECT 1".to_string(), None).await;
        assert!(run.failure.is_none(), "round {round}: {:?}", run.failure);
    }
}

pub async fn check_multiple_statements(f: &Flavor) {
    let conn = f.connect().await;
    let table = sqlgen_quote(f, "tg_multi");
    let sql = format!(
        "CREATE {} TABLE {table} (id INTEGER PRIMARY KEY, label VARCHAR(20));\n\
         INSERT INTO {table} VALUES (1, 'one'), (2, 'two; not a split'), (3, NULL);\n\
         -- a comment; with a semicolon\n\
         UPDATE {table} SET label = 'x' WHERE id > 1;\n\
         SELECT id, label FROM {table} ORDER BY id;\n\
         SELECT '' AS empty_text, NULL AS missing;\n\
         SELECT * FROM tg_no_such_table;\n\
         SELECT 'never runs';",
        f.temp_keyword
    );
    let run = conn.run_query(sql, None).await;
    let failure = run.failure.clone().expect("the sixth statement fails");
    assert_eq!(failure.statement_index, 5, "{run:?}");
    assert!(!failure.cancelled);
    assert!(failure.message.contains("tg_no_such_table"), "{failure:?}");
    assert_eq!(run.results.len(), 5, "{run:?}");
    assert!(run.results[0].columns.is_empty());
    assert_eq!(run.results[1].rows_affected, Some(3));
    assert_eq!(run.results[2].rows_affected, Some(2));
    let rows = &run.results[3];
    assert_eq!(rows.rows_affected, None);
    assert_eq!(
        rows.columns
            .iter()
            .map(|c| c.name.as_str())
            .collect::<Vec<_>>(),
        ["id", "label"]
    );
    assert_eq!(rows.rows.len(), 3);
    assert_eq!(string(&rows.rows[0][1]), "one");
    assert_eq!(string(&rows.rows[2][1]), "x");
    // NULL and the empty text are told apart.
    assert_eq!(run.results[4].rows[0][0], text(""));
    assert_eq!(run.results[4].rows[0][1], Value::Null);
    assert!(run.elapsed_ms > 0.0);
    assert!(run.results.iter().all(|r| r.elapsed_ms >= 0.0));

    // The row limit keeps the first rows and says that more came.
    let run = conn
        .run_query(
            format!("SELECT id FROM {table} ORDER BY id; SELECT 1"),
            Some(2),
        )
        .await;
    assert!(run.failure.is_none());
    assert_eq!(run.results[0].rows.len(), 2);
    assert!(run.results[0].truncated);
    assert!(!run.results[1].truncated);

    // Nothing to run is not an error.
    let run = conn.run_query("  \n ".into(), None).await;
    assert!(run.failure.is_none() && run.results.is_empty(), "{run:?}");

    // A syntax error is reported with the server's own words.
    let run = conn.run_query("SELEC 1".into(), None).await;
    let failure = run.failure.expect("syntax error");
    assert_eq!(failure.statement_index, 0);
    assert!(
        failure.message.to_lowercase().contains("syntax"),
        "{failure:?}"
    );
    run_ok(&conn, &format!("DROP TABLE {table}")).await;
}

/// Edits on seeded tables, always rolled back, and on a temporary table, saved.
pub async fn check_edits(f: &Flavor) {
    let conn = f.connect().await;
    let customers = f.table("customers");
    let before = scalar(&conn, "SELECT name FROM customers WHERE id = 1").await;
    assert_eq!(string(&before), "Ada Lovelace");

    // 1. A whole edit set that works, tried and rolled back.
    let good = EditSet {
        table: customers.clone(),
        key_is_primary: true,
        edits: vec![
            RowEdit::Update {
                key: vec![cell("id", int(1))],
                changes: vec![cell("name", text("Ada King")), cell("notes", Value::Null)],
            },
            RowEdit::Insert {
                values: vec![
                    cell("name", text("New Customer")),
                    cell("email", text("new.customer@example.com")),
                ],
            },
            RowEdit::Delete {
                key: vec![cell("id", int(200))],
            },
        ],
    };
    let preview = conn.preview_edits(good.clone()).unwrap();
    assert_eq!(preview.len(), 3);
    assert!(
        preview[0].contains("'Ada King'") && preview[0].ends_with(';'),
        "{preview:?}"
    );
    assert!(preview[1].starts_with("INSERT INTO "), "{preview:?}");
    assert!(preview[2].starts_with("DELETE FROM "), "{preview:?}");
    let applied = conn.check_edits(good.clone()).await.unwrap();
    assert_eq!(applied.rows_affected, vec![1, 1, 1]);
    assert_eq!(
        scalar(&conn, "SELECT name FROM customers WHERE id = 1").await,
        before
    );
    assert_eq!(
        conn.count_rows(customers.clone(), vec![]).await.unwrap(),
        200
    );
    assert_eq!(
        number(&scalar(&conn, "SELECT COUNT(*) FROM orders").await),
        1000.0
    );

    // 2. An edit set whose last edit fails: the earlier edits are undone too.
    let mut bad = good.clone();
    bad.edits.push(RowEdit::Insert {
        values: vec![
            cell("name", text("Duplicate")),
            cell("email", text("ada@example.com")),
        ],
    });
    let error = conn.apply_edits(bad).await.unwrap_err();
    assert!(matches!(error, CoreError::Database { .. }), "{error:?}");
    assert_eq!(
        scalar(&conn, "SELECT name FROM customers WHERE id = 1").await,
        before
    );
    assert_eq!(
        conn.count_rows(customers.clone(), vec![]).await.unwrap(),
        200
    );

    // 3. A key that matches nothing fails the set, and nothing is saved.
    let stale = EditSet {
        table: customers.clone(),
        key_is_primary: true,
        edits: vec![
            RowEdit::Update {
                key: vec![cell("id", int(2))],
                changes: vec![cell("country", text("FR"))],
            },
            RowEdit::Update {
                key: vec![cell("id", int(123_456))],
                changes: vec![cell("country", text("FR"))],
            },
        ],
    };
    let error = conn.apply_edits(stale).await.unwrap_err();
    assert!(
        error.message().contains("Edit 2 matched no row"),
        "{error:?}"
    );
    assert_eq!(
        string(&scalar(&conn, "SELECT country FROM customers WHERE id = 2").await),
        "DE"
    );

    // 4. Saving a cell with the value it already has still counts as one row.
    let same = EditSet {
        table: customers.clone(),
        key_is_primary: true,
        edits: vec![RowEdit::Update {
            key: vec![cell("id", int(2))],
            changes: vec![cell("country", text("DE"))],
        }],
    };
    assert_eq!(conn.check_edits(same).await.unwrap().rows_affected, vec![1]);

    // 5. A two-column primary key.
    let items = EditSet {
        table: f.table("order_items"),
        key_is_primary: true,
        edits: vec![RowEdit::Update {
            key: vec![cell("order_id", int(1)), cell("product_id", int(4))],
            changes: vec![cell("quantity", int(77))],
        }],
    };
    assert_eq!(
        conn.check_edits(items).await.unwrap().rows_affected,
        vec![1]
    );
    assert_eq!(
        number(
            &scalar(
                &conn,
                "SELECT quantity FROM order_items WHERE order_id = 1 AND product_id = 4"
            )
            .await
        ),
        2.0
    );

    // 6. On a table of our own the edits are saved for real.
    let temp = f.temp_table("tg_edits");
    run_ok(
        &conn,
        &format!(
            "CREATE {} TABLE tg_edits (id {}, label VARCHAR(40) NOT NULL DEFAULT 'fresh', amount INTEGER)",
            f.temp_keyword, f.serial
        ),
    )
    .await;
    let first = EditSet {
        table: temp.clone(),
        key_is_primary: true,
        edits: vec![
            RowEdit::Insert {
                values: vec![cell("label", text("a")), cell("amount", int(1))],
            },
            RowEdit::Insert {
                values: vec![cell("label", text("b"))],
            },
            RowEdit::Insert { values: vec![] },
        ],
    };
    assert_eq!(
        conn.apply_edits(first).await.unwrap().rows_affected,
        vec![1, 1, 1]
    );
    let second = EditSet {
        table: temp.clone(),
        key_is_primary: true,
        edits: vec![
            RowEdit::Update {
                key: vec![cell("id", int(1))],
                changes: vec![cell("amount", Value::Null), cell("label", text("a2"))],
            },
            RowEdit::Delete {
                key: vec![cell("id", int(2))],
            },
        ],
    };
    assert_eq!(
        conn.apply_edits(second).await.unwrap().rows_affected,
        vec![1, 1]
    );
    let page = conn
        .fetch_page(page_of(temp, vec![], vec![sort("id", false)], 10, 0))
        .await
        .unwrap();
    assert_eq!(page.rows.len(), 2);
    assert_eq!(number(&page.rows[0][0]), 1.0);
    assert_eq!(string(&page.rows[0][1]), "a2");
    assert_eq!(page.rows[0][2], Value::Null);
    assert_eq!(number(&page.rows[1][0]), 3.0);
    assert_eq!(
        string(&page.rows[1][1]),
        "fresh",
        "the default filled the empty insert"
    );
    run_ok(&conn, "DROP TABLE tg_edits").await;
}

fn spec(name: &str, data_type: &str) -> ColumnSpec {
    ColumnSpec {
        name: name.to_string(),
        data_type: data_type.to_string(),
        nullable: true,
        default_value: None,
        comment: None,
        is_auto_increment: false,
        extra: None,
    }
}

fn spec_of(structure: &TableStructure, name: &str) -> ColumnSpec {
    let c = structure
        .columns
        .iter()
        .find(|c| c.name == name)
        .unwrap_or_else(|| panic!("no column {name} in {:?}", structure.columns));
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

/// Structure changes on a scratch table of our own, dropped at the end.
pub async fn check_structure(f: &Flavor) {
    let conn = f.connect().await;
    let is_sqlite = f.name == "SQLite";
    let is_mysql = f.name == "MySQL" || f.name == "MariaDB";
    let name = format!("tg_struct_{}", std::process::id());
    let renamed = format!("{name}_b");
    let _ = conn
        .run_query(format!("DROP TABLE IF EXISTS {name}"), None)
        .await;
    let _ = conn
        .run_query(format!("DROP TABLE IF EXISTS {renamed}"), None)
        .await;
    run_ok(
        &conn,
        &format!(
            "CREATE TABLE {name} (id {}, a varchar(10), b integer, changed timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP)",
            f.serial
        ),
    )
    .await;
    // The app names SQLite's schema, so the test does too.
    let table = if is_sqlite {
        TableRef::in_schema("main", &name)
    } else {
        f.table(&name)
    };
    let before = conn.table_structure(table.clone()).await.unwrap();

    // 1. Add a column, rename one, add an index: preview and run.
    let mut note = spec("note", "varchar(20)");
    note.nullable = false;
    note.default_value = Some("new".to_string());
    let mut title = spec_of(&before, "a");
    title.name = "title".to_string();
    let changes = vec![
        StructureChange::ChangeColumn {
            from: spec_of(&before, "a"),
            to: title,
        },
        StructureChange::AddColumn { column: note },
        StructureChange::AddIndex {
            index: IndexSpec {
                name: format!("{name}_title"),
                columns: vec!["title".to_string(), "b".to_string()],
                is_unique: true,
            },
        },
    ];
    let preview = conn
        .preview_structure(table.clone(), changes.clone())
        .unwrap();
    assert_eq!(preview.len(), 3, "{preview:?}");
    assert!(preview.iter().all(|s| s.ends_with(';')), "{preview:?}");
    conn.apply_structure(table.clone(), changes).await.unwrap();
    let after = conn.table_structure(table.clone()).await.unwrap();
    let names: Vec<&str> = after.columns.iter().map(|c| c.name.as_str()).collect();
    assert_eq!(names, vec!["id", "title", "b", "changed", "note"]);
    let note = spec_of(&after, "note");
    assert!(!note.nullable);
    assert!(
        note.default_value.as_deref().unwrap_or("").contains("new"),
        "{note:?}"
    );
    let index = after
        .indexes
        .iter()
        .find(|i| i.name == format!("{name}_title"))
        .expect("the new index");
    assert!(index.is_unique);
    assert_eq!(index.columns, vec!["title", "b"]);

    // 2. Type, NULL rule and default of a column that exists.
    let mut wide = spec_of(&after, "b");
    wide.data_type = "bigint".to_string();
    wide.nullable = false;
    wide.default_value = Some("7".to_string());
    let retype = vec![StructureChange::ChangeColumn {
        from: spec_of(&after, "b"),
        to: wide,
    }];
    if is_sqlite {
        let error = conn
            .apply_structure(table.clone(), retype)
            .await
            .unwrap_err();
        assert!(
            error.message().contains("SQLite cannot change"),
            "{}",
            error.message()
        );
    } else {
        conn.apply_structure(table.clone(), retype).await.unwrap();
        let b = spec_of(&conn.table_structure(table.clone()).await.unwrap(), "b");
        assert!(b.data_type.starts_with("bigint"), "{b:?}");
        assert!(!b.nullable);
        assert_eq!(b.default_value.as_deref(), Some("7"));
    }

    // 3. MySQL: a comment on a column keeps its default and "on update".
    if is_mysql {
        run_ok(
            &conn,
            &format!("ALTER TABLE {name} MODIFY changed timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP"),
        )
        .await;
        let now = conn.table_structure(table.clone()).await.unwrap();
        let from = spec_of(&now, "changed");
        assert!(
            from.extra
                .as_deref()
                .unwrap_or("")
                .to_lowercase()
                .contains("on update"),
            "{from:?}"
        );
        let mut to = from.clone();
        to.comment = Some("when it's changed".to_string());
        conn.apply_structure(
            table.clone(),
            vec![StructureChange::ChangeColumn {
                from: from.clone(),
                to,
            }],
        )
        .await
        .unwrap();
        let got = spec_of(
            &conn.table_structure(table.clone()).await.unwrap(),
            "changed",
        );
        assert_eq!(got.comment.as_deref(), Some("when it's changed"));
        assert_eq!(got.extra, from.extra);
        assert_eq!(got.default_value, from.default_value);
        assert!(!got.nullable);
    }

    // 4. A change that fails: the ones before it are taken back where the engine can.
    let failing = vec![
        StructureChange::AddColumn {
            column: spec("extra_one", "integer"),
        },
        StructureChange::DropColumn {
            name: "no_such_column".to_string(),
        },
    ];
    let error = conn
        .apply_structure(table.clone(), failing)
        .await
        .unwrap_err();
    let now = conn.table_structure(table.clone()).await.unwrap();
    let has_extra = now.columns.iter().any(|c| c.name == "extra_one");
    if is_mysql {
        assert!(has_extra);
        assert!(
            error.message().contains("already run"),
            "{}",
            error.message()
        );
    } else {
        assert!(!has_extra, "the first statement was not taken back");
    }
    // The connection still works after the failure.
    assert_eq!(number(&scalar(&conn, "SELECT 1").await), 1.0);

    // 5. Drop the index and a column, rename the table.
    conn.apply_structure(
        table.clone(),
        vec![
            StructureChange::DropIndex {
                name: format!("{name}_title"),
            },
            StructureChange::DropColumn {
                name: "note".to_string(),
            },
            StructureChange::RenameTable {
                name: renamed.clone(),
            },
        ],
    )
    .await
    .unwrap();
    let last = conn
        .table_structure(TableRef {
            schema: table.schema.clone(),
            name: renamed.clone(),
        })
        .await
        .unwrap();
    assert!(!last.columns.iter().any(|c| c.name == "note"));
    assert!(
        !last
            .indexes
            .iter()
            .any(|i| i.name == format!("{name}_title"))
    );
    assert!(conn.table_structure(table.clone()).await.is_err());

    // 6. Copy the table with its rows, empty the copy, drop both.
    let source = TableRef {
        schema: table.schema.clone(),
        name: renamed.clone(),
    };
    run_ok(&conn, &format!("INSERT INTO {renamed} (b) VALUES (1), (2)")).await;
    let copy_name = format!("{name}_c");
    let _ = conn
        .run_query(format!("DROP TABLE IF EXISTS {copy_name}"), None)
        .await;
    let copy = TableRef {
        schema: table.schema.clone(),
        name: copy_name.clone(),
    };
    conn.apply_item_operations(vec![ItemOperation {
        item: source.clone(),
        arguments: None,
        change: ItemChange::Clone {
            name: copy_name.clone(),
            with_rows: true,
        },
    }])
    .await
    .unwrap();
    assert_eq!(conn.count_rows(copy.clone(), vec![]).await.unwrap(), 2);
    let truncate = ItemOperation {
        item: copy.clone(),
        arguments: None,
        change: ItemChange::Truncate {
            cascade: false,
            restart_identity: true,
        },
    };
    assert_eq!(
        conn.preview_item_operations(vec![truncate.clone()])
            .unwrap()
            .len(),
        1
    );
    conn.apply_item_operations(vec![truncate]).await.unwrap();
    assert_eq!(conn.count_rows(copy.clone(), vec![]).await.unwrap(), 0);
    assert_eq!(conn.count_rows(source.clone(), vec![]).await.unwrap(), 2);
    let drop = |item: &TableRef| ItemOperation {
        item: item.clone(),
        arguments: None,
        change: ItemChange::Drop {
            item_type: ItemType::Table,
            cascade: false,
            ignore_foreign_keys: true,
        },
    };
    conn.apply_item_operations(vec![drop(&copy), drop(&source)])
        .await
        .unwrap();
    assert!(conn.table_structure(source).await.is_err());
    assert!(conn.table_structure(copy.clone()).await.is_err());
    // Dropping what is not there is an error, and the connection still works.
    assert!(conn.apply_item_operations(vec![drop(&copy)]).await.is_err());
    assert_eq!(number(&scalar(&conn, "SELECT 1").await), 1.0);

    // 7. Make a table from nothing: two columns, a key and an index.
    let column = |name: &str, data_type: &str, nullable: bool| ColumnSpec {
        name: name.into(),
        data_type: data_type.into(),
        nullable,
        default_value: None,
        comment: None,
        is_auto_increment: false,
        extra: None,
    };
    let mut label = column("label", "varchar(20)", true);
    label.default_value = Some("new".into());
    let create = vec![StructureChange::CreateTable {
        columns: vec![column("id", "integer", false), label],
        primary_key: vec!["id".into()],
        indexes: vec![IndexSpec {
            name: format!("{copy_name}_label"),
            columns: vec!["label".into()],
            is_unique: false,
        }],
        foreign_keys: vec![],
        checks: vec![],
    }];
    assert!(
        conn.preview_structure(copy.clone(), create.clone())
            .unwrap()[0]
            .starts_with("CREATE TABLE")
    );
    conn.apply_structure(copy.clone(), create.clone())
        .await
        .unwrap();
    let made = conn.table_structure(copy.clone()).await.unwrap();
    assert_eq!(
        made.columns
            .iter()
            .map(|c| c.name.as_str())
            .collect::<Vec<_>>(),
        ["id", "label"]
    );
    assert!(made.columns[0].is_primary_key && !made.columns[0].nullable);
    assert!(
        made.indexes
            .iter()
            .any(|i| i.name == format!("{copy_name}_label"))
    );
    // A second time the name is taken.
    assert!(conn.apply_structure(copy.clone(), create).await.is_err());
    conn.apply_item_operations(vec![drop(&copy)]).await.unwrap();

    // 8. Foreign keys: made with a new table; dropped and added on a table that exists.
    let parent = TableRef {
        schema: table.schema.clone(),
        name: format!("{name}_p"),
    };
    let child = TableRef {
        schema: table.schema.clone(),
        name: format!("{name}_k"),
    };
    let _ = conn
        .run_query(format!("DROP TABLE IF EXISTS {}", child.name), None)
        .await;
    let _ = conn
        .run_query(format!("DROP TABLE IF EXISTS {}", parent.name), None)
        .await;
    conn.apply_structure(
        parent.clone(),
        vec![StructureChange::CreateTable {
            columns: vec![column("id", "integer", false)],
            primary_key: vec!["id".into()],
            indexes: vec![],
            foreign_keys: vec![],
            checks: vec![],
        }],
    )
    .await
    .unwrap();
    let key = |on_delete: &str| ForeignKeyInfo {
        name: format!("{name}_k_fk"),
        columns: vec!["parent_id".into()],
        referenced_schema: None,
        referenced_table: parent.name.clone(),
        referenced_columns: vec!["id".into()],
        on_update: "NO ACTION".into(),
        on_delete: on_delete.into(),
    };
    conn.apply_structure(
        child.clone(),
        vec![StructureChange::CreateTable {
            columns: vec![
                column("id", "integer", false),
                column("parent_id", "integer", true),
            ],
            primary_key: vec!["id".into()],
            indexes: vec![],
            foreign_keys: vec![key("CASCADE")],
            checks: vec![],
        }],
    )
    .await
    .unwrap();
    let keys = conn
        .table_structure(child.clone())
        .await
        .unwrap()
        .foreign_keys;
    assert_eq!(keys.len(), 1, "{}", f.name);
    assert_eq!(keys[0].columns, ["parent_id"]);
    assert_eq!(keys[0].referenced_table, parent.name);
    assert_eq!(keys[0].referenced_columns, ["id"]);
    assert_eq!(keys[0].on_delete, "CASCADE");
    let drop_key = vec![StructureChange::DropForeignKey {
        name: keys[0].name.clone(),
    }];
    let add_key = vec![StructureChange::AddForeignKey {
        key: key("SET NULL"),
    }];
    if is_sqlite {
        for change in [drop_key, add_key] {
            let refused = conn.preview_structure(child.clone(), change).unwrap_err();
            assert!(refused.to_string().contains("SQLite cannot add or remove"));
        }
    } else {
        conn.apply_structure(child.clone(), drop_key).await.unwrap();
        let keys = conn
            .table_structure(child.clone())
            .await
            .unwrap()
            .foreign_keys;
        assert!(keys.is_empty(), "{}", f.name);
        conn.apply_structure(child.clone(), add_key).await.unwrap();
        let keys = conn
            .table_structure(child.clone())
            .await
            .unwrap()
            .foreign_keys;
        assert_eq!(keys.len(), 1, "{}", f.name);
        assert_eq!(keys[0].name, format!("{name}_k_fk"));
        assert_eq!(keys[0].on_delete, "SET NULL");
        // A key that points at a column that is not there is refused by the server.
        let mut wrong = key("CASCADE");
        wrong.name = format!("{name}_k_fk2");
        wrong.referenced_columns = vec!["nothing".into()];
        assert!(
            conn.apply_structure(
                child.clone(),
                vec![StructureChange::AddForeignKey { key: wrong }]
            )
            .await
            .is_err()
        );
    }
    conn.apply_item_operations(vec![drop(&child), drop(&parent)])
        .await
        .unwrap();
    conn.disconnect().await;
}

/// Triggers: one is made on a scratch table, read back, changed, kept when the
/// new text fails, and dropped. `make` gives the CREATE TRIGGER text for a table,
/// a trigger name and the number the trigger writes into column `n`.
pub async fn check_triggers(f: &Flavor, make: impl Fn(&str, &str, u8) -> String) {
    let conn = f.connect().await;
    let table = f.table(&format!("tg_trg_{}", std::process::id()));
    let name = format!("tg_trg_{}_t", std::process::id());
    let _ = conn
        .run_query(format!("DROP TABLE IF EXISTS {}", table.name), None)
        .await;
    run_ok(
        &conn,
        &format!(
            "CREATE TABLE {} (id INTEGER PRIMARY KEY, n INTEGER)",
            table.name
        ),
    )
    .await;
    let fired = |id: u8| {
        let conn = conn.clone();
        let table = table.name.clone();
        async move {
            run_ok(
                &conn,
                &format!("INSERT INTO {table} (id, n) VALUES ({id}, 0)"),
            )
            .await;
            let cell = scalar(&conn, &format!("SELECT n FROM {table} WHERE id = {id}")).await;
            number(&cell)
        }
    };
    assert!(conn.list_triggers(table.clone()).await.unwrap().is_empty());
    assert!(
        conn.trigger_definition(table.clone(), name.clone())
            .await
            .is_err()
    );
    for wrong in ["", "DROP TABLE x", "CREATE VIEW v AS SELECT 1"] {
        assert!(
            conn.save_trigger(table.clone(), None, wrong.to_string())
                .await
                .is_err()
        );
    }

    match conn
        .save_trigger(table.clone(), None, make(&table.name, &name, 1))
        .await
    {
        Err(error) if f.name == "MySQL" && error.message().contains("1419") => {
            // The test user of this server may not make triggers while binary logging is on.
            eprintln!("MySQL: triggers not tried: {}", error.message());
        }
        made => {
            made.unwrap();
            let listed = conn.list_triggers(table.clone()).await.unwrap();
            assert_eq!(listed.len(), 1, "{}", f.name);
            assert_eq!(listed[0].name, name);
            assert_eq!(fired(1).await, 1.0, "{}", f.name);

            // What the database gives back can be saved again as it is.
            let given = conn
                .trigger_definition(table.clone(), name.clone())
                .await
                .unwrap();
            assert!(given.to_uppercase().starts_with("CREATE"), "{given}");
            let shown = conn
                .preview_trigger(table.clone(), Some(name.clone()), given.clone())
                .unwrap();
            assert_eq!(shown.len(), 2);
            assert!(shown[0].starts_with("DROP TRIGGER"), "{}", shown[0]);
            conn.save_trigger(table.clone(), Some(name.clone()), given)
                .await
                .unwrap();
            assert_eq!(fired(2).await, 1.0, "{}", f.name);

            conn.save_trigger(
                table.clone(),
                Some(name.clone()),
                make(&table.name, &name, 2),
            )
            .await
            .unwrap();
            assert_eq!(fired(3).await, 2.0, "{}", f.name);
            assert_eq!(conn.list_triggers(table.clone()).await.unwrap().len(), 1);

            // A text the server refuses leaves the old trigger.
            let broken = make("tg_no_such_table", &name, 3);
            let refused = conn
                .save_trigger(table.clone(), Some(name.clone()), broken)
                .await
                .unwrap_err();
            if f.name == "MySQL" || f.name == "MariaDB" {
                assert!(
                    refused.message().contains("The old trigger was put back."),
                    "{}",
                    refused.message()
                );
            }
            assert_eq!(fired(4).await, 2.0, "{}", f.name);

            conn.drop_trigger(table.clone(), name.clone())
                .await
                .unwrap();
            assert!(conn.list_triggers(table.clone()).await.unwrap().is_empty());
            assert_eq!(fired(5).await, 0.0, "{}", f.name);
            assert!(
                conn.drop_trigger(table.clone(), name.clone())
                    .await
                    .is_err()
            );
        }
    }
    run_ok(&conn, &format!("DROP TABLE {}", table.name)).await;
    conn.disconnect().await;
}

/// Saving definitions: a view and (where there are any) a function are made,
/// changed, and keep their old definition when the new one fails.
pub async fn check_definition_saving(f: &Flavor) {
    let conn = f.connect().await;
    let is_sqlite = f.name == "SQLite";
    let is_postgres = f.name == "PostgreSQL";
    let number = |value: Value| format!("{value:?}");
    let view = f.table(&format!("tg_def_{}", std::process::id()));
    let _ = conn
        .run_query(format!("DROP VIEW IF EXISTS {}", view.name), None)
        .await;
    let text = |n: u8| format!("CREATE VIEW {} AS SELECT {n} AS a;", view.name);
    conn.save_definition(view.clone(), ObjectKind::View, text(1), true)
        .await
        .unwrap();
    let read = format!("SELECT a FROM {}", view.name);
    assert!(
        number(scalar(&conn, &read).await).contains('1'),
        "{}",
        f.name
    );
    // The same name a second time is refused as a new item, and replaced as an old one.
    assert!(
        conn.save_definition(view.clone(), ObjectKind::View, text(2), true)
            .await
            .is_err()
    );
    conn.save_definition(view.clone(), ObjectKind::View, text(2), false)
        .await
        .unwrap();
    assert!(
        number(scalar(&conn, &read).await).contains('2'),
        "{}",
        f.name
    );
    // What the database gives back can be saved again as it is.
    let given = conn
        .object_definition(view.clone(), ObjectKind::View)
        .await
        .unwrap();
    conn.save_definition(view.clone(), ObjectKind::View, given, false)
        .await
        .unwrap();
    assert!(
        number(scalar(&conn, &read).await).contains('2'),
        "{}",
        f.name
    );
    // More columns, then fewer: PostgreSQL has to drop the view for the second.
    let wide = format!("CREATE VIEW {} AS SELECT 2 AS a, 3 AS b", view.name);
    conn.save_definition(view.clone(), ObjectKind::View, wide, false)
        .await
        .unwrap();
    let both = format!("SELECT b FROM {}", view.name);
    assert!(
        number(scalar(&conn, &both).await).contains('3'),
        "{}",
        f.name
    );
    conn.save_definition(view.clone(), ObjectKind::View, text(2), false)
        .await
        .unwrap();
    assert!(conn.run_query(both, None).await.failure.is_some());
    assert!(
        number(scalar(&conn, &read).await).contains('2'),
        "{}",
        f.name
    );
    // A definition that fails leaves the old view.
    let broken = format!(
        "CREATE VIEW {} AS SELECT nothing_here FROM tg_no_such_table",
        view.name
    );
    assert!(
        conn.save_definition(view.clone(), ObjectKind::View, broken, false)
            .await
            .is_err()
    );
    assert!(
        number(scalar(&conn, &read).await).contains('2'),
        "{}",
        f.name
    );
    assert!(
        conn.save_definition(view.clone(), ObjectKind::View, "DROP VIEW x".into(), false)
            .await
            .is_err()
    );
    run_ok(&conn, &format!("DROP VIEW {}", view.name)).await;
    // A new view that cannot be read is not made either (SQLite would take it as it is).
    let unreadable = format!(
        "CREATE VIEW {} AS SELECT nothing_here FROM tg_no_such_table",
        view.name
    );
    assert!(
        conn.save_definition(view.clone(), ObjectKind::View, unreadable, true)
            .await
            .is_err()
    );
    let _ = conn
        .run_query(format!("DROP VIEW IF EXISTS {}", view.name), None)
        .await;
    assert!(
        conn.run_query(read.clone(), None).await.failure.is_some(),
        "{}",
        f.name
    );

    if !is_sqlite {
        // A function on PostgreSQL; a procedure on MySQL and MariaDB, whose test
        // user may not make functions while binary logging is on.
        let routine = f.table(&format!("tg_fn_{}", std::process::id()));
        let (kind, word) = if is_postgres {
            (ObjectKind::Function, "FUNCTION")
        } else {
            (ObjectKind::Procedure, "PROCEDURE")
        };
        let _ = conn
            .run_query(format!("DROP {word} IF EXISTS {}", routine.name), None)
            .await;
        let body = |n: u8| {
            if is_postgres {
                format!(
                    "CREATE FUNCTION {}() RETURNS integer LANGUAGE sql AS $$ SELECT {n} $$",
                    routine.name
                )
            } else {
                format!("CREATE PROCEDURE {}() SELECT {n} AS a", routine.name)
            }
        };
        let call = if is_postgres {
            format!("SELECT {}()", routine.name)
        } else {
            format!("CALL {}()", routine.name)
        };
        // CALL answers with the rows and then a line of its own: the rows are wanted.
        let answer = |sql: String| {
            let conn = conn.clone();
            async move {
                let results = run_ok(&conn, &sql).await;
                let cell = results
                    .iter()
                    .find_map(|r| r.rows.first())
                    .and_then(|row| row.first())
                    .cloned();
                format!("{cell:?}")
            }
        };
        conn.save_definition(routine.clone(), kind, body(1), true)
            .await
            .unwrap();
        assert!(answer(call.clone()).await.contains('1'), "{}", f.name);
        conn.save_definition(routine.clone(), kind, body(2), false)
            .await
            .unwrap();
        assert!(answer(call.clone()).await.contains('2'), "{}", f.name);
        let broken = if is_postgres {
            format!(
                "CREATE FUNCTION {}() RETURNS integer LANGUAGE sql AS $$ SELECT nothing_here FROM tg_no_such_table $$",
                routine.name
            )
        } else {
            format!("CREATE PROCEDURE {}() SELECT (", routine.name)
        };
        let refused = conn
            .save_definition(routine.clone(), kind, broken, false)
            .await
            .unwrap_err();
        if f.name == "MySQL" {
            assert!(
                refused
                    .message()
                    .contains("The old definition was put back."),
                "{}",
                refused.message()
            );
        }
        assert!(answer(call.clone()).await.contains('2'), "{}", f.name);
        run_ok(&conn, &format!("DROP {word} {}", routine.name)).await;
    }
    conn.disconnect().await;
}

/// The definitions of the seeded items: each must hold the words given.
pub async fn check_definitions(f: &Flavor, wanted: &[(&str, ObjectKind, &str)]) {
    let conn = f.connect().await;
    let objects = conn.list_objects(None).await.unwrap();
    for (name, kind, words) in wanted {
        let object = objects
            .iter()
            .find(|o| o.name == *name && o.kind == *kind)
            .unwrap_or_else(|| panic!("{name} is not in the item list"));
        let item = TableRef {
            schema: object.schema.clone(),
            name: object.name.clone(),
        };
        let text = match conn.object_definition(item, *kind).await {
            Ok(text) => text,
            // MySQL hides the body of a routine from a user who did not make it.
            Err(error) if error.message().contains("SHOW_ROUTINE") => continue,
            Err(error) => panic!("{name}: {error:?}"),
        };
        assert!(
            text.to_lowercase().contains(&words.to_lowercase()),
            "{name}: {text}"
        );
        assert!(text.to_uppercase().starts_with("CREATE"), "{name}: {text}");
        assert!(
            text.ends_with(';') && !text.ends_with(";;"),
            "{name}: {text}"
        );
    }
    let missing = TableRef {
        schema: objects.first().and_then(|o| o.schema.clone()),
        name: "tg_no_such_view".into(),
    };
    assert!(
        conn.object_definition(missing, ObjectKind::View)
            .await
            .is_err()
    );
    conn.disconnect().await;
}

/// Adds, changes, renames and removes a check, and reads the facts of the table.
/// The value the next row gets, on each engine. `create` makes a table with a counted column `id`.
pub async fn check_counter(f: &Flavor, id_type: &str) {
    let conn = f.connect().await;
    let name = format!("tg_counter_{}", std::process::id());
    run_ok(&conn, &format!("DROP TABLE IF EXISTS {name}")).await;
    run_ok(
        &conn,
        &format!("CREATE TABLE {name} (id {id_type}, word varchar(20))"),
    )
    .await;
    let reset = |next| ItemOperation {
        item: f.table(&name),
        arguments: None,
        change: ItemChange::ResetAutoIncrement {
            column: "id".into(),
            next,
        },
    };
    for next in [50, 70] {
        conn.apply_item_operations(vec![reset(next)]).await.unwrap();
        run_ok(&conn, &format!("INSERT INTO {name} (word) VALUES ('a')")).await;
    }
    let run = conn
        .run_query(format!("SELECT id FROM {name} ORDER BY id"), None)
        .await;
    let ids: Vec<String> = run.results[0]
        .rows
        .iter()
        .map(|r| format!("{:?}", r[0]))
        .collect();
    assert!(
        ids.len() == 2 && ids[0].contains("50") && ids[1].contains("70"),
        "{ids:?}"
    );
    run_ok(&conn, &format!("DROP TABLE {name}")).await;
    conn.disconnect().await;
}

pub async fn check_checks(f: &Flavor) {
    let conn = f.connect().await;
    let name = format!("tg_check_{}", std::process::id());
    let table = f.table(&name);
    let _ = conn
        .run_query(format!("DROP TABLE IF EXISTS {name}"), None)
        .await;
    let check = |name: &str, expression: &str| CheckInfo {
        name: name.to_string(),
        expression: expression.to_string(),
        options: String::new(),
    };
    let mut columns = vec![spec("id", "integer"), spec("word", "varchar(20)")];
    columns[0].nullable = false;
    conn.apply_structure(
        table.clone(),
        vec![StructureChange::CreateTable {
            columns,
            primary_key: vec!["id".to_string()],
            indexes: vec![],
            foreign_keys: vec![],
            checks: vec![check("tg_positive", "id > 0")],
        }],
    )
    .await
    .unwrap();
    run_ok(&conn, &format!("INSERT INTO {name} VALUES (5, 'it''s')")).await;
    let refused = conn
        .run_query(format!("INSERT INTO {name} VALUES (-1, 'x')"), None)
        .await;
    assert!(refused.failure.is_some());

    // A text with a quote and brackets survives being read and written again.
    let tricky = "word <> 'a''b (c' or (id > 1)";
    conn.apply_structure(
        table.clone(),
        vec![StructureChange::AddCheck {
            check: check("tg_word", tricky),
        }],
    )
    .await
    .unwrap();
    let checks = conn.table_structure(table.clone()).await.unwrap().checks;
    let names: Vec<&str> = checks.iter().map(|c| c.name.as_str()).collect();
    assert_eq!(names, vec!["tg_positive", "tg_word"], "{checks:?}");
    let word = checks[1].clone();
    let mut again = word.clone();
    again.name = "tg_word_b".to_string();
    conn.apply_structure(
        table.clone(),
        vec![StructureChange::ChangeCheck {
            from: word.clone(),
            to: again,
        }],
    )
    .await
    .unwrap();
    let checks = conn.table_structure(table.clone()).await.unwrap().checks;
    assert_eq!(checks[1].name, "tg_word_b");
    assert_eq!(checks[1].expression, word.expression);

    // A condition the rows do not meet leaves the old check.
    let failed = conn
        .apply_structure(
            table.clone(),
            vec![StructureChange::ChangeCheck {
                from: checks[0].clone(),
                to: check("tg_positive", "id > 100"),
            }],
        )
        .await;
    assert!(failed.is_err());
    let kept = conn.table_structure(table.clone()).await.unwrap().checks;
    assert_eq!(kept, checks);

    conn.apply_structure(
        table.clone(),
        vec![StructureChange::DropCheck {
            name: "tg_positive".to_string(),
        }],
    )
    .await
    .unwrap();
    let left = conn.table_structure(table.clone()).await.unwrap().checks;
    assert_eq!(left.len(), 1);
    run_ok(&conn, &format!("DROP TABLE {name}")).await;

    let facts = conn.table_facts(f.table("big_table")).await.unwrap();
    // The table has 1,000,000 rows, but a server that only samples it can be off by more than half.
    assert!(facts.rows.unwrap_or(0) > 100_000, "{facts:?}");
    assert!(facts.size_bytes.unwrap_or(0) > 1_000_000, "{facts:?}");
    assert_eq!(facts.created.is_some(), f.name != "PostgreSQL");

    let details = conn.table_details(f.table("big_table")).await.unwrap();
    let get = |key: &str| {
        details
            .iter()
            .find(|d| d.key == key)
            .map(|d| d.value.as_str())
    };
    assert_eq!(get("kind"), Some("Table"), "{details:?}");
    let rows: i64 = get("rows").unwrap()[1..].parse().unwrap();
    assert!(rows > 100_000, "{details:?}");
    let size = |key: &str| get(key).unwrap().parse::<i64>().unwrap();
    assert!(size("data_bytes") > 1_000_000, "{details:?}");
    assert_eq!(
        size("data_bytes") + size("index_bytes"),
        size("total_bytes")
    );
    assert!(size("columns") > 0);
    assert_eq!(get("engine").is_some(), f.name != "PostgreSQL");
    assert_eq!(get("owner").is_some(), f.name == "PostgreSQL");
    let view = conn
        .table_details(f.table("active_customers"))
        .await
        .unwrap();
    assert!(
        view.iter().any(|d| d.key == "kind" && d.value == "View"),
        "{view:?}"
    );
    assert!(
        !view.iter().any(|d| d.key == "rows" || d.key == "comment"),
        "{view:?}"
    );
    let gone = conn.table_details(f.table("tg_not_there")).await;
    assert!(gone.unwrap_err().to_string().contains("tg_not_there"));
    conn.disconnect().await;
}

struct Watcher(std::sync::Mutex<Vec<SentStatement>>);

impl StatementWatcher for Watcher {
    fn sent(&self, statement: SentStatement) {
        self.0.lock().unwrap().push(statement);
    }
}

/// Every statement is told with its time, also the core's own; those the app lists itself are not.
pub async fn check_statement_log(f: &Flavor) {
    let conn = f.connect().await;
    let watcher = Arc::new(Watcher(std::sync::Mutex::new(Vec::new())));
    conn.watch_statements(Some(watcher.clone()));
    let taken = || std::mem::take(&mut *watcher.0.lock().unwrap());

    conn.list_objects(None).await.unwrap();
    let names = taken();
    assert!(
        !names.is_empty() && names.iter().all(|s| !s.failed),
        "{names:?}"
    );
    assert!(names[0].sql.starts_with("SELECT"), "{names:?}");
    assert!(names[0].sent_at_ms > 1.7e12 && names[0].elapsed_ms > 0.0);

    conn.fetch_page(page_of(f.table("customers"), vec![], vec![], 2, 0))
        .await
        .unwrap();
    let page = taken();
    assert!(
        page.iter()
            .any(|s| s.sql.contains("SELECT *") && s.sql.contains("LIMIT 2")),
        "{page:?}"
    );
    conn.table_structure(f.table("customers")).await.unwrap();
    assert!(!taken().is_empty());

    conn.run_typed("SELECT 1".into(), None).await;
    conn.ping().await.unwrap();
    assert_eq!(taken(), vec![]);
    let run = conn.run_query("SELECT nothing_here".into(), None).await;
    assert!(run.failure.is_some());
    let failed = taken();
    assert_eq!(failed.len(), 1);
    assert!(failed[0].failed && failed[0].sql == "SELECT nothing_here");
    conn.watch_statements(None);
    run_ok(&conn, "SELECT 1").await;
    assert_eq!(taken(), vec![]);
    conn.disconnect().await;
}
