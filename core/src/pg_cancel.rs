//! Cancelling a PostgreSQL statement without hitting the one after it.
//!
//! A cancel goes over a connection of its own, and the server closes that connection only after
//! it has told the busy session to stop. `tokio-postgres` hangs up without waiting for that, so
//! the signal could arrive late and stop the next statement. Here the end is waited for.

use std::io;
use std::pin::Pin;
use std::task::{Context, Poll};
use std::time::Duration;

use postgres_native_tls::MakeTlsConnector;
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, ReadBuf};
use tokio::net::TcpStream;
use tokio::sync::oneshot;
use tokio_postgres::tls::MakeTlsConnect;
use tokio_postgres::{CancelToken, NoTls};

use crate::config::ConnectionConfig;
use crate::error::{CoreError, Result};

/// How long the server may take to answer before the cancel counts as sent.
const LIMIT: Duration = Duration::from_secs(10);
/// For the ways to cancel in which the end cannot be waited for.
const PAUSE: Duration = Duration::from_millis(100);

/// Where the server is.
pub(crate) enum Place {
    Tcp { host: String, port: u16 },
    Socket(String),
}

impl Place {
    pub fn of(config: &ConnectionConfig) -> Self {
        let port = config.port_or_default();
        match &config.socket_path {
            Some(folder) => Place::Socket(format!("{folder}/.s.PGSQL.{port}")),
            None => Place::Tcp {
                host: config.host.clone(),
                port,
            },
        }
    }
}

/// Lent to `tokio-postgres` to send the cancel; the connection comes back when it is let go.
/// Waiting inside `poll_shutdown` would not do: the TLS layer does not pass a shutdown on.
struct Lent<S> {
    stream: Option<S>,
    back: Option<oneshot::Sender<S>>,
}

impl<S: Unpin> Lent<S> {
    fn new(stream: S) -> (Self, oneshot::Receiver<S>) {
        let (back, returned) = oneshot::channel();
        let lent = Lent {
            stream: Some(stream),
            back: Some(back),
        };
        (lent, returned)
    }

    fn inner(self: Pin<&mut Self>) -> Pin<&mut S> {
        // Only `drop` takes it.
        Pin::new(self.get_mut().stream.as_mut().expect("still lent"))
    }
}

impl<S> Drop for Lent<S> {
    fn drop(&mut self) {
        if let (Some(stream), Some(back)) = (self.stream.take(), self.back.take()) {
            let _ = back.send(stream);
        }
    }
}

impl<S: AsyncRead + Unpin> AsyncRead for Lent<S> {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        self.inner().poll_read(cx, buf)
    }
}

impl<S: AsyncWrite + Unpin> AsyncWrite for Lent<S> {
    fn poll_write(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<io::Result<usize>> {
        self.inner().poll_write(cx, buf)
    }

    fn poll_flush(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        self.inner().poll_flush(cx)
    }

    fn poll_shutdown(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<()>> {
        // It stays open, to see the server hang up.
        self.inner().poll_flush(cx)
    }
}

/// Reads until the server has hung up.
async fn closed<S: AsyncRead + Unpin>(returned: oneshot::Receiver<S>) {
    let Ok(mut stream) = returned.await else {
        return;
    };
    let mut space = [0u8; 256];
    // An error is a hang-up as well.
    while let Ok(1..) = stream.read(&mut space).await {}
}

fn problem(e: impl std::fmt::Display) -> CoreError {
    CoreError::database(format!("Could not cancel the query: {e}"))
}

/// Stops the running statement. When this returns, the server has sent the signal.
pub(crate) async fn cancel(
    token: &CancelToken,
    place: &Place,
    tls: Option<&MakeTlsConnector>,
) -> Result<()> {
    tokio::time::timeout(LIMIT, send(token, place, tls))
        .await
        .map_err(|_| problem("the server did not answer in time"))?
}

async fn send(token: &CancelToken, place: &Place, tls: Option<&MakeTlsConnector>) -> Result<()> {
    match place {
        #[cfg(unix)]
        Place::Socket(path) => {
            let stream = tokio::net::UnixStream::connect(path)
                .await
                .map_err(problem)?;
            let (lent, returned) = Lent::new(stream);
            token.cancel_query_raw(lent, NoTls).await.map_err(problem)?;
            closed(returned).await;
            Ok(())
        }
        #[cfg(not(unix))]
        Place::Socket(_) => token.cancel_query(NoTls).await.map_err(problem),
        Place::Tcp { host, port } => {
            let mut found: Vec<_> = tokio::net::lookup_host((host.as_str(), *port))
                .await
                .map_err(problem)?
                .collect();
            found.dedup();
            if found.len() > 1 && !found.iter().all(|a| a.ip().is_loopback()) {
                // One name for several servers: only the token knows which one this session is on.
                match tls {
                    Some(tls) => token.cancel_query(tls.clone()).await,
                    None => token.cancel_query(NoTls).await,
                }
                .map_err(problem)?;
                tokio::time::sleep(PAUSE).await;
                return Ok(());
            }
            let stream = TcpStream::connect(&found[..]).await.map_err(problem)?;
            let (lent, returned) = Lent::new(stream);
            match tls {
                Some(tls) => {
                    let mut tls = tls.clone();
                    let tls = MakeTlsConnect::<Lent<TcpStream>>::make_tls_connect(&mut tls, host)
                        .map_err(problem)?;
                    token.cancel_query_raw(lent, tls).await
                }
                None => token.cancel_query_raw(lent, NoTls).await,
            }
            .map_err(problem)?;
            closed(returned).await;
            Ok(())
        }
    }
}
