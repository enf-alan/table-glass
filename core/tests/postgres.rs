//! PostgreSQL against the test server of `scripts/testdb/up.sh`.

mod common;

use common::*;
use tableglass_core::*;

fn flavor() -> Flavor {
    Flavor {
        name: "PostgreSQL",
        config: server_config(Engine::Postgres, "POSTGRES", 54320),
        schema: None,
        weird_column: "quote\"inside",
        temp_keyword: "TEMP",
        temp_schema: None,
        slow_sql: "SELECT pg_sleep(30)",
        serial: "SERIAL PRIMARY KEY",
    }
}

async fn ready() -> Option<Flavor> {
    let f = flavor();
    available("PostgreSQL", &f.config).await.then_some(f)
}

#[tokio::test]
async fn test_connection_names_the_server() {
    let Some(f) = ready().await else { return };
    check_test_connection(&f).await;
}

#[tokio::test]
async fn wrong_password() {
    let Some(f) = ready().await else { return };
    check_wrong_password(&f).await;
}

#[tokio::test]
async fn unreachable_host() {
    let Some(f) = ready().await else { return };
    check_unreachable_host(&f).await;
}

#[tokio::test]
async fn unknown_database() {
    let Some(f) = ready().await else { return };
    check_unknown_database(&f).await;
}

#[tokio::test]
async fn tls_failure() {
    let Some(f) = ready().await else { return };
    // The test server has no TLS, so asking for it must fail clearly…
    let mut config = f.config.clone();
    config.tls = TlsMode::Required;
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::Tls { .. }), "{error:?}");
    assert!(error.message().contains("encrypted"), "{error:?}");
    // …while "preferred" goes on without it.
    config.tls = TlsMode::Preferred;
    assert!(
        test_connection(config, None)
            .await
            .unwrap()
            .starts_with("PostgreSQL ")
    );
}

#[tokio::test]
async fn connects_from_a_url() {
    let Some(f) = ready().await else { return };
    let url = format!(
        "postgres://{}:{}@{}:{}/{}?sslmode=disable",
        user(),
        password(),
        f.config.host,
        f.config.port.unwrap(),
        database()
    );
    let config = parse_connection_url(url).unwrap();
    assert!(
        test_connection(config, None)
            .await
            .unwrap()
            .starts_with("PostgreSQL ")
    );
}

#[tokio::test]
async fn databases_schemas_and_objects() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;

    let databases = conn.list_databases().await.unwrap();
    let current: Vec<&str> = databases
        .iter()
        .filter(|d| d.is_current)
        .map(|d| d.name.as_str())
        .collect();
    assert_eq!(current, ["tableglass"]);
    assert!(databases.iter().any(|d| d.name == "tableglass_other"));
    assert!(databases.iter().all(|d| !d.name.starts_with("template")));

    let schemas = conn.list_schemas().await.unwrap();
    assert!(schemas.iter().any(|s| s.name == "public" && s.is_default));
    assert!(schemas.iter().any(|s| s.name == "sales" && !s.is_default));
    assert!(schemas.iter().all(|s| !s.name.starts_with("pg_")));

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
    assert_eq!(kind("order_totals"), ObjectKind::MaterializedView);
    assert_eq!(kind("customer_order_count"), ObjectKind::Function);
    let function = objects
        .iter()
        .find(|o| o.name == "customer_order_count")
        .unwrap();
    assert_eq!(
        function.arguments.as_deref(),
        Some("wanted_customer integer")
    );
    let customers = objects.iter().find(|o| o.name == "customers").unwrap();
    assert_eq!(customers.comment.as_deref(), Some("People who buy things"));
    assert_eq!(customers.schema.as_deref(), Some("public"));

    let sales = conn.list_objects(Some("sales".into())).await.unwrap();
    assert_eq!(
        sales.iter().map(|o| o.name.as_str()).collect::<Vec<_>>(),
        ["regions"]
    );
    let regions = conn
        .fetch_page(page_of(
            TableRef::in_schema("sales", "regions"),
            vec![],
            vec![sort("code", false)],
            10,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(regions.rows.len(), 3);
    assert_eq!(string(&regions.rows[0][0]), "AS");

    // The second database is reached with a connection of its own.
    let mut other = f.config.clone();
    other.database = "tableglass_other".into();
    let other = connect_sql(other).await.unwrap();
    let notes = other.list_objects(None).await.unwrap();
    assert!(
        notes
            .iter()
            .any(|o| o.name == "notes" && o.kind == ObjectKind::Table)
    );
}

#[tokio::test]
async fn table_structure() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;

    let customers = conn.table_structure(f.table("customers")).await.unwrap();
    assert_eq!(customers.comment.as_deref(), Some("People who buy things"));
    let by_name = |name: &str| {
        customers
            .columns
            .iter()
            .find(|c| c.name == name)
            .unwrap()
            .clone()
    };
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
    let id = by_name("id");
    assert!(id.is_primary_key && id.is_auto_increment && !id.nullable);
    assert_eq!(id.data_type, "integer");
    assert_eq!(by_name("email").data_type, "character varying(255)");
    let country = by_name("country");
    assert_eq!(country.data_type, "character(2)");
    assert_eq!(country.default_value.as_deref(), Some("'US'::bpchar"));
    assert_eq!(country.comment.as_deref(), Some("ISO 3166-1 alpha-2 code"));
    assert!(!country.nullable && !country.is_primary_key && !country.is_auto_increment);
    let notes = by_name("notes");
    assert!(notes.nullable && notes.default_value.is_none() && notes.comment.is_none());
    assert_eq!(by_name("created_at").data_type, "timestamp with time zone");
    assert!(
        customers
            .indexes
            .iter()
            .any(|i| i.is_primary && i.columns == ["id"] && i.is_unique)
    );
    assert!(
        customers
            .indexes
            .iter()
            .any(|i| !i.is_primary && i.is_unique && i.columns == ["email"])
    );

    let orders = conn.table_structure(f.table("orders")).await.unwrap();
    let index = orders
        .indexes
        .iter()
        .find(|i| i.name == "orders_status_placed_idx")
        .unwrap();
    assert_eq!(index.columns, ["status", "placed_at"]);
    assert!(!index.is_unique && !index.is_primary);
    assert_eq!(index.method.as_deref(), Some("btree"));
    assert_eq!(
        orders.indexes[0].name, "orders_pkey",
        "the primary key comes first"
    );
    assert_eq!(orders.foreign_keys.len(), 1);
    let key = &orders.foreign_keys[0];
    assert_eq!(key.columns, ["customer_id"]);
    assert_eq!(key.referenced_table, "customers");
    assert_eq!(key.referenced_schema.as_deref(), Some("public"));
    assert_eq!(key.referenced_columns, ["id"]);
    assert_eq!(key.on_delete, "CASCADE");
    assert_eq!(key.on_update, "NO ACTION");
    assert_eq!(orders.triggers.len(), 1);
    let trigger = &orders.triggers[0];
    assert_eq!(trigger.name, "orders_touch_updated_at");
    assert_eq!(trigger.timing, "BEFORE");
    assert_eq!(trigger.event, "UPDATE");
    assert!(
        trigger.definition.contains("touch_updated_at()"),
        "{trigger:?}"
    );
    let status = orders.columns.iter().find(|c| c.name == "status").unwrap();
    assert_eq!(status.data_type, "order_status");

    let items = conn.table_structure(f.table("order_items")).await.unwrap();
    assert_eq!(items.indexes[0].columns, ["order_id", "product_id"]);
    assert_eq!(items.columns.iter().filter(|c| c.is_primary_key).count(), 2);
    assert_eq!(items.foreign_keys.len(), 2);

    // Views and materialized views have columns too.
    let view = conn
        .list_columns(f.table("active_customers"))
        .await
        .unwrap();
    assert_eq!(view.len(), 4);
    let totals = conn.list_columns(f.table("order_totals")).await.unwrap();
    assert_eq!(totals.len(), 3);
    assert_eq!(
        conn.list_indexes(f.table("big_table")).await.unwrap().len(),
        2
    );
    assert!(
        conn.list_foreign_keys(f.table("customers"))
            .await
            .unwrap()
            .is_empty()
    );
    assert!(
        conn.list_triggers(f.table("customers"))
            .await
            .unwrap()
            .is_empty()
    );

    let error = conn
        .table_structure(f.table("no_such_table"))
        .await
        .unwrap_err();
    assert!(error.message().contains("no_such_table"), "{error:?}");
}

#[tokio::test]
async fn the_empty_table() {
    let Some(f) = ready().await else { return };
    check_empty_table(&f).await;
}

#[tokio::test]
async fn the_table_without_a_primary_key() {
    let Some(f) = ready().await else { return };
    check_no_primary_key(&f).await;
}

#[tokio::test]
async fn the_weird_table() {
    let Some(f) = ready().await else { return };
    check_weird_table(&f).await;
}

#[tokio::test]
async fn unicode_names_and_values() {
    let Some(f) = ready().await else { return };
    check_unicode(&f).await;
}

#[tokio::test]
async fn paging_and_filtering_a_million_rows() {
    let Some(f) = ready().await else { return };
    check_big_table(&f).await;
}

#[tokio::test]
async fn cancel_a_slow_query() {
    let Some(f) = ready().await else { return };
    check_cancel(&f).await;
}

#[tokio::test]
async fn a_late_cancel_does_not_stop_the_next_query() {
    let Some(f) = ready().await else { return };
    check_late_cancel(f.connect().await, 300).await;
}

#[tokio::test]
async fn several_statements() {
    let Some(f) = ready().await else { return };
    check_multiple_statements(&f).await;
}

#[tokio::test]
async fn edits_in_a_transaction() {
    let Some(f) = ready().await else { return };
    check_edits(&f).await;
}

fn dec(s: &str) -> Value {
    Value::Decimal { value: s.into() }
}

/// Row 1 (ordinary values) and row 2 (edge values) of `all_types`, in column order.
fn expected_rows() -> (Vec<(&'static str, Value)>, Vec<Value>) {
    let ordinary = vec![
        ("id", int(1)),
        ("c_smallint", int(123)),
        ("c_integer", int(123456)),
        ("c_bigint", int(1234567890123)),
        ("c_numeric", dec("12345.678900")),
        ("c_real", Value::Float { value: 1.5 }),
        (
            "c_double",
            Value::Float {
                value: std::f64::consts::E,
            },
        ),
        ("c_money", text("$19.99")),
        ("c_boolean", Value::Bool { value: true }),
        ("c_char", text("abc  ")),
        ("c_varchar", text("varchar value")),
        ("c_text", text("text value")),
        (
            "c_bytea",
            Value::Bytes {
                value: vec![0xde, 0xad, 0xbe, 0xef],
            },
        ),
        (
            "c_date",
            Value::Date {
                value: "2026-12-22".into(),
            },
        ),
        (
            "c_time",
            Value::Time {
                value: "13:45:30".into(),
            },
        ),
        (
            "c_timetz",
            Value::Time {
                value: "13:45:30+08".into(),
            },
        ),
        (
            "c_timestamp",
            Value::DateTime {
                value: "2026-12-22 13:45:30".into(),
            },
        ),
        (
            "c_timestamptz",
            Value::DateTimeTz {
                value: "2026-12-22 13:45:30+00".into(),
            },
        ),
        ("c_interval", text("1 day 02:03:04")),
        (
            "c_uuid",
            Value::Uuid {
                value: "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11".into(),
            },
        ),
        (
            "c_json",
            Value::Json {
                value: "{\"a\": 1, \"b\": [1, 2]}".into(),
            },
        ),
        (
            "c_jsonb",
            Value::Json {
                value: "{\"a\": 1, \"b\": [1, 2]}".into(),
            },
        ),
        ("c_xml", text("<a>text</a>")),
        ("c_inet", text("192.168.1.10")),
        ("c_cidr", text("10.0.0.0/8")),
        ("c_macaddr", text("08:00:2b:01:02:03")),
        (
            "c_int_array",
            Value::Array {
                values: vec![int(1), int(2), int(3)],
            },
        ),
        (
            "c_text_array",
            Value::Array {
                values: vec![text("one"), text("two words"), text("with \"quote\"")],
            },
        ),
        ("c_int4range", text("[1,10)")),
        ("c_tsvector", text("'brown':3 'fox':4 'quick':2 'the':1")),
        ("c_point", text("(1.5,2.5)")),
        ("c_bit", text("10101010")),
        ("c_varbit", text("1010")),
        ("c_enum", text("happy")),
    ];
    let edge = vec![
        int(2),
        int(-32768),
        int(-2147483648),
        int(9223372036854775807),
        dec("-0.000001"),
        Value::Float { value: f64::NAN },
        Value::Float {
            value: f64::INFINITY,
        },
        text("-$0.01"),
        Value::Bool { value: false },
        text("     "),
        text(""),
        text(""),
        Value::Bytes { value: vec![] },
        Value::Date {
            value: "0001-01-01".into(),
        },
        Value::Time {
            value: "00:00:00".into(),
        },
        Value::Time {
            value: "23:59:59.999999-12".into(),
        },
        Value::DateTime {
            value: "9999-12-31 23:59:59.999999".into(),
        },
        Value::DateTimeTz {
            value: "1970-01-01 00:00:00+00".into(),
        },
        text("-1 years"),
        Value::Uuid {
            value: "00000000-0000-0000-0000-000000000000".into(),
        },
        Value::Json {
            value: "null".into(),
        },
        Value::Json { value: "[]".into() },
        text("<empty/>"),
        text("::1"),
        text("::/0"),
        text("ff:ff:ff:ff:ff:ff"),
        Value::Array { values: vec![] },
        Value::Array {
            values: vec![Value::Null, text("")],
        },
        text("empty"),
        text(""),
        text("(0,0)"),
        text("00000000"),
        text(""),
        text("sad"),
    ];
    (ordinary, edge)
}

fn same(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Float { value: x }, Value::Float { value: y }) => {
            (x.is_nan() && y.is_nan()) || x == y
        }
        _ => a == b,
    }
}

#[tokio::test]
async fn every_type() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;
    let (ordinary, edge) = expected_rows();

    // The same values must come back from a typed-in query and from a table page.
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
        assert_eq!(columns.len(), ordinary.len(), "{what}");
        for (i, (name, expected)) in ordinary.iter().enumerate() {
            assert_eq!(&columns[i].name, name, "{what}");
            assert!(
                same(&rows[0][i], expected),
                "{what} row 1 {name}: {:?} is not {expected:?}",
                rows[0][i]
            );
            assert!(
                same(&rows[1][i], &edge[i]),
                "{what} row 2 {name}: {:?} is not {:?}",
                rows[1][i],
                edge[i]
            );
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
    assert_eq!(type_of("c_integer"), "int4");
    assert_eq!(type_of("c_text_array"), "_text");
    assert_eq!(type_of("c_enum"), "mood");
    assert_eq!(type_of("c_timestamptz"), "timestamptz");

    // Every value can be written back as it was read: update row 1 with its
    // own values plus row 2's, in a transaction that is rolled back.
    let names: Vec<&str> = ordinary.iter().map(|(n, _)| *n).collect();
    let to_edge: Vec<CellValue> = names
        .iter()
        .zip(&edge)
        .skip(1)
        .map(|(n, v)| cell(n, v.clone()))
        .collect();
    let to_null: Vec<CellValue> = names.iter().skip(1).map(|n| cell(n, Value::Null)).collect();
    let to_ordinary: Vec<CellValue> = ordinary
        .iter()
        .skip(1)
        .map(|(n, v)| cell(n, v.clone()))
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
        .run_query(format!("BEGIN;\n{preview}\nROLLBACK;"), None)
        .await;
    assert!(run.failure.is_none(), "{:?}\n{preview}", run.failure);
    assert_eq!(run.results.len(), 6);
    assert!(run.results[1..5].iter().all(|r| r.rows_affected == Some(1)));

    // Without a primary key the row is found by all its values, also for the
    // types that have no "=" (json, xml, point).
    let all_columns: Vec<CellValue> = ordinary.iter().map(|(n, v)| cell(n, v.clone())).collect();
    let by_values = EditSet {
        table: f.table("all_types"),
        key_is_primary: false,
        edits: vec![RowEdit::Update {
            key: all_columns,
            changes: vec![cell("c_text", text("changed"))],
        }],
    };
    assert_eq!(
        conn.check_edits(by_values).await.unwrap().rows_affected,
        vec![1]
    );

    // Expressions and odd results.
    let results = run_ok(
        &conn,
        "SELECT 1::int2 AS a, 'x'::\"char\" AS b, ARRAY[[1,2],[3,4]] AS c, NULL::int[] AS d, \
                '{\"k\": null}'::jsonb -> 'k' AS e, now() - now() AS f, 10::oid AS g, \
                ARRAY['2026-01-02'::date] AS h, ARRAY[1.50, NULL]::numeric[] AS i, \
                'happy'::mood AS j, ARRAY['sad', 'ok']::mood[] AS k, E'\\\\x41'::bytea AS l",
    )
    .await;
    let row = &results[0].rows[0];
    assert_eq!(row[0], int(1));
    assert_eq!(row[1], text("x"));
    assert_eq!(
        row[2],
        Value::Array {
            values: vec![
                Value::Array {
                    values: vec![int(1), int(2)]
                },
                Value::Array {
                    values: vec![int(3), int(4)]
                },
            ]
        }
    );
    assert_eq!(row[3], Value::Null);
    assert_eq!(
        row[4],
        Value::Json {
            value: "null".into()
        }
    );
    assert_eq!(row[5], text("00:00:00"));
    assert_eq!(row[6], int(10));
    assert_eq!(
        row[7],
        Value::Array {
            values: vec![Value::Date {
                value: "2026-01-02".into()
            }]
        }
    );
    assert_eq!(
        row[8],
        Value::Array {
            values: vec![dec("1.50"), Value::Null]
        }
    );
    assert_eq!(row[9], text("happy"));
    assert_eq!(
        row[10],
        Value::Array {
            values: vec![text("sad"), text("ok")]
        }
    );
    assert_eq!(row[11], Value::Bytes { value: vec![0x41] });

    // INSERT … RETURNING gives rows, not just a count.
    let results = run_ok(
        &conn,
        "CREATE TEMP TABLE tg_returning (id serial PRIMARY KEY, v text); \
         INSERT INTO tg_returning (v) VALUES ('a'), ('b') RETURNING id, v; \
         DELETE FROM tg_returning",
    )
    .await;
    assert_eq!(results[1].rows.len(), 2);
    assert_eq!(results[1].rows[1], vec![int(2), text("b")]);
    assert_eq!(results[2].rows_affected, Some(2));
}

#[tokio::test]
async fn a_failed_statement_leaves_the_earlier_ones_done() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;
    // Each statement is sent on its own, as psql does, so the first two are
    // not undone by the third failing.
    let run = conn
        .run_query(
            "CREATE TEMP TABLE tg_psql (id int); INSERT INTO tg_psql VALUES (1); SELECT 1/0; SELECT 2".into(),
            None,
        )
        .await;
    let failure = run.failure.unwrap();
    assert_eq!(failure.statement_index, 2);
    assert!(failure.message.contains("division by zero"), "{failure:?}");
    assert_eq!(
        number(&scalar(&conn, "SELECT COUNT(*) FROM tg_psql").await),
        1.0
    );

    // A function body with semicolons stays one statement.
    let results = run_ok(
        &conn,
        "CREATE FUNCTION pg_temp.tg_twice(n int) RETURNS int LANGUAGE plpgsql AS $$\n\
         BEGIN\n  RETURN n * 2;\nEND;\n$$;\nSELECT pg_temp.tg_twice(21);",
    )
    .await;
    assert_eq!(results.len(), 2);
    assert_eq!(results[1].rows[0][0], int(42));
}

#[tokio::test]
async fn structure_changes() {
    let Some(f) = ready().await else { return };
    check_structure(&f).await;
}

#[tokio::test]
async fn triggers() {
    let Some(f) = ready().await else { return };
    // The trigger's function takes the number as its argument.
    let conn = f.connect().await;
    run_ok(
        &conn,
        "CREATE OR REPLACE FUNCTION tg_trg_set_n() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN NEW.n := TG_ARGV[0]::int; RETURN NEW; END $$",
    )
    .await;
    conn.disconnect().await;
    check_triggers(&f, |table, name, n| {
        format!(
            "CREATE TRIGGER {name} BEFORE INSERT ON {table}\nFOR EACH ROW EXECUTE FUNCTION tg_trg_set_n({n})"
        )
    })
    .await;
    let conn = f.connect().await;
    run_ok(&conn, "DROP FUNCTION tg_trg_set_n()").await;
    conn.disconnect().await;
}

#[tokio::test]
async fn definition_saving() {
    let Some(f) = ready().await else { return };
    check_definition_saving(&f).await;
}

#[tokio::test]
async fn definitions() {
    let Some(f) = ready().await else { return };
    check_definitions(
        &f,
        &[
            ("active_customers", ObjectKind::View, "from customers"),
            (
                "order_totals",
                ObjectKind::MaterializedView,
                "create materialized view",
            ),
            ("customer_order_count", ObjectKind::Function, "returns"),
        ],
    )
    .await;
}

#[tokio::test]
async fn checks() {
    let Some(f) = ready().await else { return };
    check_checks(&f).await;
}

/// The script of a table makes the same table again: it is run and read back.
#[tokio::test]
async fn table_scripts_make_the_same_table() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;
    run_ok(
        &conn,
        "DROP SCHEMA IF EXISTS \"tg Script\" CASCADE; CREATE SCHEMA \"tg Script\"; \
         CREATE TYPE \"tg Script\".mood AS ENUM ('ok', 'it''s'); \
         CREATE TABLE \"tg Script\".parent (a int, b int, PRIMARY KEY (a, b)); \
         CREATE UNLOGGED TABLE \"tg Script\".\"Odd one\" ( \
           id serial PRIMARY KEY, always_id bigint GENERATED ALWAYS AS IDENTITY, \
           \"Sel ect\" varchar(10) COLLATE \"C\" NOT NULL DEFAULT 'it''s', \
           feel \"tg Script\".mood DEFAULT 'ok', x int, y int, \
           total int GENERATED ALWAYS AS (x + y) STORED, tags text[], \
           CONSTRAINT pair UNIQUE (x, y), CONSTRAINT small CHECK (x < 100) NO INHERIT, \
           CONSTRAINT up FOREIGN KEY (x, y) REFERENCES \"tg Script\".parent (a, b) ON DELETE SET NULL); \
         CREATE INDEX part_of ON \"tg Script\".\"Odd one\" (lower(\"Sel ect\") DESC) WHERE x > 3; \
         COMMENT ON TABLE \"tg Script\".\"Odd one\" IS 'the table''s'; \
         COMMENT ON COLUMN \"tg Script\".\"Odd one\".x IS 'an x'; \
         CREATE TABLE \"tg Script\".days (day date NOT NULL, n int) PARTITION BY RANGE (day); \
         CREATE TABLE \"tg Script\".days_a PARTITION OF \"tg Script\".days \
           FOR VALUES FROM ('2026-01-01') TO ('2027-01-01'); \
         CREATE TABLE \"tg Script\".child (extra int) INHERITS (\"tg Script\".parent); \
         CREATE TABLE \"tg Script\".nothing ()",
    )
    .await;
    for name in ["Odd one", "days_a", "days", "child", "nothing"] {
        let table = TableRef::in_schema("tg Script", name);
        let read = || conn.object_definition(table.clone(), ObjectKind::Table);
        let script = read().await.unwrap();
        run_ok(
            &conn,
            &format!("DROP TABLE \"tg Script\".\"{name}\" CASCADE"),
        )
        .await;
        run_ok(&conn, &script).await;
        assert_eq!(read().await.unwrap(), script);
        if name == "Odd one" {
            for part in [
                "CREATE SEQUENCE IF NOT EXISTS \"tg Script\".\"Odd one_id_seq\" AS integer;",
                "CREATE UNLOGGED TABLE \"tg Script\".\"Odd one\" (\n  id integer DEFAULT nextval(",
                "  \"Sel ect\" character varying(10) COLLATE pg_catalog.\"C\" DEFAULT 'it''s'::character varying NOT NULL,",
                "  total integer GENERATED ALWAYS AS ((x + y)) STORED",
                "CONSTRAINT small CHECK ((x < 100)) NO INHERIT",
                "ON DELETE SET NULL",
                "WHERE (x > 3);",
                "IS 'the table''s';",
            ] {
                assert!(script.contains(part), "{part}\n---\n{script}");
            }
        }
    }
    run_ok(&conn, "DROP SCHEMA \"tg Script\" CASCADE").await;
    conn.disconnect().await;
}

#[tokio::test]
async fn sequences_types_and_overloaded_functions() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;
    let place = Some("tg_objects".to_string());
    let at = |name: &str| TableRef::in_schema("tg_objects", name);
    run_ok(
        &conn,
        "DROP SCHEMA IF EXISTS tg_objects CASCADE; CREATE SCHEMA tg_objects; \
         CREATE FUNCTION tg_objects.twice(a int) RETURNS int LANGUAGE sql AS 'SELECT a * 2'; \
         CREATE FUNCTION tg_objects.twice(a text) RETURNS text LANGUAGE sql AS 'SELECT a || a'; \
         CREATE PROCEDURE tg_objects.nothing() LANGUAGE sql AS 'SELECT 1'; \
         CREATE TYPE tg_objects.span AS RANGE (subtype = numeric)",
    )
    .await;

    // A sequence: made, used, changed, renamed.
    let mut wanted = SequenceInfo {
        name: "ticket".into(),
        owner: String::new(),
        comment: Some("it's a number".into()),
        data_type: "integer".into(),
        current: None,
        min: 1,
        max: 1000,
        start: 10,
        increment: 5,
        cache: 2,
        cycles: true,
        used_by: vec![],
    };
    conn.save_sequence(place.clone(), None, wanted.clone())
        .await
        .unwrap();
    run_ok(
        &conn,
        "CREATE TABLE tg_objects.t (id int DEFAULT nextval('tg_objects.ticket')); \
         INSERT INTO tg_objects.t DEFAULT VALUES; ANALYZE tg_objects.t",
    )
    .await;
    let read = conn.sequence(at("ticket")).await.unwrap();
    assert!(!read.owner.is_empty());
    assert_eq!(read.used_by, vec!["t.id"]);
    assert!(read.current.is_some());
    wanted.owner = read.owner.clone();
    wanted.used_by = read.used_by.clone();
    wanted.current = read.current;
    assert_eq!(read, wanted);
    let changed = SequenceInfo {
        name: "ticket two".into(),
        comment: None,
        data_type: "bigint".into(),
        current: Some(5_000_000_000),
        max: 9_000_000_000,
        cycles: false,
        ..read.clone()
    };
    conn.save_sequence(place.clone(), Some(read.clone()), changed.clone())
        .await
        .unwrap();
    assert_eq!(conn.sequence(at("ticket two")).await.unwrap(), changed);
    assert_eq!(
        number(&scalar(&conn, "SELECT nextval('tg_objects.\"ticket two\"')").await),
        5_000_000_005.0
    );
    let script = conn
        .object_definition(at("ticket two"), ObjectKind::Sequence)
        .await
        .unwrap();
    assert!(script.starts_with("CREATE SEQUENCE \"tg_objects\".\"ticket two\" AS bigint"));
    // Limits the value does not fit are refused, and nothing changes.
    let now = conn.sequence(at("ticket two")).await.unwrap();
    let bad = SequenceInfo {
        max: 2,
        name: "other".into(),
        ..now.clone()
    };
    assert!(
        conn.save_sequence(place.clone(), Some(now.clone()), bad)
            .await
            .is_err()
    );
    assert_eq!(conn.sequence(at("ticket two")).await.unwrap(), now);
    assert!(conn.sequence(at("missing")).await.is_err());

    // Types of each kind: made, read back, changed.
    let entry = |name: &str, detail: &str| TypeEntry {
        name: name.into(),
        detail: detail.into(),
        original: None,
    };
    let made = |name: &str, kind: TypeKind, entries: Vec<TypeEntry>, base: Option<&str>| TypeInfo {
        name: name.into(),
        kind,
        owner: String::new(),
        comment: Some("a type".into()),
        entries,
        base: base.map(Into::into),
        default_value: None,
        not_null: false,
    };
    for new in [
        made(
            "size",
            TypeKind::Enumeration,
            vec![entry("s", ""), entry("it's", "")],
            None,
        ),
        made(
            "place",
            TypeKind::Composite,
            vec![entry("x", "integer"), entry("Label", "text")],
            None,
        ),
        made(
            "positive",
            TypeKind::Domain,
            vec![entry("above", "VALUE > 0")],
            Some("integer"),
        ),
    ] {
        conn.save_type(place.clone(), None, new.clone())
            .await
            .unwrap();
        let read = conn.user_type(at(&new.name)).await.unwrap();
        assert_eq!(
            (read.kind, read.entries.len()),
            (new.kind, new.entries.len())
        );
        assert_eq!(read.comment, new.comment);
        let mut next = read.clone();
        next.name = format!("{} 2", new.name);
        next.entries[0].name = "first".into();
        next.entries.push(match new.kind {
            TypeKind::Enumeration => entry("xl", ""),
            TypeKind::Composite => entry("day", "date"),
            _ => entry("below", "CHECK (VALUE < 100)"),
        });
        if new.kind != TypeKind::Enumeration {
            next.entries.remove(1);
        }
        next.not_null = new.kind == TypeKind::Domain;
        next.default_value = next.not_null.then(|| "7".to_string());
        conn.save_type(place.clone(), Some(read), next.clone())
            .await
            .unwrap();
        let again = conn.user_type(at(&next.name)).await.unwrap();
        let names = |t: &TypeInfo| {
            let mut names: Vec<_> = t.entries.iter().map(|e| e.name.clone()).collect();
            names.sort();
            names
        };
        assert_eq!(names(&again), names(&next));
        assert_eq!(
            (again.not_null, &again.default_value),
            (next.not_null, &next.default_value)
        );
        // The written out statement makes the same type.
        let read = || conn.object_definition(at(&next.name), ObjectKind::Type);
        let script = read().await.unwrap();
        run_ok(&conn, &format!("DROP TYPE tg_objects.\"{}\"", next.name)).await;
        run_ok(&conn, &script).await;
        assert_eq!(read().await.unwrap(), script);
    }
    let span = conn.user_type(at("span")).await.unwrap();
    assert_eq!(
        (span.kind, span.base.as_deref()),
        (TypeKind::Range, Some("numeric"))
    );

    // Listed, and one of two functions with the same name is dropped by its arguments.
    let objects = conn.list_objects(place.clone()).await.unwrap();
    let names = |kind: ObjectKind| {
        objects
            .iter()
            .filter(|o| o.kind == kind)
            .map(|o| o.name.as_str())
            .collect::<Vec<_>>()
    };
    assert_eq!(names(ObjectKind::Sequence), vec!["ticket two"]);
    assert_eq!(
        names(ObjectKind::Type),
        vec!["place 2", "positive 2", "size 2", "span"]
    );
    let drop = |name: &str, item_type: ItemType, arguments: Option<&str>| ItemOperation {
        item: at(name),
        arguments: arguments.map(Into::into),
        change: ItemChange::Drop {
            item_type,
            cascade: false,
            ignore_foreign_keys: false,
        },
    };
    conn.apply_item_operations(vec![
        drop("twice", ItemType::Function, Some("a text")),
        drop("nothing", ItemType::Procedure, Some("")),
        drop("positive 2", ItemType::Type, None),
        drop("size 2", ItemType::Type, None),
        drop("t", ItemType::Table, None),
        drop("ticket two", ItemType::Sequence, None),
    ])
    .await
    .unwrap();
    let left: Vec<_> = conn
        .list_objects(place)
        .await
        .unwrap()
        .into_iter()
        .map(|o| (o.name, o.arguments))
        .collect();
    assert_eq!(
        left,
        vec![
            ("twice".to_string(), Some("a integer".to_string())),
            ("place 2".to_string(), None),
            ("span".to_string(), None),
        ]
    );
    run_ok(&conn, "DROP SCHEMA tg_objects CASCADE").await;
    conn.disconnect().await;
}

#[tokio::test]
async fn ping_estimate_and_cipher() {
    let Some(f) = ready().await else { return };
    check_ping(&f, "SELECT pg_backend_pid()", |n| {
        format!("SELECT pg_terminate_backend({n})")
    })
    .await;
    check_estimate(&f, "ANALYZE big_table").await;
    // This server is reached without TLS.
    assert_eq!(f.connect().await.tls_cipher().await.unwrap(), "");
}

#[tokio::test]
async fn counter() {
    let Some(f) = ready().await else { return };
    check_counter(&f, "serial PRIMARY KEY").await;
}

#[tokio::test]
async fn tells_every_statement() {
    let Some(f) = ready().await else { return };
    check_statement_log(&f).await;
}

#[tokio::test]
async fn text_in_another_encoding() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;
    let name = "tg_sql_ascii";
    run_ok(&conn, &format!("DROP DATABASE IF EXISTS {name}")).await;
    run_ok(
        &conn,
        &format!(
            "CREATE DATABASE {name} ENCODING 'SQL_ASCII' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0"
        ),
    )
    .await;
    let mut config = f.config.clone();
    config.database = name.into();
    let ascii = connect_sql(config).await.unwrap();
    run_ok(
        &ascii,
        r"CREATE TABLE t (id int PRIMARY KEY, name text); INSERT INTO t VALUES (1, E'Zo\xEB')",
    )
    .await;
    let table = TableRef {
        schema: None,
        name: "t".into(),
    };
    let request = page_of(table, vec![], vec![sort("id", false)], 10, 0);
    // The server does not send bytes that are not UTF-8 …
    let refused = ascii.run_query("SELECT name FROM t".into(), None).await;
    assert!(refused.failure.unwrap().message.contains("0xeb"));
    ascii
        .view_using_encoding(Some("LATIN1".into()))
        .await
        .unwrap();
    assert_eq!(scalar(&ascii, "SELECT name FROM t").await, text("Zoë"));
    let page = ascii.fetch_page(request).await.unwrap();
    assert_eq!(page.rows[0][1], text("Zoë"));
    run_ok(&ascii, "INSERT INTO t VALUES (2, 'Мир')").await;
    ascii.view_using_encoding(None).await.unwrap();
    assert_eq!(
        scalar(&ascii, "SELECT name FROM t WHERE id = 2").await,
        text("Мир")
    );
    assert!(
        ascii
            .view_using_encoding(Some("EUC_TW".into()))
            .await
            .is_err()
    );
    ascii.disconnect().await;
    run_ok(&conn, &format!("DROP DATABASE {name} WITH (FORCE)")).await;
}

#[tokio::test]
async fn an_encoding_never_changes_what_is_written() {
    let Some(f) = ready().await else { return };
    let conn = f.connect().await;
    let name = "tg_latin1";
    run_ok(&conn, &format!("DROP DATABASE IF EXISTS {name}")).await;
    run_ok(
        &conn,
        &format!(
            "CREATE DATABASE {name} ENCODING 'LATIN1' LC_COLLATE 'C' LC_CTYPE 'C' TEMPLATE template0"
        ),
    )
    .await;
    let mut config = f.config.clone();
    config.database = name.into();
    let latin = connect_sql(config).await.unwrap();
    run_ok(
        &latin,
        "CREATE TABLE t (id int PRIMARY KEY, name text); INSERT INTO t VALUES (1, 'Zoë')",
    )
    .await;
    latin
        .view_using_encoding(Some("LATIN1".into()))
        .await
        .unwrap();
    let read = "SELECT name FROM t WHERE id = 1";
    assert_eq!(scalar(&latin, read).await, text("Zoë"));
    let refused = latin
        .run_query("INSERT INTO t VALUES (2, 'ë')".into(), None)
        .await;
    assert!(refused.failure.unwrap().message.contains("ASCII"));
    let table = TableRef {
        schema: None,
        name: "t".into(),
    };
    latin
        .apply_edits(EditSet {
            table,
            key_is_primary: true,
            edits: vec![RowEdit::Update {
                key: vec![cell("id", int(1))],
                changes: vec![cell("name", text("Chloë"))],
            }],
        })
        .await
        .unwrap();
    assert_eq!(scalar(&latin, read).await, text("Chloë"));
    latin.view_using_encoding(None).await.unwrap();
    assert_eq!(scalar(&latin, read).await, text("Chloë"));
    latin.disconnect().await;
    run_ok(&conn, &format!("DROP DATABASE {name} WITH (FORCE)")).await;
}
