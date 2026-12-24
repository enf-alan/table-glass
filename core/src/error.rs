//! The one error type the app sees.

/// An error the app can show to the user.
///
/// Every variant carries a message that is ready to show. The variants let
/// the app react to the common causes (ask for the password again, point at
/// the host field) without reading the text.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error, uniffi::Error)]
pub enum CoreError {
    /// The server refused the user name or password.
    #[error("{message}")]
    AuthFailed { message: String },
    /// Nothing answered at the host and port (or the socket, or the SSH server).
    #[error("{message}")]
    Unreachable { message: String },
    /// The server answered, but the database (or file) does not exist.
    #[error("{message}")]
    UnknownDatabase { message: String },
    /// The encrypted connection could not be set up.
    #[error("{message}")]
    Tls { message: String },
    /// The SSH tunnel could not be set up.
    #[error("{message}")]
    Ssh { message: String },
    /// The connection settings or the request make no sense as given.
    #[error("{message}")]
    InvalidInput { message: String },
    /// The engine cannot do what was asked.
    #[error("{message}")]
    NotSupported { message: String },
    /// The running query was cancelled.
    #[error("{message}")]
    Cancelled { message: String },
    /// The database (or its client library) reported a problem.
    #[error("{message}")]
    Database { message: String },
    /// A background task of the core stopped before it finished.
    #[error("The task stopped before it finished: {message}")]
    Internal { message: String },
}

/// The app's side of a callback broke.
impl From<uniffi::UnexpectedUniFFICallbackError> for CoreError {
    fn from(e: uniffi::UnexpectedUniFFICallbackError) -> Self {
        CoreError::Internal { message: e.reason }
    }
}

pub type Result<T> = std::result::Result<T, CoreError>;

impl CoreError {
    /// The same kind of error with its message rewritten.
    pub(crate) fn map_message(mut self, change: impl FnOnce(&str) -> String) -> Self {
        match &mut self {
            CoreError::AuthFailed { message }
            | CoreError::Unreachable { message }
            | CoreError::UnknownDatabase { message }
            | CoreError::Tls { message }
            | CoreError::Ssh { message }
            | CoreError::InvalidInput { message }
            | CoreError::NotSupported { message }
            | CoreError::Cancelled { message }
            | CoreError::Database { message }
            | CoreError::Internal { message } => *message = change(message),
        }
        self
    }

    pub(crate) fn auth(message: impl Into<String>) -> Self {
        CoreError::AuthFailed {
            message: message.into(),
        }
    }
    pub(crate) fn unreachable(message: impl Into<String>) -> Self {
        CoreError::Unreachable {
            message: message.into(),
        }
    }
    pub(crate) fn unknown_database(message: impl Into<String>) -> Self {
        CoreError::UnknownDatabase {
            message: message.into(),
        }
    }
    pub(crate) fn tls(message: impl Into<String>) -> Self {
        CoreError::Tls {
            message: message.into(),
        }
    }
    pub(crate) fn ssh(message: impl Into<String>) -> Self {
        CoreError::Ssh {
            message: message.into(),
        }
    }
    pub(crate) fn invalid(message: impl Into<String>) -> Self {
        CoreError::InvalidInput {
            message: message.into(),
        }
    }
    pub(crate) fn not_supported(message: impl Into<String>) -> Self {
        CoreError::NotSupported {
            message: message.into(),
        }
    }
    pub(crate) fn cancelled() -> Self {
        CoreError::Cancelled {
            message: "The query was cancelled.".to_string(),
        }
    }
    pub(crate) fn database(message: impl Into<String>) -> Self {
        CoreError::Database {
            message: message.into(),
        }
    }
    pub(crate) fn internal(message: impl Into<String>) -> Self {
        CoreError::Internal {
            message: message.into(),
        }
    }

    /// The text to show, whatever the variant.
    pub fn message(&self) -> &str {
        match self {
            CoreError::AuthFailed { message }
            | CoreError::Unreachable { message }
            | CoreError::UnknownDatabase { message }
            | CoreError::Tls { message }
            | CoreError::Ssh { message }
            | CoreError::InvalidInput { message }
            | CoreError::NotSupported { message }
            | CoreError::Cancelled { message }
            | CoreError::Database { message }
            | CoreError::Internal { message } => message,
        }
    }

    pub fn is_cancelled(&self) -> bool {
        matches!(self, CoreError::Cancelled { .. })
    }
}

impl From<tokio::task::JoinError> for CoreError {
    fn from(e: tokio::task::JoinError) -> Self {
        CoreError::internal(e.to_string())
    }
}
