//! The one function of `whoami` that tokio-postgres calls. See Cargo.toml.

/// The name of the logged-in user, from the environment (`USER`, then
/// `LOGNAME`), as `psql` does.
pub fn username() -> std::io::Result<String> {
    ["USER", "LOGNAME"]
        .into_iter()
        .find_map(|name| std::env::var(name).ok().filter(|v| !v.is_empty()))
        .ok_or_else(|| {
            std::io::Error::new(
                std::io::ErrorKind::NotFound,
                "no user name was given and none is set in the environment",
            )
        })
}
