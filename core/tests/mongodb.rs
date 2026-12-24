//! MongoDB against the test server of `scripts/testdb/up.sh`.
//! All tests but `commands` only read; that one writes to a collection of its own.

mod common;

use std::sync::Arc;
use std::time::{Duration, Instant};

use common::*;
use serde_json::{Value as Json, json};
use tableglass_core::*;

fn config() -> ConnectionConfig {
    let mut config = server_config(Engine::Mongodb, "MONGODB", 27018);
    // The test user is the root user, kept in "admin".
    config.auth_database = Some("admin".into());
    config
}

async fn ready() -> Option<ConnectionConfig> {
    let config = config();
    available("MongoDB", &config).await.then_some(config)
}

async fn connect() -> Option<Arc<DocumentConnection>> {
    let config = ready().await?;
    Some(
        connect_document(config, None)
            .await
            .expect("connect to MongoDB"),
    )
}

fn request(collection: &str) -> FindRequest {
    FindRequest {
        database: database(),
        collection: collection.into(),
        filter: None,
        projection: None,
        sort: None,
        skip: 0,
        limit: 0,
        canonical: false,
    }
}

async fn find(conn: &DocumentConnection, request: FindRequest) -> Vec<Json> {
    conn.find(request)
        .await
        .expect("find")
        .documents
        .iter()
        .map(|d| serde_json::from_str(d).expect("each document is JSON"))
        .collect()
}

fn s(text: &str) -> Option<String> {
    Some(text.to_string())
}

#[tokio::test]
async fn test_connection_names_the_server() {
    let Some(config) = ready().await else { return };
    let line = test_connection(config.clone(), None).await.unwrap();
    let (server, version) = line.split_once(' ').unwrap();
    assert_eq!(server, "MongoDB", "{line}");
    assert!(version.starts_with(|c: char| c.is_ascii_digit()), "{line}");

    // The same from a URL.
    let url = format!(
        "mongodb://{}:{}@{}:{}/{}?authSource=admin",
        user(),
        password(),
        config.host,
        config.port.unwrap(),
        database()
    );
    let parsed = parse_connection_url(url).unwrap();
    assert_eq!(parsed.auth_database.as_deref(), Some("admin"));
    let conn = connect_document(parsed, None).await.unwrap();
    assert_eq!(conn.server_version().await.unwrap(), line);
    conn.ping().await.unwrap();
    assert_eq!(
        conn.count(database(), "customers".into(), None)
            .await
            .unwrap(),
        200
    );
    conn.disconnect().await;
}

#[tokio::test]
async fn wrong_password() {
    let Some(mut config) = ready().await else {
        return;
    };
    config.password = Some("not the password".into());
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(error.message().contains("tableglass"), "{error:?}");

    // The right password, looked up in the wrong database.
    config.password = Some(password());
    config.auth_database = Some(database());
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");

    // No user at all, on a server that wants one.
    config.user = String::new();
    config.password = None;
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(
        error.message().contains("asks for a user name"),
        "{error:?}"
    );
}

#[tokio::test]
async fn unreachable_host() {
    let Some(mut config) = ready().await else {
        return;
    };
    config.port = Some(closed_port().await);
    config.connect_timeout_secs = 2;
    let started = Instant::now();
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
    assert!(
        error.message().contains(&config.port.unwrap().to_string()),
        "{error:?}"
    );
    assert!(started.elapsed() < Duration::from_secs(8));
}

#[tokio::test]
async fn tls_failure() {
    let Some(mut config) = ready().await else {
        return;
    };
    // The test server does not speak TLS.
    config.tls = TlsMode::Required;
    config.connect_timeout_secs = 3;
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Tls { .. }), "{error:?}");
    assert!(error.message().contains("encrypted"), "{error:?}");
}

/// The replica set that speaks TLS, by a URL with both its members.
async fn replica_set(user: &str, options: &str) -> Option<ConnectionConfig> {
    let port = env("TG_TEST_MONGODB_TLS_PORT", "27019");
    let second = env("TG_TEST_MONGODB_TLS_PORT_2", "27020");
    let mut config = parse_connection_url(format!(
        "mongodb://{user}localhost:{port},localhost:{second}/{}?replicaSet=tg&{options}",
        database()
    ))
    .unwrap();
    config.connect_timeout_secs = 5;
    config.tls = TlsMode::VerifyFull;
    config.tls_ca_path = Some(tls_file("ca.pem"));
    let mut first = config.clone();
    first.host = "127.0.0.1".into();
    available("MongoDB with TLS", &first)
        .await
        .then_some(config)
}

fn tls_file(name: &str) -> String {
    let folder = env(
        "TG_TEST_TLS_DIR",
        &format!("{}/../build/testdb/tls", env!("CARGO_MANIFEST_DIR")),
    );
    format!("{folder}/{name}")
}

#[tokio::test]
async fn a_url_with_several_hosts_reaches_the_replica_set() {
    let user = format!("{}:{}@", user(), password());
    let Some(mut config) = replica_set(&user, "authSource=admin").await else {
        return;
    };
    let conn = connect_document(config.clone(), None).await.unwrap();
    assert_eq!(find(&conn, request("members")).await.len(), 1);
    conn.disconnect().await;

    // One of the members is away: the other ones still serve.
    let gone = closed_port().await;
    let address = config.mongodb_address.clone().unwrap();
    config.mongodb_address = Some(address.replace("localhost:27020", &format!("localhost:{gone}")));
    test_connection(config.clone(), None).await.unwrap();

    config.password = Some("wrong".into());
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");

    config.mongodb_address = Some(format!("mongodb://localhost:{gone},127.0.0.1:{gone}/?"));
    config.connect_timeout_secs = 2;
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
}

#[tokio::test]
async fn logs_in_with_a_certificate_in_one_file_or_two() {
    let Some(mut config) = replica_set("", "authMechanism=MONGODB-X509").await else {
        return;
    };
    for (cert, key) in [
        (Some("both.pem"), None),
        (None, Some("both.pem")),
        (Some("client.pem"), Some("client.key")),
    ] {
        config.tls_cert_path = cert.map(tls_file);
        config.tls_key_path = key.map(tls_file);
        let conn = connect_document(config.clone(), None).await.unwrap();
        assert_eq!(find(&conn, request("members")).await.len(), 1);
        conn.disconnect().await;
    }
    config.tls_cert_path = None;
    config.tls_key_path = None;
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
}

#[tokio::test]
async fn an_address_that_dns_does_not_know() {
    let mut config = parse_connection_url("mongodb+srv://nowhere.invalid/db".into()).unwrap();
    config.connect_timeout_secs = 5;
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
    assert!(error.message().contains("nowhere.invalid"), "{error:?}");
}

#[tokio::test]
async fn databases_collections_and_views() {
    let Some(conn) = connect().await else { return };
    let databases = conn.list_databases().await.unwrap();
    let names: Vec<&str> = databases.iter().map(|d| d.name.as_str()).collect();
    for expected in ["admin", "tableglass", "tableglass_other"] {
        assert!(names.contains(&expected), "{names:?}");
    }
    let main = databases.iter().find(|d| d.name == "tableglass").unwrap();
    assert!(main.size_bytes > 0 && !main.is_empty);

    let collections = conn.list_collections(database()).await.unwrap();
    let listed: Vec<(&str, CollectionKind)> = collections
        .iter()
        .map(|c| (c.name.as_str(), c.kind))
        .collect();
    assert_eq!(
        listed,
        [
            ("active_customers", CollectionKind::View),
            ("all_types", CollectionKind::Collection),
            ("big", CollectionKind::Collection),
            ("customers", CollectionKind::Collection),
            ("empty", CollectionKind::Collection),
            ("orders", CollectionKind::Collection),
            ("products", CollectionKind::Collection),
            // Where the server keeps the definitions of views; listed as the reference app lists it.
            ("system.views", CollectionKind::Collection),
        ]
    );

    // The second database.
    let other = conn
        .list_collections("tableglass_other".into())
        .await
        .unwrap();
    assert_eq!(other.len(), 1);
    assert_eq!(other[0].name, "notes");
    let mut notes = request("notes");
    notes.database = "tableglass_other".into();
    assert_eq!(
        find(&conn, notes).await,
        [json!({"_id": 1, "body": "This collection lives in the second database."})]
    );

    // A database that does not exist is simply empty: MongoDB makes a
    // database when something is first written to it.
    assert!(
        conn.list_collections("tg_no_such_database".into())
            .await
            .unwrap()
            .is_empty()
    );
}

#[tokio::test]
async fn indexes() {
    let Some(conn) = connect().await else { return };
    let mut indexes = conn
        .list_indexes(database(), "customers".into())
        .await
        .unwrap();
    indexes.sort_by(|a, b| a.name.cmp(&b.name));
    let listed: Vec<(&str, &str, bool)> = indexes
        .iter()
        .map(|i| (i.name.as_str(), i.keys_json.as_str(), i.is_unique))
        .collect();
    assert_eq!(
        listed,
        [
            ("_id_", r#"{"_id":1}"#, false),
            (
                "country_1_isActive_1",
                r#"{"country":1,"isActive":1}"#,
                false
            ),
            ("email_1", r#"{"email":1}"#, true),
        ]
    );
    let orders = conn
        .list_indexes(database(), "orders".into())
        .await
        .unwrap();
    assert!(
        orders
            .iter()
            .any(|i| i.keys_json == r#"{"customerId":1,"placedAt":-1}"#),
        "{orders:?}"
    );
    // Only the index every collection has.
    let empty = conn.list_indexes(database(), "empty".into()).await.unwrap();
    assert_eq!(empty.len(), 1);
    // A view has no indexes; asking is an error the server words.
    let error = conn
        .list_indexes(database(), "active_customers".into())
        .await
        .unwrap_err();
    assert!(matches!(error, CoreError::Database { .. }), "{error:?}");
    assert!(error.message().contains("view"), "{error:?}");
}

#[tokio::test]
async fn the_empty_collection() {
    let Some(conn) = connect().await else { return };
    let result = conn.find(request("empty")).await.unwrap();
    assert!(result.documents.is_empty());
    assert!(result.elapsed_ms >= 0.0);
    assert_eq!(
        conn.count(database(), "empty".into(), None).await.unwrap(),
        0
    );
    // A collection that does not exist looks the same.
    assert!(
        conn.find(request("tg_no_such_collection"))
            .await
            .unwrap()
            .documents
            .is_empty()
    );
}

#[tokio::test]
async fn find_with_filter_projection_sort_skip_limit() {
    let Some(conn) = connect().await else { return };

    // All of it at once.
    let mut r = request("customers");
    r.filter = s(r#"{"country": "DE", "isActive": true}"#);
    r.projection = s(r#"{"name": 1, "_id": 0}"#);
    r.sort = s(r#"{"createdAt": -1}"#);
    r.skip = 1;
    r.limit = 3;
    // Germany: Zoë, and customers 10, 18, 26 … 194 (not 42, 98, 154: inactive).
    assert_eq!(
        find(&conn, r).await,
        [
            json!({"name": "Customer 186"}),
            json!({"name": "Customer 178"}),
            json!({"name": "Customer 170"})
        ]
    );
    assert_eq!(
        conn.count(
            database(),
            "customers".into(),
            s(r#"{"country": "DE", "isActive": true}"#)
        )
        .await
        .unwrap(),
        22
    );

    // Two sort keys, in the order they are written.
    let mut r = request("customers");
    r.projection = s(r#"{"country": 1, "name": 1, "_id": 0}"#);
    r.sort = s(r#"{"country": -1, "name": 1}"#);
    r.limit = 2;
    assert_eq!(
        find(&conn, r).await,
        [
            json!({"name": "Customer 104", "country": "US"}),
            json!({"name": "Customer 112", "country": "US"})
        ]
    );

    // A whole document, with nested ones, in the order the fields are stored.
    let mut r = request("customers");
    r.filter = s(r#"{"_id": {"$oid": "c00000000000000000000005"}}"#);
    let found = conn.find(r).await.unwrap();
    assert_eq!(
        found.documents,
        [concat!(
            r#"{"_id":{"$oid":"c00000000000000000000005"},"name":"Émile \"Quote\" Dupont","#,
            r#""email":"emile@example.com","country":"FR","isActive":true,"notes":"Line one\nLine two\tTab","#,
            r#""createdAt":{"$date":"2026-01-01T13:00:00Z"},"#,
            r#""address":{"city":"City 5","zip":"10004","geo":{"lat":4.5,"lng":3.75}}}"#
        )]
    );

    // null is not the same as a missing field.
    let mut r = request("customers");
    r.filter = s(r#"{"email": {"$in": ["zoe@example.com", "customer10@example.com"]}}"#);
    r.sort = s(r#"{"_id": 1}"#);
    let two = find(&conn, r).await;
    assert_eq!(two[0]["notes"], Json::Null);
    assert!(two[0].as_object().unwrap().contains_key("notes"));
    assert!(!two[1].as_object().unwrap().contains_key("notes"));
    let missing = conn
        .count(
            database(),
            "customers".into(),
            s(r#"{"notes": {"$exists": false}}"#),
        )
        .await
        .unwrap();
    assert_eq!(missing, 39);

    // Operators, nested fields, dates.
    let nested = conn
        .count(
            database(),
            "customers".into(),
            s(r#"{"address.geo.lat": {"$gte": 89}}"#),
        )
        .await
        .unwrap();
    assert_eq!(nested, 2);
    let early = conn
        .count(
            database(),
            "customers".into(),
            s(r#"{"createdAt": {"$lt": {"$date": "2026-01-01T12:00:00Z"}}}"#),
        )
        .await
        .unwrap();
    assert_eq!(early, 3);
    let either = conn
        .count(
            database(),
            "customers".into(),
            s(r#"{"$or": [{"country": "IE"}, {"name": {"$regex": "^Ada"}}]}"#),
        )
        .await
        .unwrap();
    assert_eq!(either, 2);

    // The view reads like a collection.
    assert_eq!(
        conn.count(database(), "active_customers".into(), None)
            .await
            .unwrap(),
        171
    );
    let mut r = request("active_customers");
    r.sort = s(r#"{"_id": 1}"#);
    r.limit = 1;
    assert_eq!(
        find(&conn, r).await,
        [
            json!({"_id": {"$oid": "c00000000000000000000001"}, "name": "Ada Lovelace", "email": "ada@example.com", "country": "GB"})
        ]
    );

    // An array of documents, and a decimal.
    let mut r = request("orders");
    r.filter = s(r#"{"_id": {"$oid": "a00000000000000000000001"}}"#);
    let order = &find(&conn, r).await[0];
    assert_eq!(order["status"], "paid");
    assert_eq!(order["total"], json!({"$numberDecimal": "12.50"}));
    assert_eq!(order["items"].as_array().unwrap().len(), 2);
    assert_eq!(
        order["items"][0]["productId"],
        json!({"$oid": "b00000000000000000000004"})
    );
    let decimal = conn
        .count(
            database(),
            "products".into(),
            s(r#"{"price": {"$gt": {"$numberDecimal": "159.00"}}}"#),
        )
        .await
        .unwrap();
    assert_eq!(decimal, 2);
}

#[tokio::test]
async fn unicode() {
    let Some(conn) = connect().await else { return };
    let mut r = request("customers");
    r.filter = s(r#"{"name": "山田太郎"}"#);
    r.projection = s(r#"{"notes": 1, "country": 1, "_id": 0}"#);
    assert_eq!(
        find(&conn, r).await,
        [json!({"country": "JP", "notes": "日本語のメモ"})]
    );
    let mut r = request("customers");
    r.filter = s(r#"{"name": {"$regex": "müller$", "$options": "i"}}"#);
    r.projection = s(r#"{"name": 1, "_id": 0}"#);
    assert_eq!(find(&conn, r).await, [json!({"name": "Zoë Müller"})]);
    let mut r = request("customers");
    r.filter = s(r#"{"name": "Seán O'Brien"}"#);
    assert_eq!(find(&conn, r).await.len(), 1);
}

#[tokio::test]
async fn every_type() {
    let Some(conn) = connect().await else { return };

    // Plain JSON where a value fits it.
    let mut r = request("all_types");
    r.filter = s(r#"{"_id": 1}"#);
    let relaxed = &find(&conn, r.clone()).await[0];
    assert_eq!(
        relaxed,
        &json!({
            "_id": 1,
            "cString": "text value",
            "cInt32": 123456,
            "cInt64": 1234567890123_i64,
            "cDouble": std::f64::consts::E,
            "cDecimal": {"$numberDecimal": "12345.678900"},
            "cBool": true,
            "cNull": null,
            "cDate": {"$date": "2026-12-22T13:45:30Z"},
            "cObjectId": {"$oid": "f00000000000000000000001"},
            "cBinary": {"$binary": {"base64": "3q2+7w==", "subType": "00"}},
            "cUuid": {"$binary": {"base64": "oO68mZwLTvi7bWu5vTgKEQ==", "subType": "04"}},
            "cRegex": {"$regularExpression": {"pattern": "^ab+c$", "options": "i"}},
            "cTimestamp": {"$timestamp": {"t": 1798000000, "i": 1}},
            "cArray": [1, "two", {"three": 3}, [4, 5]],
            "cObject": {"a": 1, "b": {"c": [1, 2, 3]}},
            "cMinKey": {"$minKey": 1},
            "cMaxKey": {"$maxKey": 1},
        })
    );

    // Every value with its exact type.
    r.canonical = true;
    let exact = &find(&conn, r).await[0];
    assert_eq!(exact["_id"], json!({"$numberInt": "1"}));
    assert_eq!(exact["cInt32"], json!({"$numberInt": "123456"}));
    assert_eq!(exact["cInt64"], json!({"$numberLong": "1234567890123"}));
    assert_eq!(
        exact["cDouble"],
        json!({"$numberDouble": "2.718281828459045"})
    );
    assert_eq!(
        exact["cDate"],
        json!({"$date": {"$numberLong": "1797947130000"}})
    );
    assert_eq!(exact["cArray"][0], json!({"$numberInt": "1"}));
    assert_eq!(exact["cString"], "text value");

    // The edges.
    let mut r = request("all_types");
    r.filter = s(r#"{"_id": 2}"#);
    r.canonical = true;
    let edges = &find(&conn, r).await[0];
    assert_eq!(edges["cString"], "");
    assert_eq!(edges["cInt32"], json!({"$numberInt": "-2147483648"}));
    assert_eq!(
        edges["cInt64"],
        json!({"$numberLong": "9223372036854775807"})
    );
    assert_eq!(edges["cBool"], false);
    assert_eq!(edges["cArray"], json!([]));
    assert_eq!(edges["cObject"], json!({}));
    assert!(!edges.as_object().unwrap().contains_key("cNull"));

    // Ids of three kinds in one collection, and the same field holding
    // different types in different documents.
    let mut r = request("all_types");
    r.filter = s(r#"{"_id": "a string id"}"#);
    assert_eq!(
        find(&conn, r).await,
        [json!({"_id": "a string id", "onlyThisDocumentHasThisField": true})]
    );
    let mut r = request("all_types");
    r.filter = s(r#"{"_id": {"$oid": "f00000000000000000000004"}}"#);
    assert_eq!(
        find(&conn, r).await,
        [
            json!({"_id": {"$oid": "f00000000000000000000004"}, "cString": 12345, "cInt32": "a string where others have a number"})
        ]
    );
    assert_eq!(
        conn.count(database(), "all_types".into(), None)
            .await
            .unwrap(),
        4
    );
    // Find by a typed value: a UUID, a 64-bit number.
    let by_uuid = conn
        .count(
            database(),
            "all_types".into(),
            s(r#"{"cUuid": {"$uuid": "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11"}}"#),
        )
        .await
        .unwrap();
    assert_eq!(by_uuid, 1);
    let by_long = conn
        .count(
            database(),
            "all_types".into(),
            s(r#"{"cInt64": {"$numberLong": "9223372036854775807"}}"#),
        )
        .await
        .unwrap();
    assert_eq!(by_long, 1);
}

#[tokio::test]
async fn page_and_filter_the_big_collection() {
    let Some(conn) = connect().await else { return };
    assert_eq!(
        conn.count(database(), "big".into(), None).await.unwrap(),
        100_000
    );
    assert_eq!(
        conn.count(database(), "big".into(), s(r#"{"groupId": 7}"#))
            .await
            .unwrap(),
        100
    );

    // A page from the far end.
    let mut r = request("big");
    r.sort = s(r#"{"_id": -1}"#);
    r.skip = 10;
    r.limit = 5;
    r.projection = s(r#"{"label": 1}"#);
    let started = Instant::now();
    let page = find(&conn, r).await;
    assert_eq!(
        page.iter()
            .map(|d| d["_id"].as_i64().unwrap())
            .collect::<Vec<_>>(),
        [99_990, 99_989, 99_988, 99_987, 99_986]
    );
    assert_eq!(page[0], json!({"_id": 99_990, "label": "row 99990"}));
    assert!(started.elapsed() < Duration::from_secs(5));

    // A page deep inside, in stored order of _id.
    let mut r = request("big");
    r.sort = s(r#"{"_id": 1}"#);
    r.skip = 50_000;
    r.limit = 2;
    let page = find(&conn, r).await;
    assert_eq!(
        page[0],
        json!({"_id": 50_001, "groupId": 1, "amount": 75001.5, "label": "row 50001", "createdAt": {"$date": "2026-01-01T13:53:21Z"}})
    );
    assert_eq!(page[1]["_id"], 50_002);

    // A filter with a range, sorted.
    let mut r = request("big");
    r.filter = s(r#"{"amount": {"$gt": 149990}, "groupId": {"$ne": 0}}"#);
    r.sort = s(r#"{"amount": 1}"#);
    let rows = find(&conn, r).await;
    assert_eq!(
        rows.iter()
            .map(|d| d["_id"].as_i64().unwrap())
            .collect::<Vec<_>>(),
        [99_994, 99_995, 99_996, 99_997, 99_998, 99_999]
    );

    // The limit holds without a filter too.
    let mut r = request("big");
    r.limit = 1000;
    assert_eq!(conn.find(r).await.unwrap().documents.len(), 1000);
}

#[tokio::test]
async fn wrong_input() {
    let Some(conn) = connect().await else { return };
    let mut r = request("customers");
    r.filter = s(r#"{"country": "DE""#);
    let error = conn.find(r).await.unwrap_err();
    assert!(matches!(error, CoreError::InvalidInput { .. }), "{error:?}");
    assert!(error.message().contains("filter"), "{error:?}");

    let mut r = request("customers");
    r.sort = s(r#"["name"]"#);
    let error = conn.find(r).await.unwrap_err();
    assert!(matches!(error, CoreError::InvalidInput { .. }), "{error:?}");
    assert!(error.message().contains("sort"), "{error:?}");

    // What the server refuses comes back in its words.
    let mut r = request("customers");
    r.filter = s(r#"{"country": {"$nope": 1}}"#);
    let error = conn.find(r).await.unwrap_err();
    assert!(matches!(error, CoreError::Database { .. }), "{error:?}");
    assert!(error.message().contains("$nope"), "{error:?}");

    // The connection is still good.
    assert_eq!(
        conn.count(database(), "customers".into(), s(""))
            .await
            .unwrap(),
        200
    );
}

#[tokio::test]
async fn cancel_a_slow_find() {
    let Some(conn) = connect().await else { return };
    let worker = Arc::clone(&conn);
    let started = Instant::now();
    // About a minute, if nobody stops it: 200 documents, 300 ms each.
    let running = tokio::spawn(async move {
        let mut r = request("customers");
        r.filter = s(r#"{"$where": "sleep(300) || true"}"#);
        worker.find(r).await
    });
    tokio::time::sleep(Duration::from_millis(700)).await;
    assert!(!running.is_finished());
    conn.cancel();
    let result = tokio::time::timeout(Duration::from_secs(6), running)
        .await
        .expect("cancel did not stop the find")
        .unwrap();
    let error = result.unwrap_err();
    assert!(matches!(error, CoreError::Cancelled { .. }), "{error:?}");
    assert!(started.elapsed() < Duration::from_secs(6));

    // The work stopped on the server too, not only here.
    let mut stopped = false;
    for _ in 0..20 {
        tokio::time::sleep(Duration::from_millis(100)).await;
        if conn.running_operations().await.unwrap() == 0 {
            stopped = true;
            break;
        }
    }
    assert!(stopped, "the find still runs on the server");

    // The connection works again.
    assert_eq!(
        conn.count(database(), "customers".into(), None)
            .await
            .unwrap(),
        200
    );
}

#[tokio::test]
async fn commands() {
    let Some(conn) = connect().await else { return };
    let run = async |command: Json| -> Json {
        let text = conn
            .run_command(database(), command.to_string(), false)
            .await
            .expect("run the command");
        serde_json::from_str(&text).expect("the reply is JSON")
    };
    let _ = conn
        .run_command(
            database(),
            json!({"drop": "tg_tmp_commands"}).to_string(),
            false,
        )
        .await;
    // The command's name is the first key; the rest follows in the order written.
    let reply = run(json!({"insert": "tg_tmp_commands", "documents": [
        {"_id": 1, "name": "Ada", "at": {"$date": "2026-01-01T09:00:00Z"}},
        {"_id": 2, "name": "Zoë"},
    ]}))
    .await;
    assert_eq!(reply["n"], 2);
    let reply = run(json!({"update": "tg_tmp_commands", "updates": [
        {"q": {"_id": 2}, "u": {"$set": {"name": "Zoë Müller"}}}
    ]}))
    .await;
    assert_eq!(reply["nModified"], 1);
    // A cursor command answers its first batch.
    let reply = run(
        json!({"aggregate": "tg_tmp_commands", "pipeline": [{"$sort": {"_id": -1}}], "cursor": {}}),
    )
    .await;
    let batch = reply["cursor"]["firstBatch"].as_array().unwrap();
    assert_eq!(batch.len(), 2);
    assert_eq!(batch[0]["name"], "Zoë Müller");
    assert_eq!(batch[1]["at"]["$date"], "2026-01-01T09:00:00Z");
    // A write the server refuses is in the reply, not an error of the command.
    let reply = run(json!({"insert": "tg_tmp_commands", "documents": [{"_id": 1}]})).await;
    assert_eq!(reply["n"], 0);
    assert!(
        reply["writeErrors"][0]["errmsg"]
            .as_str()
            .unwrap()
            .contains("duplicate key")
    );
    let reply = run(json!({"delete": "tg_tmp_commands", "deletes": [{"q": {}, "limit": 0}]})).await;
    assert_eq!(reply["n"], 2);
    run(json!({"drop": "tg_tmp_commands"})).await;

    let unknown = conn
        .run_command(database(), json!({"noSuchCommand": 1}).to_string(), false)
        .await
        .unwrap_err();
    assert!(unknown.to_string().contains("noSuchCommand"), "{unknown}");
    let wrong = conn
        .run_command(database(), "{not json".into(), false)
        .await
        .unwrap_err();
    assert!(wrong.to_string().contains("not valid JSON"), "{wrong}");
    assert!(
        conn.run_command(database(), " ".into(), false)
            .await
            .is_err()
    );
    conn.disconnect().await;
}
