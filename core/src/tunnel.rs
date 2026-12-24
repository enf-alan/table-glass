//! SSH tunnels: a local port that leads, through an SSH server, to the database.

use std::sync::{Arc, Mutex};

use russh::client;
use russh::keys::{HashAlg, PrivateKeyWithHashAlg, load_secret_key};
use tokio::net::TcpListener;

use crate::config::{ConnectionConfig, SshAuth, SshTunnel};
use crate::error::{CoreError, Result};

/// An open tunnel. It closes when dropped.
pub(crate) struct Tunnel {
    pub local_port: u16,
    /// The database's own address, as the user wrote it.
    target: String,
    task: tokio::task::JoinHandle<()>,
}

impl Tunnel {
    /// Errors of the database driver name the local end of the tunnel,
    /// which means nothing to the user: name the database's own address.
    pub(crate) fn name_target(&self, error: CoreError) -> CoreError {
        let local = format!("127.0.0.1:{}", self.local_port);
        error.map_message(|message| message.replace(&local, &self.target))
    }
}

/// `name_target` for a result, when there may be no tunnel.
pub(crate) fn name_target<T>(tunnel: &Option<Tunnel>, result: Result<T>) -> Result<T> {
    match (tunnel, result) {
        (Some(tunnel), Err(error)) => Err(tunnel.name_target(error)),
        (_, result) => result,
    }
}

impl Drop for Tunnel {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// The fingerprint ("SHA256:…") of the key an SSH server shows. Nothing is
/// logged in to.
#[uniffi::export(async_runtime = "tokio")]
pub async fn ssh_host_key(host: String, port: u16) -> Result<String> {
    let seen = Arc::new(Mutex::new(None));
    let checker = KeyChecker {
        // No key has this fingerprint, so the server is refused after it showed its own.
        expected: Some("none".to_string()),
        seen: Arc::clone(&seen),
    };
    let connecting = client::connect(
        Arc::new(client::Config::default()),
        (host.as_str(), port),
        checker,
    );
    let timeout = std::time::Duration::from_secs(10);
    let result = tokio::time::timeout(timeout, connecting).await;
    if let Some(fingerprint) = seen.lock().unwrap_or_else(|p| p.into_inner()).take() {
        return Ok(fingerprint);
    }
    Err(match result {
        Err(_) => CoreError::unreachable(format!(
            "The SSH server at {host}:{port} did not answer within {} seconds.",
            timeout.as_secs()
        )),
        Ok(Err(russh::Error::IO(e))) => CoreError::unreachable(format!(
            "Could not reach the SSH server at {host}:{port}: {e}"
        )),
        Ok(Err(e)) => CoreError::ssh(format!("Could not set up SSH with {host}:{port}: {e}")),
        Ok(Ok(_)) => CoreError::ssh(format!("{host}:{port} showed no SSH key.")),
    })
}

/// Whether a private key file cannot be read without a passphrase.
#[uniffi::export]
pub fn ssh_key_needs_passphrase(path: String) -> bool {
    matches!(
        load_secret_key(path, None),
        Err(russh::keys::Error::KeyIsEncrypted)
    )
}

struct KeyChecker {
    expected: Option<String>,
    /// The fingerprint the server showed, when it was not the expected one.
    seen: Arc<Mutex<Option<String>>>,
}

impl client::Handler for KeyChecker {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_public_key: &russh::keys::PublicKeyOrCertificate,
    ) -> std::result::Result<bool, Self::Error> {
        let fingerprint = server_public_key
            .public_key()
            .fingerprint(HashAlg::Sha256)
            .to_string();
        match &self.expected {
            Some(expected) if expected.trim() != fingerprint => {
                *self.seen.lock().unwrap_or_else(|p| p.into_inner()) = Some(fingerprint);
                Ok(false)
            }
            _ => Ok(true),
        }
    }
}

/// When the config asks for an SSH tunnel, opens it and returns a config that
/// points at the local end. Otherwise returns the config as it is.
pub(crate) async fn through_tunnel(
    config: &ConnectionConfig,
) -> Result<(ConnectionConfig, Option<Tunnel>)> {
    let Some(ssh) = &config.ssh else {
        return Ok((config.clone(), None));
    };
    let tunnel = open(
        ssh,
        &config.engine.info().name,
        config.host.clone(),
        config.port_or_default(),
        config.timeout(),
    )
    .await?;
    let mut local = config.clone();
    local.ssh = None;
    local.host = "127.0.0.1".to_string();
    local.port = Some(tunnel.local_port);
    Ok((local, Some(tunnel)))
}

async fn open(
    ssh: &SshTunnel,
    engine_name: &str,
    target_host: String,
    target_port: u16,
    timeout: std::time::Duration,
) -> Result<Tunnel> {
    let server = format!("{}:{}", ssh.host, ssh.port);
    let seen = Arc::new(Mutex::new(None));
    let checker = KeyChecker {
        expected: ssh.host_key_fingerprint.clone().filter(|f| !f.is_empty()),
        seen: Arc::clone(&seen),
    };
    let ssh_config = Arc::new(client::Config {
        keepalive_interval: Some(std::time::Duration::from_secs(30)),
        ..Default::default()
    });

    let connecting = client::connect(ssh_config, (ssh.host.as_str(), ssh.port), checker);
    let mut session = match tokio::time::timeout(timeout, connecting).await {
        Err(_) => {
            return Err(CoreError::unreachable(format!(
                "The SSH server at {server} did not answer within {} seconds.",
                timeout.as_secs()
            )));
        }
        Ok(Err(e)) => {
            if let Some(fingerprint) = seen.lock().unwrap_or_else(|p| p.into_inner()).take() {
                return Err(CoreError::ssh(format!(
                    "The SSH server at {server} shows a different key than the one accepted \
                     before ({fingerprint}). Not connecting."
                )));
            }
            return Err(match e {
                russh::Error::IO(io) => CoreError::unreachable(format!(
                    "Could not reach the SSH server at {server}: {io}"
                )),
                other => CoreError::ssh(format!("Could not set up SSH with {server}: {other}")),
            });
        }
        Ok(Ok(session)) => session,
    };

    let ssh_error = |e: russh::Error| CoreError::ssh(format!("SSH login at {server} failed: {e}"));
    let result = match &ssh.auth {
        SshAuth::Password { password } => session
            .authenticate_password(ssh.user.as_str(), password.as_str())
            .await
            .map_err(ssh_error)?,
        SshAuth::PrivateKey { path, passphrase } => {
            let key = load_secret_key(path, passphrase.as_deref()).map_err(|e| {
                CoreError::ssh(format!("Could not read the SSH private key {path}: {e}"))
            })?;
            let hash = session
                .best_supported_rsa_hash()
                .await
                .map_err(ssh_error)?
                .flatten();
            session
                .authenticate_publickey(
                    ssh.user.as_str(),
                    PrivateKeyWithHashAlg::new(Arc::new(key), hash),
                )
                .await
                .map_err(ssh_error)?
        }
    };
    if !result.success() {
        let how = match &ssh.auth {
            SshAuth::Password { .. } => "password",
            SshAuth::PrivateKey { .. } => "private key",
        };
        return Err(CoreError::auth(format!(
            "The SSH server at {server} refused the {how} of user \"{}\".",
            ssh.user
        )));
    }

    // Ask the SSH server for the database once now, so that "the SSH server
    // cannot reach the database" is said in those words.
    let target = format!("{target_host}:{target_port}");
    let probe = session.channel_open_direct_tcpip(
        target_host.clone(),
        u32::from(target_port),
        "127.0.0.1",
        0,
    );
    match tokio::time::timeout(timeout, probe).await {
        Err(_) => {
            return Err(CoreError::unreachable(format!(
                "The SSH server at {server} got no answer from {engine_name} at {target} within {} seconds.",
                timeout.as_secs()
            )));
        }
        Ok(Err(e)) => {
            return Err(CoreError::unreachable(format!(
                "The SSH server at {server} could not reach {engine_name} at {target}: {e}"
            )));
        }
        Ok(Ok(channel)) => {
            let _ = channel.close().await;
        }
    }

    let listener = TcpListener::bind(("127.0.0.1", 0))
        .await
        .map_err(|e| CoreError::ssh(format!("Could not open a local port for the tunnel: {e}")))?;
    let local_port = listener
        .local_addr()
        .map_err(|e| CoreError::ssh(e.to_string()))?
        .port();

    let session = Arc::new(session);
    let task = tokio::spawn(async move {
        let mut connections = tokio::task::JoinSet::new();
        loop {
            let Ok((mut local, peer)) = listener.accept().await else {
                break;
            };
            let session = Arc::clone(&session);
            let target_host = target_host.clone();
            connections.spawn(async move {
                let channel = session
                    .channel_open_direct_tcpip(
                        target_host,
                        u32::from(target_port),
                        "127.0.0.1",
                        u32::from(peer.port()),
                    )
                    .await;
                // When the SSH server cannot reach the database, the local
                // connection is simply closed; the driver reports that.
                if let Ok(channel) = channel {
                    let mut remote = channel.into_stream();
                    let _ = tokio::io::copy_bidirectional(&mut local, &mut remote).await;
                }
            });
        }
    });

    Ok(Tunnel {
        local_port,
        target,
        task,
    })
}

/// A tunnel for a program that connects by itself, such as pg_dump.
#[derive(uniffi::Object)]
pub struct LocalTunnel {
    port: u16,
    tunnel: Mutex<Option<Tunnel>>,
}

#[uniffi::export]
impl LocalTunnel {
    /// The port of 127.0.0.1 that leads to the database.
    pub fn port(&self) -> u16 {
        self.port
    }

    /// Closes the tunnel. It also closes when nothing holds it any more.
    pub fn close(&self) {
        self.tunnel.lock().unwrap_or_else(|p| p.into_inner()).take();
    }
}

/// Opens the SSH tunnel of a configuration, and nothing else.
#[uniffi::export(async_runtime = "tokio")]
pub async fn open_tunnel(config: ConnectionConfig) -> Result<Arc<LocalTunnel>> {
    match through_tunnel(&config).await? {
        (_, Some(tunnel)) => Ok(Arc::new(LocalTunnel {
            port: tunnel.local_port,
            tunnel: Mutex::new(Some(tunnel)),
        })),
        (_, None) => Err(CoreError::ssh(
            "This connection has no SSH server.".to_string(),
        )),
    }
}
