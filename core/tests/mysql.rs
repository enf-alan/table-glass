//! MySQL and MariaDB against the test servers of `scripts/testdb/up.sh`.
//! The same tests run against both; where the two differ, the test says so.

mod common;

use common::*;
use tableglass_core::*;

fn flavor(engine: Engine) -> Flavor {
    let (name, variable, port) = match engine {
        Engine::Mariadb => ("MariaDB", "MARIADB", 33062),
        _ => ("MySQL", "MYSQL", 33061),
    };
    Flavor {
        name,
        config: server_config(engine, variable, port),
        schema: None,
        weird_column: "back`tick",
        temp_keyword: "TEMPORARY",
        temp_schema: None,
        slow_sql: "SELECT SLEEP(30)",
        serial: "INT AUTO_INCREMENT PRIMARY KEY",
    }
}

async fn ready(engine: Engine) -> Option<Flavor> {
    let f = flavor(engine);
    available(f.name, &f.config).await.then_some(f)
}

fn dec(s: &str) -> Value {
    Value::Decimal { value: s.into() }
}
fn float(f: f64) -> Value {
    Value::Float { value: f }
}
fn bytes(b: &[u8]) -> Value {
    Value::Bytes { value: b.to_vec() }
}
fn uint(u: u64) -> Value {
    Value::UInt { value: u }
}

/// POINT(x y) the way MySQL stores it: SRID 0, then little-endian WKB.
fn point(x: f64, y: f64) -> Value {
    let mut b = vec![0, 0, 0, 0, 1, 1, 0, 0, 0];
    b.extend_from_slice(&x.to_le_bytes());
    b.extend_from_slice(&y.to_le_bytes());
    Value::Bytes { value: b }
}

/// Rows 1 and 2 of `all_types`, in column order.
fn expected_rows(mariadb: bool) -> Vec<(&'static str, Value, Value)> {
    // MariaDB has no JSON type of its own: JSON is text there.
    let json = |s: &str| {
        if mariadb {
            text(s)
        } else {
            Value::Json { value: s.into() }
        }
    };
    vec![
        ("id", int(1), int(2)),
        ("c_tinyint", int(12), int(-128)),
        ("c_smallint", int(1234), int(-32768)),
        ("c_mediumint", int(123456), int(-8388608)),
        ("c_int", int(123456789), int(-2147483648)),
        ("c_bigint", int(1234567890123), int(i64::MIN)),
        ("c_unsigned", uint(u64::MAX), uint(0)),
        ("c_decimal", dec("12345.678900"), dec("-0.000001")),
        ("c_float", float(1.5), float(-1.5)),
        ("c_double", float(std::f64::consts::E), float(0.0)),
        ("c_bit", uint(0b1010_1010), uint(0)),
        ("c_bool", int(1), int(0)),
        ("c_char", text("abc"), text("")),
        ("c_varchar", text("varchar value"), text("")),
        ("c_tinytext", text("tiny text"), text("")),
        ("c_text", text("text value"), text("")),
        ("c_mediumtext", text("medium text"), text("")),
        ("c_longtext", text("long text"), text("")),
        (
            "c_binary",
            bytes(&[0xde, 0xad, 0xbe, 0xef]),
            bytes(&[0, 0, 0, 0]),
        ),
        ("c_varbinary", bytes(&[1, 2]), bytes(&[])),
        ("c_blob", bytes(&[0, 0xff, 0, 0xff]), bytes(&[])),
        (
            "c_date",
            Value::Date {
                value: "2026-12-22".into(),
            },
            Value::Date {
                value: "1000-01-01".into(),
            },
        ),
        (
            "c_time",
            Value::Time {
                value: "13:45:30".into(),
            },
            Value::Time {
                value: "-838:59:59".into(),
            },
        ),
        (
            "c_datetime",
            Value::DateTime {
                value: "2026-12-22 13:45:30.123456".into(),
            },
            Value::DateTime {
                value: "9999-12-31 23:59:59.999999".into(),
            },
        ),
        (
            "c_timestamp",
            Value::DateTime {
                value: "2026-12-22 13:45:30".into(),
            },
            Value::DateTime {
                value: "1970-01-02 00:00:00".into(),
            },
        ),
        ("c_year", int(2026), int(1901)),
        ("c_enum", text("happy"), text("sad")),
        ("c_set", text("a,c"), text("")),
        ("c_json", json("{\"a\": 1, \"b\": [1, 2]}"), json("[]")),
        ("c_point", point(1.5, 2.5), point(0.0, 0.0)),
    ]
}

macro_rules! engine_tests {
    ($module:ident, $engine:expr) => {
        mod $module {
            use super::*;

            #[tokio::test]
            async fn test_connection_names_the_server() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_test_connection(&f).await;
            }

            #[tokio::test]
            async fn wrong_password() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_wrong_password(&f).await;
            }

            #[tokio::test]
            async fn unreachable_host() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_unreachable_host(&f).await;
            }

            #[tokio::test]
            async fn unknown_database() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_unknown_database(&f).await;
            }

            #[tokio::test]
            async fn tls() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                super::tls(&f).await;
            }

            #[tokio::test]
            async fn connects_from_a_url() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                let scheme = if $engine == Engine::Mariadb {
                    "mariadb"
                } else {
                    "mysql"
                };
                let url = format!(
                    "{scheme}://{}:{}@{}:{}/{}?ssl-mode=DISABLED",
                    user(),
                    password(),
                    f.config.host,
                    f.config.port.unwrap(),
                    database()
                );
                let config = parse_connection_url(url).unwrap();
                assert_eq!(config.engine, $engine);
                assert!(test_connection(config, None).await.unwrap().starts_with(f.name));
            }

            #[tokio::test]
            async fn databases_and_objects() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                super::databases_and_objects(&f).await;
            }

            #[tokio::test]
            async fn table_structure() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                structure(&f).await;
            }

            #[tokio::test]
            async fn the_empty_table() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_empty_table(&f).await;
            }

            #[tokio::test]
            async fn the_table_without_a_primary_key() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_no_primary_key(&f).await;
            }

            #[tokio::test]
            async fn the_weird_table() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_weird_table(&f).await;
            }

            #[tokio::test]
            async fn unicode_names_and_values() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_unicode(&f).await;
            }

            #[tokio::test]
            async fn paging_and_filtering_a_million_rows() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_big_table(&f).await;
            }

            #[tokio::test]
            async fn cancel_a_slow_query() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_cancel(&f).await;
            }

            #[tokio::test]
            async fn ping_and_estimate() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_ping(&f, "SELECT CONNECTION_ID()", |n| format!("KILL {n}")).await;
                check_estimate(&f, "ANALYZE TABLE big_table").await;
                assert!(f.connect().await.tls_cipher().await.is_ok());
            }

            #[tokio::test]
            async fn several_statements() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_multiple_statements(&f).await;
            }

            #[tokio::test]
            async fn edits_in_a_transaction() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_edits(&f).await;
            }

            #[tokio::test]
            async fn structure_changes() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_structure(&f).await;
            }

            #[tokio::test]
            async fn counter_and_column_order() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_counter(&f, "int AUTO_INCREMENT PRIMARY KEY").await;
                check_column_order(&f).await;
            }

            #[tokio::test]
            async fn checks() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_checks(&f).await;
            }

            #[tokio::test]
            async fn triggers() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_triggers(&f, |table, name, n| {
                    format!(
                        "CREATE TRIGGER {name} BEFORE INSERT ON {table}\nFOR EACH ROW\nSET NEW.n = {n}"
                    )
                })
                .await;
            }

            #[tokio::test]
            async fn definition_saving() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_definition_saving(&f).await;
            }

            #[tokio::test]
            async fn definitions() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                check_definitions(
                    &f,
                    &[
                        ("active_customers", ObjectKind::View, "customers"),
                        ("customer_order_count", ObjectKind::Function, "returns"),
                        ("orders_for_customer", ObjectKind::Procedure, "procedure"),
                        ("orders", ObjectKind::Table, "create table"),
                    ],
                )
                .await;
            }

            #[tokio::test]
            async fn every_type() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                super::every_type(&f).await;
            }

            #[tokio::test]
            async fn procedures_and_switching_database() {
                let Some(f) = ready($engine).await else {
                    return;
                };
                super::procedures_and_switching_database(&f).await;
            }
        }
    };
}

engine_tests!(mysql, Engine::Mysql);
engine_tests!(mariadb, Engine::Mariadb);

async fn tls(f: &Flavor) {
    // Both test servers make their own certificate when they start, so an
    // encrypted connection works when the certificate is not checked…
    let mut config = f.config.clone();
    config.tls = TlsMode::Required;
    let conn = connect_sql(config.clone()).await.unwrap();
    let cipher = run_ok(&conn, "SHOW SESSION STATUS LIKE 'Ssl_cipher'").await;
    assert!(
        !string(&cipher[0].rows[0][1]).is_empty(),
        "the connection is not encrypted"
    );
    config.tls = TlsMode::Preferred;
    assert!(test_connection(config.clone(), None).await.is_ok());
    // …and fails clearly when it is checked, because nobody signed it.
    config.tls = TlsMode::VerifyFull;
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Tls { .. }), "{error:?}");
    assert!(error.message().contains("encrypted"), "{error:?}");
    // Without TLS the session has no cipher.
    let plain = f.connect().await;
    let cipher = run_ok(&plain, "SHOW SESSION STATUS LIKE 'Ssl_cipher'").await;
    assert_eq!(string(&cipher[0].rows[0][1]), "");
}

async fn databases_and_objects(f: &Flavor) {
    let conn = f.connect().await;
    let databases = conn.list_databases().await.unwrap();
    let current: Vec<&str> = databases
        .iter()
        .filter(|d| d.is_current)
        .map(|d| d.name.as_str())
        .collect();
    assert_eq!(current, ["tableglass"]);
    assert!(databases.iter().any(|d| d.name == "tableglass_other"));
    assert!(
        conn.list_schemas().await.unwrap().is_empty(),
        "MySQL has no schemas inside a database"
    );

    let objects = conn.list_objects(None).await.unwrap();
    let find = |name: &str| {
        objects
            .iter()
            .find(|o| o.name == name)
            .unwrap_or_else(|| panic!("{name} is missing from {objects:?}"))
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
        assert_eq!(find(table).kind, ObjectKind::Table, "{table}");
    }
    assert_eq!(find("active_customers").kind, ObjectKind::View);
    assert_eq!(find("active_customers").comment, None);
    assert_eq!(
        find("customers").comment.as_deref(),
        Some("People who buy things")
    );
    assert_eq!(find("customers").schema.as_deref(), Some("tableglass"));
    let function = find("customer_order_count");
    assert_eq!(function.kind, ObjectKind::Function);
    assert!(
        function
            .arguments
            .as_deref()
            .unwrap()
            .starts_with("wanted_customer int"),
        "{function:?}"
    );
    let procedure = find("orders_for_customer");
    assert_eq!(procedure.kind, ObjectKind::Procedure);
    assert!(
        procedure
            .arguments
            .as_deref()
            .unwrap()
            .starts_with("IN wanted_customer int"),
        "{procedure:?}"
    );

    // Another database is listed by name, without switching to it.
    let other = conn
        .list_objects(Some("tableglass_other".into()))
        .await
        .unwrap();
    assert_eq!(
        other.iter().map(|o| o.name.as_str()).collect::<Vec<_>>(),
        ["notes"]
    );
    let notes = conn
        .fetch_page(page_of(
            TableRef::in_schema("tableglass_other", "notes"),
            vec![],
            vec![],
            10,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(notes.rows.len(), 1);
}

async fn structure(f: &Flavor) {
    let conn = f.connect().await;
    let customers = conn.table_structure(f.table("customers")).await.unwrap();
    assert_eq!(customers.comment.as_deref(), Some("People who buy things"));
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
    assert!(id.data_type.starts_with("int"), "{id:?}");
    assert_eq!(by_name("email").data_type, "varchar(255)");
    let country = by_name("country");
    assert_eq!(country.data_type, "char(2)");
    assert!(
        country.default_value.as_deref().unwrap().contains("US"),
        "{country:?}"
    );
    assert_eq!(country.comment.as_deref(), Some("ISO 3166-1 alpha-2 code"));
    assert!(!country.nullable && !country.is_auto_increment);
    let notes = by_name("notes");
    assert!(notes.nullable && notes.comment.is_none());
    assert_eq!(notes.default_value, None, "no default is not the text NULL");
    assert_eq!(customers.indexes[0].name, "PRIMARY");
    assert!(customers.indexes[0].is_primary && customers.indexes[0].is_unique);
    assert!(
        customers
            .indexes
            .iter()
            .any(|i| i.is_unique && !i.is_primary && i.columns == ["email"])
    );
    assert_eq!(customers.triggers.len(), 1);
    let trigger = &customers.triggers[0];
    assert_eq!(
        (
            trigger.name.as_str(),
            trigger.timing.as_str(),
            trigger.event.as_str()
        ),
        ("customers_trim_email", "BEFORE", "INSERT")
    );
    assert!(
        trigger.definition.contains("TRIM(NEW.email)"),
        "{trigger:?}"
    );

    let orders = conn.table_structure(f.table("orders")).await.unwrap();
    let index = orders
        .indexes
        .iter()
        .find(|i| i.name == "orders_status_placed_idx")
        .unwrap();
    assert_eq!(index.columns, ["status", "placed_at"]);
    assert!(!index.is_unique);
    assert_eq!(index.method.as_deref(), Some("btree"));
    assert_eq!(orders.foreign_keys.len(), 1);
    let key = &orders.foreign_keys[0];
    assert_eq!(key.name, "orders_customer_fk");
    assert_eq!(key.columns, ["customer_id"]);
    assert_eq!(key.referenced_table, "customers");
    assert_eq!(key.referenced_schema.as_deref(), Some("tableglass"));
    assert_eq!(key.referenced_columns, ["id"]);
    assert_eq!(key.on_delete, "CASCADE");
    let status = orders.columns.iter().find(|c| c.name == "status").unwrap();
    assert_eq!(
        status.data_type,
        "enum('pending','paid','shipped','cancelled')"
    );
    assert!(status.default_value.as_deref().unwrap().contains("pending"));

    let items = conn.table_structure(f.table("order_items")).await.unwrap();
    assert_eq!(items.indexes[0].columns, ["order_id", "product_id"]);
    assert_eq!(items.columns.iter().filter(|c| c.is_primary_key).count(), 2);
    assert_eq!(items.foreign_keys.len(), 2);

    assert_eq!(
        conn.list_columns(f.table("active_customers"))
            .await
            .unwrap()
            .len(),
        4
    );
    assert!(
        conn.table_structure(f.table("active_customers"))
            .await
            .unwrap()
            .comment
            .is_none()
    );
    let error = conn
        .table_structure(f.table("no_such_table"))
        .await
        .unwrap_err();
    assert!(error.message().contains("no_such_table"), "{error:?}");
}

async fn every_type(f: &Flavor) {
    let conn = f.connect().await;
    let mariadb = f.config.engine == Engine::Mariadb;
    let expected = expected_rows(mariadb);

    // A typed-in query (text protocol) and a table page (binary protocol)
    // must give the same values.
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
        assert_eq!(rows.len(), 3, "{what}");
        assert_eq!(columns.len(), expected.len(), "{what}");
        for (i, (name, ordinary, edge)) in expected.iter().enumerate() {
            assert_eq!(&columns[i].name, name, "{what}");
            assert_eq!(&rows[0][i], ordinary, "{what} row 1 {name}");
            assert_eq!(&rows[1][i], edge, "{what} row 2 {name}");
            if i > 0 {
                assert_eq!(rows[2][i], Value::Null, "{what} row 3 {name}");
            }
        }
    }
    let type_of = |name: &str| {
        typed_in.columns[column_index(&typed_in.columns, name)]
            .type_name
            .clone()
    };
    assert_eq!(type_of("c_int"), "INT");
    assert_eq!(type_of("c_unsigned"), "BIGINT UNSIGNED");
    assert_eq!(type_of("c_varchar"), "VARCHAR");
    assert_eq!(type_of("c_blob"), "BLOB");
    assert_eq!(type_of("c_text"), "TEXT");
    assert_eq!(type_of("c_datetime"), "DATETIME");
    assert_eq!(type_of("c_decimal"), "DECIMAL");

    // Every value can be written back as it was read, in a transaction that
    // is rolled back.
    let to_edge: Vec<CellValue> = expected
        .iter()
        .skip(1)
        .map(|(n, _, e)| cell(n, e.clone()))
        .collect();
    let to_null: Vec<CellValue> = expected
        .iter()
        .skip(1)
        .map(|(n, _, _)| cell(n, Value::Null))
        .collect();
    let to_ordinary: Vec<CellValue> = expected
        .iter()
        .skip(1)
        .map(|(n, o, _)| cell(n, o.clone()))
        .collect();
    let edits = EditSet {
        table: f.table("all_types"),
        key_is_primary: true,
        edits: vec![
            RowEdit::Update {
                key: vec![cell("id", int(1))],
                changes: to_edge,
            },
            RowEdit::Update {
                key: vec![cell("id", int(2))],
                changes: to_null,
            },
            RowEdit::Update {
                key: vec![cell("id", int(3))],
                changes: to_ordinary.clone(),
            },
            RowEdit::Insert {
                values: std::iter::once(cell("id", int(4)))
                    .chain(to_ordinary)
                    .collect(),
            },
        ],
    };
    assert_eq!(
        conn.check_edits(edits.clone()).await.unwrap().rows_affected,
        vec![1, 1, 1, 1]
    );
    assert_eq!(
        number(&scalar(&conn, "SELECT COUNT(*) FROM all_types").await),
        3.0
    );
    // The preview is SQL the server accepts as it stands.
    let preview = conn.preview_edits(edits).unwrap().join("\n");
    let run = conn
        .run_query(format!("START TRANSACTION;\n{preview}\nROLLBACK;"), None)
        .await;
    assert!(run.failure.is_none(), "{:?}\n{preview}", run.failure);
    assert_eq!(run.results.len(), 6);
    assert!(
        run.results[1..5].iter().all(|r| r.rows_affected == Some(1)),
        "{:?}",
        run.results
    );
    assert_eq!(
        number(&scalar(&conn, "SELECT COUNT(*) FROM all_types").await),
        3.0
    );

    // Expressions.
    let results = run_ok(
        &conn,
        "SELECT 1 + 1 AS a, 1 / 3 AS b, NOW() IS NOT NULL AS c, CAST('x' AS BINARY) AS d, \
                NULL AS e, 18446744073709551615 AS f, -1.5e0 AS g, CAST(5 AS UNSIGNED) AS h",
    )
    .await;
    let row = &results[0].rows[0];
    assert_eq!(row[0], int(2));
    assert_eq!(row[1], dec("0.3333"));
    assert_eq!(row[2], int(1));
    assert_eq!(row[3], bytes(b"x"));
    assert_eq!(row[4], Value::Null);
    assert_eq!(number(&row[5]), 18446744073709551615.0);
    assert_eq!(row[6], float(-1.5));
    assert_eq!(number(&row[7]), 5.0);
}

async fn procedures_and_switching_database(f: &Flavor) {
    let conn = f.connect().await;
    // A procedure gives its rows and then its own "done" result.
    let results = run_ok(
        &conn,
        "CALL orders_for_customer(1); SELECT customer_order_count(1)",
    )
    .await;
    let rows = &results[0];
    assert_eq!(
        rows.columns
            .iter()
            .map(|c| c.name.as_str())
            .collect::<Vec<_>>(),
        ["id", "status", "total", "placed_at"]
    );
    assert_eq!(rows.rows.len(), 5);
    let last = results.last().unwrap();
    assert_eq!(number(&last.rows[0][0]), 5.0);

    // USE moves the connection to another database.
    run_ok(&conn, "USE tableglass_other").await;
    let databases = conn.list_databases().await.unwrap();
    assert!(
        databases
            .iter()
            .any(|d| d.name == "tableglass_other" && d.is_current)
    );
    assert_eq!(conn.list_objects(None).await.unwrap().len(), 1);
    assert_eq!(
        number(&scalar(&conn, "SELECT COUNT(*) FROM notes").await),
        1.0
    );
}

/// Columns are moved, and a collation of their own stays with them.
async fn check_column_order(f: &Flavor) {
    let conn = f.connect().await;
    let name = format!("tg_order_{}", std::process::id());
    run_ok(&conn, &format!("DROP TABLE IF EXISTS {name}")).await;
    run_ok(
        &conn,
        &format!(
            "CREATE TABLE {name} (a int, b varchar(20) CHARACTER SET latin1 COLLATE latin1_bin NOT NULL DEFAULT 'x', \
             c int, d int GENERATED ALWAYS AS (a + c) VIRTUAL)"
        ),
    )
    .await;
    let read = || async { conn.table_structure(f.table(&name)).await.unwrap().columns };
    let before = read().await;
    assert_eq!(before[1].extra.as_deref(), Some("COLLATE latin1_bin"));
    let shift = |column: &ColumnInfo, after: Option<&str>| StructureChange::MoveColumn {
        column: ColumnSpec::from(column),
        after: after.map(String::from),
    };
    conn.apply_structure(
        f.table(&name),
        vec![shift(&before[1], None), shift(&before[0], Some("c"))],
    )
    .await
    .unwrap();
    let after = read().await;
    let names: Vec<&str> = after.iter().map(|c| c.name.as_str()).collect();
    assert_eq!(names, ["b", "c", "a", "d"]);
    assert_eq!(after[0], before[1]);
    let refused = conn
        .apply_structure(f.table(&name), vec![shift(&after[3], None)])
        .await;
    assert!(refused.unwrap_err().to_string().contains("computed"));
    run_ok(&conn, &format!("DROP TABLE {name}")).await;
    conn.disconnect().await;
}

#[tokio::test]
async fn a_statement_larger_than_the_server_takes() {
    for engine in [Engine::Mysql, Engine::Mariadb] {
        let Some(f) = ready(engine).await else {
            continue;
        };
        let conn = f.connect().await;
        let limit = match scalar(&conn, "SELECT @@max_allowed_packet").await {
            Value::UInt { value } => value as usize,
            Value::Int { value } => value as usize,
            other => panic!("{other:?}"),
        };
        let sql = format!("SELECT LENGTH('{}')", "x".repeat(limit));
        let outcome = conn.run_query(sql, None).await;
        let message = format!("{outcome:?}");
        assert!(
            message.contains("larger than the server accepts"),
            "{}",
            &message[..message.len().min(300)]
        );
        // The connection is still there.
        assert_eq!(scalar(&conn, "SELECT 1").await, Value::Int { value: 1 });
    }
}

#[tokio::test]
async fn tells_every_statement() {
    for engine in [Engine::Mysql, Engine::Mariadb] {
        let Some(f) = ready(engine).await else {
            continue;
        };
        check_statement_log(&f).await;
    }
}

async fn check_encoding(engine: Engine) {
    let Some(f) = ready(engine).await else { return };
    let conn = f.connect().await;
    // UTF-8 written into a latin1 column, as old programs did, and a real latin1 text.
    run_ok(
        &conn,
        "CREATE TEMPORARY TABLE tg_enc (id INT PRIMARY KEY, a VARCHAR(20) CHARACTER SET latin1, b VARCHAR(20) CHARACTER SET cp1251); \
         INSERT INTO tg_enc VALUES (1, CONVERT(X'5A6FC3AB' USING latin1), 'Мир')",
    )
    .await;
    let a = "SELECT a FROM tg_enc";
    let b = "SELECT b FROM tg_enc";
    assert_eq!(scalar(&conn, a).await, text("ZoÃ«"));
    assert_eq!(scalar(&conn, b).await, text("Мир"));
    conn.view_using_encoding(Some("utf8".into())).await.unwrap();
    assert_eq!(scalar(&conn, a).await, text("Zoë"));
    conn.view_using_encoding(Some("cp1251".into()))
        .await
        .unwrap();
    assert_eq!(scalar(&conn, b).await, text("Мир"));
    conn.view_using_encoding(None).await.unwrap();
    assert_eq!(scalar(&conn, a).await, text("ZoÃ«"));
    conn.disconnect().await;
}

#[tokio::test]
async fn mysql_text_in_another_encoding() {
    check_encoding(Engine::Mysql).await;
}

#[tokio::test]
async fn mariadb_text_in_another_encoding() {
    check_encoding(Engine::Mariadb).await;
}
