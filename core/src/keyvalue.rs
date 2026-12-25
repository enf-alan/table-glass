//! Redis and Valkey (one driver serves both).

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Instant;

use redis::aio::MultiplexedConnection;
use redis::{
    AsyncConnectionConfig, ClientTlsConfig, ConnectionAddr, IntoConnectionInfo,
    RedisConnectionInfo, TlsCertificates,
};
use tokio::sync::{Mutex, Notify};

use crate::config::{ConnectionConfig, TlsMode};
use crate::engine::Engine;
use crate::error::{CoreError, Result};
use crate::tunnel::Tunnel;

/// What a command answered.
#[derive(Debug, Clone, PartialEq, uniffi::Enum)]
pub enum RedisReply {
    Nil,
    Int {
        value: i64,
    },
    Double {
        value: f64,
    },
    Bool {
        value: bool,
    },
    /// A status line such as "OK" or "PONG".
    Status {
        value: String,
    },
    /// A string that is valid UTF-8.
    Text {
        value: String,
    },
    /// A string that is not text.
    Bytes {
        value: Vec<u8>,
    },
    /// A list of replies. Maps come as key, value, key, value.
    Array {
        items: Vec<RedisReply>,
    },
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct CommandResult {
    pub reply: RedisReply,
    pub elapsed_ms: f64,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct KeyDatabase {
    pub index: u32,
    pub key_count: u64,
    pub is_current: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct KeyInfo {
    /// The key exactly as stored (keys need not be text).
    pub key: Vec<u8>,
    /// The key as text, for showing.
    pub name: String,
    /// "string", "hash", "list", "set", "zset", "stream", …; "none" when the
    /// key is gone.
    pub key_type: String,
    /// Milliseconds until the key expires; `None` when it never does.
    pub ttl_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct KeyScanPage {
    pub keys: Vec<KeyInfo>,
    /// Pass this back to get the next page. 0 means the scan is complete.
    pub next_cursor: u64,
}

/// An open connection to Redis or Valkey.
#[derive(uniffi::Object)]
pub struct KeyValueConnection {
    engine: Engine,
    config: ConnectionConfig,
    /// `None` after a cancel or a disconnect; the next call reconnects.
    conn: Mutex<Option<MultiplexedConnection>>,
    database: std::sync::atomic::AtomicI64,
    closed: std::sync::atomic::AtomicBool,
    cancel: Notify,
    _tunnel: Option<Tunnel>,
}

fn name_of(config: &ConnectionConfig) -> &'static str {
    if config.engine == Engine::Valkey {
        "Valkey"
    } else {
        "Redis"
    }
}

fn map_err(e: redis::RedisError) -> CoreError {
    // An answer from the server: its code and its own words.
    if let Some(code) = e.code() {
        let code = code.trim_matches('"');
        let detail = e.detail().unwrap_or("");
        return CoreError::database(format!("{code} {detail}").trim().to_string());
    }
    if e.is_io_error() {
        return CoreError::database(format!("The connection to the server was lost: {e}"));
    }
    CoreError::database(e.to_string())
}

fn connect_error(e: redis::RedisError, config: &ConnectionConfig) -> CoreError {
    let name = name_of(config);
    let target = config.target();
    let text = e.to_string();
    let code = e.code().unwrap_or("");
    if e.kind() == redis::ErrorKind::AuthenticationFailed
        || matches!(code, "WRONGPASS" | "NOAUTH")
        || text.contains("WRONGPASS")
        || text.contains("NOAUTH")
        || text.contains("invalid password")
        || text.contains("invalid username-password")
    {
        return CoreError::auth(format!(
            "{name} at {target} refused the password{}.",
            if config.password.is_none() {
                ": it asks for one, and none was given"
            } else {
                ""
            }
        ));
    }
    if text.contains("DB index is out of range") || text.contains("invalid DB index") {
        return CoreError::unknown_database(format!(
            "{name} at {target} has no database number {}.",
            config.database
        ));
    }
    if text.contains("AUTH") && text.contains("without any password configured") {
        return CoreError::auth(format!(
            "{name} at {target} has no password set, but one was given. Leave the password empty."
        ));
    }
    let lower = text.to_ascii_lowercase();
    if config.tls != TlsMode::Disabled
        && (lower.contains("tls")
            || lower.contains("ssl")
            || lower.contains("certificate")
            || lower.contains("handshake"))
    {
        return CoreError::tls(format!(
            "Could not set up an encrypted connection to {name} at {target}: {text}"
        ));
    }
    if e.is_timeout() && config.tls != TlsMode::Disabled && config.tls != TlsMode::Preferred {
        // A server without TLS reads the handshake as a half-typed command
        // and waits for the rest of it.
        return CoreError::tls(format!(
            "{name} at {target} did not answer the request for an encrypted connection within {} seconds. The server may not have TLS turned on.",
            config.timeout().as_secs()
        ));
    }
    if e.is_timeout() {
        return CoreError::unreachable(format!(
            "{name} at {target} did not answer within {} seconds.",
            config.timeout().as_secs()
        ));
    }
    if e.is_io_error() || e.is_connection_refusal() {
        return CoreError::unreachable(format!("Could not reach {name} at {target}: {text}"));
    }
    CoreError::database(format!("Could not connect to {name} at {target}: {text}"))
}

async fn open(config: &ConnectionConfig, database: i64) -> Result<MultiplexedConnection> {
    let tls = matches!(
        config.tls,
        TlsMode::Required | TlsMode::VerifyCa | TlsMode::VerifyFull
    );
    let addr = match &config.socket_path {
        Some(path) => ConnectionAddr::Unix(PathBuf::from(path)),
        None if tls => ConnectionAddr::TcpTls {
            host: config.host.clone(),
            port: config.port_or_default(),
            insecure: config.tls == TlsMode::Required,
            tls_params: None,
        },
        None => ConnectionAddr::Tcp(config.host.clone(), config.port_or_default()),
    };
    let mut settings = RedisConnectionInfo::default().set_db(database);
    if !config.user.is_empty() {
        settings = settings.set_username(&config.user);
    }
    if let Some(password) = config.password.as_deref().filter(|p| !p.is_empty()) {
        settings = settings.set_password(password);
    }
    let info = addr
        .into_connection_info()
        .map_err(|e| connect_error(e, config))?
        .set_redis_settings(settings);
    let client = if tls && config.socket_path.is_none() {
        let root_cert = match config.tls_ca_path.as_deref().filter(|p| !p.is_empty()) {
            Some(path) => Some(std::fs::read(path).map_err(|e| {
                CoreError::tls(format!("Could not read the certificate file {path}: {e}"))
            })?),
            None => None,
        };
        let client_tls =
            crate::tls::client_pem(config)?.map(|(client_cert, client_key)| ClientTlsConfig {
                client_cert,
                client_key,
            });
        redis::Client::build_with_tls(
            info,
            TlsCertificates {
                client_tls,
                root_cert,
            },
        )
    } else {
        redis::Client::open(info)
    }
    .map_err(|e| connect_error(e, config))?;
    let options = AsyncConnectionConfig::new()
        .set_connection_timeout(Some(config.timeout()))
        .set_response_timeout(None);
    let mut conn = client
        .get_multiplexed_async_connection_with_config(&options)
        .await
        .map_err(|e| connect_error(e, config))?;
    // For CLIENT LIST on the server. A user who may not send it connects all the same.
    let _ = redis::cmd("CLIENT")
        .arg("SETNAME")
        .arg("TableGlass")
        .query_async::<redis::Value>(&mut conn)
        .await;
    Ok(conn)
}

/// The Sentinel addresses of the host field: "a", "a:26380, b" or "[::1]:26379".
fn sentinels(host: &str, port: Option<u16>) -> Result<Vec<(String, u16)>> {
    let usual = port.unwrap_or(26379);
    let mut found = Vec::new();
    for part in host.split(',').map(str::trim).filter(|p| !p.is_empty()) {
        let bad = || CoreError::invalid(format!("{part} is not a Sentinel address (host:port)."));
        let (name, port) = if let Some(rest) = part.strip_prefix('[') {
            let (name, after) = rest.split_once(']').ok_or_else(bad)?;
            (name, after.strip_prefix(':'))
        } else if part.matches(':').count() == 1 {
            let (name, port) = part.split_once(':').ok_or_else(bad)?;
            (name, Some(port))
        } else {
            (part, None)
        };
        let port = match port {
            Some(port) => port.parse().map_err(|_| bad())?,
            None => usual,
        };
        found.push((name.to_string(), port));
    }
    if found.is_empty() {
        return Err(CoreError::invalid("Enter the address of a Sentinel."));
    }
    Ok(found)
}

/// Asks the Sentinels, one after the other, for the current master: the one
/// named "mymaster", else the first they list. Returns the config that leads to it.
async fn master_of(config: &ConnectionConfig) -> Result<ConnectionConfig> {
    let mut problems = Vec::new();
    for (host, port) in sentinels(&config.host, config.port)? {
        let mut asked = config.clone();
        asked.sentinel = false;
        asked.host = host;
        asked.port = Some(port);
        let mut reply = sentinel_masters(&asked).await;
        // A Sentinel usually has no password of its own, and then refuses one.
        if reply.is_err() && asked.password.is_some() {
            let mut open = asked.clone();
            open.password = None;
            open.user = String::new();
            let again = sentinel_masters(&open).await;
            if again.is_ok() {
                reply = again;
            }
        }
        match reply {
            Ok(masters) => {
                let chosen = masters
                    .iter()
                    .find(|m| m.0 == "mymaster")
                    .or_else(|| masters.first());
                if let Some((_, host, port)) = chosen {
                    let mut master = config.clone();
                    master.sentinel = false;
                    master.host = host.clone();
                    master.port = Some(*port);
                    return Ok(master);
                }
                problems.push(format!("{} watches no master", asked.target()));
            }
            Err(e) => problems.push(e.message().to_string()),
        }
    }
    Err(CoreError::unreachable(format!(
        "No Sentinel named a master. {}",
        problems.join(" ")
    )))
}

/// Name, host and port of every master a Sentinel watches.
async fn sentinel_masters(config: &ConnectionConfig) -> Result<Vec<(String, String, u16)>> {
    let mut conn = open(config, 0).await?;
    let masters: Vec<std::collections::HashMap<String, String>> = redis::cmd("SENTINEL")
        .arg("MASTERS")
        .query_async(&mut conn)
        .await
        .map_err(|e| {
            CoreError::database(format!(
                "{} did not answer as a Sentinel: {e}",
                config.target()
            ))
        })?;
    Ok(masters
        .into_iter()
        .filter_map(|m| {
            Some((
                m.get("name")?.clone(),
                m.get("ip")?.clone(),
                m.get("port")?.parse().ok()?,
            ))
        })
        .collect())
}

async fn check_is_master(
    conn: &mut MultiplexedConnection,
    config: &ConnectionConfig,
) -> Result<()> {
    let role: redis::Value = redis::cmd("ROLE")
        .query_async(conn)
        .await
        .map_err(|e| connect_error(e, config))?;
    let is_master = match &role {
        redis::Value::Array(parts) => parts
            .first()
            .and_then(|p| redis::from_redis_value_ref::<String>(p).ok())
            .is_some_and(|r| r == "master"),
        _ => false,
    };
    if is_master {
        Ok(())
    } else {
        Err(CoreError::database(format!(
            "The Sentinel named {} as the master, but that server is not a master now. Try again in a moment.",
            config.target()
        )))
    }
}

fn reply_of(value: redis::Value) -> RedisReply {
    use redis::Value as V;
    match value {
        V::Nil => RedisReply::Nil,
        V::Int(value) => RedisReply::Int { value },
        V::Double(value) => RedisReply::Double { value },
        V::Boolean(value) => RedisReply::Bool { value },
        V::Okay => RedisReply::Status {
            value: "OK".to_string(),
        },
        V::SimpleString(value) => RedisReply::Status { value },
        V::BulkString(bytes) => match String::from_utf8(bytes) {
            Ok(value) => RedisReply::Text { value },
            Err(e) => RedisReply::Bytes {
                value: e.into_bytes(),
            },
        },
        V::VerbatimString { text, .. } => RedisReply::Text { value: text },
        V::Array(items) | V::Set(items) => RedisReply::Array {
            items: items.into_iter().map(reply_of).collect(),
        },
        V::Push { data, .. } => RedisReply::Array {
            items: data.into_iter().map(reply_of).collect(),
        },
        V::Map(pairs) => RedisReply::Array {
            items: pairs
                .into_iter()
                .flat_map(|(k, v)| [reply_of(k), reply_of(v)])
                .collect(),
        },
        V::Attribute { data, .. } => reply_of(*data),
        V::BigNumber(n) => RedisReply::Text {
            value: format!("{n:?}"),
        },
        V::ServerError(e) => RedisReply::Text {
            value: format!("{e}"),
        },
        _ => RedisReply::Nil,
    }
}

/// Splits a command line the way redis-cli does: words, "double quotes" with
/// `\n`, `\t`, `\xHH` and `\"` escapes, and 'single quotes'.
pub(crate) fn split_command_line(line: &str) -> Result<Vec<Vec<u8>>> {
    let bytes = line.as_bytes();
    let mut args = Vec::new();
    let mut i = 0;
    loop {
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        let mut arg = Vec::new();
        let quote = match bytes[i] {
            q @ (b'"' | b'\'') => {
                i += 1;
                Some(q)
            }
            _ => None,
        };
        loop {
            let Some(&b) = bytes.get(i) else {
                if quote.is_some() {
                    return Err(CoreError::invalid(
                        "The command has a quote that is never closed.",
                    ));
                }
                break;
            };
            match quote {
                None if b.is_ascii_whitespace() => break,
                Some(q) if b == q => {
                    i += 1;
                    if bytes.get(i).is_some_and(|n| !n.is_ascii_whitespace()) {
                        return Err(CoreError::invalid(
                            "The command has text right after a closing quote.",
                        ));
                    }
                    break;
                }
                Some(b'"') if b == b'\\' => {
                    let escaped = *bytes.get(i + 1).ok_or_else(|| {
                        CoreError::invalid("The command ends in the middle of an escape.")
                    })?;
                    i += 2;
                    match escaped {
                        b'n' => arg.push(b'\n'),
                        b'r' => arg.push(b'\r'),
                        b't' => arg.push(b'\t'),
                        b'a' => arg.push(7),
                        b'b' => arg.push(8),
                        b'x' => {
                            let hex = bytes
                                .get(i..i + 2)
                                .and_then(|h| std::str::from_utf8(h).ok())
                                .and_then(|h| u8::from_str_radix(h, 16).ok())
                                .ok_or_else(|| {
                                    CoreError::invalid("A \\x escape needs two hex digits.")
                                })?;
                            arg.push(hex);
                            i += 2;
                        }
                        other => arg.push(other),
                    }
                }
                Some(b'\'') if b == b'\\' && bytes.get(i + 1) == Some(&b'\'') => {
                    arg.push(b'\'');
                    i += 2;
                }
                _ => {
                    arg.push(b);
                    i += 1;
                }
            }
        }
        args.push(arg);
    }
    Ok(args)
}

/// Opens a connection to Redis or Valkey.
#[uniffi::export(async_runtime = "tokio")]
pub async fn connect_key_value(config: ConnectionConfig) -> Result<Arc<KeyValueConnection>> {
    if !matches!(config.engine, Engine::Redis | Engine::Valkey) {
        return Err(CoreError::invalid(format!(
            "{} is not a key-value store.",
            config.engine.info().name
        )));
    }
    config.validate()?;
    let database: i64 = if config.database.trim().is_empty() {
        0
    } else {
        config
            .database
            .trim()
            .parse()
            .map_err(|_| CoreError::invalid("The database must be a number, such as 0."))?
    };
    let by_sentinel = config.sentinel;
    let config = if by_sentinel {
        master_of(&config).await?
    } else {
        config
    };
    let (config, tunnel) = crate::tunnel::through_tunnel(&config).await?;
    let opened = async {
        let mut conn = open(&config, database).await?;
        if by_sentinel {
            check_is_master(&mut conn, &config).await?;
        }
        // A server that wants a password lets the connection open and
        // refuses the first command, so ask something now.
        redis::cmd("PING")
            .query_async::<redis::Value>(&mut conn)
            .await
            .map_err(|e| connect_error(e, &config))?;
        Ok(conn)
    };
    let conn = crate::tunnel::name_target(&tunnel, opened.await)?;
    Ok(Arc::new(KeyValueConnection {
        engine: config.engine,
        config,
        conn: Mutex::new(Some(conn)),
        database: std::sync::atomic::AtomicI64::new(database),
        closed: std::sync::atomic::AtomicBool::new(false),
        cancel: Notify::new(),
        _tunnel: tunnel,
    }))
}

impl KeyValueConnection {
    /// Sends one command and waits for its answer, unless `cancel` comes first.
    async fn send(&self, command: &redis::Cmd) -> Result<redis::Value> {
        use std::sync::atomic::Ordering;
        let mut guard = self.conn.lock().await;
        if guard.is_none() {
            if self.closed.load(Ordering::SeqCst) {
                return Err(CoreError::database("The connection is closed."));
            }
            *guard = Some(open(&self.config, self.database.load(Ordering::SeqCst)).await?);
        }
        let Some(conn) = guard.as_mut() else {
            return Err(CoreError::internal("no connection"));
        };
        tokio::select! {
            result = command.query_async::<redis::Value>(conn) => result.map_err(map_err),
            _ = self.cancel.notified() => {
                // The command may still be running on the server; drop this
                // connection so its late answer cannot be taken for another's.
                *guard = None;
                Err(CoreError::cancelled())
            }
        }
    }

    /// Sends several commands in one go and waits for all their answers.
    async fn send_all(&self, pipe: &redis::Pipeline) -> Result<Vec<redis::Value>> {
        use std::sync::atomic::Ordering;
        let mut guard = self.conn.lock().await;
        if guard.is_none() {
            if self.closed.load(Ordering::SeqCst) {
                return Err(CoreError::database("The connection is closed."));
            }
            *guard = Some(open(&self.config, self.database.load(Ordering::SeqCst)).await?);
        }
        let Some(conn) = guard.as_mut() else {
            return Err(CoreError::internal("no connection"));
        };
        tokio::select! {
            result = pipe.query_async::<Vec<redis::Value>>(conn) => result.map_err(map_err),
            _ = self.cancel.notified() => {
                *guard = None;
                Err(CoreError::cancelled())
            }
        }
    }

    /// Type and time to live of each key, asked in one go.
    async fn describe_keys(&self, keys: Vec<Vec<u8>>) -> Result<Vec<KeyInfo>> {
        if keys.is_empty() {
            return Ok(Vec::new());
        }
        let mut pipe = redis::pipe();
        for key in &keys {
            pipe.cmd("TYPE").arg(key).cmd("PTTL").arg(key);
        }
        let mut answers = self.send_all(&pipe).await?.into_iter();
        let mut infos = Vec::with_capacity(keys.len());
        for key in keys {
            let key_type = match answers.next() {
                Some(redis::Value::SimpleString(s)) => s,
                Some(redis::Value::BulkString(b)) => String::from_utf8_lossy(&b).into_owned(),
                _ => "none".to_string(),
            };
            let ttl = match answers.next() {
                Some(redis::Value::Int(ms)) if ms >= 0 => Some(ms),
                _ => None,
            };
            infos.push(KeyInfo {
                name: String::from_utf8_lossy(&key).into_owned(),
                key,
                key_type,
                ttl_ms: ttl,
            });
        }
        Ok(infos)
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl KeyValueConnection {
    pub fn engine(&self) -> Engine {
        self.engine
    }

    /// A short line such as "Redis 8.2.1" or "Valkey 8.1.4".
    pub async fn server_version(&self) -> Result<String> {
        let info = match self.send(redis::cmd("INFO").arg("server")).await? {
            redis::Value::BulkString(b) => String::from_utf8_lossy(&b).into_owned(),
            redis::Value::VerbatimString { text, .. } => text,
            _ => String::new(),
        };
        let field = |name: &str| {
            info.lines()
                .find_map(|l| l.strip_prefix(name)?.strip_prefix(':'))
                .map(|v| v.trim().to_string())
        };
        Ok(match (field("valkey_version"), field("redis_version")) {
            (Some(v), _) => format!("Valkey {v}"),
            (None, Some(v)) => format!("Redis {v}"),
            (None, None) => name_of(&self.config).to_string(),
        })
    }

    /// Keeps the connection awake, and tells whether it is still there. A busy one counts as there.
    pub async fn ping(&self) -> Result<()> {
        if self.conn.try_lock().is_err() {
            return Ok(());
        }
        crate::sql::answered_in_time(async { self.send(&redis::cmd("PING")).await.map(|_| ()) })
            .await
    }

    /// Every database of the server with its number of keys.
    pub async fn list_databases(&self) -> Result<Vec<KeyDatabase>> {
        // Hosted services often refuse CONFIG; 16 is the usual number.
        let mut total: u32 = 16;
        if let Ok(redis::Value::Array(items)) = self
            .send(redis::cmd("CONFIG").arg("GET").arg("databases"))
            .await
            && let Some(redis::Value::BulkString(b)) = items.get(1)
        {
            total = String::from_utf8_lossy(b).parse().unwrap_or(16);
        }
        let keyspace = match self.send(redis::cmd("INFO").arg("keyspace")).await? {
            redis::Value::BulkString(b) => String::from_utf8_lossy(&b).into_owned(),
            redis::Value::VerbatimString { text, .. } => text,
            _ => String::new(),
        };
        let mut counts = std::collections::HashMap::new();
        for line in keyspace.lines() {
            // db0:keys=10023,expires=2,avg_ttl=...
            let Some((db, rest)) = line.strip_prefix("db").and_then(|l| l.split_once(':')) else {
                continue;
            };
            let Ok(index) = db.parse::<u32>() else {
                continue;
            };
            let keys = rest
                .split(',')
                .find_map(|part| part.strip_prefix("keys="))
                .and_then(|n| n.trim().parse::<u64>().ok())
                .unwrap_or(0);
            counts.insert(index, keys);
            total = total.max(index + 1);
        }
        let current = self.database.load(std::sync::atomic::Ordering::SeqCst);
        Ok((0..total)
            .map(|index| KeyDatabase {
                index,
                key_count: counts.get(&index).copied().unwrap_or(0),
                is_current: i64::from(index) == current,
            })
            .collect())
    }

    /// Switches this connection to another database.
    pub async fn select_database(&self, index: u32) -> Result<()> {
        self.send(redis::cmd("SELECT").arg(index))
            .await
            .map_err(|e| {
                if e.message().contains("out of range") || e.message().contains("invalid DB index")
                {
                    CoreError::unknown_database(format!("There is no database number {index}."))
                } else {
                    e
                }
            })?;
        self.database
            .store(i64::from(index), std::sync::atomic::Ordering::SeqCst);
        Ok(())
    }

    /// One step of a key scan. Start with cursor 0 and go on with
    /// `next_cursor` until it is 0 again. A step can return fewer keys than
    /// `count`, even none, before the scan is complete. `pattern` is a glob
    /// such as `user:*`; `key_type` limits the scan to one type.
    pub async fn scan_keys(
        &self,
        cursor: u64,
        pattern: Option<String>,
        count: u32,
        key_type: Option<String>,
    ) -> Result<KeyScanPage> {
        let mut command = redis::cmd("SCAN");
        command.arg(cursor);
        if let Some(pattern) = pattern.filter(|p| !p.is_empty()) {
            command.arg("MATCH").arg(pattern);
        }
        command.arg("COUNT").arg(count.max(1));
        if let Some(key_type) = key_type.filter(|t| !t.is_empty()) {
            command.arg("TYPE").arg(key_type);
        }
        let redis::Value::Array(mut parts) = self.send(&command).await? else {
            return Err(CoreError::internal("SCAN answered in an unknown form"));
        };
        if parts.len() != 2 {
            return Err(CoreError::internal("SCAN answered in an unknown form"));
        }
        let keys = match parts.pop() {
            Some(redis::Value::Array(items)) => items
                .into_iter()
                .filter_map(|item| match item {
                    redis::Value::BulkString(b) => Some(b),
                    redis::Value::SimpleString(s) => Some(s.into_bytes()),
                    _ => None,
                })
                .collect(),
            _ => Vec::new(),
        };
        let next_cursor = match parts.pop() {
            Some(redis::Value::BulkString(b)) => String::from_utf8_lossy(&b).parse().unwrap_or(0),
            Some(redis::Value::Int(i)) => i as u64,
            _ => 0,
        };
        Ok(KeyScanPage {
            keys: self.describe_keys(keys).await?,
            next_cursor,
        })
    }

    /// Type and time to live of one key.
    pub async fn key_info(&self, key: Vec<u8>) -> Result<KeyInfo> {
        self.describe_keys(vec![key])
            .await?
            .pop()
            .ok_or_else(|| CoreError::internal("no key info"))
    }

    /// Runs a command given as its words, for example `["HGETALL", "user:1"]`.
    pub async fn run_command(&self, arguments: Vec<Vec<u8>>) -> Result<CommandResult> {
        let Some((name, rest)) = arguments.split_first() else {
            return Err(CoreError::invalid("Type a command."));
        };
        let upper = String::from_utf8_lossy(name).to_ascii_uppercase();
        if matches!(
            upper.as_str(),
            "SUBSCRIBE" | "PSUBSCRIBE" | "SSUBSCRIBE" | "MONITOR" | "SYNC" | "PSYNC"
        ) {
            return Err(CoreError::not_supported(format!(
                "{upper} keeps the connection busy and cannot be run here."
            )));
        }
        let mut command = redis::cmd(&upper);
        for argument in rest {
            command.arg(argument.as_slice());
        }
        let started = Instant::now();
        let value = self.send(&command).await?;
        // Keep track of SELECT typed by hand, so a reconnect returns to it.
        if upper == "SELECT"
            && let Some(index) = rest
                .first()
                .and_then(|a| String::from_utf8_lossy(a).parse::<i64>().ok())
        {
            self.database
                .store(index, std::sync::atomic::Ordering::SeqCst);
        }
        Ok(CommandResult {
            reply: reply_of(value),
            elapsed_ms: started.elapsed().as_secs_f64() * 1000.0,
        })
    }

    /// Runs several commands as one transaction (MULTI ... EXEC): all of
    /// them or none, with no other command of this app in between. Answers
    /// one reply per command.
    pub async fn run_transaction(&self, commands: Vec<Vec<Vec<u8>>>) -> Result<Vec<RedisReply>> {
        if commands.is_empty() {
            return Ok(Vec::new());
        }
        let mut pipe = redis::pipe();
        pipe.atomic();
        for arguments in &commands {
            let Some((name, rest)) = arguments.split_first() else {
                return Err(CoreError::invalid("A command in the transaction is empty."));
            };
            let command = pipe.cmd(&String::from_utf8_lossy(name).to_ascii_uppercase());
            for argument in rest {
                command.arg(argument.as_slice());
            }
        }
        Ok(self
            .send_all(&pipe)
            .await?
            .into_iter()
            .map(reply_of)
            .collect())
    }

    /// Runs a command typed as one line, split the way redis-cli splits it.
    pub async fn run_command_line(&self, line: String) -> Result<CommandResult> {
        self.run_command(split_command_line(&line)?).await
    }

    /// Stops waiting for the command that is running now. The server may
    /// still finish it; the connection is replaced so its answer is dropped.
    pub fn cancel(&self) {
        self.cancel.notify_waiters();
    }

    pub async fn disconnect(&self) {
        self.closed.store(true, std::sync::atomic::Ordering::SeqCst);
        self.cancel.notify_waiters();
        self.conn.lock().await.take();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn words(line: &str) -> Vec<String> {
        split_command_line(line)
            .unwrap()
            .into_iter()
            .map(|a| String::from_utf8_lossy(&a).into_owned())
            .collect()
    }

    #[test]
    fn splits_like_redis_cli() {
        assert_eq!(words("GET greeting"), ["GET", "greeting"]);
        assert_eq!(
            words("  SET  k   \"hello world\"  "),
            ["SET", "k", "hello world"]
        );
        assert_eq!(
            words("SET k 'it\\'s' \"a\\\"b\\n\""),
            ["SET", "k", "it's", "a\"b\n"]
        );
        assert_eq!(words("SET k \"\""), ["SET", "k", ""]);
        assert_eq!(words(""), Vec::<String>::new());
        assert_eq!(
            split_command_line("SET k \"\\x00\\xff\"").unwrap()[2],
            vec![0u8, 255]
        );
    }

    #[test]
    fn refuses_broken_quotes() {
        assert!(split_command_line("SET k \"open").is_err());
        assert!(split_command_line("SET k \"a\"b").is_err());
        assert!(split_command_line("SET k \"\\x0\"").is_err());
    }
}
