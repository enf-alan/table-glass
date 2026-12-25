//! What the app hands over to open a connection.

use crate::engine::Engine;
use crate::error::{CoreError, Result};

/// How much encryption the connection asks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum TlsMode {
    /// Never encrypt.
    Disabled,
    /// Encrypt when the server offers it, without checking its certificate.
    /// Redis, Valkey and MongoDB cannot negotiate, so for them this means
    /// "not encrypted".
    Preferred,
    /// Always encrypt, without checking the certificate.
    Required,
    /// Encrypt and check that the certificate is signed by a trusted authority.
    VerifyCa,
    /// Like `VerifyCa`, and the certificate must be for this host name.
    VerifyFull,
}

/// How to log in to the SSH server of a tunnel.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum SshAuth {
    Password {
        password: String,
    },
    /// A private key file (OpenSSH or PEM), with its passphrase if it has one.
    PrivateKey {
        path: String,
        passphrase: Option<String>,
    },
}

/// An SSH server to go through to reach the database.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct SshTunnel {
    pub host: String,
    pub port: u16,
    pub user: String,
    pub auth: SshAuth,
    /// The server key the user already accepted ("SHA256:…"). When set, a
    /// server with another key is refused. When `None`, any key is accepted.
    pub host_key_fingerprint: Option<String>,
}

/// Everything needed to open one connection.
///
/// The core never stores it: the app keeps passwords in the Keychain and
/// passes them in each time.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ConnectionConfig {
    pub engine: Engine,
    pub host: String,
    /// `None` means the engine's usual port.
    pub port: Option<u16>,
    pub user: String,
    pub password: Option<String>,
    /// The database to open. Empty means the server's default. For Redis and
    /// Valkey it is the database number ("0").
    pub database: String,
    pub tls: TlsMode,
    /// A PEM file with the certificate authority to trust, for the verify modes.
    pub tls_ca_path: Option<String>,
    /// PEM files with the client's own certificate and private key, for servers
    /// that ask who is connecting. The key may be in the certificate file.
    pub tls_cert_path: Option<String>,
    pub tls_key_path: Option<String>,
    /// PostgreSQL only: start with TLS at once ("sslnegotiation=direct").
    pub tls_direct: bool,
    /// PostgreSQL only: log in without channel binding.
    pub disable_channel_binding: bool,
    /// PostgreSQL only: list the system schemas too.
    pub system_schemas: bool,
    /// MySQL only: allow the server to ask for the password in clear text.
    pub cleartext_password: bool,
    /// MySQL only: allow LOAD DATA LOCAL INFILE. Only the file that the
    /// statement itself names is ever sent.
    pub local_infile: bool,
    /// Redis only: `host` holds Sentinel addresses ("a:26379,b:26379"); they are
    /// asked for the master, and that is what is connected to.
    pub sentinel: bool,
    /// A Unix socket to use in place of host and port.
    pub socket_path: Option<String>,
    /// The database file (SQLite only).
    pub file_path: Option<String>,
    /// SQLite only: make the file when it does not exist.
    pub create_file: bool,
    /// MongoDB only: the database that holds the user ("authSource").
    pub auth_database: Option<String>,
    /// MongoDB only: how to log in, by the name MongoDB gives it
    /// ("MONGODB-X509", "MONGODB-OIDC", "SCRAM-SHA-256", ...). `None` lets the server choose.
    pub auth_mechanism: Option<String>,
    /// MongoDB only: the address when it names several hosts or is a
    /// `mongodb+srv` one, without user, password, login and TLS options.
    pub mongodb_address: Option<String>,
    /// SQLite only: the passphrase of an encrypted file, or its raw key as `x'...'`.
    pub passphrase: Option<String>,
    /// MySQL only: the server name to ask for in TLS, when it is not the host.
    pub tls_server_name: Option<String>,
    /// MySQL only: a server of before 5.5, with its old kind of password.
    pub old_server: bool,
    pub ssh: Option<SshTunnel>,
    /// How long to wait for the server to answer, in seconds. 0 means 10.
    pub connect_timeout_secs: u32,
}

impl ConnectionConfig {
    pub fn new(engine: Engine) -> Self {
        ConnectionConfig {
            engine,
            host: if engine == Engine::Sqlite {
                String::new()
            } else {
                "127.0.0.1".to_string()
            },
            port: None,
            user: String::new(),
            password: None,
            database: String::new(),
            tls: if engine == Engine::Sqlite {
                TlsMode::Disabled
            } else {
                TlsMode::Preferred
            },
            tls_ca_path: None,
            tls_cert_path: None,
            tls_key_path: None,
            tls_direct: false,
            disable_channel_binding: false,
            system_schemas: false,
            cleartext_password: false,
            local_infile: false,
            sentinel: false,
            socket_path: None,
            file_path: None,
            create_file: false,
            auth_database: None,
            auth_mechanism: None,
            mongodb_address: None,
            passphrase: None,
            tls_server_name: None,
            old_server: false,
            ssh: None,
            connect_timeout_secs: 0,
        }
    }

    pub(crate) fn port_or_default(&self) -> u16 {
        self.port
            .or(self.engine.info().default_port)
            .unwrap_or_default()
    }

    pub(crate) fn timeout(&self) -> std::time::Duration {
        std::time::Duration::from_secs(match self.connect_timeout_secs {
            0 => 10,
            n => u64::from(n),
        })
    }

    /// "host:port" (or the socket, or the file) for messages.
    pub(crate) fn target(&self) -> String {
        if let Some(path) = self
            .file_path
            .as_deref()
            .filter(|_| self.engine == Engine::Sqlite)
        {
            return path.to_string();
        }
        if let Some(socket) = &self.socket_path {
            return socket.clone();
        }
        if let Some(address) = &self.mongodb_address {
            let hosts = address.split_once("://").map_or("", |(_, rest)| rest);
            return hosts.split('/').next().unwrap_or("").to_string();
        }
        if self.host.contains(':') {
            format!("[{}]:{}", self.host, self.port_or_default())
        } else {
            format!("{}:{}", self.host, self.port_or_default())
        }
    }

    /// Checks what can be checked without a network.
    pub(crate) fn validate(&self) -> Result<()> {
        if self.engine == Engine::Sqlite {
            if self.file_path.as_deref().unwrap_or("").is_empty() {
                return Err(CoreError::invalid("Choose a database file."));
            }
            if self.ssh.is_some() {
                return Err(CoreError::invalid(
                    "A SQLite file cannot be opened through an SSH tunnel.",
                ));
            }
            return Ok(());
        }
        if self.socket_path.is_some() && self.ssh.is_some() {
            return Err(CoreError::invalid(
                "A Unix socket cannot be combined with an SSH tunnel.",
            ));
        }
        if self.socket_path.is_none() && self.host.trim().is_empty() {
            return Err(CoreError::invalid("Enter a host."));
        }
        if let Some(ssh) = &self.ssh {
            if ssh.host.trim().is_empty() {
                return Err(CoreError::invalid("Enter the SSH host."));
            }
            if ssh.user.trim().is_empty() {
                return Err(CoreError::invalid("Enter the SSH user."));
            }
            if self.mongodb_address.is_some() {
                return Err(CoreError::invalid(
                    "An SSH tunnel leads to one host. Use a mongodb:// address with one host.",
                ));
            }
            if self.sentinel {
                return Err(CoreError::invalid(
                    "Redis Sentinel cannot be combined with an SSH tunnel: the Sentinel names an address that only its own network knows.",
                ));
            }
        }
        Ok(())
    }
}

/// A new, empty configuration for an engine, with the usual defaults.
#[uniffi::export]
pub fn default_connection_config(engine: Engine) -> ConnectionConfig {
    ConnectionConfig::new(engine)
}

/// Reads a connection URL such as `postgres://user:pass@host:5432/db?sslmode=require`.
///
/// Understood schemes: `postgres`, `postgresql`, `mysql`, `mariadb`, `sqlite`,
/// `redis`, `rediss`, `valkey`, `valkeys`, `mongodb`.
#[uniffi::export]
pub fn parse_connection_url(url: String) -> Result<ConnectionConfig> {
    let text = url.trim();
    let (scheme, rest) = text.split_once(':').ok_or_else(|| {
        CoreError::invalid(
            "This is not a connection URL: it has no scheme (for example postgres://).",
        )
    })?;
    let scheme = scheme.to_ascii_lowercase();
    let (engine, tls_scheme) = match scheme.as_str() {
        "postgres" | "postgresql" => (Engine::Postgres, false),
        "mysql" => (Engine::Mysql, false),
        "mariadb" => (Engine::Mariadb, false),
        "sqlite" | "sqlite3" | "file" => (Engine::Sqlite, false),
        "redis" => (Engine::Redis, false),
        "rediss" => (Engine::Redis, true),
        "valkey" => (Engine::Valkey, false),
        "valkeys" => (Engine::Valkey, true),
        "mongodb" | "mongodb+srv" => (Engine::Mongodb, false),
        other => {
            return Err(CoreError::invalid(format!(
                "Unknown kind of connection URL: {other}://"
            )));
        }
    };
    let mut config = ConnectionConfig::new(engine);

    if engine == Engine::Sqlite {
        // sqlite:///absolute/path, sqlite://relative/path, sqlite:path
        let path = rest.split(['?', '#']).next().unwrap_or("");
        let path = match path.strip_prefix("//") {
            Some(p) => p,
            None => path,
        };
        let path = percent_decode(path)?;
        if path.is_empty() {
            return Err(CoreError::invalid("The URL does not name a database file."));
        }
        config.file_path = Some(path);
        return Ok(config);
    }

    let mut one_host = text.to_string();
    if engine == Engine::Mongodb
        && let Some((address, first)) = several_hosts(&scheme, rest)
    {
        one_host = first;
        config.mongodb_address = Some(address);
        if scheme == "mongodb+srv" {
            // Such an address means encrypted, unless it says otherwise.
            config.tls = TlsMode::VerifyFull;
        }
    }
    let parsed = url::Url::parse(&one_host)
        .map_err(|e| CoreError::invalid(format!("The connection URL could not be read: {e}")))?;

    if let Some(host) = parsed.host_str() {
        let host = percent_decode(host.trim_start_matches('[').trim_end_matches(']'))?;
        if host.starts_with('/') {
            config.socket_path = Some(host);
        } else if !host.is_empty() {
            config.host = host;
        }
    }
    config.port = parsed.port();
    config.user = percent_decode(parsed.username())?;
    config.password = match parsed.password() {
        Some(p) => Some(percent_decode(p)?),
        None => None,
    };
    config.database = percent_decode(parsed.path().trim_start_matches('/'))?;
    if tls_scheme {
        config.tls = TlsMode::Required;
    }

    for (key, value) in parsed.query_pairs() {
        let value = value.to_string();
        match key.to_ascii_lowercase().as_str() {
            "sslmode" | "ssl-mode" | "ssl_mode" | "tlsmode" => {
                config.tls = parse_tls_mode(&value)?;
            }
            "ssl" | "tls" => {
                config.tls = if is_true(&value) {
                    TlsMode::Required
                } else {
                    TlsMode::Disabled
                };
            }
            "tlsinsecure" | "tlsallowinvalidcertificates" => {
                if is_true(&value) {
                    config.tls = TlsMode::Required;
                } else if config.tls != TlsMode::Disabled {
                    config.tls = TlsMode::VerifyFull;
                }
            }
            "sslrootcert" | "ssl-ca" | "tlscafile" => config.tls_ca_path = Some(value),
            "sslcert" | "ssl-cert" | "tlscertificatekeyfile" => config.tls_cert_path = Some(value),
            "sslkey" | "ssl-key" => config.tls_key_path = Some(value),
            "sslnegotiation" => config.tls_direct = value.eq_ignore_ascii_case("direct"),
            "authsource" => config.auth_database = Some(value),
            "authmechanism" => config.auth_mechanism = Some(value.to_ascii_uppercase()),
            "socket" | "unix_socket" => config.socket_path = Some(value),
            "host" if value.starts_with('/') => config.socket_path = Some(value),
            "connect_timeout" | "connecttimeout" => {
                config.connect_timeout_secs = value.parse().unwrap_or(0);
            }
            "user" if config.user.is_empty() => config.user = value,
            "password" if config.password.is_none() => config.password = Some(value),
            "dbname" | "database" if config.database.is_empty() => config.database = value,
            _ => {}
        }
    }

    // MongoDB with no "tls" option means not encrypted; so does redis://.
    if matches!(engine, Engine::Mongodb | Engine::Redis | Engine::Valkey)
        && config.tls == TlsMode::Preferred
    {
        config.tls = TlsMode::Disabled;
    }
    if matches!(engine, Engine::Redis | Engine::Valkey) && !config.database.is_empty() {
        config.database.parse::<u32>().map_err(|_| {
            CoreError::invalid(
                "The database of a Redis URL must be a number, as in redis://host/0.",
            )
        })?;
    }
    Ok(config)
}

/// For a MongoDB address with several hosts, or one that is looked up in DNS:
/// what the driver reads itself, and the same URL with only the first host.
fn several_hosts(scheme: &str, rest: &str) -> Option<(String, String)> {
    let rest = rest.strip_prefix("//")?;
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let (authority, tail) = rest.split_at(end);
    let (user, hosts) = match authority.rsplit_once('@') {
        Some((user, hosts)) => (format!("{user}@"), hosts),
        None => (String::new(), authority),
    };
    if scheme != "mongodb+srv" && !hosts.contains(',') {
        return None;
    }
    // The login and TLS are set from the config, where the form can change them.
    let options: Vec<&str> = tail
        .split_once('?')
        .map_or("", |(_, query)| query.split('#').next().unwrap_or(""))
        .split('&')
        .filter(|option| {
            let name = option.split('=').next().unwrap_or("").to_ascii_lowercase();
            !(name.is_empty()
                || name.starts_with("auth")
                || name.starts_with("tls")
                || name == "ssl")
        })
        .collect();
    let first = hosts.split(',').next().unwrap_or("");
    Some((
        format!("{scheme}://{hosts}/?{}", options.join("&")),
        format!("mongodb://{user}{first}{tail}"),
    ))
}

fn is_true(value: &str) -> bool {
    matches!(
        value.to_ascii_lowercase().as_str(),
        "1" | "true" | "yes" | "on"
    )
}

fn parse_tls_mode(value: &str) -> Result<TlsMode> {
    Ok(
        match value.to_ascii_lowercase().replace('_', "-").as_str() {
            "disable" | "disabled" | "false" | "off" => TlsMode::Disabled,
            "allow" | "prefer" | "preferred" => TlsMode::Preferred,
            "require" | "required" | "true" | "on" => TlsMode::Required,
            "verify-ca" => TlsMode::VerifyCa,
            "verify-full" | "verify-identity" => TlsMode::VerifyFull,
            other => {
                return Err(CoreError::invalid(format!(
                    "Unknown TLS mode in the URL: {other}"
                )));
            }
        },
    )
}

fn percent_decode(text: &str) -> Result<String> {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            let hex = bytes
                .get(i + 1..i + 3)
                .and_then(|h| std::str::from_utf8(h).ok())
                .and_then(|h| u8::from_str_radix(h, 16).ok())
                .ok_or_else(|| CoreError::invalid("The connection URL has a broken % escape."))?;
            out.push(hex);
            i += 3;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8(out)
        .map_err(|_| CoreError::invalid("The connection URL is not valid UTF-8 after decoding."))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_a_postgres_url() {
        let c = parse_connection_url(
            "postgres://alice:p%40ss%2Fword@db.example.com:6543/shop?sslmode=verify-full".into(),
        )
        .unwrap();
        assert_eq!(c.engine, Engine::Postgres);
        assert_eq!(c.host, "db.example.com");
        assert_eq!(c.port, Some(6543));
        assert_eq!(c.user, "alice");
        assert_eq!(c.password.as_deref(), Some("p@ss/word"));
        assert_eq!(c.database, "shop");
        assert_eq!(c.tls, TlsMode::VerifyFull);
    }

    #[test]
    fn a_url_without_port_or_password_keeps_the_defaults() {
        let c = parse_connection_url("postgresql://bob@localhost/app".into()).unwrap();
        assert_eq!(c.port, None);
        assert_eq!(c.port_or_default(), 5432);
        assert_eq!(c.password, None);
        assert_eq!(c.tls, TlsMode::Preferred);
    }

    #[test]
    fn reads_mysql_and_mariadb_urls() {
        let c =
            parse_connection_url("mysql://root:secret@127.0.0.1:3307/app?ssl-mode=REQUIRED".into())
                .unwrap();
        assert_eq!(c.engine, Engine::Mysql);
        assert_eq!(c.port, Some(3307));
        assert_eq!(c.tls, TlsMode::Required);
        let c = parse_connection_url("mariadb://u@h/d?ssl-mode=VERIFY_IDENTITY".into()).unwrap();
        assert_eq!(c.engine, Engine::Mariadb);
        assert_eq!(c.tls, TlsMode::VerifyFull);
        let c =
            parse_connection_url("mysql://u@localhost/d?socket=/tmp/mysql.sock".into()).unwrap();
        assert_eq!(c.socket_path.as_deref(), Some("/tmp/mysql.sock"));
    }

    #[test]
    fn reads_redis_urls() {
        let c = parse_connection_url("redis://:secret@cache:6380/2".into()).unwrap();
        assert_eq!(c.engine, Engine::Redis);
        assert_eq!(c.user, "");
        assert_eq!(c.password.as_deref(), Some("secret"));
        assert_eq!(c.database, "2");
        assert_eq!(c.tls, TlsMode::Disabled);
        let c = parse_connection_url("rediss://default:pw@cache".into()).unwrap();
        assert_eq!(c.tls, TlsMode::Required);
        assert_eq!(c.port_or_default(), 6379);
        let c = parse_connection_url("valkey://cache/0".into()).unwrap();
        assert_eq!(c.engine, Engine::Valkey);
        assert!(parse_connection_url("redis://cache/notanumber".into()).is_err());
    }

    #[test]
    fn reads_a_mongodb_url() {
        let c = parse_connection_url(
            "mongodb://app:pw@mongo.example.com:27018/shop?authSource=admin&tls=true".into(),
        )
        .unwrap();
        assert_eq!(c.engine, Engine::Mongodb);
        assert_eq!(c.database, "shop");
        assert_eq!(c.auth_database.as_deref(), Some("admin"));
        assert_eq!(c.tls, TlsMode::Required);
        let c = parse_connection_url("mongodb://localhost".into()).unwrap();
        assert_eq!(c.tls, TlsMode::Disabled);
        assert_eq!(c.database, "");
    }

    #[test]
    fn reads_sqlite_urls() {
        let c = parse_connection_url("sqlite:///Users/me/My%20Data/app.db".into()).unwrap();
        assert_eq!(c.engine, Engine::Sqlite);
        assert_eq!(c.file_path.as_deref(), Some("/Users/me/My Data/app.db"));
        let c = parse_connection_url("sqlite:relative.db".into()).unwrap();
        assert_eq!(c.file_path.as_deref(), Some("relative.db"));
    }

    #[test]
    fn reads_ipv6_hosts_and_sockets() {
        let c = parse_connection_url("postgres://u@[::1]:5433/d".into()).unwrap();
        assert_eq!(c.host, "::1");
        assert_eq!(c.target(), "[::1]:5433");
        let c = parse_connection_url("postgres://u@%2Fvar%2Frun%2Fpostgresql/d".into()).unwrap();
        assert_eq!(c.socket_path.as_deref(), Some("/var/run/postgresql"));
        let c = parse_connection_url("postgres:///d?host=/tmp&user=me".into()).unwrap();
        assert_eq!(c.socket_path.as_deref(), Some("/tmp"));
        assert_eq!(c.user, "me");
        assert_eq!(c.database, "d");
    }

    #[test]
    fn refuses_what_it_cannot_read() {
        for bad in [
            "not a url",
            "oracle://host/db",
            "postgres://host:notaport/db",
            "postgres://u:%zz@host/db",
            "postgres://u@h/d?sslmode=sometimes",
            "sqlite:",
        ] {
            let err = parse_connection_url(bad.into()).unwrap_err();
            assert!(
                matches!(err, CoreError::InvalidInput { .. }),
                "{bad}: {err:?}"
            );
        }
    }

    #[test]
    fn reads_mongodb_addresses_of_several_hosts() {
        let c = parse_connection_url(
            "mongodb://ada:p%40ss@a.test:1,b.test:2/shop?replicaSet=rs0&authSource=admin&tls=true&authMechanism=scram-sha-256".into(),
        )
        .unwrap();
        assert_eq!(c.user, "ada");
        assert_eq!(c.password.as_deref(), Some("p@ss"));
        assert_eq!(c.database, "shop");
        assert_eq!(c.tls, TlsMode::Required);
        assert_eq!(c.auth_database.as_deref(), Some("admin"));
        assert_eq!(c.auth_mechanism.as_deref(), Some("SCRAM-SHA-256"));
        assert_eq!(
            c.mongodb_address.as_deref(),
            Some("mongodb://a.test:1,b.test:2/?replicaSet=rs0")
        );
        assert_eq!(c.target(), "a.test:1,b.test:2");

        let c =
            parse_connection_url("mongodb+srv://ada:x@cluster.example.com/shop".into()).unwrap();
        assert_eq!(c.tls, TlsMode::VerifyFull);
        assert_eq!(
            c.mongodb_address.as_deref(),
            Some("mongodb+srv://cluster.example.com/?")
        );
        let c =
            parse_connection_url("mongodb+srv://cluster.example.com/?tls=false".into()).unwrap();
        assert_eq!(c.tls, TlsMode::Disabled);
        let c = parse_connection_url("mongodb://localhost/db".into()).unwrap();
        assert_eq!(c.mongodb_address, None);
    }

    #[test]
    fn validate_catches_missing_fields() {
        assert!(ConnectionConfig::new(Engine::Sqlite).validate().is_err());
        let mut c = ConnectionConfig::new(Engine::Postgres);
        assert!(c.validate().is_ok());
        c.host = " ".into();
        assert!(c.validate().is_err());
    }
}
