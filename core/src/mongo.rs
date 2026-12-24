//! MongoDB.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use futures_util::{FutureExt, TryStreamExt};
use mongodb::bson::{Bson, Document, doc};
use mongodb::error::ErrorKind;
use mongodb::options::oidc::{Callback, CallbackContext, IdpServerResponse};
use mongodb::options::{AuthMechanism, ClientOptions, Credential, ServerAddress, Tls, TlsOptions};
use mongodb::results::CollectionType;
use tokio::sync::Notify;

use crate::config::{ConnectionConfig, TlsMode};
use crate::engine::Engine;
use crate::error::{CoreError, Result};
use crate::tls::{ClientKeyFile, client_key_file};
use crate::tunnel::Tunnel;

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DocumentDatabase {
    pub name: String,
    pub size_bytes: u64,
    pub is_empty: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum CollectionKind {
    Collection,
    View,
    TimeSeries,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct CollectionInfo {
    pub name: String,
    pub kind: CollectionKind,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct DocumentIndex {
    pub name: String,
    /// The indexed fields as JSON, for example `{"email":1}`.
    pub keys_json: String,
    pub is_unique: bool,
}

/// A find request. `filter`, `projection` and `sort` are JSON documents
/// (extended JSON, so `{"_id": {"$oid": "…"}}` names an ObjectId); empty or
/// `None` means "no filter", "all fields", "any order".
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct FindRequest {
    pub database: String,
    pub collection: String,
    pub filter: Option<String>,
    pub projection: Option<String>,
    pub sort: Option<String>,
    pub skip: u64,
    /// 0 means no limit.
    pub limit: u32,
    /// `true` writes every value with its exact type
    /// (`{"$numberInt": "1"}`); `false` writes plain JSON where it can.
    pub canonical: bool,
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FindResult {
    /// One extended-JSON text per document.
    pub documents: Vec<String>,
    pub elapsed_ms: f64,
}

/// An open connection to MongoDB.
#[derive(uniffi::Object)]
pub struct DocumentConnection {
    client: mongodb::Client,
    cancel: Notify,
    /// Goes into the comment of every find and count, so that `cancel` can
    /// find the work on the server and stop it there.
    tag: String,
    next_operation: AtomicU64,
    _tunnel: Option<Tunnel>,
    _client_file: Option<ClientKeyFile>,
}

fn map_err(e: mongodb::error::Error) -> CoreError {
    match e.kind.as_ref() {
        ErrorKind::Command(command) => CoreError::database(command.message.clone()),
        ErrorKind::Authentication { message, .. } => CoreError::auth(message.clone()),
        ErrorKind::ServerSelection { .. } | ErrorKind::Io(_) => {
            CoreError::database(format!("The connection to the server was lost: {e}"))
        }
        _ => CoreError::database(e.to_string()),
    }
}

fn connect_error(e: mongodb::error::Error, config: &ConnectionConfig) -> CoreError {
    if let Some(SignInFailed(why)) = e.get_custom::<SignInFailed>() {
        return why.clone();
    }
    let target = config.target();
    let text = e.to_string();
    if text.contains("driver requires at least") {
        return CoreError::not_supported(format!(
            "MongoDB at {target} is older than version 4.2, the oldest one TableGlass can talk to."
        ));
    }
    let lower = text.to_ascii_lowercase();
    let auth = matches!(e.kind.as_ref(), ErrorKind::Authentication { .. })
        || matches!(e.kind.as_ref(), ErrorKind::Command(c) if c.code == 18)
        || lower.contains("authentication failed")
        || lower.contains("scram failure");
    if auth {
        return CoreError::auth(format!(
            "MongoDB at {target} refused the user name or password for \"{}\".",
            config.user
        ));
    }
    if matches!(e.kind.as_ref(), ErrorKind::Command(c) if c.code == 13) {
        return CoreError::auth(format!(
            "MongoDB at {target} asks for a user name and password."
        ));
    }
    if config.tls != TlsMode::Disabled
        && (lower.contains("tls")
            || lower.contains("ssl")
            || lower.contains("certificate")
            || lower.contains("handshake")
            || lower.contains("invalidcontenttype")
            || lower.contains("corrupt message"))
    {
        return CoreError::tls(format!(
            "Could not set up an encrypted connection to MongoDB at {target}: {text}"
        ));
    }
    match e.kind.as_ref() {
        ErrorKind::ServerSelection { .. } | ErrorKind::Io(_) | ErrorKind::DnsResolve { .. } => {
            CoreError::unreachable(format!("Could not reach MongoDB at {target}: {text}"))
        }
        _ => CoreError::database(format!("Could not connect to MongoDB at {target}: {text}")),
    }
}

/// Reads a JSON document typed by the user.
fn parse_document(what: &str, text: Option<&str>) -> Result<Option<Document>> {
    let Some(text) = text.map(str::trim).filter(|t| !t.is_empty()) else {
        return Ok(None);
    };
    let json: serde_json::Value = serde_json::from_str(text)
        .map_err(|e| CoreError::invalid(format!("The {what} is not valid JSON: {e}")))?;
    match Bson::try_from(json) {
        Ok(Bson::Document(document)) => Ok(Some(document)),
        Ok(_) => Err(CoreError::invalid(format!(
            "The {what} must be a JSON object, such as {{\"name\": \"Ada\"}}."
        ))),
        Err(e) => Err(CoreError::invalid(format!(
            "The {what} is not valid extended JSON: {e}"
        ))),
    }
}

fn to_json(document: Document, canonical: bool) -> String {
    let bson = Bson::Document(document);
    if canonical {
        bson.into_canonical_extjson().to_string()
    } else {
        bson.into_relaxed_extjson().to_string()
    }
}

/// What an identity provider gave after the user signed in there.
#[derive(Clone, PartialEq, Eq, uniffi::Record)]
pub struct IdentityToken {
    pub access_token: String,
    pub refresh_token: Option<String>,
    /// How long the token is good for.
    pub expires_in_secs: Option<u64>,
}

/// Signs the user in at an identity provider. The app does it, in a browser.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait IdentitySignIn: Send + Sync {
    async fn sign_in(
        &self,
        issuer: String,
        client_id: String,
        scopes: Vec<String>,
        refresh_token: Option<String>,
    ) -> Result<IdentityToken>;
}

/// The way to log in that the config names.
fn credential(
    config: &ConnectionConfig,
    sign_in: Option<Arc<dyn IdentitySignIn>>,
) -> Result<Option<Credential>> {
    let mechanism = match config.auth_mechanism.as_deref().unwrap_or("") {
        "" | "DEFAULT" => None,
        "SCRAM-SHA-1" => Some(AuthMechanism::ScramSha1),
        "SCRAM-SHA-256" => Some(AuthMechanism::ScramSha256),
        "PLAIN" => Some(AuthMechanism::Plain),
        "MONGODB-X509" => Some(AuthMechanism::MongoDbX509),
        "MONGODB-OIDC" => Some(AuthMechanism::MongoDbOidc),
        other => {
            return Err(CoreError::not_supported(format!(
                "The address asks for the login \"{other}\", which TableGlass does not have."
            )));
        }
    };
    let external = matches!(
        mechanism,
        Some(AuthMechanism::MongoDbX509 | AuthMechanism::MongoDbOidc | AuthMechanism::Plain)
    );
    let needs_user = !matches!(
        mechanism,
        Some(AuthMechanism::MongoDbX509 | AuthMechanism::MongoDbOidc)
    );
    if config.user.is_empty() && needs_user {
        return Ok(None);
    }
    let is_srv = config
        .mongodb_address
        .as_deref()
        .is_some_and(|a| a.starts_with("mongodb+srv"));
    let mut credential = Credential::default();
    credential.username = Some(config.user.clone()).filter(|u| !u.is_empty());
    credential.password = config.password.clone().filter(|_| needs_user);
    credential.source = Some(
        config
            .auth_database
            .clone()
            .filter(|s| !s.is_empty())
            .or_else(|| external.then(|| "$external".to_string()))
            .or_else(|| Some(config.database.clone()).filter(|d| !d.is_empty() && !is_srv))
            .unwrap_or_else(|| "admin".to_string()),
    );
    if matches!(mechanism, Some(AuthMechanism::MongoDbOidc)) {
        let sign_in = sign_in.ok_or_else(|| {
            CoreError::not_supported("Signing in through an identity provider needs the app.")
        })?;
        // The driver sends tokens to well-known hosts only, unless told which
        // ones are meant: here the ones the user typed.
        let hosts: Vec<Bson> = config
            .target()
            .split(',')
            .map(|host| match host.strip_prefix('[') {
                Some(v6) => v6.split(']').next().unwrap_or("").to_string(),
                None => host.split(':').next().unwrap_or("").to_string(),
            })
            .flat_map(|host| {
                // A looked-up address leads to other hosts of the same domain.
                let domain = host.split_once('.').filter(|_| is_srv);
                let others = domain.map(|(_, domain)| format!("*.{domain}"));
                [Some(host.clone()), others]
            })
            .flatten()
            .map(Bson::String)
            .collect();
        credential.mechanism_properties = Some(doc! { "ALLOWED_HOSTS": hosts });
        credential.oidc_callback = Callback::human(move |context: CallbackContext| {
            let sign_in = Arc::clone(&sign_in);
            async move {
                let provider = context.idp_info.ok_or_else(|| {
                    mongodb::error::Error::custom("The server names no identity provider.")
                })?;
                let token = sign_in
                    .sign_in(
                        provider.issuer,
                        provider.client_id.unwrap_or_default(),
                        provider.request_scopes.unwrap_or_default(),
                        context.refresh_token,
                    )
                    .await
                    .map_err(|e| mongodb::error::Error::custom(SignInFailed(e)))?;
                Ok(IdpServerResponse::builder()
                    .access_token(token.access_token)
                    .refresh_token(token.refresh_token)
                    .expires(
                        token
                            .expires_in_secs
                            .map(|s| Instant::now() + Duration::from_secs(s)),
                    )
                    .build())
            }
            .boxed()
        });
    }
    credential.mechanism = mechanism;
    Ok(Some(credential))
}

/// Why the user could not be signed in, carried through the driver's own errors.
struct SignInFailed(CoreError);

/// Opens a connection to MongoDB. `sign_in` is asked when the server wants the
/// user to sign in at an identity provider.
#[uniffi::export(async_runtime = "tokio")]
pub async fn connect_document(
    config: ConnectionConfig,
    sign_in: Option<Arc<dyn IdentitySignIn>>,
) -> Result<Arc<DocumentConnection>> {
    if config.engine != Engine::Mongodb {
        return Err(CoreError::invalid(format!(
            "{} is not a document database.",
            config.engine.info().name
        )));
    }
    config.validate()?;
    let (config, tunnel) = crate::tunnel::through_tunnel(&config).await?;
    let connect_error = |e: mongodb::error::Error, config: &ConnectionConfig| {
        let error = connect_error(e, config);
        match &tunnel {
            Some(tunnel) => tunnel.name_target(error),
            None => error,
        }
    };

    let mut options = match &config.mongodb_address {
        Some(address) => tokio::time::timeout(config.timeout(), ClientOptions::parse(address))
            .await
            .map_err(|_| {
                CoreError::unreachable(format!("The address {} was not found.", config.target()))
            })?
            .map_err(|e| connect_error(e, &config))?,
        None => ClientOptions::default(),
    };
    if config.mongodb_address.is_none() {
        options.hosts = vec![match &config.socket_path {
            Some(path) => ServerAddress::Unix {
                path: PathBuf::from(path),
            },
            None => ServerAddress::Tcp {
                host: config.host.clone(),
                port: Some(config.port_or_default()),
            },
        }];
        // One host is given and that host is used, also when it is a member of a
        // replica set whose other members cannot be reached from here.
        options.direct_connection = Some(true);
    }
    options.app_name = Some("TableGlass".to_string());
    options.connect_timeout = Some(config.timeout());
    options.server_selection_timeout = Some(config.timeout());
    let credential = credential(&config, sign_in)?;
    let is_signed_in = credential.is_some();
    options.credential = credential;
    // The driver reads it again for each server it finds.
    let mut client_file = None;
    options.tls = Some(match config.tls {
        TlsMode::Disabled | TlsMode::Preferred => Tls::Disabled,
        mode => {
            let mut tls = TlsOptions::default();
            tls.allow_invalid_certificates = Some(mode == TlsMode::Required);
            tls.ca_file_path = config.tls_ca_path.clone().map(PathBuf::from);
            // The driver wants certificate and key in one file.
            client_file = client_key_file(&config)?;
            tls.cert_key_file_path = client_file.as_ref().map(|f| f.path.clone());
            Tls::Enabled(tls)
        }
    });

    let client = mongodb::Client::with_options(options).map_err(|e| connect_error(e, &config))?;
    // The driver connects lazily; a ping makes it connect and log in now.
    client
        .database("admin")
        .run_command(doc! { "ping": 1 })
        .await
        .map_err(|e| connect_error(e, &config))?;
    if !is_signed_in {
        // A ping is answered without logging in. Listing is not, so this
        // tells now whether the server wants a user name.
        let listed = client
            .database("admin")
            .run_command(doc! { "listDatabases": 1, "nameOnly": true })
            .await;
        if let Err(e) = listed
            && matches!(e.kind.as_ref(), ErrorKind::Command(c) if c.code == 13)
        {
            return Err(connect_error(e, &config));
        }
    }
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    Ok(Arc::new(DocumentConnection {
        client,
        cancel: Notify::new(),
        tag: format!("tableglass-{}-{nanos}", std::process::id()),
        next_operation: AtomicU64::new(1),
        _tunnel: tunnel,
        _client_file: client_file,
    }))
}

impl DocumentConnection {
    /// Waits for `work`, unless `cancel` comes first.
    async fn cancellable<T>(
        &self,
        work: impl Future<Output = std::result::Result<T, mongodb::error::Error>>,
    ) -> Result<T> {
        tokio::select! {
            result = work => result.map_err(map_err),
            _ = self.cancel.notified() => Err(CoreError::cancelled()),
        }
    }

    /// Like `cancellable`, for work that carries `comment`: on cancel the
    /// server is told to stop it too.
    async fn killable<T>(
        &self,
        comment: &str,
        work: impl Future<Output = std::result::Result<T, mongodb::error::Error>>,
    ) -> Result<T> {
        tokio::select! {
            result = work => result.map_err(|e| {
                // 11601: the work was stopped on the server.
                if matches!(e.kind.as_ref(), ErrorKind::Command(c) if c.code == 11601) {
                    CoreError::cancelled()
                } else {
                    map_err(e)
                }
            }),
            _ = self.cancel.notified() => {
                // Best effort: a user who may not see or stop operations
                // still gets the answer "cancelled" at once.
                let _ = tokio::time::timeout(Duration::from_secs(3), self.kill(comment)).await;
                Err(CoreError::cancelled())
            }
        }
    }

    fn next_comment(&self) -> String {
        format!(
            "{}-{}",
            self.tag,
            self.next_operation.fetch_add(1, Ordering::Relaxed)
        )
    }

    /// Stops, on the server, the operations that carry `comment`.
    async fn kill(&self, comment: &str) -> std::result::Result<(), mongodb::error::Error> {
        let admin = self.client.database("admin");
        let running: Vec<Document> = admin
            .aggregate(vec![
                doc! { "$currentOp": { "allUsers": false, "localOps": false } },
                doc! { "$match": { "command.comment": comment } },
                doc! { "$project": { "opid": 1 } },
            ])
            .await?
            .try_collect()
            .await?;
        for operation in running {
            if let Some(id) = operation.get("opid") {
                admin
                    .run_command(doc! { "killOp": 1, "op": id.clone() })
                    .await?;
            }
        }
        Ok(())
    }
}

#[uniffi::export(async_runtime = "tokio")]
impl DocumentConnection {
    /// A short line such as "MongoDB 8.0.4".
    pub async fn server_version(&self) -> Result<String> {
        let info = self
            .cancellable(async {
                self.client
                    .database("admin")
                    .run_command(doc! { "buildInfo": 1 })
                    .await
            })
            .await?;
        Ok(format!("MongoDB {}", info.get_str("version").unwrap_or(""))
            .trim()
            .to_string())
    }

    /// Tells whether the server still answers.
    pub async fn ping(&self) -> Result<()> {
        crate::sql::answered_in_time(async {
            self.client
                .database("admin")
                .run_command(doc! { "ping": 1 })
                .await
                .map(|_| ())
                .map_err(map_err)
        })
        .await
    }

    pub async fn list_databases(&self) -> Result<Vec<DocumentDatabase>> {
        let databases = self
            .cancellable(async { self.client.list_databases().await })
            .await?;
        Ok(databases
            .into_iter()
            .map(|d| DocumentDatabase {
                name: d.name,
                size_bytes: d.size_on_disk,
                is_empty: d.empty,
            })
            .collect())
    }

    /// Collections and views of a database, by name.
    pub async fn list_collections(&self, database: String) -> Result<Vec<CollectionInfo>> {
        let db = self.client.database(&database);
        let specs: Vec<_> = self
            .cancellable(async { db.list_collections().await?.try_collect().await })
            .await?;
        let mut collections: Vec<CollectionInfo> = specs
            .into_iter()
            .map(|s| CollectionInfo {
                name: s.name,
                kind: match s.collection_type {
                    CollectionType::View => CollectionKind::View,
                    CollectionType::Timeseries => CollectionKind::TimeSeries,
                    _ => CollectionKind::Collection,
                },
            })
            .collect();
        collections.sort_by(|a, b| a.name.cmp(&b.name));
        Ok(collections)
    }

    pub async fn list_indexes(
        &self,
        database: String,
        collection: String,
    ) -> Result<Vec<DocumentIndex>> {
        let coll = self
            .client
            .database(&database)
            .collection::<Document>(&collection);
        let models: Vec<mongodb::IndexModel> = self
            .cancellable(async { coll.list_indexes().await?.try_collect().await })
            .await?;
        Ok(models
            .into_iter()
            .map(|model| {
                let options = model.options.unwrap_or_default();
                DocumentIndex {
                    name: options.name.unwrap_or_default(),
                    keys_json: to_json(model.keys, false),
                    is_unique: options.unique.unwrap_or(false),
                }
            })
            .collect())
    }

    /// Finds documents and returns them as extended JSON.
    pub async fn find(&self, request: FindRequest) -> Result<FindResult> {
        let started = Instant::now();
        let filter = parse_document("filter", request.filter.as_deref())?.unwrap_or_default();
        let projection = parse_document("projection", request.projection.as_deref())?;
        let sort = parse_document("sort", request.sort.as_deref())?;
        let coll = self
            .client
            .database(&request.database)
            .collection::<Document>(&request.collection);
        let comment = self.next_comment();
        let mut find = coll
            .find(filter)
            .skip(request.skip)
            .comment(Bson::String(comment.clone()));
        if request.limit > 0 {
            find = find.limit(i64::from(request.limit));
        }
        if let Some(projection) = projection {
            find = find.projection(projection);
        }
        if let Some(sort) = sort {
            find = find.sort(sort);
        }
        let documents: Vec<Document> = self
            .killable(&comment, async { find.await?.try_collect().await })
            .await?;
        Ok(FindResult {
            documents: documents
                .into_iter()
                .map(|d| to_json(d, request.canonical))
                .collect(),
            elapsed_ms: started.elapsed().as_secs_f64() * 1000.0,
        })
    }

    /// Runs a database command given as a JSON document, such as
    /// `{"insert": "users", "documents": [{"name": "Ada"}]}`. The command's
    /// name is its first key. Answers the server's reply as JSON; a command
    /// that opens a cursor answers its first batch.
    pub async fn run_command(
        &self,
        database: String,
        command: String,
        canonical: bool,
    ) -> Result<String> {
        let Some(command) = parse_document("command", Some(&command))? else {
            return Err(CoreError::invalid("Type a command."));
        };
        let db = self.client.database(&database);
        let reply = self
            .cancellable(async { db.run_command(command).await })
            .await?;
        Ok(to_json(reply, canonical))
    }

    /// How many documents of a collection pass the filter.
    pub async fn count(
        &self,
        database: String,
        collection: String,
        filter: Option<String>,
    ) -> Result<u64> {
        let filter = parse_document("filter", filter.as_deref())?.unwrap_or_default();
        let coll = self
            .client
            .database(&database)
            .collection::<Document>(&collection);
        let comment = self.next_comment();
        self.killable(&comment, async {
            coll.count_documents(filter)
                .comment(Bson::String(comment.clone()))
                .await
        })
        .await
    }

    /// How many finds and counts of this connection the server is still
    /// working on. After `cancel` it goes back to 0.
    pub async fn running_operations(&self) -> Result<u32> {
        let prefix = format!("^{}-", self.tag);
        let running: Vec<Document> = self
            .cancellable(async {
                self.client
                    .database("admin")
                    .aggregate(vec![
                        doc! { "$currentOp": { "allUsers": false, "localOps": false } },
                        doc! { "$match": { "command.comment": { "$regex": prefix } } },
                        doc! { "$project": { "opid": 1 } },
                    ])
                    .await?
                    .try_collect()
                    .await
            })
            .await?;
        Ok(running.len() as u32)
    }

    /// Stops what is running now. A find or a count is also stopped on the
    /// server.
    pub fn cancel(&self) {
        self.cancel.notify_waiters();
    }

    pub async fn disconnect(&self) {
        self.cancel.notify_waiters();
        self.client.clone().shutdown().await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_filters() {
        assert_eq!(parse_document("filter", None).unwrap(), None);
        assert_eq!(parse_document("filter", Some("  ")).unwrap(), None);
        let d = parse_document("filter", Some(r#"{"age": {"$gt": 3}, "name": "Ada"}"#))
            .unwrap()
            .unwrap();
        assert_eq!(d.keys().collect::<Vec<_>>(), ["age", "name"]);
        let d = parse_document(
            "filter",
            Some(r#"{"_id": {"$oid": "c00000000000000000000001"}}"#),
        )
        .unwrap()
        .unwrap();
        assert!(matches!(d.get("_id"), Some(Bson::ObjectId(_))));
        assert!(parse_document("filter", Some("{name: 1}")).is_err());
        assert!(parse_document("sort", Some("[1]")).is_err());
    }

    #[test]
    fn sort_keeps_the_order_of_its_keys() {
        let d = parse_document("sort", Some(r#"{"z": 1, "a": -1, "m": 1}"#))
            .unwrap()
            .unwrap();
        assert_eq!(d.keys().collect::<Vec<_>>(), ["z", "a", "m"]);
    }
}
