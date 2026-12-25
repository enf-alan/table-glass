//! TableGlass core.
//!
//! Everything that talks to a database lives here, so it can be tested
//! without the app. The Swift app calls it through UniFFI.
//!
//! - [`connect_sql`] opens PostgreSQL, MySQL, MariaDB or SQLite and gives a
//!   [`SqlConnection`]: metadata, queries, table pages and edits.
//! - [`connect_key_value`] opens Redis or Valkey ([`KeyValueConnection`]).
//! - [`connect_document`] opens MongoDB ([`DocumentConnection`]).
//! - [`test_connection`] tries a configuration and names the server.
//!
//! Passwords are passed in with each [`ConnectionConfig`] and never stored.

use std::sync::Arc;

uniffi::setup_scaffolding!();

mod config;
mod encoding;
mod engine;
mod error;
mod keyvalue;
mod log;
mod mongo;
mod mysql;
mod pg_cancel;
mod pg_objects;
mod postgres;
mod split;
mod sql;
pub mod sqlgen;
mod sqlite;
mod structure;
mod tls;
mod tunnel;
mod types;

pub use config::{
    ConnectionConfig, SshAuth, SshTunnel, TlsMode, default_connection_config, parse_connection_url,
};
pub use encoding::can_read_encoding;
pub use engine::{Engine, EngineInfo, supported_engines};
pub use error::CoreError;
pub use keyvalue::{
    CommandResult, KeyDatabase, KeyInfo, KeyScanPage, KeyValueConnection, RedisReply,
    connect_key_value,
};
pub use log::{SentStatement, StatementWatcher};
pub use mongo::{
    CollectionInfo, CollectionKind, DocumentConnection, DocumentDatabase, DocumentIndex,
    FindRequest, FindResult, IdentitySignIn, IdentityToken, connect_document,
};
pub use pg_objects::{SequenceInfo, TypeEntry, TypeInfo, TypeKind};
pub use split::split_statements;
pub use sql::{SqlConnection, connect_sql};
pub use structure::{ColumnSpec, IndexSpec, ItemChange, ItemOperation, ItemType, StructureChange};
pub use tunnel::{LocalTunnel, open_tunnel, ssh_host_key, ssh_key_needs_passphrase};
pub use types::*;

/// Tries a configuration: connects, asks the server who it is, disconnects.
/// Returns a short line such as "PostgreSQL 18.1".
#[uniffi::export(async_runtime = "tokio")]
pub async fn test_connection(
    config: ConnectionConfig,
    sign_in: Option<Arc<dyn IdentitySignIn>>,
) -> Result<String, CoreError> {
    match config.engine {
        Engine::Postgres | Engine::Mysql | Engine::Mariadb | Engine::Sqlite => {
            let connection = connect_sql(config).await?;
            let version = connection.server_version().await;
            connection.disconnect().await;
            version
        }
        Engine::Redis | Engine::Valkey => {
            let connection = connect_key_value(config).await?;
            let version = connection.server_version().await;
            connection.disconnect().await;
            version
        }
        Engine::Mongodb => {
            let connection = connect_document(config, sign_in).await?;
            let version = connection.server_version().await;
            connection.disconnect().await;
            version
        }
    }
}

/// The version of the core, shown in the app's About window.
#[uniffi::export]
pub fn core_version() -> String {
    env!("CARGO_PKG_VERSION").to_string()
}

/// The version of the SQLite library built into the core.
///
/// It opens an in-memory database and asks it, so it also proves that an
/// async call from Swift reaches a real driver and comes back.
#[uniffi::export(async_runtime = "tokio")]
pub async fn sqlite_library_version() -> Result<String, CoreError> {
    tokio::task::spawn_blocking(|| {
        let conn = rusqlite::Connection::open_in_memory()?;
        conn.query_row("SELECT sqlite_version()", [], |row| row.get::<_, String>(0))
    })
    .await
    .map_err(|e| CoreError::Internal {
        message: e.to_string(),
    })?
    .map_err(|e| CoreError::Database {
        message: e.to_string(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn core_version_matches_the_crate() {
        assert_eq!(core_version(), env!("CARGO_PKG_VERSION"));
    }

    #[tokio::test]
    async fn sqlite_answers_with_a_version_number() {
        let version = sqlite_library_version().await.unwrap();
        let parts: Vec<&str> = version.split('.').collect();
        assert!(parts.len() >= 3, "unexpected version: {version}");
        assert!(
            parts.iter().all(|p| p.parse::<u32>().is_ok()),
            "unexpected version: {version}"
        );
    }
}
