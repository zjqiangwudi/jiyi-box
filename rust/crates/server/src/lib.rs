pub mod auth;
pub mod config;
pub mod db;
pub mod qbit;
pub mod shares;
pub mod storage;
pub mod uploads;

use std::{
    io::SeekFrom,
    net::SocketAddr,
    path::{Path as FsPath, PathBuf},
    sync::Arc,
};

use anyhow::{Context, Result};
use axum::{
    Extension, Json, Router,
    body::Body,
    extract::{ConnectInfo, DefaultBodyLimit, FromRequestParts, Path, Query, State},
    http::{HeaderMap, HeaderValue, StatusCode, header, request::Parts},
    middleware,
    response::{Html, IntoResponse, Response},
    routing::{delete, get, post, put},
};
use bytes::Bytes;
use jiyi_box_core::engine::MagnetEngine;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncSeekExt};
use tokio_util::io::ReaderStream;
use tower_http::cors::CorsLayer;

use crate::{
    auth::{
        AuthService, AuthUser, CallerToken, JiyiLoginPayload, JiyiRegisterPayload, require_auth,
    },
    config::ServerConfig,
    db::Database,
    qbit::QbitBackend,
    shares::{
        CreateShareRequest, SaveShareRequest, ShareAccessError, ShareService, UpdateShareRequest,
        WEB_SHARE_HTML,
    },
    storage::{NasStorage, guess_mime},
    uploads::{InitUploadRequest, UploadError, UploadManager},
};

#[derive(Clone)]
pub enum DownloadBackend {
    Builtin(Arc<MagnetEngine>),
    Qbit(QbitBackend),
}

impl DownloadBackend {
    pub fn name(&self) -> &'static str {
        match self {
            DownloadBackend::Builtin(_) => "builtin",
            DownloadBackend::Qbit(_) => "qbittorrent",
        }
    }

    pub async fn stop(&self) {
        if let DownloadBackend::Builtin(engine) = self {
            engine.stop().await;
        }
    }
}

#[derive(Clone)]
pub struct NasAppState {
    pub backend: DownloadBackend,
    pub db: Database,
    pub storage: NasStorage,
    pub uploads: UploadManager,
    pub shares: ShareService,
    pub auth: AuthService,
    pub trust_proxy_headers: bool,
}

pub struct ServerRuntime {
    pub router: Router,
    pub backend: DownloadBackend,
    pub uploads: UploadManager,
    pub db: Database,
}

struct ServerError {
    status: StatusCode,
    message: String,
}

impl ServerError {
    fn bad_request(msg: impl Into<String>) -> Self {
        Self {
            status: StatusCode::BAD_REQUEST,
            message: msg.into(),
        }
    }

    fn unauthorized(msg: impl Into<String>) -> Self {
        Self {
            status: StatusCode::UNAUTHORIZED,
            message: msg.into(),
        }
    }

    fn forbidden(msg: impl Into<String>) -> Self {
        Self {
            status: StatusCode::FORBIDDEN,
            message: msg.into(),
        }
    }

    fn not_found(msg: impl Into<String>) -> Self {
        Self {
            status: StatusCode::NOT_FOUND,
            message: msg.into(),
        }
    }

    fn internal(msg: impl Into<String>) -> Self {
        Self {
            status: StatusCode::INTERNAL_SERVER_ERROR,
            message: msg.into(),
        }
    }
}

impl From<UploadError> for ServerError {
    fn from(err: UploadError) -> Self {
        match err {
            UploadError::BadRequest(msg) => ServerError::bad_request(msg),
            UploadError::Forbidden(msg) => ServerError::forbidden(msg),
            UploadError::NotFound(msg) => ServerError::not_found(msg),
            UploadError::Internal(msg) => ServerError::internal(msg),
        }
    }
}

impl IntoResponse for ServerError {
    fn into_response(self) -> Response {
        #[derive(Serialize)]
        struct Body {
            error: String,
        }
        (self.status, Json(Body { error: self.message })).into_response()
    }
}

pub async fn build_server_router(cfg: &ServerConfig) -> Result<(Router, DownloadBackend)> {
    let runtime = build_server_runtime(cfg).await?;
    Ok((runtime.router, runtime.backend))
}

pub async fn build_server_runtime(cfg: &ServerConfig) -> Result<ServerRuntime> {
    let storage = NasStorage::new(
        cfg.downloads_dir(),
        cfg.uploads_dir(),
        cfg.private_dir(),
        cfg.tmp_uploads_dir(),
    )
    .context("初始化 NAS 存储目录失败")?;
    let db = Database::open(&cfg.db_path())?;
    let uploads = UploadManager::new(db.clone(), storage.clone());
    // Sweep any expired upload sessions or orphaned `.part` files left over from prior crashes.
    uploads.cleanup_expired_uploads(cfg.upload_ttl_secs, 0).await;

    let shares = ShareService::new(db.clone(), storage.clone());
    let auth = AuthService::new(cfg.access_token.clone(), cfg.jiyi_auth_url.clone());

    let backend = if let Some(qbit_cfg) = cfg.qbit.clone() {
        DownloadBackend::Qbit(QbitBackend::new(
            qbit_cfg,
            storage.downloads_dir().clone(),
            db.clone(),
        ))
    } else {
        let engine = Arc::new(
            MagnetEngine::new(cfg.downloads_dir(), cfg.state_dir())
                .await
                .context("初始化 NAS 内置磁力引擎失败")?,
        );
        DownloadBackend::Builtin(engine)
    };

    let state = NasAppState {
        backend: backend.clone(),
        db: db.clone(),
        storage,
        uploads: uploads.clone(),
        shares,
        auth: auth.clone(),
        trust_proxy_headers: cfg.trust_proxy_headers,
    };

    let mut nas_routes = Router::new()
        .route("/api/v1/health", get(nas_health))
        .route("/api/v1/auth/login", post(auth_login))
        .route("/api/v1/auth/register", post(auth_register))
        .route("/api/v1/auth/me", get(auth_me))
        .route("/api/v1/auth/invites", post(auth_create_invite))
        .route("/api/v1/nas/files", get(list_nas_files).delete(delete_nas_files))
        .route("/api/v1/nas/mkdir", post(create_nas_dir))
        .route("/api/v1/nas/stream", get(stream_nas_file))
        .route("/api/v1/nas/text", get(read_nas_text))
        .route("/api/v1/uploads/init", post(init_upload))
        .route(
            "/api/v1/uploads/{id}/chunks/{index}",
            put(upload_chunk).layer(DefaultBodyLimit::max(32 * 1024 * 1024)),
        )
        .route("/api/v1/uploads/{id}/complete", post(complete_upload))
        .route("/api/v1/uploads/{id}", delete(abort_upload))
        // Circle & custom share routes (authenticated)
        .route("/api/v1/circle/feed", get(list_circle_feed))
        .route("/api/v1/shares", post(create_share_handler))
        .route(
            "/api/v1/shares/{id}",
            get(get_share_handler)
                .patch(update_share_handler)
                .delete(delete_share_handler),
        )
        .route("/api/v1/shares/{id}/save", post(save_share_handler))
        .route(
            "/api/v1/shares/{id}/items/{item_id}/stream",
            get(stream_share_item_handler),
        )
        .route(
            "/api/v1/shares/{id}/items/{item_id}/text",
            get(read_share_item_text_handler),
        )
        // Public H5 share routes (unauthenticated; passcode & visibility enforced in ShareService)
        .route("/s/{id}", get(serve_web_share_page))
        .route("/api/v1/public/shares/{id}", get(get_public_share_handler))
        .route(
            "/api/v1/public/shares/{id}/items/{item_id}/stream",
            get(stream_public_share_item_handler),
        )
        .route(
            "/api/v1/public/shares/{id}/items/{item_id}/text",
            get(read_public_share_item_text_handler),
        );

    nas_routes = nas_routes
        .route(
            "/api/v1/torrents",
            get(list_torrents_handler).post(add_torrent_handler),
        )
        .route(
            "/api/v1/torrents/{id}",
            get(get_torrent_detail_handler).delete(delete_torrent_handler),
        )
        .route("/api/v1/torrents/{id}/pause", post(pause_torrent_handler))
        .route("/api/v1/torrents/{id}/resume", post(resume_torrent_handler))
        .route(
            "/api/v1/torrents/{id}/reannounce",
            post(reannounce_torrent_handler),
        );

    if matches!(backend, DownloadBackend::Qbit(_)) {
        nas_routes = nas_routes
            .route("/api/v1/magnets/inspect", post(qbit_inspect_magnet))
            .route(
                "/api/v1/torrents/{id}/files/{file_id}/stream",
                get(qbit_stream_torrent_file),
            );
    }

    let app_router = match &backend {
        DownloadBackend::Builtin(engine) => {
            let core_routes = jiyi_box_core::http::build_router(engine.clone());
            nas_routes.with_state(state).fallback_service(core_routes)
        }
        DownloadBackend::Qbit(_) => nas_routes.with_state(state),
    };

    let router = app_router
        .layer(middleware::from_fn_with_state(auth, require_auth))
        .layer(CorsLayer::permissive());

    Ok(ServerRuntime {
        router,
        backend,
        uploads,
        db,
    })
}

async fn nas_health(State(state): State<NasAppState>) -> impl IntoResponse {
    #[derive(Serialize)]
    struct NasHealthBody {
        ok: bool,
        mode: &'static str,
        version: &'static str,
        auth_required: bool,
        auth_mode: &'static str,
        jiyi_auth_url: Option<String>,
        jiyi_instance_id: Option<String>,
        download_backend: &'static str,
        qbit_version: Option<String>,
        download_dir: String,
        upload_dir: String,
    }
    let jiyi_instance_id = state.auth.fetch_jiyi_instance_id().await;
    let qbit_version = match &state.backend {
        DownloadBackend::Qbit(qb) => qb.fetch_version().await,
        DownloadBackend::Builtin(_) => None,
    };
    Json(NasHealthBody {
        ok: true,
        mode: "nas",
        version: env!("CARGO_PKG_VERSION"),
        auth_required: true,
        auth_mode: if state.auth.is_jiyi_mode() {
            "jiyi"
        } else {
            "token"
        },
        jiyi_auth_url: state.auth.jiyi_url().map(ToOwned::to_owned),
        jiyi_instance_id,
        download_backend: state.backend.name(),
        qbit_version,
        download_dir: state.storage.downloads_dir().to_string_lossy().into_owned(),
        upload_dir: state.storage.uploads_dir().to_string_lossy().into_owned(),
    })
}

async fn auth_login(
    State(state): State<NasAppState>,
    Json(req): Json<JiyiLoginPayload>,
) -> Result<impl IntoResponse, ServerError> {
    let (status, resp) = state
        .auth
        .login_via_jiyi(req)
        .await
        .map_err(|e| ServerError::unauthorized(format!("{e:#}")))?;
    Ok((status, Json(resp)))
}

async fn auth_register(
    State(state): State<NasAppState>,
    Json(req): Json<JiyiRegisterPayload>,
) -> Result<impl IntoResponse, ServerError> {
    let (status, resp) = state
        .auth
        .register_via_jiyi(req)
        .await
        .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
    Ok((status, Json(resp)))
}

async fn auth_me(Extension(user): Extension<AuthUser>) -> impl IntoResponse {
    Json(user)
}

async fn auth_create_invite(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Extension(token): Extension<CallerToken>,
) -> Result<impl IntoResponse, ServerError> {
    if !user.admin {
        return Err(ServerError {
            status: StatusCode::FORBIDDEN,
            message: "只有小圈子管理员可以生成邀请码".to_string(),
        });
    }
    let invite = state
        .auth
        .create_invite_via_jiyi(&token.0)
        .await
        .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
    Ok(Json(invite))
}

// ---------------------------------------------------------------------------
// Unified magnet & torrent routes (enforces creator/admin permissions across both backends)
// ---------------------------------------------------------------------------

fn require_qbit(state: &NasAppState) -> Result<&QbitBackend, ServerError> {
    match &state.backend {
        DownloadBackend::Qbit(qb) => Ok(qb),
        DownloadBackend::Builtin(_) => Err(ServerError::internal("当前未启用 qBittorrent 后端")),
    }
}

fn resolve_torrent_info_hash(state: &NasAppState, id: usize) -> Result<Option<String>, ServerError> {
    match &state.backend {
        DownloadBackend::Qbit(_) => state
            .db
            .get_qbit_hash_by_id(id)
            .map_err(|e| ServerError::internal(format!("查询任务映射失败: {e:#}"))),
        DownloadBackend::Builtin(engine) => Ok(engine
            .get_torrent_detail(id)
            .ok()
            .map(|d| d.summary.info_hash)),
    }
}

fn ensure_torrent_manage_perm(
    state: &NasAppState,
    user: &AuthUser,
    id: usize,
    require_explicit_owner_when_untracked: bool,
) -> Result<Option<String>, ServerError> {
    let hash = resolve_torrent_info_hash(state, id)?;
    if user.admin {
        return Ok(hash);
    }
    let Some(ref h) = hash else {
        return Err(ServerError::not_found("未找到对应的离线下载任务"));
    };
    let owner = state
        .db
        .get_torrent_owner(h)
        .map_err(|e| ServerError::internal(format!("查询任务权限失败: {e:#}")))?;
    match owner {
        Some(ref o) if o == &user.account_id => Ok(hash),
        Some(_) => Err(ServerError::forbidden(
            "只有任务创建者或管理员可以操作或删除该离线任务",
        )),
        None if require_explicit_owner_when_untracked => Err(ServerError::forbidden(
            "该离线任务未记录归属成员，仅管理员可删除",
        )),
        None => Ok(hash),
    }
}

#[derive(Deserialize)]
struct InspectReq {
    magnet: String,
}

async fn qbit_inspect_magnet(
    State(state): State<NasAppState>,
    Json(req): Json<InspectReq>,
) -> Result<impl IntoResponse, ServerError> {
    let qb = require_qbit(&state)?;
    let res = qb
        .inspect_magnet(&req.magnet)
        .await
        .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
    Ok(Json(res))
}

#[derive(Deserialize)]
struct AddTorrentReq {
    magnet: String,
    #[serde(default)]
    only_files: Option<Vec<usize>>,
    #[serde(default)]
    output_folder: Option<String>,
}

async fn add_torrent_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Json(req): Json<AddTorrentReq>,
) -> Result<impl IntoResponse, ServerError> {
    let summary = match &state.backend {
        DownloadBackend::Qbit(qb) => qb
            .add_torrent(&req.magnet, req.only_files)
            .await
            .map_err(|e| ServerError::bad_request(format!("{e:#}")))?,
        DownloadBackend::Builtin(engine) => engine
            .add_torrent(&req.magnet, req.only_files, req.output_folder)
            .await
            .map_err(|e| ServerError::bad_request(format!("{e:#}")))?,
    };
    let _ = state
        .db
        .set_torrent_owner_if_absent(&summary.info_hash, &user.account_id);
    Ok(Json(summary))
}

async fn list_torrents_handler(
    State(state): State<NasAppState>,
) -> Result<impl IntoResponse, ServerError> {
    let torrents = match &state.backend {
        DownloadBackend::Qbit(qb) => qb
            .list_torrents()
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
        DownloadBackend::Builtin(engine) => engine.list_torrents(),
    };
    Ok(Json(serde_json::json!({ "torrents": torrents })))
}

async fn get_torrent_detail_handler(
    State(state): State<NasAppState>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ServerError> {
    let detail = match &state.backend {
        DownloadBackend::Qbit(qb) => qb
            .get_torrent_detail(id)
            .await
            .map_err(|e| ServerError::bad_request(format!("{e:#}")))?,
        DownloadBackend::Builtin(engine) => engine
            .get_torrent_detail(id)
            .map_err(|e| ServerError::bad_request(format!("{e:#}")))?,
    };
    Ok(Json(detail))
}

async fn pause_torrent_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ServerError> {
    ensure_torrent_manage_perm(&state, &user, id, false)?;
    match &state.backend {
        DownloadBackend::Qbit(qb) => qb
            .pause_torrent(id)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
        DownloadBackend::Builtin(engine) => engine
            .pause_torrent(id)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
    }
    Ok(Json(serde_json::json!({ "ok": true })))
}

async fn resume_torrent_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ServerError> {
    ensure_torrent_manage_perm(&state, &user, id, false)?;
    match &state.backend {
        DownloadBackend::Qbit(qb) => qb
            .resume_torrent(id)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
        DownloadBackend::Builtin(engine) => engine
            .resume_torrent(id)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
    }
    Ok(Json(serde_json::json!({ "ok": true })))
}

async fn reannounce_torrent_handler(
    State(state): State<NasAppState>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ServerError> {
    match &state.backend {
        DownloadBackend::Qbit(qb) => qb
            .reannounce_torrent(id)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
        DownloadBackend::Builtin(engine) => engine
            .reannounce_torrent(id)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
    }
    Ok(Json(serde_json::json!({ "ok": true })))
}

#[derive(Deserialize)]
struct DeleteTorrentQuery {
    #[serde(default)]
    delete_files: bool,
}

async fn delete_torrent_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<usize>,
    Query(q): Query<DeleteTorrentQuery>,
) -> Result<impl IntoResponse, ServerError> {
    let hash = ensure_torrent_manage_perm(&state, &user, id, true)?;
    match &state.backend {
        DownloadBackend::Qbit(qb) => qb
            .delete_torrent(id, q.delete_files)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
        DownloadBackend::Builtin(engine) => engine
            .delete_torrent(id, q.delete_files)
            .await
            .map_err(|e| ServerError::internal(format!("{e:#}")))?,
    }
    if let Some(h) = hash {
        let _ = state.db.delete_torrent_owner(&h);
    }
    Ok(Json(serde_json::json!({ "ok": true })))
}

async fn qbit_stream_torrent_file(
    State(state): State<NasAppState>,
    Path((id, file_id)): Path<(usize, usize)>,
    headers: HeaderMap,
) -> Result<Response, ServerError> {
    let qb = require_qbit(&state)?;
    let abs_path = qb
        .resolve_file_disk_path(id, file_id)
        .await
        .map_err(|e| ServerError::not_found(format!("{e:#}")))?;
    serve_disk_file_range(abs_path, false, headers).await
}

// ---------------------------------------------------------------------------
// NAS virtual file space & chunked upload routes
// ---------------------------------------------------------------------------

#[derive(Deserialize)]
struct PathQuery {
    #[serde(default)]
    path: String,
}

async fn list_nas_files(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Query(q): Query<PathQuery>,
) -> Result<impl IntoResponse, ServerError> {
    let storage = state.storage.clone();
    let rel = q.path;
    let account_id = user.account_id;
    let list = tokio::task::spawn_blocking(move || storage.list_dir(&rel, &account_id))
        .await
        .map_err(|e| ServerError::internal(format!("列出目录任务失败: {e}")))?
        .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
    Ok(Json(list))
}

#[derive(Deserialize)]
struct MkdirRequest {
    path: String,
}

async fn create_nas_dir(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Json(req): Json<MkdirRequest>,
) -> Result<impl IntoResponse, ServerError> {
    let norm = state
        .storage
        .create_dir(&req.path, &user.account_id)
        .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
    Ok(Json(serde_json::json!({ "ok": true, "path": norm })))
}

#[derive(Deserialize)]
struct BatchDeleteRequest {
    paths: Vec<String>,
}

async fn delete_nas_files(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Json(req): Json<BatchDeleteRequest>,
) -> Result<impl IntoResponse, ServerError> {
    let storage = state.storage.clone();
    let db = state.db.clone();
    let paths = req.paths;

    let (ok, failed, deleted) = tokio::task::spawn_blocking(move || -> Result<_, ServerError> {
        verify_delete_permissions(&storage, &db, &user, &paths)?;
        let res = storage.delete_paths(&paths, &user.account_id);
        for rel in &res.2 {
            let _ = db.delete_assets_by_prefix(rel);
        }
        Ok(res)
    })
    .await
    .map_err(|e| ServerError::internal(format!("删除任务失败: {e}")))??;

    let _ = deleted;

    Ok(Json(serde_json::json!({
        "ok": true,
        "deleted": ok,
        "failed": failed
    })))
}

fn verify_delete_permissions(
    storage: &NasStorage,
    db: &Database,
    user: &AuthUser,
    raw_paths: &[String],
) -> Result<(), ServerError> {
    for raw in raw_paths {
        let resolved = storage
            .resolve_user_path(raw, &user.account_id)
            .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
        if resolved.is_top_root {
            return Err(ServerError::forbidden("不允许删除根目录"));
        }
        // Inside `private/`, paths are strictly jailed to the caller's own directory, so any owner can manage them.
        if resolved.is_private || user.admin {
            continue;
        }
        let norm = &resolved.canonical_rel;
        if db
            .has_foreign_owner_under_path(norm, &user.account_id)
            .map_err(|e| ServerError::internal(format!("校验文件归属失败: {e:#}")))?
        {
            return Err(ServerError::forbidden(
                "无权删除其他成员上传或分享的文件，请联系管理员",
            ));
        }
        if norm == "downloads" || norm.starts_with("downloads/") {
            let owner = db
                .get_asset_owner(norm)
                .map_err(|e| ServerError::internal(format!("校验文件归属失败: {e:#}")))?;
            if owner.as_deref() != Some(user.account_id.as_str()) {
                return Err(ServerError::forbidden(
                    "普通成员无权直接删除公共离线下载目录中的文件，请联系管理员",
                ));
            }
        }
        if resolved.abs_path.is_file() {
            let owner = db
                .get_asset_owner(norm)
                .map_err(|e| ServerError::internal(format!("校验文件归属失败: {e:#}")))?;
            if owner.as_deref() != Some(user.account_id.as_str()) {
                return Err(ServerError::forbidden(
                    "只能删除自己上传或转存的文件，请联系管理员",
                ));
            }
        } else if resolved.abs_path.is_dir() {
            let owned = db
                .list_owned_asset_paths_under(norm, &user.account_id)
                .map_err(|e| ServerError::internal(format!("校验目录归属失败: {e:#}")))?;
            if dir_contains_unowned_file(&resolved.abs_path, norm, &owned) {
                return Err(ServerError::forbidden(
                    "该目录包含非本人上传的文件，无法删除",
                ));
            }
        }
    }
    Ok(())
}

fn dir_contains_unowned_file(
    abs_dir: &FsPath,
    rel_dir: &str,
    owned_paths: &std::collections::HashSet<String>,
) -> bool {
    let Ok(rd) = std::fs::read_dir(abs_dir) else {
        return true;
    };
    for entry in rd.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        let child_abs = entry.path();
        let child_rel = format!("{rel_dir}/{name}");
        let Ok(meta) = std::fs::metadata(&child_abs) else {
            return true;
        };
        if meta.is_dir() {
            if dir_contains_unowned_file(&child_abs, &child_rel, owned_paths) {
                return true;
            }
        } else if meta.is_file() && !owned_paths.contains(&child_rel) {
            return true;
        }
    }
    false
}

#[derive(Deserialize)]
struct TextQuery {
    path: String,
    #[serde(default)]
    offset: u64,
    #[serde(default = "default_text_limit")]
    limit: u64,
}

fn default_text_limit() -> u64 {
    512 * 1024
}

async fn read_nas_text(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Query(q): Query<TextQuery>,
) -> Result<impl IntoResponse, ServerError> {
    let storage = state.storage.clone();
    let account_id = user.account_id;
    let chunk = tokio::task::spawn_blocking(move || {
        storage.read_text_chunk_for_user(&q.path, &account_id, q.offset, q.limit)
    })
    .await
    .map_err(|e| ServerError::internal(format!("读取文本失败: {e}")))?
    .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
    Ok(Json(chunk))
}

#[derive(Deserialize)]
struct StreamQuery {
    path: String,
    #[serde(default)]
    download: bool,
}

async fn stream_nas_file(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Query(q): Query<StreamQuery>,
    headers: HeaderMap,
) -> Result<Response, ServerError> {
    let resolved = state
        .storage
        .resolve_user_path(&q.path, &user.account_id)
        .map_err(|e| ServerError::bad_request(format!("{e:#}")))?;
    serve_disk_file_range(resolved.abs_path, q.download, headers).await
}

async fn serve_disk_file_range(
    abs_path: PathBuf,
    force_download: bool,
    headers: HeaderMap,
) -> Result<Response, ServerError> {
    if !abs_path.is_file() {
        return Err(ServerError::not_found("文件不存在"));
    }

    let mut file = tokio::fs::File::open(&abs_path)
        .await
        .map_err(|e| ServerError::internal(format!("打开文件失败: {e}")))?;
    let total_len = file
        .metadata()
        .await
        .map_err(|e| ServerError::internal(format!("读取文件元信息失败: {e}")))?
        .len();

    let raw_name = abs_path
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| "file".to_string());
    // Strip `.!qB` suffix when guessing MIME type for in-progress qBittorrent files
    let mime_name = raw_name.strip_suffix(".!qB").unwrap_or(&raw_name);
    let mime = guess_mime(mime_name);

    let mut status = StatusCode::OK;
    let mut out_headers = HeaderMap::new();
    out_headers.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));
    if let Ok(ct) = HeaderValue::from_str(&mime) {
        out_headers.insert(header::CONTENT_TYPE, ct);
    }
    if force_download {
        let safe_ascii: String = mime_name
            .chars()
            .map(|c| {
                if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' {
                    c
                } else {
                    '_'
                }
            })
            .collect();
        let utf8_encoded = percent_encode_utf8(mime_name);
        let disp = format!("attachment; filename=\"{safe_ascii}\"; filename*=UTF-8''{utf8_encoded}");
        if let Ok(cd) = HeaderValue::from_str(&disp) {
            out_headers.insert(header::CONTENT_DISPOSITION, cd);
        }
    }

    let parsed_range = headers
        .get(header::RANGE)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| parse_byte_range(v, total_len));

    let reader: Box<dyn AsyncRead + Send + Unpin> =
        if let Some((start, end_exclusive)) = parsed_range {
            if total_len == 0
                || start >= total_len
                || end_exclusive <= start
                || end_exclusive > total_len
            {
                return Err(ServerError {
                    status: StatusCode::RANGE_NOT_SATISFIABLE,
                    message: format!("无效的 Range 请求: total={total_len}"),
                });
            }
            status = StatusCode::PARTIAL_CONTENT;
            file.seek(SeekFrom::Start(start))
                .await
                .map_err(|e| ServerError::internal(format!("文件定位失败: {e}")))?;
            let to_take = end_exclusive - start;
            out_headers.insert(
                header::CONTENT_LENGTH,
                HeaderValue::from_maybe_shared(Bytes::from(to_take.to_string())).unwrap(),
            );
            out_headers.insert(
                header::CONTENT_RANGE,
                HeaderValue::from_maybe_shared(Bytes::from(format!(
                    "bytes {}-{}/{}",
                    start,
                    end_exclusive - 1,
                    total_len
                )))
                .unwrap(),
            );
            Box::new(file.take(to_take))
        } else {
            out_headers.insert(
                header::CONTENT_LENGTH,
                HeaderValue::from_maybe_shared(Bytes::from(total_len.to_string())).unwrap(),
            );
            Box::new(file)
        };

    let body_stream = ReaderStream::with_capacity(reader, 65536);
    Ok((status, out_headers, Body::from_stream(body_stream)).into_response())
}

async fn init_upload(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Json(req): Json<InitUploadRequest>,
) -> Result<impl IntoResponse, ServerError> {
    let res = state
        .uploads
        .init_upload(req, &user.account_id)
        .await
        .map_err(ServerError::from)?;
    Ok(Json(res))
}

async fn upload_chunk(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path((id, index)): Path<(String, u64)>,
    body: Bytes,
) -> Result<impl IntoResponse, ServerError> {
    let res = state
        .uploads
        .write_chunk(&id, index, &body, &user)
        .await
        .map_err(ServerError::from)?;
    Ok(Json(res))
}

async fn complete_upload(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<String>,
) -> Result<impl IntoResponse, ServerError> {
    let res = state
        .uploads
        .complete_upload(&id, &user)
        .await
        .map_err(ServerError::from)?;
    Ok(Json(res))
}

async fn abort_upload(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<String>,
) -> Result<impl IntoResponse, ServerError> {
    state
        .uploads
        .abort_upload(&id, &user)
        .await
        .map_err(ServerError::from)?;
    Ok(Json(serde_json::json!({ "ok": true })))
}

fn parse_byte_range(header_val: &str, total_len: u64) -> Option<(u64, u64)> {
    let spec = header_val.trim().strip_prefix("bytes=")?;
    let first = spec.split(',').next()?.trim();
    let (start_str, end_str) = first.split_once('-')?;

    if start_str.is_empty() {
        let suffix = end_str.parse::<u64>().ok()?;
        if suffix == 0 || total_len == 0 {
            return None;
        }
        return Some((total_len.saturating_sub(suffix), total_len));
    }

    let start = start_str.parse::<u64>().ok()?;
    let end_exclusive = if end_str.is_empty() {
        total_len
    } else {
        end_str.parse::<u64>().ok()?.saturating_add(1).min(total_len)
    };
    Some((start, end_exclusive))
}

fn percent_encode_utf8(input: &str) -> String {
    let mut out = String::with_capacity(input.len() * 2);
    for b in input.as_bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(*b as char);
        } else {
            out.push_str(&format!("%{:02X}", b));
        }
    }
    out
}

// ---------------------------------------------------------------------------
// Circle feed, custom share management, and public H5 share routes
// ---------------------------------------------------------------------------

fn share_err_response(err: ShareAccessError) -> Response {
    #[derive(Serialize)]
    struct ErrBody {
        error: String,
    }
    match err {
        ShareAccessError::NotFound(msg) => {
            (StatusCode::NOT_FOUND, Json(ErrBody { error: msg })).into_response()
        }
        ShareAccessError::Gone(msg) => {
            (StatusCode::GONE, Json(ErrBody { error: msg })).into_response()
        }
        ShareAccessError::Forbidden(msg) => {
            (StatusCode::FORBIDDEN, Json(ErrBody { error: msg })).into_response()
        }
        ShareAccessError::Locked(locked) => {
            let status = if locked.error.is_some() {
                StatusCode::FORBIDDEN
            } else {
                StatusCode::OK
            };
            (status, Json(locked)).into_response()
        }
        ShareAccessError::TooManyRequests(msg) => {
            (StatusCode::TOO_MANY_REQUESTS, Json(ErrBody { error: msg })).into_response()
        }
        ShareAccessError::BadRequest(msg) => {
            (StatusCode::BAD_REQUEST, Json(ErrBody { error: msg })).into_response()
        }
        ShareAccessError::Internal(msg) => {
            (StatusCode::INTERNAL_SERVER_ERROR, Json(ErrBody { error: msg })).into_response()
        }
    }
}

#[derive(Deserialize)]
struct CircleFeedQuery {
    #[serde(default)]
    q: Option<String>,
    #[serde(rename = "type", default)]
    media_type: Option<String>,
    #[serde(default)]
    mine: bool,
    #[serde(default = "default_feed_limit")]
    limit: usize,
    #[serde(default)]
    offset: usize,
}

fn default_feed_limit() -> usize {
    50
}

async fn list_circle_feed(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Query(q): Query<CircleFeedQuery>,
) -> Response {
    let svc = state.shares.clone();
    let res = tokio::task::spawn_blocking(move || {
        svc.list_feed(
            &user,
            q.q.as_deref(),
            q.media_type.as_deref(),
            q.mine,
            q.limit,
            q.offset,
        )
    })
    .await;
    match res {
        Ok(Ok(shares)) => Json(serde_json::json!({ "shares": shares })).into_response(),
        Ok(Err(err)) => share_err_response(err),
        Err(e) => share_err_response(ShareAccessError::Internal(format!("读取圈子动态异常: {e}"))),
    }
}

async fn create_share_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Json(req): Json<CreateShareRequest>,
) -> Response {
    let svc = state.shares.clone();
    let res = tokio::task::spawn_blocking(move || svc.create_share(&user, req)).await;
    match res {
        Ok(Ok(dto)) => (StatusCode::CREATED, Json(dto)).into_response(),
        Ok(Err(err)) => share_err_response(err),
        Err(e) => share_err_response(ShareAccessError::Internal(format!("创建分享任务异常: {e}"))),
    }
}

async fn get_share_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<String>,
) -> Response {
    let svc = state.shares.clone();
    let res = tokio::task::spawn_blocking(move || svc.get_authed_share(&user, &id)).await;
    match res {
        Ok(Ok(dto)) => Json(dto).into_response(),
        Ok(Err(err)) => share_err_response(err),
        Err(e) => share_err_response(ShareAccessError::Internal(format!("读取分享详情异常: {e}"))),
    }
}

async fn update_share_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<String>,
    Json(req): Json<UpdateShareRequest>,
) -> Response {
    let svc = state.shares.clone();
    let res = tokio::task::spawn_blocking(move || svc.update_share(&user, &id, req)).await;
    match res {
        Ok(Ok(dto)) => Json(dto).into_response(),
        Ok(Err(err)) => share_err_response(err),
        Err(e) => share_err_response(ShareAccessError::Internal(format!("更新分享异常: {e}"))),
    }
}

async fn delete_share_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<String>,
) -> Response {
    let svc = state.shares.clone();
    let res = tokio::task::spawn_blocking(move || svc.delete_share(&user, &id)).await;
    match res {
        Ok(Ok(())) => Json(serde_json::json!({ "ok": true })).into_response(),
        Ok(Err(err)) => share_err_response(err),
        Err(e) => share_err_response(ShareAccessError::Internal(format!("删除分享异常: {e}"))),
    }
}

async fn save_share_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path(id): Path<String>,
    Json(req): Json<SaveShareRequest>,
) -> Response {
    let svc = state.shares.clone();
    let res = tokio::task::spawn_blocking(move || svc.save_share_to_nas(&user, &id, req)).await;
    match res {
        Ok(Ok(saved)) => Json(saved).into_response(),
        Ok(Err(err)) => share_err_response(err),
        Err(e) => share_err_response(ShareAccessError::Internal(format!("转存任务异常: {e}"))),
    }
}

#[derive(Deserialize)]
struct ShareStreamQuery {
    #[serde(default)]
    download: bool,
}

async fn stream_share_item_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path((id, item_id)): Path<(String, i64)>,
    Query(q): Query<ShareStreamQuery>,
    headers: HeaderMap,
) -> Response {
    let (_, abs_path) = match state
        .shares
        .resolve_authed_item_path(&user, &id, item_id, q.download)
    {
        Ok(pair) => pair,
        Err(err) => return share_err_response(err),
    };
    match serve_disk_file_range(abs_path, q.download, headers).await {
        Ok(resp) => resp,
        Err(err) => err.into_response(),
    }
}

#[derive(Deserialize)]
struct ShareTextQuery {
    #[serde(default)]
    offset: u64,
    #[serde(default = "default_text_limit")]
    limit: u64,
}

async fn read_share_item_text_handler(
    State(state): State<NasAppState>,
    Extension(user): Extension<AuthUser>,
    Path((id, item_id)): Path<(String, i64)>,
    Query(q): Query<ShareTextQuery>,
) -> Response {
    let (item, _) = match state
        .shares
        .resolve_authed_item_path(&user, &id, item_id, false)
    {
        Ok(pair) => pair,
        Err(err) => return share_err_response(err),
    };
    let storage = state.storage.clone();
    let rel = item.rel_path;
    let res = tokio::task::spawn_blocking(move || {
        storage.read_text_chunk_canonical(&rel, q.offset, q.limit)
    })
    .await;
    match res {
        Ok(Ok(chunk)) => Json(chunk).into_response(),
        Ok(Err(e)) => ServerError::bad_request(format!("{e:#}")).into_response(),
        Err(e) => ServerError::internal(format!("读取文本失败: {e}")).into_response(),
    }
}

// --- Public H5 Share Handlers (No auth required) ---

async fn serve_web_share_page() -> impl IntoResponse {
    Html(WEB_SHARE_HTML)
}

#[derive(Deserialize)]
struct PublicShareQuery {
    #[serde(default)]
    code: Option<String>,
    #[serde(default)]
    download: bool,
    #[serde(default)]
    offset: u64,
    #[serde(default = "default_text_limit")]
    limit: u64,
}

fn extract_client_key(
    trust_proxy_headers: bool,
    peer_addr: Option<SocketAddr>,
    headers: &HeaderMap,
) -> String {
    if trust_proxy_headers {
        if let Some(xff) = headers
            .get("x-forwarded-for")
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.split(',').next())
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            return xff.to_string();
        }
        if let Some(real_ip) = headers
            .get("x-real-ip")
            .and_then(|v| v.to_str().ok())
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            return real_ip.to_string();
        }
    }
    if let Some(addr) = peer_addr {
        return addr.ip().to_string();
    }
    "direct".to_string()
}

fn extract_passcode<'a>(q_code: Option<&'a str>, headers: &'a HeaderMap) -> Option<&'a str> {
    q_code
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .or_else(|| {
            headers
                .get("x-share-passcode")
                .and_then(|v| v.to_str().ok())
                .map(str::trim)
                .filter(|s| !s.is_empty())
        })
}

/// Extracts the peer socket address populated by `into_make_service_with_connect_info`,
/// gracefully yielding `None` in non-socket in-process tests (`tower::ServiceExt::oneshot`).
struct MaybePeerAddr(Option<SocketAddr>);

impl<S: Send + Sync> FromRequestParts<S> for MaybePeerAddr {
    type Rejection = std::convert::Infallible;

    async fn from_request_parts(parts: &mut Parts, _state: &S) -> Result<Self, Self::Rejection> {
        let addr = parts
            .extensions
            .get::<ConnectInfo<SocketAddr>>()
            .map(|ci| ci.0);
        Ok(MaybePeerAddr(addr))
    }
}

async fn get_public_share_handler(
    State(state): State<NasAppState>,
    MaybePeerAddr(peer_addr): MaybePeerAddr,
    Path(id): Path<String>,
    Query(q): Query<PublicShareQuery>,
    headers: HeaderMap,
) -> Response {
    let client_key = extract_client_key(state.trust_proxy_headers, peer_addr, &headers);
    let code = extract_passcode(q.code.as_deref(), &headers).map(ToOwned::to_owned);
    let svc = state.shares.clone();
    let res = tokio::task::spawn_blocking(move || {
        svc.get_public_share(&id, code.as_deref(), &client_key)
    })
    .await;
    match res {
        Ok(Ok(dto)) => Json(dto).into_response(),
        Ok(Err(err)) => share_err_response(err),
        Err(e) => share_err_response(ShareAccessError::Internal(format!("读取公开分享异常: {e}"))),
    }
}

async fn stream_public_share_item_handler(
    State(state): State<NasAppState>,
    MaybePeerAddr(peer_addr): MaybePeerAddr,
    Path((id, item_id)): Path<(String, i64)>,
    Query(q): Query<PublicShareQuery>,
    headers: HeaderMap,
) -> Response {
    let client_key = extract_client_key(state.trust_proxy_headers, peer_addr, &headers);
    let code = extract_passcode(q.code.as_deref(), &headers);
    let (_, abs_path) = match state.shares.resolve_public_item_path(
        &id,
        item_id,
        code,
        &client_key,
        q.download,
    ) {
        Ok(pair) => pair,
        Err(err) => return share_err_response(err),
    };
    match serve_disk_file_range(abs_path, q.download, headers).await {
        Ok(resp) => resp,
        Err(err) => err.into_response(),
    }
}

async fn read_public_share_item_text_handler(
    State(state): State<NasAppState>,
    MaybePeerAddr(peer_addr): MaybePeerAddr,
    Path((id, item_id)): Path<(String, i64)>,
    Query(q): Query<PublicShareQuery>,
    headers: HeaderMap,
) -> Response {
    let client_key = extract_client_key(state.trust_proxy_headers, peer_addr, &headers);
    let code = extract_passcode(q.code.as_deref(), &headers);
    let (item, _) = match state
        .shares
        .resolve_public_item_path(&id, item_id, code, &client_key, false)
    {
        Ok(pair) => pair,
        Err(err) => return share_err_response(err),
    };
    let storage = state.storage.clone();
    let rel = item.rel_path;
    let res = tokio::task::spawn_blocking(move || {
        storage.read_text_chunk_canonical(&rel, q.offset, q.limit)
    })
    .await;
    match res {
        Ok(Ok(chunk)) => Json(chunk).into_response(),
        Ok(Err(e)) => ServerError::bad_request(format!("{e:#}")).into_response(),
        Err(e) => ServerError::internal(format!("读取文本失败: {e}")).into_response(),
    }
}
