//! Tells the app about every statement that goes to the server, with its time.

use std::sync::{Arc, RwLock};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

/// One statement that was sent, also one the core sent on its own.
#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct SentStatement {
    /// Of a very long statement only the beginning.
    pub sql: String,
    /// When it was sent, in milliseconds since 1970.
    pub sent_at_ms: f64,
    /// Until the answer was read.
    pub elapsed_ms: f64,
    pub failed: bool,
}

/// Told every statement after its answer. It must return quickly.
#[uniffi::export(with_foreign)]
pub trait StatementWatcher: Send + Sync {
    fn sent(&self, statement: SentStatement);
}

tokio::task_local! {
    /// Set while a statement runs that the app lists itself.
    static QUIET: ();
}

/// Runs work whose statements are not told.
pub(crate) async fn quietly<T>(work: impl Future<Output = T>) -> T {
    QUIET.scope((), work).await
}

const LONGEST: usize = 8_000;

#[derive(Clone, Default)]
pub(crate) struct Log {
    watcher: Arc<RwLock<Option<Arc<dyn StatementWatcher>>>>,
}

impl Log {
    pub fn watch(&self, watcher: Option<Arc<dyn StatementWatcher>>) {
        *self.watcher.write().unwrap_or_else(|e| e.into_inner()) = watcher;
    }

    /// Call it just before sending; the answer to `done` ends it. Dropped before that, the
    /// statement counts as failed.
    pub fn sending(&self, sql: &str) -> Sending {
        let watcher = if QUIET.try_with(|_| ()).is_ok() {
            None
        } else {
            self.watcher
                .read()
                .unwrap_or_else(|e| e.into_inner())
                .clone()
        };
        Sending {
            sql: watcher.as_ref().map(|_| shortened(sql)).unwrap_or_default(),
            watcher,
            at: SystemTime::now(),
            started: Instant::now(),
            failed: true,
        }
    }
}

pub(crate) struct Sending {
    watcher: Option<Arc<dyn StatementWatcher>>,
    sql: String,
    at: SystemTime,
    started: Instant,
    failed: bool,
}

impl Sending {
    pub fn done(mut self) {
        self.failed = false;
    }

    /// Ends it with the outcome, and hands that back.
    pub fn ended<T, E>(self, outcome: Result<T, E>) -> Result<T, E> {
        if outcome.is_ok() {
            self.done();
        }
        outcome
    }
}

impl Drop for Sending {
    fn drop(&mut self) {
        let Some(watcher) = self.watcher.take() else {
            return;
        };
        watcher.sent(SentStatement {
            sql: std::mem::take(&mut self.sql),
            sent_at_ms: self
                .at
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_secs_f64() * 1000.0)
                .unwrap_or(0.0),
            elapsed_ms: self.started.elapsed().as_secs_f64() * 1000.0,
            failed: self.failed,
        });
    }
}

/// The statement on one line, each run of spaces outside of quotes as one, and cut when very long.
fn shortened(sql: &str) -> String {
    let mut out = String::new();
    let mut quote = None;
    let mut space = false;
    for c in sql.trim().chars() {
        if out.len() >= LONGEST {
            out.push('…');
            break;
        }
        match quote {
            Some(q) => {
                if c == q {
                    quote = None;
                }
            }
            None if c == '\'' || c == '"' || c == '`' => quote = Some(c),
            None if c == ' ' => {
                if space {
                    continue;
                }
                space = true;
                out.push(c);
                continue;
            }
            None => {}
        }
        space = false;
        out.push(c);
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    struct Kept(Mutex<Vec<SentStatement>>);
    impl StatementWatcher for Kept {
        fn sent(&self, statement: SentStatement) {
            self.0.lock().unwrap().push(statement);
        }
    }

    #[tokio::test]
    async fn tells_statements_but_not_quiet_ones() {
        let kept = Arc::new(Kept(Mutex::new(Vec::new())));
        let log = Log::default();
        log.sending("SELECT 0").done();
        log.watch(Some(kept.clone()));
        log.sending("SELECT  1").done();
        drop(log.sending("SELECT 2"));
        quietly(async { log.sending("SELECT 3").done() }).await;
        let seen = kept.0.lock().unwrap();
        let seen: Vec<_> = seen.iter().map(|s| (s.sql.as_str(), s.failed)).collect();
        assert_eq!(seen, [("SELECT 1", false), ("SELECT 2", true)]);
    }

    #[test]
    fn shortens_only_outside_of_quotes() {
        assert_eq!(shortened(" a   b 'c   d'  e"), "a b 'c   d' e");
        assert!(shortened(&"x".repeat(LONGEST * 2)).len() < LONGEST + 10);
    }
}
