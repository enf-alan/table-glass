//! The less common settings of a connection: client certificates, direct TLS,
//! system schemas, local files, Sentinel and the key of an SSH server.
//!
//! The certificate tests need servers that ask for one, and the certificates in
//! `TG_TEST_TLS_DIR`: `scripts/testdb/up.sh` makes both. Without them they are skipped.

mod common;

use std::sync::{Arc, Mutex};

use common::*;
use tableglass_core::*;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

fn tls_dir() -> Option<String> {
    std::env::var("TG_TEST_TLS_DIR")
        .ok()
        .filter(|dir| std::path::Path::new(dir).join("ca.pem").exists())
}

fn port(name: &str, otherwise: u16) -> Option<u16> {
    let set = std::env::var(name).ok().and_then(|p| p.parse().ok());
    Some(set.unwrap_or(otherwise))
}

fn with_certificate(mut config: ConnectionConfig, dir: &str) -> ConnectionConfig {
    config.tls = TlsMode::VerifyFull;
    config.host = "localhost".into();
    config.tls_ca_path = Some(format!("{dir}/ca.pem"));
    config.tls_cert_path = Some(format!("{dir}/client.pem"));
    config.tls_key_path = Some(format!("{dir}/client.key"));
    config
}

#[tokio::test]
async fn postgres_with_a_client_certificate() {
    let Some(dir) = tls_dir() else {
        return skip("no certificates in TG_TEST_TLS_DIR");
    };
    let mut plain = ConnectionConfig::new(Engine::Postgres);
    plain.port = port("TG_TEST_POSTGRES_TLS_PORT", 54329);
    plain.user = "tableglass".into();
    let config = with_certificate(plain, &dir);
    assert!(
        test_connection(config.clone(), None)
            .await
            .unwrap()
            .starts_with("PostgreSQL ")
    );

    let secure = connect_sql(config.clone()).await.unwrap();
    assert!(!secure.tls_cipher().await.unwrap().is_empty());
    check_late_cancel(secure, 40).await;

    let mut direct = config.clone();
    direct.tls_direct = true;
    check_late_cancel(connect_sql(direct.clone()).await.unwrap(), 40).await;
    assert!(
        test_connection(direct, None)
            .await
            .unwrap()
            .starts_with("PostgreSQL ")
    );

    // The key inside the certificate's file.
    let mut both = config.clone();
    both.tls_cert_path = Some(format!("{dir}/both.pem"));
    both.tls_key_path = None;
    test_connection(both, None).await.unwrap();

    let mut without = config.clone();
    without.tls_cert_path = None;
    without.tls_key_path = None;
    assert!(test_connection(without, None).await.is_err());

    // A key that does not belong to the certificate, and one without a certificate.
    let mut wrong = config.clone();
    wrong.tls_key_path = Some(format!("{dir}/server.key"));
    let error = test_connection(wrong, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Tls { .. }), "{error:?}");
    let mut alone = config;
    alone.tls_cert_path = None;
    let error = test_connection(alone, None).await.unwrap_err();
    assert!(
        error.message().contains("without its certificate"),
        "{error:?}"
    );
}

#[tokio::test]
async fn valkey_with_a_client_certificate() {
    let Some(dir) = tls_dir() else {
        return skip("no certificates in TG_TEST_TLS_DIR");
    };
    let mut plain = ConnectionConfig::new(Engine::Valkey);
    plain.port = port("TG_TEST_VALKEY_TLS_PORT", 63799);
    let config = with_certificate(plain, &dir);
    assert!(
        test_connection(config.clone(), None)
            .await
            .unwrap()
            .starts_with("Valkey ")
    );
    let mut without = config;
    without.tls_cert_path = None;
    without.tls_key_path = None;
    assert!(test_connection(without, None).await.is_err());
}

#[tokio::test]
async fn system_schemas_are_listed_when_asked_for() {
    let mut config = server_config(Engine::Postgres, "POSTGRES", 54320);
    if !available("PostgreSQL", &config).await {
        return;
    }
    let names = |schemas: Vec<SchemaInfo>| schemas.into_iter().map(|s| s.name).collect::<Vec<_>>();
    let conn = connect_sql(config.clone()).await.unwrap();
    let plain = names(conn.list_schemas().await.unwrap());
    assert!(plain.contains(&"public".to_string()));
    assert!(!plain.contains(&"pg_catalog".to_string()));
    config.system_schemas = true;
    config.disable_channel_binding = true;
    let conn = connect_sql(config).await.unwrap();
    let all = names(conn.list_schemas().await.unwrap());
    assert!(
        all.contains(&"pg_catalog".to_string()) && all.contains(&"information_schema".to_string())
    );
    assert!(!all.iter().any(|n| n.starts_with("pg_toast")));
}

#[tokio::test]
async fn load_data_local_is_off_until_allowed() {
    let mut config = server_config(Engine::Mysql, "MYSQL", 33061);
    if !available("MySQL", &config).await {
        return;
    }
    let path = std::env::temp_dir().join(format!("tg-infile-{}.csv", std::process::id()));
    std::fs::write(&path, "1,one\n2,two\n").unwrap();
    let load = format!(
        "load data local infile '{}' into table tg_infile fields terminated by ','",
        path.display()
    );
    let make = "CREATE TEMPORARY TABLE tg_infile (id INT, label VARCHAR(20))";
    let conn = connect_sql(config.clone()).await.unwrap();
    run_ok(&conn, make).await;
    let run = conn.run_query(load.clone(), None).await;
    assert!(
        run.failure
            .unwrap()
            .message
            .contains("is off for this connection")
    );

    config.local_infile = true;
    let conn = connect_sql(config).await.unwrap();
    run_ok(&conn, make).await;
    let run = conn.run_query(load, None).await;
    match run.failure {
        // The server has its own switch, which is off by default in MySQL 8.
        Some(failure) => assert!(
            failure.message.to_lowercase().contains("local"),
            "{failure:?}"
        ),
        None => assert_eq!(
            number(&scalar(&conn, "SELECT COUNT(*) FROM tg_infile").await),
            2.0
        ),
    }
    let _ = std::fs::remove_file(&path);
}

/// A Sentinel that knows one master (or none), as far as this app talks to it.
async fn fake_sentinel(masters: Vec<(&'static str, u16)>) -> u16 {
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
        .await
        .unwrap();
    let port = listener.local_addr().unwrap().port();
    let masters = Arc::new(masters);
    tokio::spawn(async move {
        while let Ok((mut socket, _)) = listener.accept().await {
            let masters = Arc::clone(&masters);
            tokio::spawn(async move {
                let mut buffer = vec![0; 4096];
                while let Ok(n) = socket.read(&mut buffer).await {
                    if n == 0 {
                        break;
                    }
                    let text = String::from_utf8_lossy(&buffer[..n]).to_string();
                    let mut reply = String::new();
                    // One reply for each command ("*n" starts one).
                    for command in text.split('*').skip(1) {
                        if command.to_uppercase().contains("SENTINEL") {
                            reply += &format!("*{}\r\n", masters.len());
                            for (name, port) in masters.iter() {
                                let fields =
                                    ["name", name, "ip", "127.0.0.1", "port", &port.to_string()]
                                        .map(|f| format!("${}\r\n{f}\r\n", f.len()));
                                reply += &format!("*6\r\n{}", fields.concat());
                            }
                        } else {
                            reply += "+OK\r\n";
                        }
                    }
                    if socket.write_all(reply.as_bytes()).await.is_err() {
                        break;
                    }
                }
            });
        }
    });
    port
}

#[tokio::test]
async fn sentinel_leads_to_the_master() {
    let direct = server_config(Engine::Valkey, "VALKEY", 63791);
    let mut direct = ConnectionConfig {
        user: String::new(),
        password: None,
        database: String::new(),
        ..direct
    };
    direct.tls = TlsMode::Disabled;
    if !available("Valkey", &direct).await {
        return;
    }
    let real = direct.port.unwrap();
    let sentinel = fake_sentinel(vec![("other", 1), ("mymaster", real)]).await;
    let mut config = direct.clone();
    config.sentinel = true;
    // The first address does not answer; the second does.
    config.host = format!("127.0.0.1:1, 127.0.0.1:{sentinel}");
    config.port = None;
    assert!(
        test_connection(config.clone(), None)
            .await
            .unwrap()
            .starts_with("Valkey ")
    );

    // No name "mymaster": the first one listed.
    let first = fake_sentinel(vec![("cache", real)]).await;
    config.host = format!("127.0.0.1:{first}");
    test_connection(config.clone(), None).await.unwrap();

    let empty = fake_sentinel(vec![]).await;
    config.host = format!("127.0.0.1:{empty}");
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(
        error.message().contains("No Sentinel named a master"),
        "{error:?}"
    );
    // A plain server is not a Sentinel.
    config.host = format!("127.0.0.1:{real}");
    assert!(test_connection(config.clone(), None).await.is_err());
    config.host = "a:notaport".into();
    assert!(matches!(
        test_connection(config, None).await.unwrap_err(),
        CoreError::InvalidInput { .. }
    ));
}

/// Needs mysql-client-cert.pem and mysql-client-key.pem in `TG_TEST_TLS_DIR` and a user
/// "tg_tmp_x509" that MySQL lets in only with a certificate.
#[tokio::test]
async fn mysql_with_a_client_certificate() {
    let Some(dir) =
        tls_dir().filter(|d| std::path::Path::new(&format!("{d}/mysql-ca.pem")).exists())
    else {
        return skip("no MySQL certificates in TG_TEST_TLS_DIR");
    };
    let mut config = server_config(Engine::Mysql, "MYSQL", 33061);
    config.user = "tg_tmp_x509".into();
    config.password = Some("tg-tmp".into());
    config.database = String::new();
    // Not VerifyCa: macOS refuses the ten-year certificate MySQL makes for itself.
    config.tls = TlsMode::Required;
    let error = test_connection(config.clone(), None).await.unwrap_err();
    assert!(!matches!(error, CoreError::Tls { .. }), "{error:?}");
    config.tls_cert_path = Some(format!("{dir}/mysql-client-cert.pem"));
    config.tls_key_path = Some(format!("{dir}/mysql-client-key.pem"));
    assert!(
        test_connection(config, None)
            .await
            .unwrap()
            .starts_with("MySQL ")
    );
}

/// Passes everything on to the MySQL test server and keeps what the client says.
async fn listening_in(to: String) -> (u16, Arc<Mutex<Vec<u8>>>) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let heard = Arc::new(Mutex::new(Vec::new()));
    let keep = Arc::clone(&heard);
    tokio::spawn(async move {
        while let Ok((client, _)) = listener.accept().await {
            let server = tokio::net::TcpStream::connect(&to).await.unwrap();
            let (mut from_client, mut to_client) = client.into_split();
            let (mut from_server, mut to_server) = server.into_split();
            let keep = Arc::clone(&keep);
            tokio::spawn(async move { tokio::io::copy(&mut from_server, &mut to_client).await });
            tokio::spawn(async move {
                let mut buffer = [0; 4096];
                while let Ok(n @ 1..) = from_client.read(&mut buffer).await {
                    keep.lock().unwrap().extend(&buffer[..n]);
                    if to_server.write_all(&buffer[..n]).await.is_err() {
                        break;
                    }
                }
            });
        }
    });
    (port, heard)
}

#[tokio::test]
async fn mysql_asks_for_the_server_by_its_other_name() {
    let mut config = server_config(Engine::Mysql, "MYSQL", 33061);
    if !available("MySQL", &config).await {
        return;
    }
    let (port, heard) = listening_in(format!("{}:{}", config.host, config.port.unwrap())).await;
    config.host = "localhost".into();
    config.port = Some(port);
    config.tls = TlsMode::Required;
    let says = |name: &str| {
        let heard = heard.lock().unwrap();
        heard.windows(name.len()).any(|w| w == name.as_bytes())
    };
    test_connection(config.clone(), None).await.unwrap();
    assert!(!says("shop-7.example.com"));
    config.tls_server_name = Some("shop-7.example.com".into());
    test_connection(config, None).await.unwrap();
    assert!(says("shop-7.example.com"));
}

#[tokio::test]
async fn the_dialect_for_old_mysql_servers_reads_a_new_one_too() {
    let mut config = server_config(Engine::Mysql, "MYSQL", 33061);
    if !available("MySQL", &config).await {
        return;
    }
    config.old_server = true;
    let db = connect_sql(config).await.unwrap();
    let objects = db.list_objects(None).await.unwrap();
    assert!(objects.iter().any(|o| o.name == "orders"));
    let routines = objects
        .iter()
        .filter(|o| matches!(o.kind, ObjectKind::Function | ObjectKind::Procedure));
    // An old server cannot tell their arguments.
    assert!(routines.clone().count() > 0);
    assert!(
        routines
            .clone()
            .all(|o| o.arguments.as_deref().unwrap_or("").is_empty())
    );
    db.disconnect().await;
}
