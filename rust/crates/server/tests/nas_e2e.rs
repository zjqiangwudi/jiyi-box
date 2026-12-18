use std::sync::{Arc, Mutex};

use axum::{
    Json, Router,
    body::Body,
    extract::State,
    http::{HeaderMap, HeaderValue, Method, Request, StatusCode, header},
    routing::{get, post},
};
use http_body_util::BodyExt;
use jiyi_box_server::{
    build_server_router, build_server_runtime,
    config::{DEFAULT_UPLOAD_TTL_SECS, QbitConfig, ServerConfig},
};
use serde_json::{Value, json};
use tokio::net::TcpListener;
use tower::ServiceExt;

#[tokio::test]
async fn nas_server_auth_upload_stream_text_and_batch_delete() {
    let base = std::env::temp_dir().join(format!(
        "jiyi_box_nas_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let token = "test_secret_token_123456";
    let cfg = ServerConfig {
        host: "127.0.0.1".to_string(),
        port: 0,
        data_dir: base.clone(),
        access_token: token.to_string(),
        token_generated: false,
        jiyi_auth_url: None,
        qbit: None,
        trust_proxy_headers: false,
        upload_ttl_secs: DEFAULT_UPLOAD_TTL_SECS,
    };
    let (app, engine) = build_server_router(&cfg).await.unwrap();

    // 1. Health endpoint works without auth
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/health")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let body: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(body["mode"], "nas");
    assert_eq!(body["auth_mode"], "token");

    // 2. Protected route rejects missing token
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/nas/files")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

    // 3. List virtual root returns private + uploads + downloads
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/nas/files")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let list_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    let root_entries = list_json["entries"].as_array().unwrap();
    assert_eq!(root_entries.len(), 3);
    assert_eq!(root_entries[0]["rel_path"], "private");
    assert_eq!(root_entries[0]["is_private"], true);

    // 4. Create subfolder uploads/trip
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/nas/mkdir")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"path":"uploads/trip"}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    // 5. Two-chunk upload into uploads/trip
    let mut payload = b"Hello Jiyi-Box NAS! ".to_vec();
    payload.extend(vec![b'A'; 70 * 1024]);
    let init_req = json!({
        "filename": "notes.txt",
        "target_dir": "uploads/trip",
        "total_size": payload.len(),
        "chunk_size": 65536
    });
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/uploads/init")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(init_req.to_string()))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let init_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    let upload_id = init_json["upload_id"].as_str().unwrap().to_string();
    assert_eq!(init_json["total_chunks"].as_u64().unwrap(), 2);

    for (idx, chunk) in payload.chunks(65536).enumerate() {
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(Method::PUT)
                    .uri(format!("/api/v1/uploads/{upload_id}/chunks/{idx}"))
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .body(Body::from(chunk.to_vec()))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
    }

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri(format!("/api/v1/uploads/{upload_id}/complete"))
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let complete_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(complete_json["asset"]["rel_path"], "uploads/trip/notes.txt");

    // 6. Range stream via query token returns 206 Partial Content
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!(
                    "/api/v1/nas/stream?path=uploads/trip/notes.txt&token={token}"
                ))
                .header(header::RANGE, "bytes=6-13")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::PARTIAL_CONTENT);
    let slice = resp.into_body().collect().await.unwrap().to_bytes();
    assert_eq!(&slice[..], b"Jiyi-Box");

    // 7. Text preview endpoint works
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/nas/text?path=uploads/trip/notes.txt&offset=0&limit=1024")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let text_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert!(
        text_json["content"]
            .as_str()
            .unwrap()
            .starts_with("Hello Jiyi-Box NAS!")
    );
    assert_eq!(text_json["has_more"], true);

    // 8. Path traversal is blocked
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/nas/stream?path=uploads/../../secret.txt")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);

    // 9. Batch delete removes uploads/trip
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::DELETE)
                .uri("/api/v1/nas/files")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"paths":["uploads/trip"]}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let del_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(del_json["deleted"], 1);
    assert!(!cfg.uploads_dir().join("trip").exists());

    engine.stop().await;
    let _ = tokio::fs::remove_dir_all(&base).await;
}

#[tokio::test]
async fn nas_server_delegated_jiyi_sso_login_and_me() {
    // 1. Mock an upstream Jiyi server implementing /api/v2/status, /api/v2/login, /api/v2/me
    let mock_jiyi = Router::new()
        .route(
            "/api/v2/status",
            get(|| async { Json(json!({"version": 2, "instanceId": "7252A092"})) }),
        )
        .route(
            "/api/v2/login",
            post(|Json(body): Json<Value>| async move {
                if body["name"] == "alice" && body["password"] == "secret1234" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "token": "jiyi_tok_alice_999",
                            "name": "alice",
                            "admin": true,
                            "instanceId": "7252A092",
                            "accountId": "acc_alice"
                        })),
                    )
                } else {
                    (
                        StatusCode::UNAUTHORIZED,
                        Json(json!({"detail": "用户名或密码不正确。"})),
                    )
                }
            }),
        )
        .route(
            "/api/v2/me",
            get(|headers: axum::http::HeaderMap| async move {
                let auth = headers
                    .get(header::AUTHORIZATION)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if auth == "Bearer jiyi_tok_alice_999" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "name": "alice",
                            "admin": true,
                            "instanceId": "7252A092",
                            "accountId": "acc_alice"
                        })),
                    )
                } else {
                    (
                        StatusCode::UNAUTHORIZED,
                        Json(json!({"detail": "未登录"})),
                    )
                }
            }),
        );

    let jiyi_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let jiyi_port = jiyi_listener.local_addr().unwrap().port();
    let jiyi_task = tokio::spawn(async move {
        let _ = axum::serve(jiyi_listener, mock_jiyi).await;
    });

    let base = std::env::temp_dir().join(format!(
        "jiyi_box_sso_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let cfg = ServerConfig {
        host: "127.0.0.1".to_string(),
        port: 0,
        data_dir: base.clone(),
        access_token: "fallback_admin_token".to_string(),
        token_generated: false,
        jiyi_auth_url: Some(format!("http://127.0.0.1:{jiyi_port}")),
        qbit: None,
        trust_proxy_headers: false,
        upload_ttl_secs: DEFAULT_UPLOAD_TTL_SECS,
    };
    let (app, engine) = build_server_router(&cfg).await.unwrap();

    // 2. Health reports auth_mode = "jiyi" and detects instanceId = "7252A092"
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/health")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let health: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(health["auth_mode"], "jiyi");
    assert_eq!(health["jiyi_instance_id"], "7252A092");

    // 3. Wrong password returns 401 with upstream Chinese error detail
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/auth/login")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"name":"alice","password":"wrong"}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::UNAUTHORIZED);

    // 4. Correct Jiyi credentials return unified Jiyi session token
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/auth/login")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"name":"alice","password":"secret1234"}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let login_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(login_json["token"], "jiyi_tok_alice_999");

    // 5. Using the Jiyi token accesses /api/v1/auth/me and /api/v1/nas/files cleanly
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/auth/me")
                .header(header::AUTHORIZATION, "Bearer jiyi_tok_alice_999")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let me_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(me_json["accountId"], "acc_alice");
    assert_eq!(me_json["name"], "alice");
    assert_eq!(me_json["admin"], true);

    engine.stop().await;
    jiyi_task.abort();
    let _ = tokio::fs::remove_dir_all(&base).await;
}

#[tokio::test]
async fn nas_server_qbittorrent_backend_e2e() {
    #[derive(Default)]
    struct MockQbitState {
        added: bool,
        paused: bool,
        reannounced: bool,
        file1_prio: i32,
        trackers_added: usize,
        prefs_tuned: bool,
    }
    let qstate = Arc::new(Mutex::new(MockQbitState {
        file1_prio: 1,
        ..Default::default()
    }));
    let demo_hash = "0123456789abcdef0123456789abcdef01234567";

    let mock_qbit = Router::new()
        .route(
            "/api/v2/auth/login",
            post(|| async {
                let mut h = HeaderMap::new();
                h.insert(
                    header::SET_COOKIE,
                    HeaderValue::from_static("SID=mock_sid_123; HttpOnly; Path=/"),
                );
                (StatusCode::OK, h, "Ok.")
            }),
        )
        .route(
            "/api/v2/app/version",
            get(|headers: HeaderMap| async move {
                let cookie = headers
                    .get(header::COOKIE)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if !cookie.contains("SID=mock_sid_123") {
                    return (StatusCode::FORBIDDEN, "Forbidden");
                }
                (StatusCode::OK, "v5.0.4")
            }),
        )
        .route(
            "/api/v2/app/setPreferences",
            post(
                |State(s): State<Arc<Mutex<MockQbitState>>>, body: String| async move {
                    if body.contains("announce_to_all_trackers") {
                        s.lock().unwrap().prefs_tuned = true;
                    }
                    (StatusCode::OK, "")
                },
            ),
        )
        .route(
            "/api/v2/torrents/add",
            post(|State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                let mut g = s.lock().unwrap();
                g.added = true;
                (StatusCode::OK, "Ok.")
            }),
        )
        .route(
            "/api/v2/torrents/addTrackers",
            post(|State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                s.lock().unwrap().trackers_added += 1;
                (StatusCode::OK, "")
            }),
        )
        .route(
            "/api/v2/torrents/filePrio",
            post(|State(s): State<Arc<Mutex<MockQbitState>>>, body: String| async move {
                if body.contains("id=1") && body.contains("priority=0") {
                    s.lock().unwrap().file1_prio = 0;
                }
                (StatusCode::OK, "")
            }),
        )
        .route(
            "/api/v2/torrents/info",
            get(move |State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                let g = s.lock().unwrap();
                if !g.added {
                    return Json(json!([]));
                }
                Json(json!([{
                    "hash": demo_hash,
                    "name": "DemoMovie",
                    "state": if g.paused { "stoppedDL" } else { "downloading" },
                    "progress": 0.5,
                    "size": 1000,
                    "completed": 500,
                    "uploaded": 100,
                    "dlspeed": 204800,
                    "upspeed": 1024,
                    "num_seeds": 4,
                    "num_leechs": 2,
                    "num_complete": 12,
                    "num_incomplete": 8,
                    "save_path": "/downloads",
                    "content_path": "/downloads/DemoMovie",
                    "is_private": false
                }]))
            }),
        )
        .route(
            "/api/v2/torrents/files",
            get(|State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                let g = s.lock().unwrap();
                if !g.added {
                    return Json(json!([]));
                }
                Json(json!([
                    {"index": 0, "name": "DemoMovie/movie.mp4", "size": 1000, "progress": 0.5, "priority": 1},
                    {"index": 1, "name": "DemoMovie/sample.txt", "size": 200, "progress": 0.0, "priority": g.file1_prio}
                ]))
            }),
        )
        .route(
            "/api/v2/torrents/stop",
            post(|State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                s.lock().unwrap().paused = true;
                (StatusCode::OK, "")
            }),
        )
        .route(
            "/api/v2/torrents/start",
            post(|State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                s.lock().unwrap().paused = false;
                (StatusCode::OK, "")
            }),
        )
        .route(
            "/api/v2/torrents/reannounce",
            post(|State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                s.lock().unwrap().reannounced = true;
                (StatusCode::OK, "")
            }),
        )
        .route(
            "/api/v2/torrents/delete",
            post(|State(s): State<Arc<Mutex<MockQbitState>>>| async move {
                s.lock().unwrap().added = false;
                (StatusCode::OK, "")
            }),
        )
        .with_state(qstate.clone());

    let qb_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let qb_port = qb_listener.local_addr().unwrap().port();
    let qb_task = tokio::spawn(async move {
        let _ = axum::serve(qb_listener, mock_qbit).await;
    });

    let base = std::env::temp_dir().join(format!(
        "jiyi_box_qbit_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let token = "qbit_test_tok";
    let cfg = ServerConfig {
        host: "127.0.0.1".to_string(),
        port: 0,
        data_dir: base.clone(),
        access_token: token.to_string(),
        token_generated: false,
        jiyi_auth_url: None,
        qbit: Some(QbitConfig {
            url: format!("http://127.0.0.1:{qb_port}"),
            username: "admin".to_string(),
            password: "pass".to_string(),
            download_path: Some("/downloads".to_string()),
        }),
        trust_proxy_headers: false,
        upload_ttl_secs: DEFAULT_UPLOAD_TTL_SECS,
    };
    let (app, backend) = build_server_router(&cfg).await.unwrap();

    // Place a mock downloaded file in shared downloads dir to verify Range streaming
    let movie_path = cfg.downloads_dir().join("DemoMovie").join("movie.mp4");
    tokio::fs::create_dir_all(movie_path.parent().unwrap())
        .await
        .unwrap();
    tokio::fs::write(&movie_path, b"0123456789ABCDEF_VIDEO_DATA")
        .await
        .unwrap();

    // 1. Health reports download_backend = "qbittorrent" and version = "v5.0.4"
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/health")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let health: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(health["download_backend"], "qbittorrent");
    assert_eq!(health["qbit_version"], "v5.0.4");

    // 2. Add torrent selecting only file 0
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/torrents")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "magnet": format!("magnet:?xt=urn:btih:{demo_hash}"),
                        "only_files": [0]
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let created: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    let task_id = created["id"].as_u64().unwrap();
    assert_eq!(created["peers_live"], 6);
    assert_eq!(created["peers_live_seeders"], 4);
    assert_eq!(created["peers_seen"], 20);
    assert_eq!(qstate.lock().unwrap().file1_prio, 0);
    assert!(qstate.lock().unwrap().trackers_added >= 1);
    assert!(qstate.lock().unwrap().prefs_tuned);

    // 3. Stream file 0 via HTTP Range directly from shared downloads folder
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/torrents/{task_id}/files/0/stream?token={token}"))
                .header(header::RANGE, "bytes=10-15")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::PARTIAL_CONTENT);
    let bytes = resp.into_body().collect().await.unwrap().to_bytes();
    assert_eq!(&bytes[..], b"ABCDEF");

    // 4. Pause, reannounce, resume, delete
    for action in ["pause", "reannounce", "resume"] {
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(Method::POST)
                    .uri(format!("/api/v1/torrents/{task_id}/{action}"))
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::OK);
    }
    assert!(qstate.lock().unwrap().reannounced);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::DELETE)
                .uri(format!("/api/v1/torrents/{task_id}?delete_files=true"))
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    assert!(!qstate.lock().unwrap().added);

    backend.stop().await;
    qb_task.abort();
    let _ = tokio::fs::remove_dir_all(&base).await;
}

#[tokio::test]
async fn nas_server_circle_sharing_h5_passcode_and_invite_e2e() {
    // 1. Mock Jiyi SSO with admin (alice) and regular member (bob) + /api/v2/invites
    let mock_jiyi = Router::new()
        .route(
            "/api/v2/status",
            get(|| async { Json(json!({"version": 2, "instanceId": "7252A092"})) }),
        )
        .route(
            "/api/v2/me",
            get(|headers: HeaderMap| async move {
                let auth = headers
                    .get(header::AUTHORIZATION)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if auth == "Bearer tok_alice" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "name": "alice",
                            "admin": true,
                            "instanceId": "7252A092",
                            "accountId": "acc_alice"
                        })),
                    )
                } else if auth == "Bearer tok_bob" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "name": "bob",
                            "admin": false,
                            "instanceId": "7252A092",
                            "accountId": "acc_bob"
                        })),
                    )
                } else {
                    (StatusCode::UNAUTHORIZED, Json(json!({"detail": "未登录"})))
                }
            }),
        )
        .route(
            "/api/v2/invites",
            post(|headers: HeaderMap| async move {
                let auth = headers
                    .get(header::AUTHORIZATION)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if auth == "Bearer tok_alice" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "code": "JY-7252A092-TESTINVITE",
                            "days": 7,
                            "uses": 1,
                            "serviceUrl": "http://127.0.0.1:8788"
                        })),
                    )
                } else {
                    (
                        StatusCode::FORBIDDEN,
                        Json(json!({"detail": "只有电脑管理员可以邀请成员。"})),
                    )
                }
            }),
        );

    let jiyi_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let jiyi_port = jiyi_listener.local_addr().unwrap().port();
    let jiyi_task = tokio::spawn(async move {
        let _ = axum::serve(jiyi_listener, mock_jiyi).await;
    });

    let base = std::env::temp_dir().join(format!(
        "jiyi_box_circle_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let cfg = ServerConfig {
        host: "127.0.0.1".to_string(),
        port: 0,
        data_dir: base.clone(),
        access_token: "fallback_admin_token".to_string(),
        token_generated: false,
        jiyi_auth_url: Some(format!("http://127.0.0.1:{jiyi_port}")),
        qbit: None,
        trust_proxy_headers: false,
        upload_ttl_secs: DEFAULT_UPLOAD_TTL_SECS,
    };
    let (app, backend) = build_server_router(&cfg).await.unwrap();

    // Seed sample NAS folder with a text note and video payload
    let album_dir = cfg.uploads_dir().join("周末游记");
    std::fs::create_dir_all(&album_dir).unwrap();
    std::fs::write(album_dir.join("说明.txt"), "大家好，这是周末游记！").unwrap();
    std::fs::write(album_dir.join("clip.mp4"), b"0123456789VIDEODATA").unwrap();

    // 2. Admin invite proxy works for alice, forbidden for bob
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/auth/invites")
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let inv: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(inv["code"], "JY-7252A092-TESTINVITE");

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/auth/invites")
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::FORBIDDEN);

    // 3. Alice creates a circle+link share (view-only first, passcode 8866, with source magnet)
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/shares")
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "title": "周末踏青合集",
                        "note": "手机拍的片段和说明",
                        "paths": ["uploads/周末游记"],
                        "visibility": "both",
                        "allow_download": false,
                        "passcode": "8866",
                        "source_magnet": "magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10",
                        "expires_in_hours": 24
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::CREATED);
    let created: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    let share_id = created["id"].as_str().unwrap().to_string();
    assert_eq!(created["item_count"], 2);
    assert_eq!(created["passcode"], "8866");
    let items = created["items"].as_array().unwrap();
    let video_item_id = items
        .iter()
        .find(|i| i["name"].as_str().unwrap().ends_with("clip.mp4"))
        .unwrap()["id"]
        .as_i64()
        .unwrap();
    let text_item_id = items
        .iter()
        .find(|i| i["name"].as_str().unwrap().ends_with("说明.txt"))
        .unwrap()["id"]
        .as_i64()
        .unwrap();

    // 4. Bob sees share in circle feed (without passcode leaked), can preview, cannot download/save yet
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/circle/feed?q=%E8%B8%8F%E9%9D%92")
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let feed: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    let arr = feed["shares"].as_array().unwrap();
    assert_eq!(arr.len(), 1);
    assert_eq!(arr[0]["id"], share_id);
    assert!(arr[0].get("passcode").is_none());

    // Bob previews text
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/shares/{share_id}/items/{text_item_id}/text"))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let txt: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(txt["content"], "大家好，这是周末游记！");

    // Bob tries download & save while allow_download == false -> 403 Forbidden
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!(
                    "/api/v1/shares/{share_id}/items/{video_item_id}/stream?download=true"
                ))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::FORBIDDEN);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri(format!("/api/v1/shares/{share_id}/save"))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from("{}"))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::FORBIDDEN);

    // 5. Alice enables allow_download -> Bob saves share to NAS uploads/圈子保存/...
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::PATCH)
                .uri(format!("/api/v1/shares/{share_id}"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"allow_download":true}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri(format!("/api/v1/shares/{share_id}/save"))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from("{}"))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let saved: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(saved["saved_count"], 2);
    assert!(saved["saved_dir"].as_str().unwrap().starts_with("uploads/圈子保存/"));

    // 6. Unauthenticated H5 browser access: HTML page + locked prompt + wrong code + right code + Range 206
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/s/{share_id}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let html = String::from_utf8(resp.into_body().collect().await.unwrap().to_bytes().to_vec())
        .unwrap();
    assert!(html.contains("迹忆磁匣"));

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/public/shares/{share_id}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let locked: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(locked["locked"], true);
    assert!(locked.get("items").is_none());

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/public/shares/{share_id}?code=0000"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::FORBIDDEN);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/public/shares/{share_id}?code=8866"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let pub_ok: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(pub_ok["items"].as_array().unwrap().len(), 2);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!(
                    "/api/v1/public/shares/{share_id}/items/{video_item_id}/stream?code=8866"
                ))
                .header(header::RANGE, "bytes=10-18")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::PARTIAL_CONTENT);
    let slice = resp.into_body().collect().await.unwrap().to_bytes();
    assert_eq!(&slice[..], b"VIDEODATA");

    // 7. Circle-only share is never exposed via public H5 API -> 404
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/shares")
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "title": "仅圈内文档",
                        "paths": ["uploads/周末游记/说明.txt"],
                        "visibility": "circle"
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::CREATED);
    let circle_only: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    let co_id = circle_only["id"].as_str().unwrap();
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/public/shares/{co_id}"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::NOT_FOUND);

    // 8. Revoking share immediately returns 410 Gone to both circle members and public browsers
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::PATCH)
                .uri(format!("/api/v1/shares/{share_id}"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"revoked":true}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/public/shares/{share_id}?code=8866"))
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::GONE);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/shares/{share_id}"))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::GONE);

    backend.stop().await;
    jiyi_task.abort();
    let _ = tokio::fs::remove_dir_all(&base).await;
}

#[tokio::test]
async fn nas_server_upload_integrity_orphan_cleanup_permissions_and_rate_limit_e2e() {
    // Mock Jiyi SSO with admin (alice) and non-admin member (bob)
    let mock_jiyi = Router::new()
        .route(
            "/api/v2/status",
            get(|| async { Json(json!({"version": 2, "instanceId": "SEC001"})) }),
        )
        .route(
            "/api/v2/me",
            get(|headers: HeaderMap| async move {
                let auth = headers
                    .get(header::AUTHORIZATION)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if auth == "Bearer tok_alice" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "name": "alice",
                            "admin": true,
                            "instanceId": "SEC001",
                            "accountId": "acc_alice"
                        })),
                    )
                } else if auth == "Bearer tok_bob" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "name": "bob",
                            "admin": false,
                            "instanceId": "SEC001",
                            "accountId": "acc_bob"
                        })),
                    )
                } else {
                    (StatusCode::UNAUTHORIZED, Json(json!({"detail": "未登录"})))
                }
            }),
        );

    let jiyi_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let jiyi_port = jiyi_listener.local_addr().unwrap().port();
    let jiyi_task = tokio::spawn(async move {
        let _ = axum::serve(jiyi_listener, mock_jiyi).await;
    });

    let base = std::env::temp_dir().join(format!(
        "jiyi_box_sec_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let cfg = ServerConfig {
        host: "127.0.0.1".to_string(),
        port: 0,
        data_dir: base.clone(),
        access_token: "fallback_sec_token".to_string(),
        token_generated: false,
        jiyi_auth_url: Some(format!("http://127.0.0.1:{jiyi_port}")),
        qbit: None,
        trust_proxy_headers: false,
        upload_ttl_secs: 3600,
    };

    // Pre-create an orphaned `.part` file before startup to verify boot sweep cleans it up.
    let tmp_dir = cfg.tmp_uploads_dir();
    std::fs::create_dir_all(&tmp_dir).unwrap();
    let boot_orphan = tmp_dir.join("boot_stray_orphan.part");
    std::fs::write(&boot_orphan, b"stale_data").unwrap();

    let runtime = build_server_runtime(&cfg).await.unwrap();
    let app = runtime.router.clone();
    assert!(!boot_orphan.exists(), "startup sweep should remove stray orphan .part file");

    // 1. Chunked upload integrity: incomplete upload must be rejected even though `.part` is pre-allocated!
    let payload_len = 65536 + 100;
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/uploads/init")
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "filename": "alice_secret.bin",
                        "target_dir": "uploads/alice_box",
                        "total_size": payload_len,
                        "chunk_size": 65536
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let init_json: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    let upload_id = init_json["upload_id"].as_str().unwrap().to_string();

    // Send only chunk 0 (chunk 1 missing), and first test wrong chunk size is rejected
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::PUT)
                .uri(format!("/api/v1/uploads/{upload_id}/chunks/0"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::from(vec![0xAAu8; 1024]))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);

    // Bob cannot hijack Alice's upload session -> 403 Forbidden
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::PUT)
                .uri(format!("/api/v1/uploads/{upload_id}/chunks/0"))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::from(vec![0xAAu8; 65536]))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::FORBIDDEN);

    // Alice writes chunk 0 properly, tries to complete while chunk 1 is still missing -> 400 Bad Request
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::PUT)
                .uri(format!("/api/v1/uploads/{upload_id}/chunks/0"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::from(vec![0xAAu8; 65536]))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri(format!("/api/v1/uploads/{upload_id}/complete"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::BAD_REQUEST);

    // Alice sends remaining chunk 1 and completes successfully
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::PUT)
                .uri(format!("/api/v1/uploads/{upload_id}/chunks/1"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::from(vec![0xBBu8; 100]))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri(format!("/api/v1/uploads/{upload_id}/complete"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    // 2. Expired upload session cleanup removes old sessions + .part while preserving fresh ones
    let stale_resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/uploads/init")
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "filename": "abandoned.bin",
                        "target_dir": "uploads/bob_box",
                        "total_size": 1024,
                        "chunk_size": 65536
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    let stale_id = serde_json::from_slice::<Value>(
        &stale_resp.into_body().collect().await.unwrap().to_bytes(),
    )
    .unwrap()["upload_id"]
        .as_str()
        .unwrap()
        .to_string();
    runtime
        .db
        .set_upload_session_created_at(&stale_id, 1)
        .unwrap();
    let stale_part = cfg.tmp_uploads_dir().join(format!("{stale_id}.part"));
    assert!(stale_part.exists());

    let fresh_resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/uploads/init")
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "filename": "bob_mine.txt",
                        "target_dir": "uploads/bob_box",
                        "total_size": 12,
                        "chunk_size": 65536
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    let fresh_id = serde_json::from_slice::<Value>(
        &fresh_resp.into_body().collect().await.unwrap().to_bytes(),
    )
    .unwrap()["upload_id"]
        .as_str()
        .unwrap()
        .to_string();

    let stats = runtime.uploads.cleanup_expired_uploads(3600, 0).await;
    assert_eq!(stats.expired_sessions, 1);
    assert!(!stale_part.exists());
    assert!(runtime.db.get_upload_session(&stale_id).unwrap().is_none());
    assert!(runtime.db.get_upload_session(&fresh_id).unwrap().is_some());

    // Bob finishes uploading his own file
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::PUT)
                .uri(format!("/api/v1/uploads/{fresh_id}/chunks/0"))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::from(b"hello_bob_ok".to_vec()))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri(format!("/api/v1/uploads/{fresh_id}/complete"))
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);

    // 3. Multi-user delete permissions: Bob cannot delete Alice's file/folder or shared downloads/,
    //    but CAN delete his own uploaded file/folder.
    let shared_dl = cfg.downloads_dir().join("public_movie.mp4");
    std::fs::write(&shared_dl, b"shared_video").unwrap();

    for forbidden_path in [
        "uploads/alice_box/alice_secret.bin",
        "uploads/alice_box",
        "downloads/public_movie.mp4",
    ] {
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(Method::DELETE)
                    .uri("/api/v1/nas/files")
                    .header(header::AUTHORIZATION, "Bearer tok_bob")
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(json!({"paths": [forbidden_path]}).to_string()))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(
            resp.status(),
            StatusCode::FORBIDDEN,
            "Bob must not be allowed to delete {forbidden_path}"
        );
    }

    // Bob CAN delete his own folder uploads/bob_box
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::DELETE)
                .uri("/api/v1/nas/files")
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"paths":["uploads/bob_box"]}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    assert!(!cfg.uploads_dir().join("bob_box").exists());

    // 4. Rate limit cannot be bypassed via spoofed X-Forwarded-For when trust_proxy_headers=false
    let create_share = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/shares")
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "title": "加密测试包",
                        "paths": ["uploads/alice_box/alice_secret.bin"],
                        "visibility": "link",
                        "passcode": "9988"
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(create_share.status(), StatusCode::CREATED);
    let share_id = serde_json::from_slice::<Value>(
        &create_share.into_body().collect().await.unwrap().to_bytes(),
    )
    .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_string();

    for attempt in 1..=15 {
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!("/api/v1/public/shares/{share_id}?code=0000"))
                    .header("x-forwarded-for", format!("10.20.30.{attempt}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(resp.status(), StatusCode::FORBIDDEN);
    }

    // 16th attempt with yet another spoofed X-Forwarded-For MUST still hit 429 Too Many Requests
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/public/shares/{share_id}?code=9988"))
                .header("x-forwarded-for", "203.0.113.99")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::TOO_MANY_REQUESTS);

    runtime.backend.stop().await;
    jiyi_task.abort();
    let _ = tokio::fs::remove_dir_all(&base).await;
}

#[tokio::test]
async fn nas_server_private_vault_default_upload_strict_isolation_and_selective_share_e2e() {
    let mock_jiyi = Router::new()
        .route(
            "/api/v2/status",
            get(|| async { Json(json!({"version": 2, "instanceId": "PRIV01"})) }),
        )
        .route(
            "/api/v2/me",
            get(|headers: HeaderMap| async move {
                let auth = headers
                    .get(header::AUTHORIZATION)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if auth == "Bearer tok_alice" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "name": "alice",
                            "admin": true,
                            "instanceId": "PRIV01",
                            "accountId": "acc_alice"
                        })),
                    )
                } else if auth == "Bearer tok_bob" {
                    (
                        StatusCode::OK,
                        Json(json!({
                            "name": "bob",
                            "admin": false,
                            "instanceId": "PRIV01",
                            "accountId": "acc_bob"
                        })),
                    )
                } else {
                    (StatusCode::UNAUTHORIZED, Json(json!({"detail": "未登录"})))
                }
            }),
        );

    let jiyi_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let jiyi_port = jiyi_listener.local_addr().unwrap().port();
    let jiyi_task = tokio::spawn(async move {
        let _ = axum::serve(jiyi_listener, mock_jiyi).await;
    });

    let base = std::env::temp_dir().join(format!(
        "jiyi_box_priv_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let cfg = ServerConfig {
        host: "127.0.0.1".to_string(),
        port: 0,
        data_dir: base.clone(),
        access_token: "fallback_priv_token".to_string(),
        token_generated: false,
        jiyi_auth_url: Some(format!("http://127.0.0.1:{jiyi_port}")),
        qbit: None,
        trust_proxy_headers: false,
        upload_ttl_secs: DEFAULT_UPLOAD_TTL_SECS,
    };
    let runtime = build_server_runtime(&cfg).await.unwrap();
    let app = runtime.router.clone();

    // Helper closure-style upload omitting target_dir -> MUST default to `private`
    async fn upload_default(app: &Router, token: &str, filename: &str, data: &[u8]) -> Value {
        let init = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(Method::POST)
                    .uri("/api/v1/uploads/init")
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .header(header::CONTENT_TYPE, "application/json")
                    .body(Body::from(
                        json!({
                            "filename": filename,
                            "total_size": data.len(),
                            "chunk_size": 65536
                        })
                        .to_string(),
                    ))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(init.status(), StatusCode::OK);
        let init_json: Value =
            serde_json::from_slice(&init.into_body().collect().await.unwrap().to_bytes()).unwrap();
        assert_eq!(init_json["target_dir"], "private");
        let upload_id = init_json["upload_id"].as_str().unwrap();

        let put = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(Method::PUT)
                    .uri(format!("/api/v1/uploads/{upload_id}/chunks/0"))
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .body(Body::from(data.to_vec()))
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(put.status(), StatusCode::OK);

        let done = app
            .clone()
            .oneshot(
                Request::builder()
                    .method(Method::POST)
                    .uri(format!("/api/v1/uploads/{upload_id}/complete"))
                    .header(header::AUTHORIZATION, format!("Bearer {token}"))
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(done.status(), StatusCode::OK);
        serde_json::from_slice(&done.into_body().collect().await.unwrap().to_bytes()).unwrap()
    }

    // 1. Bob uploads two files (photo.jpg + diary.txt) without target_dir -> both land in private/
    let bob_photo = upload_default(&app, "tok_bob", "photo.jpg", b"BOB_PRIVATE_JPG_DATA").await;
    assert_eq!(bob_photo["asset"]["rel_path"], "private/photo.jpg");
    let bob_diary = upload_default(&app, "tok_bob", "diary.txt", b"BOB_SECRET_DIARY").await;
    assert_eq!(bob_diary["asset"]["rel_path"], "private/diary.txt");

    // 2. Even admin Alice CANNOT list or stream Bob's private files (including direct owner_dir guesses!)
    let alice_list = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/nas/files?path=private")
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(alice_list.status(), StatusCode::OK);
    let alice_list_json: Value =
        serde_json::from_slice(&alice_list.into_body().collect().await.unwrap().to_bytes())
            .unwrap();
    assert_eq!(alice_list_json["entries"].as_array().unwrap().len(), 0);

    for probe_path in ["private/photo.jpg", "private/u_acc_bob/photo.jpg", "private/diary.txt"] {
        let resp = app
            .clone()
            .oneshot(
                Request::builder()
                    .uri(format!("/api/v1/nas/stream?path={probe_path}"))
                    .header(header::AUTHORIZATION, "Bearer tok_alice")
                    .body(Body::empty())
                    .unwrap(),
            )
            .await
            .unwrap();
        assert_eq!(
            resp.status(),
            StatusCode::NOT_FOUND,
            "Admin Alice must NOT read Bob's private file via {probe_path}"
        );
    }

    // 3. Alice uploads her own file with the exact same name `photo.jpg` -> zero collision & distinct content!
    let alice_photo = upload_default(&app, "tok_alice", "photo.jpg", b"ALICE_OWN_JPG").await;
    assert_eq!(alice_photo["asset"]["rel_path"], "private/photo.jpg");

    let alice_stream = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/nas/stream?path=private/photo.jpg")
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(alice_stream.status(), StatusCode::OK);
    assert_eq!(
        &alice_stream.into_body().collect().await.unwrap().to_bytes()[..],
        b"ALICE_OWN_JPG"
    );

    // 4. Bob explicitly shares ONLY `private/photo.jpg` to the circle -> Alice can stream THAT item,
    //    while Bob's `private/diary.txt` remains completely private.
    let share_resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/shares")
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({
                        "title": "Bob 精选照片",
                        "paths": ["private/photo.jpg"],
                        "visibility": "both"
                    })
                    .to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(share_resp.status(), StatusCode::CREATED);
    let share_json: Value =
        serde_json::from_slice(&share_resp.into_body().collect().await.unwrap().to_bytes())
            .unwrap();
    let share_id = share_json["id"].as_str().unwrap();
    let item_id = share_json["items"][0]["id"].as_i64().unwrap();

    let alice_shared_stream = app
        .clone()
        .oneshot(
            Request::builder()
                .uri(format!("/api/v1/shares/{share_id}/items/{item_id}/stream"))
                .header(header::AUTHORIZATION, "Bearer tok_alice")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(alice_shared_stream.status(), StatusCode::OK);
    assert_eq!(
        &alice_shared_stream.into_body().collect().await.unwrap().to_bytes()[..],
        b"BOB_PRIVATE_JPG_DATA"
    );

    // 5. Bob can delete his own private diary cleanly
    let del = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::DELETE)
                .uri("/api/v1/nas/files")
                .header(header::AUTHORIZATION, "Bearer tok_bob")
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(r#"{"paths":["private/diary.txt"]}"#))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(del.status(), StatusCode::OK);

    runtime.backend.stop().await;
    jiyi_task.abort();
    let _ = tokio::fs::remove_dir_all(&base).await;
}

#[tokio::test]
async fn nas_server_qbittorrent_v52_cookie_and_csrf_e2e() {
    // Simulates qBittorrent 5.2+:
    // 1. Strict CSRF check requiring Origin + Referer headers matching the target origin.
    // 2. `/api/v2/auth/login` returns HTTP 204 No Content with Base64-padded `QBT_SID_8085=...==`.
    // 3. Verifies `setPreferences` disables WebUI IP banning (`web_ui_max_auth_fail_count: 0`).
    let added = Arc::new(Mutex::new(false));
    let prefs_disabled_ban = Arc::new(Mutex::new(false));
    let demo_hash = "abcdef0123456789abcdef0123456789abcdef01";

    let prefs_flag = prefs_disabled_ban.clone();
    let mock_qbit = Router::new()
        .route(
            "/api/v2/auth/login",
            post(|headers: HeaderMap| async move {
                let origin = headers
                    .get(header::ORIGIN)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                let referer = headers
                    .get(header::REFERER)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if !origin.starts_with("http://127.0.0.1:") || !referer.ends_with('/') {
                    return (StatusCode::FORBIDDEN, HeaderMap::new(), "Forbidden");
                }
                let mut h = HeaderMap::new();
                h.insert(
                    header::SET_COOKIE,
                    HeaderValue::from_static("QBT_SID_8085=mock_v52_sid_xyz==; HttpOnly; Path=/"),
                );
                (StatusCode::NO_CONTENT, h, "")
            }),
        )
        .route(
            "/api/v2/app/version",
            get(|headers: HeaderMap| async move {
                let cookie = headers
                    .get(header::COOKIE)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if !cookie.contains("QBT_SID_8085=mock_v52_sid_xyz==") {
                    return (StatusCode::FORBIDDEN, "Forbidden");
                }
                (StatusCode::OK, "v5.2.0")
            }),
        )
        .route(
            "/api/v2/app/setPreferences",
            post(move |headers: HeaderMap, body: String| {
                let prefs_flag = prefs_flag.clone();
                async move {
                    let cookie = headers
                        .get(header::COOKIE)
                        .and_then(|v| v.to_str().ok())
                        .unwrap_or("");
                    if !cookie.contains("QBT_SID_8085=mock_v52_sid_xyz==") {
                        return (StatusCode::FORBIDDEN, "Forbidden");
                    }
                    if body.contains("web_ui_max_auth_fail_count")
                        && body.contains("web_ui_ban_duration")
                    {
                        *prefs_flag.lock().unwrap() = true;
                    }
                    (StatusCode::OK, "")
                }
            }),
        )
        .route(
            "/api/v2/torrents/add",
            post(|State(s): State<Arc<Mutex<bool>>>, headers: HeaderMap| async move {
                let cookie = headers
                    .get(header::COOKIE)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                let origin = headers
                    .get(header::ORIGIN)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if !cookie.contains("QBT_SID_8085=mock_v52_sid_xyz==") || origin.is_empty() {
                    return (StatusCode::FORBIDDEN, "Forbidden");
                }
                *s.lock().unwrap() = true;
                (StatusCode::OK, "Ok.")
            }),
        )
        .route(
            "/api/v2/torrents/addTrackers",
            post(|| async { (StatusCode::OK, "") }),
        )
        .route(
            "/api/v2/torrents/info",
            get(move |State(s): State<Arc<Mutex<bool>>>, headers: HeaderMap| async move {
                let cookie = headers
                    .get(header::COOKIE)
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("");
                if !cookie.contains("QBT_SID_8085=mock_v52_sid_xyz==") {
                    return (StatusCode::FORBIDDEN, Json(json!([])));
                }
                if !*s.lock().unwrap() {
                    return (StatusCode::OK, Json(json!([])));
                }
                (
                    StatusCode::OK,
                    Json(json!([{
                        "hash": demo_hash,
                        "name": "Qbit52Movie",
                        "state": "downloading",
                        "progress": 0.25,
                        "size": 2000,
                        "completed": 500,
                        "save_path": "/downloads",
                        "content_path": "/downloads/Qbit52Movie"
                    }])),
                )
            }),
        )
        .route(
            "/api/v2/torrents/files",
            get(|| async { Json(json!([])) }),
        )
        .with_state(added.clone());

    let qb_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let qb_port = qb_listener.local_addr().unwrap().port();
    let qb_task = tokio::spawn(async move {
        let _ = axum::serve(qb_listener, mock_qbit).await;
    });

    let base = std::env::temp_dir().join(format!(
        "jiyi_box_qbit52_e2e_{}",
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap()
            .as_millis()
    ));
    let token = "qbit52_tok";
    let cfg = ServerConfig {
        host: "127.0.0.1".to_string(),
        port: 0,
        data_dir: base.clone(),
        access_token: token.to_string(),
        token_generated: false,
        jiyi_auth_url: None,
        qbit: Some(QbitConfig {
            url: format!("http://127.0.0.1:{qb_port}"),
            username: "admin".to_string(),
            password: "jiyibox123".to_string(),
            download_path: Some("/downloads".to_string()),
        }),
        trust_proxy_headers: false,
        upload_ttl_secs: DEFAULT_UPLOAD_TTL_SECS,
    };
    let (app, backend) = build_server_router(&cfg).await.unwrap();

    // Health negotiates login with Origin/Referer and parses QBT_SID_8085 cookie from HTTP 204
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .uri("/api/v1/health")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    let health: Value =
        serde_json::from_slice(&resp.into_body().collect().await.unwrap().to_bytes()).unwrap();
    assert_eq!(health["qbit_version"], "v5.2.0");
    assert!(*prefs_disabled_ban.lock().unwrap());

    // Adding magnet succeeds with cached QBT_SID_8085 cookie
    let resp = app
        .clone()
        .oneshot(
            Request::builder()
                .method(Method::POST)
                .uri("/api/v1/torrents")
                .header(header::AUTHORIZATION, format!("Bearer {token}"))
                .header(header::CONTENT_TYPE, "application/json")
                .body(Body::from(
                    json!({ "magnet": format!("magnet:?xt=urn:btih:{demo_hash}") }).to_string(),
                ))
                .unwrap(),
        )
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
    assert!(*added.lock().unwrap());

    backend.stop().await;
    qb_task.abort();
    let _ = tokio::fs::remove_dir_all(&base).await;
}
