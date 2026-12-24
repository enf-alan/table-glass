//! Redis and Valkey against the test servers of `scripts/testdb/up.sh`.
//! The same tests run against both. Redis has a password, Valkey has none.
//!
//! The seeded keys are only read. Keys the tests write start with
//! `tg:test:`, carry a time to live and are deleted at the end.

mod common;

use std::sync::Arc;
use std::time::{Duration, Instant};

use common::*;
use tableglass_core::*;

fn config(engine: Engine) -> ConnectionConfig {
    let mut config = match engine {
        Engine::Valkey => server_config(engine, "VALKEY", 63791),
        _ => server_config(engine, "REDIS", 63790),
    };
    config.user = String::new();
    config.database = "0".into();
    if engine == Engine::Valkey {
        config.password = None;
    }
    config
}

fn name(engine: Engine) -> &'static str {
    if engine == Engine::Valkey {
        "Valkey"
    } else {
        "Redis"
    }
}

async fn ready(engine: Engine) -> Option<ConnectionConfig> {
    let config = config(engine);
    available(name(engine), &config).await.then_some(config)
}

fn args(words: &[&str]) -> Vec<Vec<u8>> {
    words.iter().map(|w| w.as_bytes().to_vec()).collect()
}

async fn run(conn: &KeyValueConnection, words: &[&str]) -> RedisReply {
    conn.run_command(args(words))
        .await
        .unwrap_or_else(|e| panic!("{words:?} failed: {e:?}"))
        .reply
}

fn t(s: &str) -> RedisReply {
    RedisReply::Text { value: s.into() }
}

fn ok() -> RedisReply {
    RedisReply::Status { value: "OK".into() }
}

/// Every key that matches, gathered over as many scan steps as it takes.
async fn scan_all(
    conn: &KeyValueConnection,
    pattern: Option<&str>,
    key_type: Option<&str>,
) -> Vec<KeyInfo> {
    let mut keys = Vec::new();
    let mut cursor = 0;
    let mut steps = 0;
    loop {
        let page = conn
            .scan_keys(
                cursor,
                pattern.map(str::to_string),
                2000,
                key_type.map(str::to_string),
            )
            .await
            .unwrap();
        keys.extend(page.keys);
        cursor = page.next_cursor;
        steps += 1;
        assert!(steps < 1000, "the scan does not end");
        if cursor == 0 {
            break;
        }
    }
    keys.sort_by(|a, b| a.name.cmp(&b.name));
    keys
}

macro_rules! engine_tests {
    ($module:ident, $engine:expr) => {
        mod $module {
            use super::*;

            #[tokio::test]
            async fn test_connection_names_the_server() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::names_the_server(c).await;
            }

            #[tokio::test]
            async fn wrong_password() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::wrong_password(c).await;
            }

            #[tokio::test]
            async fn unreachable_host() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::unreachable_host(c).await;
            }

            #[tokio::test]
            async fn unknown_database() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::unknown_database(c).await;
            }

            #[tokio::test]
            async fn tls_failure() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::tls_failure(c).await;
            }

            #[tokio::test]
            async fn databases_with_key_counts() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::databases(c).await;
            }

            #[tokio::test]
            async fn scan_with_pattern_and_cursor() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::scan(c).await;
            }

            #[tokio::test]
            async fn every_key_type_and_ttl() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::types_and_ttl(c).await;
            }

            #[tokio::test]
            async fn raw_commands() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::raw_commands(c).await;
            }

            #[tokio::test]
            async fn transaction_is_all_or_none() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::transaction(c).await;
            }

            #[tokio::test]
            async fn unicode_and_binary_keys() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::unicode_and_binary(c).await;
            }

            #[tokio::test]
            async fn cancel_a_waiting_command() {
                let Some(c) = ready($engine).await else {
                    return;
                };
                super::cancel(c).await;
            }
        }
    };
}

engine_tests!(redis, Engine::Redis);
engine_tests!(valkey, Engine::Valkey);

async fn names_the_server(config: ConnectionConfig) {
    let line = test_connection(config.clone(), None).await.unwrap();
    let (server, version) = line.split_once(' ').unwrap();
    assert_eq!(server, name(config.engine), "{line}");
    assert!(version.starts_with(|c: char| c.is_ascii_digit()), "{line}");

    // The same from a URL, into database 1.
    let scheme = if config.engine == Engine::Valkey {
        "valkey"
    } else {
        "redis"
    };
    let auth = config
        .password
        .as_ref()
        .map(|p| format!(":{p}@"))
        .unwrap_or_default();
    let url = format!(
        "{scheme}://{auth}{}:{}/1",
        config.host,
        config.port.unwrap()
    );
    let conn = connect_key_value(parse_connection_url(url).unwrap())
        .await
        .unwrap();
    assert_eq!(conn.engine(), config.engine);
    assert_eq!(
        run(&conn, &["GET", "other:db"]).await,
        t("this key lives in database 1")
    );
    conn.disconnect().await;
    let error = conn.run_command(args(&["PING"])).await.unwrap_err();
    assert!(error.message().contains("closed"), "{error:?}");
}

async fn wrong_password(mut config: ConnectionConfig) {
    let has_password = config.password.is_some();
    config.password = Some("not the password".into());
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(error.message().contains("password"), "{error:?}");
    if has_password {
        // No password at all, where one is needed.
        config.password = None;
        let error = test_connection(config, None).await.unwrap_err();
        assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
        assert!(error.message().contains("none was given"), "{error:?}");
    }
}

async fn unreachable_host(mut config: ConnectionConfig) {
    config.port = Some(closed_port().await);
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
    assert!(
        error.message().contains(&config.port.unwrap().to_string()),
        "{error:?}"
    );
}

async fn unknown_database(mut config: ConnectionConfig) {
    config.database = "9999".into();
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(
        matches!(error, CoreError::UnknownDatabase { .. }),
        "{error:?}"
    );
    assert!(error.message().contains("9999"), "{error:?}");
    config.database = "zero".into();
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::InvalidInput { .. }), "{error:?}");
}

async fn tls_failure(mut config: ConnectionConfig) {
    // The test servers do not speak TLS.
    config.tls = TlsMode::Required;
    let started = Instant::now();
    let error = test_connection(config, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Tls { .. }), "{error:?}");
    assert!(error.message().contains("encrypted"), "{error:?}");
    assert!(started.elapsed() < Duration::from_secs(8));
}

async fn databases(config: ConnectionConfig) {
    let conn = connect_key_value(config).await.unwrap();
    conn.ping().await.unwrap();
    let databases = conn.list_databases().await.unwrap();
    assert_eq!(databases.len(), 16);
    assert_eq!(
        databases.iter().map(|d| d.index).collect::<Vec<_>>(),
        (0..16).collect::<Vec<_>>()
    );
    // 10019 seeded keys in database 0 (other tests may add a few of their own).
    assert!(
        (10019..10100).contains(&databases[0].key_count),
        "{:?}",
        databases[0]
    );
    assert!(databases[0].is_current);
    assert_eq!(databases[1].key_count, 2);
    assert!(!databases[1].is_current);
    assert_eq!(databases[5].key_count, 0);

    conn.select_database(1).await.unwrap();
    assert!(conn.list_databases().await.unwrap()[1].is_current);
    let keys = scan_all(&conn, None, None).await;
    assert_eq!(
        keys.iter().map(|k| k.name.as_str()).collect::<Vec<_>>(),
        ["other:db", "settings"]
    );
    assert_eq!(keys[1].key_type, "hash");
    assert_eq!(run(&conn, &["HGET", "settings", "theme"]).await, t("dark"));

    let error = conn.select_database(9999).await.unwrap_err();
    assert!(
        matches!(error, CoreError::UnknownDatabase { .. }),
        "{error:?}"
    );
    // Still on database 1 after the refused switch.
    assert_eq!(
        run(&conn, &["GET", "other:db"]).await,
        t("this key lives in database 1")
    );

    // SELECT typed as a command is followed too.
    assert_eq!(run(&conn, &["select", "0"]).await, ok());
    assert!(conn.list_databases().await.unwrap()[0].is_current);
    assert_eq!(run(&conn, &["GET", "greeting"]).await, t("hello world"));
}

async fn scan(config: ConnectionConfig) {
    let conn = connect_key_value(config).await.unwrap();

    let users = scan_all(&conn, Some("user:*"), None).await;
    assert_eq!(
        users.iter().map(|k| k.name.as_str()).collect::<Vec<_>>(),
        ["user:1", "user:2", "user:3"]
    );
    assert!(
        users
            .iter()
            .all(|k| k.key_type == "hash" && k.ttl_ms.is_none())
    );
    assert_eq!(users[0].key, b"user:1");

    // 10,000 keys come over several steps, each key once.
    let mut cursor = 0;
    let mut steps = 0;
    let mut names = std::collections::BTreeSet::new();
    loop {
        let page = conn
            .scan_keys(cursor, Some("bulk:*".into()), 3000, None)
            .await
            .unwrap();
        for key in page.keys {
            assert_eq!(key.key_type, "string");
            names.insert(key.name);
        }
        steps += 1;
        cursor = page.next_cursor;
        if cursor == 0 {
            break;
        }
    }
    assert!(steps > 1, "the scan should need more than one step");
    assert_eq!(names.len(), 10_000);
    assert_eq!(names.first().unwrap(), "bulk:00001");
    assert_eq!(names.last().unwrap(), "bulk:10000");

    let sorted = scan_all(&conn, None, Some("zset")).await;
    assert_eq!(
        sorted.iter().map(|k| k.name.as_str()).collect::<Vec<_>>(),
        ["big:zset", "leaderboard"]
    );
    let both = scan_all(&conn, Some("big:*"), Some("list")).await;
    assert_eq!(
        both.iter().map(|k| k.name.as_str()).collect::<Vec<_>>(),
        ["big:list"]
    );
    assert!(
        scan_all(&conn, Some("no:such:key:*"), None)
            .await
            .is_empty()
    );
    // A glob with a class and a single-character wildcard.
    let some = scan_all(&conn, Some("bulk:0000[1-3]"), None).await;
    assert_eq!(some.len(), 3);
    let some = scan_all(&conn, Some("user:?"), None).await;
    assert_eq!(some.len(), 3);
}

async fn types_and_ttl(config: ConnectionConfig) {
    let conn = connect_key_value(config).await.unwrap();
    for (key, key_type) in [
        ("greeting", "string"),
        ("user:1", "hash"),
        ("queue:jobs", "list"),
        ("tags:colors", "set"),
        ("leaderboard", "zset"),
        ("events:log", "stream"),
    ] {
        let info = conn.key_info(key.as_bytes().to_vec()).await.unwrap();
        assert_eq!(info.key_type, key_type, "{key}");
        assert_eq!(info.name, key);
    }
    assert_eq!(
        conn.key_info(b"greeting".to_vec()).await.unwrap().ttl_ms,
        None
    );
    let session = conn.key_info(b"expiring:session".to_vec()).await.unwrap();
    let ttl = session.ttl_ms.expect("the session key expires");
    assert!(ttl > 0 && ttl <= 86_400_000, "{ttl}");
    let jobs = conn
        .key_info(b"queue:jobs".to_vec())
        .await
        .unwrap()
        .ttl_ms
        .unwrap();
    assert!(jobs > 0 && jobs <= 172_800_000, "{jobs}");
    let missing = conn.key_info(b"no:such:key".to_vec()).await.unwrap();
    assert_eq!((missing.key_type.as_str(), missing.ttl_ms), ("none", None));

    // Reading each type.
    assert_eq!(run(&conn, &["GET", "counter"]).await, t("42"));
    // An empty string is a value; a missing key is nil.
    assert_eq!(run(&conn, &["GET", "empty:string"]).await, t(""));
    assert_eq!(run(&conn, &["GET", "no:such:key"]).await, RedisReply::Nil);
    assert_eq!(run(&conn, &["GET", "unicode:name"]).await, t("山田太郎"));
    assert_eq!(
        run(&conn, &["GET", "binary:blob"]).await,
        RedisReply::Bytes {
            value: vec![0, 1, 2, 255]
        }
    );
    assert_eq!(
        run(&conn, &["STRLEN", "long:value"]).await,
        RedisReply::Int { value: 20_000 }
    );
    assert_eq!(
        run(&conn, &["HGETALL", "user:2"]).await,
        RedisReply::Array {
            items: vec![
                t("name"),
                t("Zoë Müller"),
                t("email"),
                t("zoe@example.com"),
                t("visits"),
                t("3")
            ]
        }
    );
    assert_eq!(
        run(&conn, &["LRANGE", "queue:jobs", "0", "1"]).await,
        RedisReply::Array {
            items: vec![t("job-1"), t("job-2")]
        }
    );
    assert_eq!(
        run(&conn, &["SCARD", "tags:colors"]).await,
        RedisReply::Int { value: 3 }
    );
    assert_eq!(
        run(&conn, &["SISMEMBER", "tags:colors", "red"]).await,
        RedisReply::Int { value: 1 }
    );
    assert_eq!(
        run(&conn, &["ZRANGE", "leaderboard", "0", "1", "WITHSCORES"]).await,
        RedisReply::Array {
            items: vec![t("dave"), t("-1"), t("carol"), t("70")]
        }
    );
    let RedisReply::Array { items } =
        run(&conn, &["XRANGE", "events:log", "-", "+", "COUNT", "1"]).await
    else {
        panic!("XRANGE should answer with a list");
    };
    assert_eq!(
        items,
        vec![RedisReply::Array {
            items: vec![
                t("1798000000000-0"),
                RedisReply::Array {
                    items: vec![t("type"), t("signup"), t("user"), t("1")]
                },
            ]
        }]
    );
    assert_eq!(
        run(&conn, &["LLEN", "big:list"]).await,
        RedisReply::Int { value: 500 }
    );
}

async fn raw_commands(config: ConnectionConfig) {
    let engine = name(config.engine);
    let conn = connect_key_value(config).await.unwrap();
    let key = format!("tg:test:{}:{engine}:raw", std::process::id());

    assert_eq!(
        run(&conn, &["PING"]).await,
        RedisReply::Status {
            value: "PONG".into()
        }
    );
    assert_eq!(
        run(&conn, &["echo", "lower case works"]).await,
        t("lower case works")
    );

    // A line typed the way it is typed in redis-cli.
    let result = conn
        .run_command_line(format!("SET {key} \"two words\" EX 60"))
        .await
        .unwrap();
    assert_eq!(result.reply, ok());
    assert!(result.elapsed_ms >= 0.0);
    assert_eq!(run(&conn, &["GET", &key]).await, t("two words"));
    let info = conn.key_info(key.as_bytes().to_vec()).await.unwrap();
    assert!(info.ttl_ms.unwrap() <= 60_000);
    assert_eq!(
        run(&conn, &["APPEND", &key, "!"]).await,
        RedisReply::Int { value: 10 }
    );
    assert_eq!(
        run(&conn, &["DEL", &key]).await,
        RedisReply::Int { value: 1 }
    );
    assert_eq!(
        run(&conn, &["EXISTS", &key]).await,
        RedisReply::Int { value: 0 }
    );

    // A transaction typed by hand.
    assert_eq!(run(&conn, &["MULTI"]).await, ok());
    assert_eq!(
        run(&conn, &["SET", &key, "1", "EX", "60"]).await,
        RedisReply::Status {
            value: "QUEUED".into()
        }
    );
    assert_eq!(
        run(&conn, &["INCR", &key]).await,
        RedisReply::Status {
            value: "QUEUED".into()
        }
    );
    assert_eq!(
        run(&conn, &["EXEC"]).await,
        RedisReply::Array {
            items: vec![ok(), RedisReply::Int { value: 2 }]
        }
    );
    assert_eq!(
        run(&conn, &["DEL", &key]).await,
        RedisReply::Int { value: 1 }
    );

    // Errors come back as the server words them.
    let error = conn
        .run_command(args(&["NOSUCHCOMMAND", "x"]))
        .await
        .unwrap_err();
    assert!(matches!(error, CoreError::Database { .. }), "{error:?}");
    assert!(
        error.message().to_lowercase().contains("unknown command"),
        "{error:?}"
    );
    let error = conn
        .run_command(args(&["INCR", "greeting"]))
        .await
        .unwrap_err();
    assert!(error.message().contains("not an integer"), "{error:?}");
    let error = conn
        .run_command(args(&["LPUSH", "greeting", "x"]))
        .await
        .unwrap_err();
    assert!(error.message().starts_with("WRONGTYPE"), "{error:?}");
    let error = conn.run_command(args(&["GET"])).await.unwrap_err();
    assert!(
        error.message().contains("wrong number of arguments"),
        "{error:?}"
    );

    // What cannot work on this kind of connection is refused with a reason.
    let error = conn
        .run_command(args(&["subscribe", "news"]))
        .await
        .unwrap_err();
    assert!(matches!(error, CoreError::NotSupported { .. }), "{error:?}");
    let error = conn.run_command(vec![]).await.unwrap_err();
    assert!(matches!(error, CoreError::InvalidInput { .. }), "{error:?}");
    let error = conn
        .run_command_line("GET \"open".into())
        .await
        .unwrap_err();
    assert!(matches!(error, CoreError::InvalidInput { .. }), "{error:?}");
    // The connection is still good after all those errors.
    assert_eq!(run(&conn, &["GET", "greeting"]).await, t("hello world"));
}

async fn unicode_and_binary(config: ConnectionConfig) {
    let engine = name(config.engine);
    let conn = connect_key_value(config).await.unwrap();
    let prefix = format!("tg:test:{}:{engine}:names:", std::process::id());
    let unicode = format!("{prefix}名前 🙂 ключ");
    let mut binary = prefix.clone().into_bytes();
    binary.extend_from_slice(&[0x00, 0xff, 0xfe]);

    conn.run_command(vec![
        b"SET".to_vec(),
        unicode.clone().into_bytes(),
        "värde ✓".as_bytes().to_vec(),
        b"EX".to_vec(),
        b"60".to_vec(),
    ])
    .await
    .unwrap();
    conn.run_command(vec![
        b"SET".to_vec(),
        binary.clone(),
        vec![0x80, 0x00],
        b"EX".to_vec(),
        b"60".to_vec(),
    ])
    .await
    .unwrap();

    let keys = scan_all(&conn, Some(&format!("{prefix}*")), None).await;
    assert_eq!(keys.len(), 2);
    let found_unicode = keys
        .iter()
        .find(|k| k.name == unicode)
        .expect("the Unicode key");
    assert_eq!(found_unicode.key, unicode.as_bytes());
    // A key that is not text is still found and can be used by its bytes.
    let found_binary = keys
        .iter()
        .find(|k| k.key == binary)
        .expect("the binary key");
    assert_eq!(found_binary.key_type, "string");
    let value = conn
        .run_command(vec![b"GET".to_vec(), found_binary.key.clone()])
        .await
        .unwrap();
    assert_eq!(
        value.reply,
        RedisReply::Bytes {
            value: vec![0x80, 0x00]
        }
    );
    assert_eq!(run(&conn, &["GET", &unicode]).await, t("värde ✓"));
    // The same key typed as a quoted line.
    let typed = conn
        .run_command_line(format!("GET \"{unicode}\""))
        .await
        .unwrap();
    assert_eq!(typed.reply, t("värde ✓"));

    conn.run_command(vec![b"DEL".to_vec(), unicode.into_bytes(), binary])
        .await
        .unwrap();
    assert!(
        scan_all(&conn, Some(&format!("{prefix}*")), None)
            .await
            .is_empty()
    );
}

async fn cancel(config: ConnectionConfig) {
    let engine = name(config.engine);
    let conn = connect_key_value(config).await.unwrap();
    conn.select_database(1).await.unwrap();
    let waiter = Arc::clone(&conn);
    let key = format!("tg:test:{}:{engine}:never", std::process::id());
    let started = Instant::now();
    let waiting =
        tokio::spawn(async move { waiter.run_command(args(&["BLPOP", &key, "20"])).await });
    tokio::time::sleep(Duration::from_millis(400)).await;
    assert!(!waiting.is_finished());
    conn.cancel();
    let result = tokio::time::timeout(Duration::from_secs(5), waiting)
        .await
        .expect("cancel did not stop the wait")
        .unwrap();
    let error = result.unwrap_err();
    assert!(matches!(error, CoreError::Cancelled { .. }), "{error:?}");
    assert!(started.elapsed() < Duration::from_secs(5));

    // The connection works again, and is still on the database it was on.
    assert_eq!(
        run(&conn, &["GET", "other:db"]).await,
        t("this key lives in database 1")
    );
    conn.cancel();
    assert_eq!(
        run(&conn, &["PING"]).await,
        RedisReply::Status {
            value: "PONG".into()
        }
    );
}

async fn transaction(config: ConnectionConfig) {
    let conn = connect_key_value(config).await.unwrap();
    run(&conn, &["DEL", "tg_tx:a", "tg_tx:b"]).await;
    // Every command runs and each has its answer.
    let replies = conn
        .run_transaction(vec![
            args(&["SET", "tg_tx:a", "1"]),
            args(&["hset", "tg_tx:b", "f", "v"]),
            args(&["RENAMENX", "tg_tx:a", "tg_tx:b"]),
            args(&["GET", "tg_tx:a"]),
        ])
        .await
        .unwrap();
    assert_eq!(replies.len(), 4);
    assert_eq!(replies[0], ok());
    assert_eq!(replies[1], RedisReply::Int { value: 1 });
    // The new name exists, so the rename answers 0.
    assert_eq!(replies[2], RedisReply::Int { value: 0 });
    assert_eq!(replies[3], t("1"));
    // A command the server refuses when it is queued: nothing is changed.
    let refused = conn
        .run_transaction(vec![
            args(&["SET", "tg_tx:a", "2"]),
            args(&["NOSUCHCOMMAND", "x"]),
        ])
        .await;
    assert!(refused.is_err());
    assert_eq!(run(&conn, &["GET", "tg_tx:a"]).await, t("1"));
    assert!(conn.run_transaction(vec![]).await.unwrap().is_empty());
    assert!(conn.run_transaction(vec![vec![]]).await.is_err());
    run(&conn, &["DEL", "tg_tx:a", "tg_tx:b"]).await;
    conn.disconnect().await;
}

#[tokio::test]
async fn the_connection_has_the_apps_name() {
    for engine in [Engine::Redis, Engine::Valkey] {
        let Some(config) = ready(engine).await else {
            continue;
        };
        let conn = connect_key_value(config).await.unwrap();
        let reply = conn
            .run_command_line("CLIENT GETNAME".into())
            .await
            .unwrap();
        assert!(format!("{reply:?}").contains("TableGlass"), "{reply:?}");
        conn.disconnect().await;
    }
}
