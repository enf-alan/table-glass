//! TLS settings shared by the engines that use the system TLS library.

use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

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
        let certificate = native_tls::Certificate::from_pem(&pem)
            .map_err(|e| CoreError::tls(format!("{path} is not a PEM certificate: {e}")))?;
        builder.add_root_certificate(certificate);
    }
    if let Some(archive) = client_archive(config)? {
        let identity = native_tls::Identity::from_pkcs12(&archive.der, &archive.password)
            .map_err(|e| CoreError::tls(format!("Could not use the client certificate: {e}")))?;
        builder.identity(identity);
    }
    if config.tls_direct {
        postgres_native_tls::set_postgresql_alpn(&mut builder);
    }
    builder
        .build()
        .map_err(|e| CoreError::tls(format!("Could not set up TLS: {e}")))
}

/// The client's certificate and key in one PKCS #12 archive, which is the form
/// every TLS library takes whatever kind of PEM the key file is.
pub(crate) struct ClientArchive {
    pub der: Vec<u8>,
    pub password: String,
}

/// The certificate and key files of the config; `None` when none is chosen.
fn client_files(config: &ConnectionConfig) -> Result<Option<(String, String)>> {
    let clean = |path: &Option<String>| path.clone().filter(|p| !p.trim().is_empty());
    match (clean(&config.tls_cert_path), clean(&config.tls_key_path)) {
        (None, None) => Ok(None),
        // The key can be in the certificate's file.
        (Some(cert), key) => Ok(Some((cert.clone(), key.unwrap_or(cert)))),
        (None, Some(_)) => Err(CoreError::tls(
            "A client key is chosen without its certificate. Choose the certificate file too.",
        )),
    }
}

/// Runs the system's openssl on the client files.
fn openssl(args: &[&str], password: &str, what: &str) -> Result<Vec<u8>> {
    let program = if std::path::Path::new("/usr/bin/openssl").exists() {
        "/usr/bin/openssl"
    } else {
        "openssl"
    };
    let output = std::process::Command::new(program)
        .args(args)
        .env("TG_ARCHIVE_PASSWORD", password)
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| CoreError::tls(format!("Could not read {what}: {e}")))?;
    if output.status.success() && !output.stdout.is_empty() {
        return Ok(output.stdout);
    }
    let said = String::from_utf8_lossy(&output.stderr);
    let first = said.lines().next().unwrap_or("").trim();
    Err(CoreError::tls(format!(
        "Could not read {what}. The files must be PEM, belong together, and the key must have no password. ({first})"
    )))
}

pub(crate) fn client_archive(config: &ConnectionConfig) -> Result<Option<ClientArchive>> {
    let Some((cert, key)) = client_files(config)? else {
        return Ok(None);
    };
    // Only this process sees the archive; the password is there because an
    // archive without one is refused by the system's TLS library.
    let password = "tableglass".to_string();
    let der = openssl(
        &[
            "pkcs12",
            "-export",
            "-in",
            &cert,
            "-inkey",
            &key,
            "-passin",
            "pass:",
            "-passout",
            "env:TG_ARCHIVE_PASSWORD",
        ],
        &password,
        &format!("the client certificate {cert} with the key {key}"),
    )?;
    Ok(Some(ClientArchive { der, password }))
}

/// The client's certificate and its key as PKCS #8, both PEM.
pub(crate) fn client_pem(config: &ConnectionConfig) -> Result<Option<(Vec<u8>, Vec<u8>)>> {
    let Some((cert, key)) = client_files(config)? else {
        return Ok(None);
    };
    let certificate = std::fs::read(&cert)
        .map_err(|e| CoreError::tls(format!("Could not read the certificate file {cert}: {e}")))?;
    let key_pem = openssl(
        &[
            "pkcs8", "-topk8", "-nocrypt", "-in", &key, "-passin", "pass:",
        ],
        "",
        &format!("the client key {key}"),
    )?;
    Ok(Some((certificate, key_pem)))
}

/// A file with the client's certificate and key together, for a library that
/// reads them from one file. Its copy is removed when this is dropped.
pub(crate) struct ClientKeyFile {
    pub path: PathBuf,
    is_copy: bool,
}

impl Drop for ClientKeyFile {
    fn drop(&mut self) {
        if self.is_copy {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}

pub(crate) fn client_key_file(config: &ConnectionConfig) -> Result<Option<ClientKeyFile>> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    static NEXT: AtomicU64 = AtomicU64::new(0);

    let mut config = config.clone();
    // One file chosen, under either name, holds both.
    if config
        .tls_cert_path
        .as_deref()
        .is_none_or(|p| p.trim().is_empty())
    {
        config.tls_cert_path = config.tls_key_path.clone();
    }
    let Some((cert, key)) = client_files(&config)? else {
        return Ok(None);
    };
    if cert == key {
        return Ok(Some(ClientKeyFile {
            path: PathBuf::from(cert),
            is_copy: false,
        }));
    }
    let Some((certificate, key)) = client_pem(&config)? else {
        return Ok(None);
    };
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_nanos());
    let path = std::env::temp_dir().join(format!(
        "tableglass-{}-{}-{nanos}.pem",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ));
    // Only this user may read it, from the moment it exists.
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .map_err(|e| CoreError::tls(format!("Could not prepare the client certificate: {e}")))?;
    let made = ClientKeyFile {
        path,
        is_copy: true,
    };
    file.write_all(&certificate)
        .and_then(|()| file.write_all(b"\n"))
        .and_then(|()| file.write_all(&key))
        .map_err(|e| CoreError::tls(format!("Could not prepare the client certificate: {e}")))?;
    Ok(Some(made))
}

/// The innermost cause of an error, which is usually the part worth showing.
pub(crate) fn root_cause(error: &(dyn std::error::Error + 'static)) -> String {
    let mut current = error;
    while let Some(next) = current.source() {
        current = next;
    }
    current.to_string()
}
