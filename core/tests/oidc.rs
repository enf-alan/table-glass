//! Signing in to MongoDB through an identity provider. Only MongoDB's paid
//! edition has it, so these tests talk to a small server of their own that
//! answers the way MongoDB does.

mod common;

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use mongodb::bson::{Binary, Bson, Document, doc, spec::BinarySubtype};
use tableglass_core::*;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

fn bytes_of(document: &Document) -> Vec<u8> {
    let mut bytes = Vec::new();
    document.to_writer(&mut bytes).unwrap();
    bytes
}

fn payload(document: &Document) -> Bson {
    Bson::Binary(Binary {
        subtype: BinarySubtype::Generic,
        bytes: bytes_of(document),
    })
}

/// One client of the stand-in server. `newest` is the highest wire version it speaks.
async fn serve(mut stream: TcpStream, newest: i32, issuer: String) -> std::io::Result<()> {
    let mut is_signed_in = false;
    loop {
        let length = stream.read_i32_le().await?;
        let id = stream.read_i32_le().await?;
        let _response_to = stream.read_i32_le().await?;
        let code = stream.read_i32_le().await?;
        let mut body = vec![0; length as usize - 16];
        stream.read_exact(&mut body).await?;
        // 2013: OP_MSG (flags, a kind byte, the document); 2004: OP_QUERY (flags, name, two numbers, the document).
        let start = if code == 2013 {
            5
        } else {
            4 + body[4..].iter().position(|b| *b == 0).unwrap() + 1 + 8
        };
        let command = Document::from_reader(&body[start..]).unwrap();
        let name = command.keys().next().unwrap().to_string();
        let sent = |key: &str| match command.get(key) {
            Some(Bson::Binary(b)) => Document::from_reader(b.bytes.as_slice()).unwrap_or_default(),
            _ => Document::new(),
        };
        let answer = match name.to_ascii_lowercase().as_str() {
            "hello" | "ismaster" => doc! {
                "isWritablePrimary": true, "ismaster": true, "helloOk": true,
                "maxBsonObjectSize": 16_777_216, "maxMessageSizeBytes": 48_000_000, "maxWriteBatchSize": 100_000,
                "minWireVersion": 0, "maxWireVersion": newest, "ok": 1.0,
            },
            "saslstart" | "saslcontinue" => match sent("payload").get_str("jwt") {
                Ok(token) if token.starts_with("good") => {
                    is_signed_in = true;
                    doc! { "conversationId": 1, "done": true, "payload": payload(&doc! {}), "ok": 1.0 }
                }
                Ok(_) => {
                    doc! { "ok": 0.0, "code": 18, "codeName": "AuthenticationFailed", "errmsg": "Authentication failed." }
                }
                Err(_) => doc! {
                    "conversationId": 1, "done": false, "ok": 1.0,
                    "payload": payload(&doc! {
                        "issuer": &issuer, "clientId": "tableglass-tests", "requestScopes": ["db.read"]
                    }),
                },
            },
            "ping" => doc! { "ok": 1.0 },
            _ if !is_signed_in => {
                doc! { "ok": 0.0, "code": 13, "codeName": "Unauthorized", "errmsg": "command requires authentication" }
            }
            "buildinfo" => doc! { "version": "8.0.0", "versionArray": [8, 0, 0, 0], "ok": 1.0 },
            "listdatabases" => {
                doc! { "databases": [{ "name": "shop", "sizeOnDisk": 1, "empty": false }], "ok": 1.0 }
            }
            "listcollections" => doc! {
                "cursor": { "id": 0_i64, "ns": "shop.$cmd.listCollections", "firstBatch": [
                    { "name": "orders", "type": "collection", "options": {}, "info": { "readOnly": false } }
                ] }, "ok": 1.0
            },
            "find" => doc! {
                "cursor": { "id": 0_i64, "ns": "shop.orders", "firstBatch": [
                    { "_id": 1, "customer": "Zoë Müller", "total": 25 }, { "_id": 2, "customer": "Ada Byron", "total": 40 }
                ] }, "ok": 1.0
            },
            "aggregate" => {
                doc! { "cursor": { "id": 0_i64, "ns": "shop.orders", "firstBatch": [{ "n": 2 }] }, "ok": 1.0 }
            }
            "count" => doc! { "n": 2, "ok": 1.0 },
            "listindexes" => {
                doc! { "cursor": { "id": 0_i64, "ns": "shop.orders", "firstBatch": [] }, "ok": 1.0 }
            }
            _ => doc! { "ok": 1.0 },
        };
        let document = bytes_of(&answer);
        let mut reply = Vec::new();
        if code == 2013 {
            reply.extend(0_u32.to_le_bytes());
            reply.push(0);
        } else {
            // OP_REPLY: flags, a cursor, where it starts, how many.
            reply.extend(8_i32.to_le_bytes());
            reply.extend(0_i64.to_le_bytes());
            reply.extend(0_i32.to_le_bytes());
            reply.extend(1_i32.to_le_bytes());
        }
        reply.extend(document);
        stream.write_i32_le(reply.len() as i32 + 16).await?;
        stream.write_i32_le(1).await?;
        stream.write_i32_le(id).await?;
        stream
            .write_i32_le(if code == 2013 { 2013 } else { 1 })
            .await?;
        stream.write_all(&reply).await?;
    }
}

async fn stand_in(port: u16, newest: i32, issuer: &str) -> u16 {
    let listener = TcpListener::bind(("127.0.0.1", port)).await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let issuer = issuer.to_string();
    tokio::spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            tokio::spawn(serve(stream, newest, issuer.clone()));
        }
    });
    port
}

fn config(port: u16) -> ConnectionConfig {
    let mut config = parse_connection_url(format!(
        "mongodb://127.0.0.1:{port}/shop?authMechanism=MONGODB-OIDC"
    ))
    .unwrap();
    config.tls = TlsMode::Disabled;
    config.connect_timeout_secs = 2;
    config
}

/// Gives these tokens, one after the other, after a wait.
struct Provider {
    tokens: Vec<Result<&'static str, CoreError>>,
    wait: Duration,
    asked: AtomicUsize,
}

impl Provider {
    fn new(tokens: Vec<Result<&'static str, CoreError>>, wait: Duration) -> Arc<Self> {
        Arc::new(Provider {
            tokens,
            wait,
            asked: AtomicUsize::new(0),
        })
    }
}

#[async_trait::async_trait]
impl IdentitySignIn for Provider {
    async fn sign_in(
        &self,
        issuer: String,
        client_id: String,
        scopes: Vec<String>,
        _refresh_token: Option<String>,
    ) -> Result<IdentityToken, CoreError> {
        assert_eq!(issuer, "https://login.example.com");
        assert_eq!(client_id, "tableglass-tests");
        assert_eq!(scopes, ["db.read"]);
        tokio::time::sleep(self.wait).await;
        let turn = self.asked.fetch_add(1, Ordering::SeqCst);
        self.tokens[turn.min(self.tokens.len() - 1)]
            .clone()
            .map(|token| IdentityToken {
                access_token: token.to_string(),
                refresh_token: None,
                expires_in_secs: Some(600),
            })
    }
}

#[tokio::test]
async fn signs_in_even_when_the_user_takes_longer_than_the_connect_timeout() {
    let port = stand_in(0, 21, "https://login.example.com").await;
    let provider = Provider::new(vec![Ok("good-1")], Duration::from_secs(4));
    let conn = connect_document(config(port), Some(provider.clone()))
        .await
        .unwrap();
    assert_eq!(conn.list_databases().await.unwrap()[0].name, "shop");
    assert_eq!(provider.asked.load(Ordering::SeqCst), 1);
    conn.disconnect().await;
}

#[tokio::test]
async fn says_why_nobody_was_signed_in() {
    let port = stand_in(0, 21, "https://login.example.com").await;
    let why = CoreError::Cancelled {
        message: "Not connected: nobody signed in.".into(),
    };
    let provider = Provider::new(vec![Err(why.clone())], Duration::ZERO);
    let error = connect_document(config(port), Some(provider))
        .await
        .err()
        .unwrap();
    assert_eq!(error, why);

    // The provider let the user in, but the server does not take the token.
    let provider = Provider::new(vec![Ok("bad")], Duration::ZERO);
    let error = connect_document(config(port), Some(provider))
        .await
        .err()
        .unwrap();
    assert!(matches!(error, CoreError::AuthFailed { .. }), "{error:?}");

    let error = connect_document(config(port), None).await.err().unwrap();
    assert!(matches!(error, CoreError::NotSupported { .. }), "{error:?}");
}

#[tokio::test]
async fn a_server_older_than_4_2_is_named_as_such() {
    let port = stand_in(0, 7, "").await;
    let mut config = config(port);
    config.auth_mechanism = None;
    let error = connect_document(config, None).await.err().unwrap();
    assert!(matches!(error, CoreError::NotSupported { .. }), "{error:?}");
    assert!(
        error.message().contains("older than version 4.2"),
        "{error:?}"
    );
}

/// For trying the app by hand: serves until it is stopped.
/// `TG_OIDC_ISSUER=http://127.0.0.1:27117 cargo test --test oidc -- --ignored`
#[tokio::test]
#[ignore = "serves until it is stopped"]
async fn serve_for_the_app() {
    let port = stand_in(27116, 21, &common::env("TG_OIDC_ISSUER", "")).await;
    println!("mongodb://127.0.0.1:{port}/shop?authMechanism=MONGODB-OIDC");
    std::future::pending::<()>().await;
}
