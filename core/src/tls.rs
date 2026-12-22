//! TLS settings shared by the engines that use the system TLS library.

use crate::config::{ConnectionConfig, TlsMode};
use crate::error::{CoreError, Result};

/// A connector that checks as much as the TLS mode of the config asks for.
pub(crate) fn native_connector(config: &ConnectionConfig) -> Result<native_tls::TlsConnector> {
    let mut builder = native_tls::TlsConnector::builder();
    match config.tls {
        TlsMode::Disabled | TlsMode::Preferred | TlsMode::Required => {
            builder.danger_accept_invalid_certs(true);
            builder.danger_accept_invalid_hostnames(true);
        }
        TlsMode::VerifyCa => {
            builder.danger_accept_invalid_hostnames(true);
        }
        TlsMode::VerifyFull => {}
    }
    if let Some(path) = &config.tls_ca_path {
        let pem = std::fs::read(path).map_err(|e| {
            CoreError::tls(format!("Could not read the certificate file {path}: {e}"))
        })?;
        let certificate = native_tls::Certificate::from_pem(&pem).map_err(|e| {
            CoreError::tls(format!("{path} is not a PEM certificate: {e}"))
        })?;
        builder.add_root_certificate(certificate);
    }
    builder
        .build()
        .map_err(|e| CoreError::tls(format!("Could not set up TLS: {e}")))
}

/// The innermost cause of an error, which is usually the part worth showing.
pub(crate) fn root_cause(error: &(dyn std::error::Error + 'static)) -> String {
    let mut current = error;
    while let Some(next) = current.source() {
        current = next;
    }
    current.to_string()
}
