//! SSH tunnels, against a small SSH server that runs inside the test and
//! forwards to the test databases. Needs `ssh-keygen` to make the keys.

mod common;

use std::path::PathBuf;
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use common::*;
use russh::keys::{HashAlg, PrivateKey, load_secret_key};
use russh::server::{self, Auth, ChannelOpenHandle, Msg, Server as _, Session, VerifiedPublicKey};
use russh::{Channel, ChannelId};
use tableglass_core::*;

const SSH_USER: &str = "tunnel";
const SSH_PASSWORD: &str = "tunnel-secret";

/// What the server saw, for the test to check.
#[derive(Default)]
struct Seen {
    targets: Vec<String>,
}

#[derive(Clone)]
struct TestServer {
    accepted_key: String,
    seen: Arc<Mutex<Seen>>,
}

impl server::Server for TestServer {
    type Handler = Self;
    fn new_client(&mut self, _: Option<std::net::SocketAddr>) -> Self {
        self.clone()
    }
}

impl server::Handler for TestServer {
    type Error = russh::Error;

    async fn auth_password(&mut self, user: &str, password: &str) -> Result<Auth, Self::Error> {
        Ok(if user == SSH_USER && password == SSH_PASSWORD {
            Auth::Accept
        } else {
            Auth::reject()
        })
    }

    async fn auth_publickey(
        &mut self,
        user: &str,
        key: VerifiedPublicKey<'_>,
    ) -> Result<Auth, Self::Error> {
        let fingerprint = key.public_key.fingerprint(HashAlg::Sha256).to_string();
        Ok(if user == SSH_USER && fingerprint == self.accepted_key {
            Auth::Accept
        } else {
            Auth::reject()
        })
    }

    async fn channel_open_direct_tcpip(
        &mut self,
        channel: Channel<Msg>,
        host_to_connect: &str,
        port_to_connect: u32,
        _originator_address: &str,
        _originator_port: u32,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        let target = format!("{host_to_connect}:{port_to_connect}");
        self.seen.lock().unwrap().targets.push(target.clone());
        // Dropping `reply` refuses the channel, as a real server does when
        // it cannot reach the target.
        if let Ok(mut remote) = tokio::net::TcpStream::connect(&target).await {
            reply.accept().await;
            tokio::spawn(async move {
                let mut local = channel.into_stream();
                let _ = tokio::io::copy_bidirectional(&mut local, &mut remote).await;
            });
        }
        Ok(())
    }

    async fn channel_close(&mut self, _: ChannelId, _: &mut Session) -> Result<(), Self::Error> {
        Ok(())
    }
}

struct Fixture {
    dir: PathBuf,
    port: u16,
    host_fingerprint: String,
    seen: Arc<Mutex<Seen>>,
    task: tokio::task::JoinHandle<()>,
}

impl Drop for Fixture {
    fn drop(&mut self) {
        self.task.abort();
        let _ = std::fs::remove_dir_all(&self.dir);
    }
}

impl Fixture {
    fn key(&self, name: &str) -> String {
        self.dir.join(name).to_string_lossy().into_owned()
    }

    fn tunnel(&self, auth: SshAuth) -> SshTunnel {
        SshTunnel {
            host: "127.0.0.1".into(),
            port: self.port,
            user: SSH_USER.into(),
            auth,
            host_key_fingerprint: None,
        }
    }

    fn password(&self) -> SshTunnel {
        self.tunnel(SshAuth::Password {
            password: SSH_PASSWORD.into(),
        })
    }
}

fn keygen(dir: &std::path::Path, name: &str, kind: &str, passphrase: &str) -> Option<PrivateKey> {
    let path = dir.join(name);
    let mut command = Command::new("ssh-keygen");
    command
        .args([
            "-q",
            "-t",
            kind,
            "-N",
            passphrase,
            "-C",
            "tableglass test",
            "-f",
        ])
        .arg(&path);
    if kind == "rsa" {
        command.args(["-b", "2048"]);
    }
    let done = command.output().ok()?;
    if !done.status.success() {
        return None;
    }
    load_secret_key(&path, Some(passphrase).filter(|p| !p.is_empty())).ok()
}

/// Starts the SSH server, or says why not.
async fn start(test: &str) -> Option<Fixture> {
    let dir = std::env::temp_dir().join(format!("tableglass-ssh-{}-{test}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let keys = (|| {
        let host = keygen(&dir, "host", "ed25519", "")?;
        let user = keygen(&dir, "user", "ed25519", "")?;
        keygen(&dir, "user_locked", "ed25519", "open sesame")?;
        keygen(&dir, "user_rsa", "rsa", "")?;
        keygen(&dir, "stranger", "ed25519", "")?;
        Some((host, user))
    })();
    let Some((host, user)) = keys else {
        let _ = std::fs::remove_dir_all(&dir);
        skip("ssh-keygen is not available to make the test keys");
        return None;
    };
    let host_fingerprint = host.public_key().fingerprint(HashAlg::Sha256).to_string();
    let config = Arc::new(server::Config {
        keys: vec![host],
        auth_rejection_time: Duration::from_millis(50),
        auth_rejection_time_initial: Some(Duration::ZERO),
        ..Default::default()
    });
    let seen = Arc::new(Mutex::new(Seen::default()));
    let mut server = TestServer {
        accepted_key: user.public_key().fingerprint(HashAlg::Sha256).to_string(),
        seen: Arc::clone(&seen),
    };
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", 0))
        .await
        .unwrap();
    let port = listener.local_addr().unwrap().port();
    let task = tokio::spawn(async move {
        let _ = server.run_on_socket(config, &listener).await;
    });
    Some(Fixture {
        dir,
        port,
        host_fingerprint,
        seen,
        task,
    })
}

fn postgres() -> ConnectionConfig {
    server_config(Engine::Postgres, "POSTGRES", 54320)
}

async fn customers(config: ConnectionConfig) -> Value {
    let conn = connect_sql(config)
        .await
        .expect("connect through the tunnel");
    let count = scalar(&conn, "SELECT count(*) FROM customers").await;
    conn.disconnect().await;
    count
}

#[tokio::test]
async fn password_login_reaches_the_database() {
    let config = postgres();
    if !available("PostgreSQL", &config).await {
        return;
    }
    let Some(ssh) = start("password").await else {
        return;
    };
    let mut tunneled = config.clone();
    tunneled.ssh = Some(ssh.password());

    let line = test_connection(tunneled.clone(), None).await.unwrap();
    assert!(line.starts_with("PostgreSQL "), "{line}");
    // The SSH server was asked for the database's own address.
    let target = format!("{}:{}", config.host, config.port.unwrap());
    // Twice: once to check that it can be reached, once for the connection.
    assert_eq!(
        ssh.seen.lock().unwrap().targets,
        [target.clone(), target.clone()]
    );

    // Real work through the tunnel, the same answers as without it.
    let direct = customers(config.clone()).await;
    assert_eq!(customers(tunneled.clone()).await, direct);
    let conn = connect_sql(tunneled.clone()).await.unwrap();
    let big = conn
        .fetch_page(page_of(
            TableRef {
                schema: Some("public".into()),
                name: "big_table".into(),
            },
            vec![],
            vec![sort("id", true)],
            500,
            0,
        ))
        .await
        .unwrap();
    assert_eq!(big.rows.len(), 500);
    assert_eq!(big.rows[0][0], int(1_000_000));
    // Two connections at a time through their own tunnels.
    let second = connect_sql(tunneled.clone()).await.unwrap();
    assert_eq!(scalar(&second, "SELECT 2").await, int(2));
    assert_eq!(scalar(&conn, "SELECT 1").await, int(1));
    second.disconnect().await;
    conn.disconnect().await;

    // From a URL plus the tunnel.
    let url = format!(
        "postgres://{}:{}@{target}/{}?sslmode=disable",
        user(),
        password(),
        database()
    );
    let mut parsed = parse_connection_url(url).unwrap();
    parsed.ssh = Some(ssh.password());
    assert_eq!(customers(parsed).await, direct);
}

#[tokio::test]
async fn stop_works_through_the_tunnel() {
    let mut config = postgres();
    if !available("PostgreSQL", &config).await {
        return;
    }
    let Some(f) = start("cancel").await else {
        return;
    };
    config.ssh = Some(f.password());
    check_late_cancel(connect_sql(config).await.unwrap(), 40).await;
}

#[tokio::test]
async fn private_key_login() {
    let config = postgres();
    if !available("PostgreSQL", &config).await {
        return;
    }
    let Some(ssh) = start("key").await else {
        return;
    };
    let with = |auth: SshAuth| {
        let mut c = config.clone();
        c.ssh = Some(ssh.tunnel(auth));
        c
    };

    // The key the server knows.
    let ok = with(SshAuth::PrivateKey {
        path: ssh.key("user"),
        passphrase: None,
    });
    assert!(
        test_connection(ok, None)
            .await
            .unwrap()
            .starts_with("PostgreSQL ")
    );

    // A key the server does not know.
    let stranger = with(SshAuth::PrivateKey {
        path: ssh.key("stranger"),
        passphrase: None,
    });
    let error = test_connection(stranger, None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(
        error.message().contains("SSH") && error.message().contains("private key"),
        "{error:?}"
    );

    // An RSA key is read and offered (this server does not know it either).
    let rsa = with(SshAuth::PrivateKey {
        path: ssh.key("user_rsa"),
        passphrase: None,
    });
    let error = test_connection(rsa, None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");

    // A locked key: wrong passphrase, none, then the right one.
    let wrong = with(SshAuth::PrivateKey {
        path: ssh.key("user_locked"),
        passphrase: Some("nope".into()),
    });
    let error = test_connection(wrong, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Ssh { .. }), "{error:?}");
    assert!(error.message().contains("user_locked"), "{error:?}");
    let none = with(SshAuth::PrivateKey {
        path: ssh.key("user_locked"),
        passphrase: None,
    });
    let error = test_connection(none, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Ssh { .. }), "{error:?}");
    let right = with(SshAuth::PrivateKey {
        path: ssh.key("user_locked"),
        passphrase: Some("open sesame".into()),
    });
    let error = test_connection(right, None).await.unwrap_err();
    // The file opens; the server just does not know this key.
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");

    // No such file.
    let missing = with(SshAuth::PrivateKey {
        path: ssh.key("no_such_key"),
        passphrase: None,
    });
    let error = test_connection(missing, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Ssh { .. }), "{error:?}");
    assert!(error.message().contains("no_such_key"), "{error:?}");
}

#[tokio::test]
async fn refusals_are_told_apart() {
    let config = postgres();
    if !available("PostgreSQL", &config).await {
        return;
    }
    let Some(ssh) = start("refusals").await else {
        return;
    };

    // Wrong SSH password: the message names SSH, not the database.
    let mut c = config.clone();
    c.ssh = Some(ssh.tunnel(SshAuth::Password {
        password: "wrong".into(),
    }));
    let error = test_connection(c, None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(
        error.message().contains("SSH") && error.message().contains(SSH_USER),
        "{error:?}"
    );

    // Right SSH password, wrong database password: the message names the database.
    let mut c = config.clone();
    c.ssh = Some(ssh.password());
    c.password = Some("wrong".into());
    let error = test_connection(c, None).await.unwrap_err();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");
    assert!(
        error.message().contains("PostgreSQL") && !error.message().contains("SSH"),
        "{error:?}"
    );

    // The server's key: the expected one passes, another one stops it.
    let mut c = config.clone();
    let mut tunnel = ssh.password();
    tunnel.host_key_fingerprint = Some(ssh.host_fingerprint.clone());
    c.ssh = Some(tunnel.clone());
    assert!(test_connection(c.clone(), None).await.is_ok());
    tunnel.host_key_fingerprint = Some("SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA".into());
    c.ssh = Some(tunnel);
    let error = test_connection(c, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Ssh { .. }), "{error:?}");
    assert!(error.message().contains("different key"), "{error:?}");
    assert!(error.message().contains(&ssh.host_fingerprint), "{error:?}");

    // No SSH server there.
    let mut c = config.clone();
    let mut tunnel = ssh.password();
    tunnel.port = closed_port().await;
    c.ssh = Some(tunnel);
    let error = test_connection(c, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
    assert!(error.message().contains("SSH server"), "{error:?}");

    // Something that is not an SSH server (the database itself).
    let mut c = config.clone();
    let mut tunnel = ssh.password();
    tunnel.port = config.port.unwrap();
    c.ssh = Some(tunnel);
    c.connect_timeout_secs = 3;
    let error = test_connection(c, None).await.unwrap_err();
    assert!(
        matches!(error, CoreError::Ssh { .. } | CoreError::Unreachable { .. }),
        "{error:?}"
    );
    assert!(error.message().contains("SSH"), "{error:?}");

    // SSH works, but the database is not where the SSH server looks.
    let mut c = config.clone();
    c.ssh = Some(ssh.password());
    c.port = Some(closed_port().await);
    let started = std::time::Instant::now();
    let error = test_connection(c, None).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
    assert!(error.message().contains("PostgreSQL"), "{error:?}");
    assert!(started.elapsed() < Duration::from_secs(8));
}

#[tokio::test]
async fn every_engine_goes_through_the_tunnel() {
    let Some(ssh) = start("engines").await else {
        return;
    };
    let mut mongo = server_config(Engine::Mongodb, "MONGODB", 27018);
    mongo.auth_database = Some("admin".into());
    let mut redis = server_config(Engine::Redis, "REDIS", 63790);
    redis.user = String::new();
    redis.database = "0".into();
    let mut valkey = server_config(Engine::Valkey, "VALKEY", 63791);
    valkey.user = String::new();
    valkey.password = None;
    valkey.database = "0".into();
    for (name, config) in [
        ("PostgreSQL", postgres()),
        ("MySQL", server_config(Engine::Mysql, "MYSQL", 33061)),
        ("MariaDB", server_config(Engine::Mariadb, "MARIADB", 33062)),
        ("Redis", redis),
        ("Valkey", valkey),
        ("MongoDB", mongo),
    ] {
        if !available(name, &config).await {
            continue;
        }
        let direct = test_connection(config.clone(), None).await.unwrap();
        let mut tunneled = config.clone();
        tunneled.ssh = Some(ssh.password());
        let line = test_connection(tunneled, None)
            .await
            .unwrap_or_else(|e| panic!("{name} through SSH: {e:?}"));
        assert_eq!(line, direct);
        let target = format!("{}:{}", config.host, config.port.unwrap());
        assert!(ssh.seen.lock().unwrap().targets.contains(&target), "{name}");
    }
}

#[tokio::test]
async fn the_server_key_can_be_read_before_logging_in() {
    let Some(ssh) = start("hostkey").await else {
        return;
    };
    assert_eq!(
        ssh_host_key("127.0.0.1".into(), ssh.port).await.unwrap(),
        ssh.host_fingerprint
    );
    let error = ssh_host_key("127.0.0.1".into(), 1).await.unwrap_err();
    assert!(matches!(error, CoreError::Unreachable { .. }), "{error:?}");
    assert!(ssh_key_needs_passphrase(ssh.key("user_locked")));
    assert!(!ssh_key_needs_passphrase(ssh.key("user")));
    assert!(!ssh_key_needs_passphrase("/nonexistent/key".into()));
}

#[tokio::test]
async fn a_tunnel_for_another_program() {
    let config = postgres();
    if !available("PostgreSQL", &config).await {
        return;
    }
    let Some(ssh) = start("program").await else {
        return;
    };
    assert!(tableglass_core::open_tunnel(config.clone()).await.is_err());
    let mut tunneled = config.clone();
    tunneled.ssh = Some(ssh.password());
    let tunnel = tableglass_core::open_tunnel(tunneled).await.unwrap();
    let mut local = config.clone();
    local.host = "127.0.0.1".into();
    local.port = Some(tunnel.port());
    assert!(test_connection(local.clone(), None).await.is_ok());
    tunnel.close();
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    assert!(test_connection(local, None).await.is_err());
}
