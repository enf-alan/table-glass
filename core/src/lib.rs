//! TableGlass core.
//!
//! Everything that talks to a database lives here, so it can be tested
//! without the app. The Swift app calls it through UniFFI.

uniffi::setup_scaffolding!();

mod engine;

pub use engine::{Engine, EngineInfo, supported_engines};

/// An error the app can show to the user.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    /// The database (or its client library) reported a problem.
    #[error("{message}")]
    Database { message: String },
    /// A background task of the core stopped before it finished.
    #[error("The task stopped before it finished: {message}")]
    Internal { message: String },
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
