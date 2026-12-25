//! SQLite against the file `scripts/testdb/up.sh sqlite` builds.

mod common;

use common::*;
use tableglass_core::*;

fn seeded_path() -> String {
    env(
        "TG_TEST_SQLITE_PATH",
        &format!(
            "{}/../build/testdb/tableglass.sqlite",
            env!("CARGO_MANIFEST_DIR")
        ),
    )
}

fn flavor() -> Flavor {
    let mut config = default_connection_config(Engine::Sqlite);
    config.file_path = Some(seeded_path());
    Flavor {
        name: "SQLite",
        config,
        schema: None,
        weird_column: "quote\"inside",
        temp_keyword: "TEMP",
        temp_schema: Some("temp"),
        slow_sql: "WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 100000000000) \
                   SELECT count(*) FROM c",
        serial: "INTEGER PRIMARY KEY",
    }
}

fn ready() -> Option<Flavor> {
    let f = flavor();
    if std::path::Path::new(&seeded_path()).exists() {
        Some(f)
    } else {
        skip(&format!(
            "the SQLite test file {} does not exist (build it with scripts/testdb/up.sh sqlite)",
            seeded_path()
        ));
        None
    }
}

/// A file of our own in the system's temporary folder, removed when dropped.
struct Scratch(std::path::PathBuf);

impl Scratch {
    fn new(name: &str) -> Self {
        let path =
            std::env::temp_dir().join(format!("tableglass-test-{}-{name}", std::process::id()));
        let _ = std::fs::remove_file(&path);
        Scratch(path)
    }
    fn config(&self) -> ConnectionConfig {
        let mut config = default_connection_config(Engine::Sqlite);
        config.file_path = Some(self.0.to_string_lossy().into_owned());
        config
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

#[tokio::test]
async fn test_connection_names_the_library() {
    let Some(f) = ready() else { return };
    check_test_connection(&f).await;
}

#[tokio::test]
async fn a_missing_file_is_not_created() {
    let scratch = Scratch::new("missing.sqlite");
    let error = test_connection(scratch.config(), None).await.unwrap_err();
    assert!(
        matches!(error, CoreError::UnknownDatabase { .. }),
        "{error:?}"
    );
    assert!(error.message().contains("does not exist"), "{error:?}");
    assert!(!scratch.0.exists());

    let mut no_path = default_connection_config(Engine::Sqlite);
    no_path.file_path = None;
    let error = test_connection(no_path, None).await.unwrap_err();
    assert!(matches!(error, CoreError::InvalidInput { .. }), "{error:?}");

    let mut folder = default_connection_config(Engine::Sqlite);
    folder.file_path = Some(std::env::temp_dir().to_string_lossy().into_owned());
    let error = test_connection(folder, None).await.unwrap_err();
    assert!(
        matches!(error, CoreError::UnknownDatabase { .. }),
        "{error:?}"
    );
}

#[tokio::test]
async fn a_file_that_is_not_a_database_is_refused() {
    let scratch = Scratch::new("not-a-database.sqlite");
    std::fs::write(
        &scratch.0,
        "This is a text file, not a database. ".repeat(40),
    )
    .unwrap();
    let error = test_connection(scratch.config(), None).await.unwrap_err();
    // It looks like an encrypted one, so a passphrase may be asked for.
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(
        error.message().contains("it is not a SQLite database"),
        "{error:?}"
    );
}

#[tokio::test]
async fn a_new_file_is_made_only_when_asked() {
    let scratch = Scratch::new("new.sqlite");
    let mut config = scratch.config();
    config.create_file = true;
    let conn = connect_sql(config).await.unwrap();
    run_ok(
        &conn,
        "CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT); INSERT INTO t (v) VALUES ('a'), ('b')",
    )
    .await;
    conn.disconnect().await;
    assert!(scratch.0.exists());

    // The same file from a URL, with what was saved in it.
    let url = format!(
        "sqlite://{}",
        scratch.0.to_string_lossy().replace(' ', "%20")
    );
    let conn = connect_sql(parse_connection_url(url).unwrap())
        .await
        .unwrap();
    assert_eq!(
        conn.count_rows(TableRef::new("t"), vec![]).await.unwrap(),
        2
    );
}

#[tokio::test]
async fn databases_and_objects() {
    let Some(f) = ready() else { return };
    let conn = f.connect().await;
    let databases = conn.list_databases().await.unwrap();
    assert!(databases.iter().any(|d| d.name == "main" && d.is_current));
    assert!(conn.list_schemas().await.unwrap().is_empty());

    let objects = conn.list_objects(None).await.unwrap();
    let kind = |name: &str| {
        objects
            .iter()
            .find(|o| o.name == name)
            .unwrap_or_else(|| panic!("{name} is missing from {objects:?}"))
            .kind
    };
    for table in [
        "customers",
        "products",
        "orders",
        "order_items",
        "all_types",
        "empty_table",
        "no_primary_key",
        "Weird Table",
        "big_table",
    ] {
        assert_eq!(kind(table), ObjectKind::Table, "{table}");
    }
    assert_eq!(kind("active_customers"), ObjectKind::View);
    assert!(
        objects.iter().all(|o| !o.name.starts_with("sqlite_")),
        "internal tables are hidden"
    );

    // An attached database is listed and can be browsed by its name.
    // (The file has to exist: the connection does not create files unless asked.)
    let scratch = Scratch::new("attached.sqlite");
    std::fs::write(&scratch.0, b"").unwrap();
    run_ok(
        &conn,
        &format!(
            "ATTACH DATABASE '{}' AS extra; CREATE TABLE extra.things (id INTEGER PRIMARY KEY, label TEXT); \
             INSERT INTO extra.things (label) VALUES ('one')",
            scratch.0.to_string_lossy()
        ),
    )
    .await;
    assert!(
        conn.list_databases()
            .await
            .unwrap()
            .iter()
            .any(|d| d.name == "extra" && !d.is_current)
    );
    let extra = conn.list_objects(Some("extra".into())).await.unwrap();
    assert_eq!(
        extra.iter().map(|o| o.name.as_str()).collect::<Vec<_>>(),
        ["things"]
    );
    let things = TableRef::in_schema("extra", "things");
    assert_eq!(conn.count_rows(things.clone(), vec![]).await.unwrap(), 1);
    assert_eq!(conn.list_columns(things).await.unwrap().len(), 2);
}

#[tokio::test]
async fn table_structure() {
    let Some(f) = ready() else { return };
    let conn = f.connect().await;

    let customers = conn.table_structure(f.table("customers")).await.unwrap();
    assert_eq!(
        customers
            .columns
            .iter()
            .map(|c| c.name.as_str())
            .collect::<Vec<_>>(),
        [
            "id",
            "name",
            "email",
            "country",
            "is_active",
            "notes",
            "created_at"
        ]
    );
    let by_name = |name: &str| {
        customers
            .columns
            .iter()
            .find(|c| c.name == name)
            .unwrap()
            .clone()
    };
    let id = by_name("id");
    assert!(id.is_primary_key && id.is_auto_increment && !id.nullable);
    assert_eq!(id.data_type, "INTEGER");
    let country = by_name("country");
    assert_eq!(country.default_value.as_deref(), Some("'US'"));
    assert!(!country.nullable && !country.is_primary_key && !country.is_auto_increment);
    assert!(by_name("notes").nullable);
    assert_eq!(by_name("notes").default_value, None);
    assert!(
        customers
            .indexes
            .iter()
            .any(|i| i.is_unique && i.columns == ["email"])
    );
    assert!(customers.triggers.is_empty() && customers.foreign_keys.is_empty());

    let orders = conn.table_structure(f.table("orders")).await.unwrap();
    let index = orders
        .indexes
        .iter()
        .find(|i| i.name == "orders_status_placed_idx")
        .unwrap();
    assert_eq!(index.columns, ["status", "placed_at"]);
    assert!(!index.is_unique && !index.is_primary);
    assert_eq!(orders.foreign_keys.len(), 1);
    let key = &orders.foreign_keys[0];
    assert_eq!(key.columns, ["customer_id"]);
    assert_eq!(key.referenced_table, "customers");
    assert_eq!(key.referenced_columns, ["id"]);
    assert_eq!(key.on_delete, "CASCADE");
    assert_eq!(key.on_update, "NO ACTION");
    assert_eq!(orders.triggers.len(), 1);
    let trigger = &orders.triggers[0];
    assert_eq!(
        (
            trigger.name.as_str(),
            trigger.timing.as_str(),
            trigger.event.as_str()
        ),
        ("orders_touch_updated_at", "AFTER", "UPDATE")
    );
    assert!(
        trigger.definition.starts_with("CREATE TRIGGER"),
        "{trigger:?}"
    );

    let items = conn.table_structure(f.table("order_items")).await.unwrap();
    assert_eq!(items.columns.iter().filter(|c| c.is_primary_key).count(), 2);
    assert!(items.columns.iter().all(|c| !c.is_auto_increment));
    assert!(
        items
            .indexes
            .iter()
            .any(|i| i.is_primary && i.columns == ["order_id", "product_id"])
    );
    assert_eq!(items.foreign_keys.len(), 2);

    assert_eq!(
        conn.list_columns(f.table("active_customers"))
            .await
            .unwrap()
            .len(),
        4
    );
    let error = conn
        .table_structure(f.table("no_such_table"))
        .await
        .unwrap_err();
    assert!(error.message().contains("no_such_table"), "{error:?}");
}

#[tokio::test]
async fn the_empty_table() {
    let Some(f) = ready() else { return };
    check_empty_table(&f).await;
}

#[tokio::test]
async fn the_table_without_a_primary_key() {
    let Some(f) = ready() else { return };
    check_no_primary_key(&f).await;
}

#[tokio::test]
async fn the_weird_table() {
    let Some(f) = ready() else { return };
    check_weird_table(&f).await;
}

#[tokio::test]
async fn unicode_names_and_values() {
    let Some(f) = ready() else { return };
    check_unicode(&f).await;
}

#[tokio::test]
async fn paging_and_filtering_a_million_rows() {
    let Some(f) = ready() else { return };
    check_big_table(&f).await;
}

#[tokio::test]
async fn no_estimate_and_no_cipher() {
    let Some(f) = ready() else { return };
    let conn = f.connect().await;
    conn.ping().await.unwrap();
    assert_eq!(
        conn.estimate_rows(f.table("big_table")).await.unwrap(),
        None
    );
    assert_eq!(conn.tls_cipher().await.unwrap(), "");
}

#[tokio::test(flavor = "multi_thread")]
async fn cancel_a_slow_query() {
    let Some(f) = ready() else { return };
    check_cancel(&f).await;
}

#[tokio::test]
async fn several_statements() {
    let Some(f) = ready() else { return };
    check_multiple_statements(&f).await;
}

#[tokio::test]
async fn edits_in_a_transaction() {
    let Some(f) = ready() else { return };
    check_edits(&f).await;
}

#[tokio::test]
async fn every_type() {
    let Some(f) = ready() else { return };
    let conn = f.connect().await;
    let float = |value: f64| Value::Float { value };
    let bytes = |b: &[u8]| Value::Bytes { value: b.to_vec() };
    let json = |s: &str| Value::Json { value: s.into() };
    let names = [
        "id",
        "c_integer",
        "c_real",
        "c_text",
        "c_blob",
        "c_numeric",
        "c_boolean",
        "c_date",
        "c_datetime",
        "c_json",
        "c_untyped",
    ];
    let expected: Vec<Vec<Value>> = vec![
        vec![
            int(1),
            int(123456),
            float(std::f64::consts::E),
            text("text value"),
            bytes(&[0xde, 0xad, 0xbe, 0xef]),
            float(12345.6789),
            Value::Bool { value: true },
            Value::Date {
                value: "2026-12-22".into(),
            },
            Value::DateTime {
                value: "2026-12-22 13:45:30".into(),
            },
            json("{\"a\": 1, \"b\": [1, 2]}"),
            text("anything"),
        ],
        vec![
            int(2),
            int(i64::MIN),
            float(-0.000001),
            text(""),
            bytes(&[]),
            int(0),
            Value::Bool { value: false },
            Value::Date {
                value: "0001-01-01".into(),
            },
            Value::DateTime {
                value: "9999-12-31 23:59:59".into(),
            },
            json("[]"),
            int(42),
        ],
        vec![
            int(3),
            Value::Null,
            Value::Null,
            Value::Null,
            Value::Null,
            Value::Null,
            Value::Null,
            Value::Null,
            Value::Null,
            Value::Null,
            Value::Null,
        ],
        // SQLite keeps what it is given: text in number columns, numbers in date columns.
        vec![
            int(4),
            text("text in an integer column"),
            text("not a number"),
            text("12345"),
            text("text in a blob column"),
            text("abc"),
            text("maybe"),
            int(20261222),
            int(1798000000),
            json("not json"),
            bytes(&[0x00, 0xff]),
        ],
    ];

    let typed_in = run_ok(&conn, "SELECT * FROM all_types ORDER BY id")
        .await
        .remove(0);
    let page = conn
        .fetch_page(page_of(
            f.table("all_types"),
            vec![],
            vec![sort("id", false)],
            10,
            0,
        ))
        .await
        .unwrap();
    for (what, columns, rows) in [
        ("query", &typed_in.columns, &typed_in.rows),
        ("page", &page.columns, &page.rows),
    ] {
        assert_eq!(
            columns.iter().map(|c| c.name.as_str()).collect::<Vec<_>>(),
            names,
            "{what}"
        );
        assert_eq!(rows, &expected, "{what}");
    }
    assert_eq!(typed_in.columns[1].type_name, "INTEGER");
    assert_eq!(typed_in.columns[9].type_name, "JSON");
    assert_eq!(typed_in.columns[10].type_name, "");

    // Every value can be written back as it was read, in a transaction that
    // is rolled back; a new row with the same values reads back the same.
    let cells = |row: &[Value]| -> Vec<CellValue> {
        names
            .iter()
            .zip(row)
            .skip(1)
            .map(|(n, v)| cell(n, v.clone()))
            .collect()
    };
    let edits = EditSet {
        table: f.table("all_types"),
        key_is_primary: true,
        edits: vec![
            RowEdit::Update {
                key: vec![cell("id", int(1))],
                changes: cells(&expected[1]),
            },
            RowEdit::Update {
                key: vec![cell("id", int(2))],
                changes: cells(&expected[2]),
            },
            RowEdit::Update {
                key: vec![cell("id", int(3))],
                changes: cells(&expected[3]),
            },
            RowEdit::Update {
                key: vec![cell("id", int(4))],
                changes: cells(&expected[0]),
            },
        ],
    };
    assert_eq!(
        conn.check_edits(edits.clone()).await.unwrap().rows_affected,
        vec![1, 1, 1, 1]
    );
    let preview = conn.preview_edits(edits).unwrap().join("\n");
    let run = conn
        .run_query(format!("BEGIN;\n{preview}\nROLLBACK;"), None)
        .await;
    assert!(run.failure.is_none(), "{:?}\n{preview}", run.failure);
    assert!(
        run.results[1..5].iter().all(|r| r.rows_affected == Some(1)),
        "{:?}",
        run.results
    );
    let again = run_ok(&conn, "SELECT * FROM all_types ORDER BY id")
        .await
        .remove(0);
    assert_eq!(again.rows, expected, "nothing was saved");

    // Without a primary key the row is found by all its values.
    for row in &expected {
        let by_values = EditSet {
            table: f.table("all_types"),
            key_is_primary: false,
            edits: vec![RowEdit::Update {
                key: names
                    .iter()
                    .zip(row)
                    .map(|(n, v)| cell(n, v.clone()))
                    .collect(),
                changes: vec![cell("c_text", text("changed"))],
            }],
        };
        assert_eq!(
            conn.check_edits(by_values).await.unwrap().rows_affected,
            vec![1],
            "{row:?}"
        );
    }

    let results = run_ok(
        &conn,
        "SELECT 1 + 1, 1 / 2.0, 'a' || 'b', x'00ff', NULL, 9223372036854775807",
    )
    .await;
    assert_eq!(
        results[0].rows[0],
        vec![
            int(2),
            float(0.5),
            text("ab"),
            bytes(&[0, 255]),
            Value::Null,
            int(i64::MAX)
        ]
    );
}

#[tokio::test]
async fn statement_counts_and_foreign_keys() {
    let scratch = Scratch::new("counts.sqlite");
    let mut config = scratch.config();
    config.create_file = true;
    let conn = connect_sql(config).await.unwrap();
    let results = run_ok(
        &conn,
        "CREATE TABLE parent (id INTEGER PRIMARY KEY);\n\
         CREATE TABLE child (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parent (id));\n\
         INSERT INTO parent VALUES (1), (2), (3);\n\
         CREATE INDEX child_parent ON child (parent_id);\n\
         DELETE FROM parent WHERE id = 3;\n\
         INSERT INTO child VALUES (1, 1) RETURNING id, parent_id;",
    )
    .await;
    let affected: Vec<Option<u64>> = results.iter().map(|r| r.rows_affected).collect();
    // A statement that changes no row reports 0, not the count before it.
    assert_eq!(
        affected,
        [Some(0), Some(0), Some(3), Some(0), Some(1), None]
    );
    assert_eq!(results[5].rows, vec![vec![int(1), int(1)]]);

    // Foreign keys are enforced.
    let run = conn
        .run_query("INSERT INTO child VALUES (2, 99)".into(), None)
        .await;
    assert!(run.failure.unwrap().message.contains("FOREIGN KEY"));
}

#[tokio::test]
async fn structure_changes() {
    let Some(f) = ready() else { return };
    check_structure(&f).await;
}

#[tokio::test]
async fn triggers() {
    let Some(f) = ready() else { return };
    check_triggers(&f, |table, name, n| {
        format!(
            "CREATE TRIGGER {name} AFTER INSERT ON {table}\nBEGIN\n  UPDATE {table} SET n = {n} WHERE id = NEW.id;\nEND"
        )
    })
    .await;
}

#[tokio::test]
async fn definition_saving() {
    let Some(f) = ready() else { return };
    check_definition_saving(&f).await;
}

#[tokio::test]
async fn definitions() {
    let Some(f) = ready() else { return };
    check_definitions(
        &f,
        &[
            ("active_customers", ObjectKind::View, "from customers"),
            ("orders", ObjectKind::Table, "create table"),
        ],
    )
    .await;
}

#[tokio::test]
async fn table_script_and_facts() {
    let Some(f) = ready() else { return };
    let conn = f.connect().await;
    let script = conn
        .object_definition(TableRef::in_schema("main", "orders"), ObjectKind::Table)
        .await
        .unwrap();
    assert!(script.starts_with("CREATE TABLE"), "{script}");
    assert!(script.contains("CHECK (status IN"), "{script}");
    let facts = conn
        .table_facts(TableRef::in_schema("main", "big_table"))
        .await
        .unwrap();
    assert_eq!(facts.rows, Some(1_000_000));
    assert!(!facts.rows_estimated);
    assert!(facts.size_bytes.unwrap() > 1_000_000);

    let details = conn
        .table_details(TableRef::in_schema("main", "big_table"))
        .await
        .unwrap();
    let known: Vec<_> = details
        .iter()
        .map(|d| (d.key.as_str(), d.value.as_str()))
        .collect();
    assert_eq!(known[..2], [("kind", "Table"), ("rows", "1000000")]);
    assert_eq!(
        details.iter().map(|d| d.key.as_str()).collect::<Vec<_>>(),
        ["kind", "rows", "columns", "indexes", "triggers"]
    );
    let view = conn
        .table_details(TableRef::new("active_customers"))
        .await
        .unwrap();
    assert_eq!(view.len(), 2, "{view:?}");
    conn.disconnect().await;
}

#[tokio::test]
async fn counter() {
    let Some(f) = ready() else { return };
    check_counter(&f, "INTEGER PRIMARY KEY AUTOINCREMENT").await;
}

#[tokio::test]
async fn tells_every_statement() {
    let Some(f) = ready() else { return };
    check_statement_log(&f).await;
}

#[tokio::test]
async fn an_encrypted_file_opens_with_its_passphrase_or_its_raw_key() {
    let raw = format!("x'{}'", "0f".repeat(32));
    for (name, key) in [("pass", "it's \"secret\""), ("raw", raw.as_str())] {
        let scratch = Scratch::new(&format!("cipher-{name}.sqlite"));
        let mut config = scratch.config();
        config.create_file = true;
        config.passphrase = Some(key.to_string());
        let db = connect_sql(config.clone()).await.unwrap();
        let run = db
            .run_query(
                "CREATE TABLE a (b TEXT); INSERT INTO a VALUES ('hidden words')".into(),
                None,
            )
            .await;
        assert!(run.failure.is_none(), "{:?}", run.failure);
        db.disconnect().await;
        let bytes = std::fs::read(&scratch.0).unwrap();
        assert!(!bytes.starts_with(b"SQLite format 3"));
        assert!(!bytes.windows(12).any(|w| w == b"hidden words"));

        config.create_file = false;
        let db = connect_sql(config.clone()).await.unwrap();
        let run = db.run_query("SELECT b FROM a".into(), None).await;
        assert_eq!(
            run.results[0].rows[0][0].as_text().as_deref(),
            Some("hidden words")
        );
        db.disconnect().await;

        for wrong in [None, Some("wrong".to_string())] {
            config.passphrase = wrong;
            let error = connect_sql(config.clone()).await.err().unwrap();
            assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
        }
    }
}

#[tokio::test]
async fn files_of_older_encryption_open_and_a_plain_file_ignores_a_passphrase() {
    let scratch = Scratch::new("cipher3.sqlite");
    let made = rusqlite::Connection::open(&scratch.0).unwrap();
    made.pragma_update(None, "key", "old").unwrap();
    made.pragma_update(None, "cipher_compatibility", 3).unwrap();
    made.execute_batch("CREATE TABLE a (b); INSERT INTO a VALUES (7)")
        .unwrap();
    drop(made);
    let mut config = scratch.config();
    config.passphrase = Some("old".into());
    let db = connect_sql(config).await.unwrap();
    assert!(
        db.run_query("SELECT b FROM a".into(), None)
            .await
            .failure
            .is_none()
    );
    db.disconnect().await;

    let Some(f) = ready() else { return };
    let mut config = f.config;
    config.passphrase = Some("not needed".into());
    connect_sql(config).await.unwrap().disconnect().await;
}
