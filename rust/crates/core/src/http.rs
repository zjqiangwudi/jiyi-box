use std::{io::SeekFrom, sync::Arc};

use axum::{
    Json, Router,
    body::Body,
    extract::{Path, Query, State},
    http::{HeaderMap, HeaderValue, StatusCode, header},
    response::{IntoResponse, Response},
    routing::{get, post},
};
use bytes::Bytes;
use librqbit::api::TorrentIdOrHash;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncSeekExt};
use tokio_util::io::ReaderStream;
use tower_http::cors::CorsLayer;

use crate::engine::MagnetEngine;

#[derive(Clone)]
struct AppState {
    engine: Arc<MagnetEngine>,
}

struct ApiErrorResponse {
    status: StatusCode,
    message: String,
}

impl ApiErrorResponse {
    fn bad_request(msg: impl Into<String>) -> Self {
        Self {
            status: StatusCode::BAD_REQUEST,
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

impl IntoResponse for ApiErrorResponse {
    fn into_response(self) -> Response {
        #[derive(Serialize)]
        struct Body {
            error: String,
        }
        (self.status, Json(Body { error: self.message })).into_response()
    }
}

pub fn build_router(engine: Arc<MagnetEngine>) -> Router {
    let state = AppState { engine };

    Router::new()
        .route("/api/v1/health", get(health))
        .route("/api/v1/magnets/inspect", post(inspect_magnet))
        .route("/api/v1/torrents", get(list_torrents).post(add_torrent))
        .route("/api/v1/torrents/{id}", get(get_torrent_detail).delete(delete_torrent))
        .route("/api/v1/torrents/{id}/pause", post(pause_torrent))
        .route("/api/v1/torrents/{id}/resume", post(resume_torrent))
        .route("/api/v1/torrents/{id}/reannounce", post(reannounce_torrent))
        .route(
            "/api/v1/torrents/{id}/files/{file_id}/stream",
            get(stream_torrent_file),
        )
        .layer(CorsLayer::permissive())
        .with_state(state)
}

async fn health(State(state): State<AppState>) -> impl IntoResponse {
    #[derive(Serialize)]
    struct HealthBody {
        ok: bool,
        version: &'static str,
        download_dir: String,
    }
    Json(HealthBody {
        ok: true,
        version: env!("CARGO_PKG_VERSION"),
        download_dir: state.engine.download_dir().to_string_lossy().into_owned(),
    })
}

#[derive(Deserialize)]
struct InspectRequest {
    magnet: String,
}

async fn inspect_magnet(
    State(state): State<AppState>,
    Json(req): Json<InspectRequest>,
) -> Result<impl IntoResponse, ApiErrorResponse> {
    let res = state
        .engine
        .inspect_magnet(&req.magnet)
        .await
        .map_err(|e| ApiErrorResponse::bad_request(format!("{e:#}")))?;
    Ok(Json(res))
}

#[derive(Deserialize)]
struct AddTorrentRequest {
    magnet: String,
    #[serde(default)]
    only_files: Option<Vec<usize>>,
    #[serde(default)]
    output_folder: Option<String>,
}

async fn add_torrent(
    State(state): State<AppState>,
    Json(req): Json<AddTorrentRequest>,
) -> Result<impl IntoResponse, ApiErrorResponse> {
    let summary = state
        .engine
        .add_torrent(&req.magnet, req.only_files, req.output_folder)
        .await
        .map_err(|e| ApiErrorResponse::bad_request(format!("{e:#}")))?;
    Ok(Json(summary))
}

async fn list_torrents(State(state): State<AppState>) -> impl IntoResponse {
    #[derive(Serialize)]
    struct ListBody<T> {
        torrents: Vec<T>,
    }
    Json(ListBody {
        torrents: state.engine.list_torrents(),
    })
}

async fn get_torrent_detail(
    State(state): State<AppState>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ApiErrorResponse> {
    let detail = state
        .engine
        .get_torrent_detail(id)
        .map_err(|e| ApiErrorResponse::bad_request(format!("{e:#}")))?;
    Ok(Json(detail))
}

async fn pause_torrent(
    State(state): State<AppState>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ApiErrorResponse> {
    state
        .engine
        .pause_torrent(id)
        .await
        .map_err(|e| ApiErrorResponse::internal(format!("{e:#}")))?;
    Ok(Json(serde_json::json!({ "ok": true })))
}

async fn resume_torrent(
    State(state): State<AppState>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ApiErrorResponse> {
    state
        .engine
        .resume_torrent(id)
        .await
        .map_err(|e| ApiErrorResponse::internal(format!("{e:#}")))?;
    Ok(Json(serde_json::json!({ "ok": true })))
}

async fn reannounce_torrent(
    State(state): State<AppState>,
    Path(id): Path<usize>,
) -> Result<impl IntoResponse, ApiErrorResponse> {
    state
        .engine
        .reannounce_torrent(id)
        .await
        .map_err(|e| ApiErrorResponse::internal(format!("{e:#}")))?;
    Ok(Json(serde_json::json!({ "ok": true })))
}

#[derive(Deserialize)]
struct DeleteQuery {
    #[serde(default)]
    delete_files: bool,
}

async fn delete_torrent(
    State(state): State<AppState>,
    Path(id): Path<usize>,
    Query(query): Query<DeleteQuery>,
) -> Result<impl IntoResponse, ApiErrorResponse> {
    state
        .engine
        .delete_torrent(id, query.delete_files)
        .await
        .map_err(|e| ApiErrorResponse::internal(format!("{e:#}")))?;
    Ok(Json(serde_json::json!({ "ok": true })))
}

async fn stream_torrent_file(
    State(state): State<AppState>,
    Path((id, file_id)): Path<(usize, usize)>,
    headers: HeaderMap,
) -> Result<Response, ApiErrorResponse> {
    let idx = TorrentIdOrHash::Id(id);

    // Ensure torrent is unpaused before streaming if it was paused.
    if let Ok(stats) = state.engine.api().api_stats_v1(idx)
        && matches!(stats.state, librqbit::TorrentStatsState::Paused)
    {
        let _ = state.engine.resume_torrent(id).await;
    }

    let mut stream = state
        .engine
        .api()
        .api_stream(idx, file_id)
        .await
        .map_err(|e| ApiErrorResponse::bad_request(format!("无法打开磁力文件流: {e}")))?;

    let total_len = stream.len();
    let mut status = StatusCode::OK;
    let mut out_headers = HeaderMap::new();
    out_headers.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));

    if let Ok(mime) = state.engine.api().torrent_file_mime_type(idx, file_id) {
        out_headers.insert(header::CONTENT_TYPE, HeaderValue::from_static(mime));
    } else {
        out_headers.insert(
            header::CONTENT_TYPE,
            HeaderValue::from_static("application/octet-stream"),
        );
    }

    let parsed_range = headers
        .get(header::RANGE)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| parse_byte_range(v, total_len));

    let reader: Box<dyn AsyncRead + Send + Unpin> = if let Some((start, end_exclusive)) =
        parsed_range
    {
        if total_len == 0 || start >= total_len || end_exclusive <= start || end_exclusive > total_len
        {
            return Err(ApiErrorResponse {
                status: StatusCode::RANGE_NOT_SATISFIABLE,
                message: format!("无效的 Range 请求: total={total_len}"),
            });
        }
        status = StatusCode::PARTIAL_CONTENT;
        stream
            .seek(SeekFrom::Start(start))
            .await
            .map_err(|e| ApiErrorResponse::internal(format!("流定位失败: {e}")))?;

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
        Box::new(stream.take(to_take))
    } else {
        out_headers.insert(
            header::CONTENT_LENGTH,
            HeaderValue::from_maybe_shared(Bytes::from(total_len.to_string())).unwrap(),
        );
        Box::new(stream)
    };

    let body_stream = ReaderStream::with_capacity(reader, 65536);
    Ok((status, out_headers, Body::from_stream(body_stream)).into_response())
}

/// Parses an HTTP `Range: bytes=...` header into `(start_inclusive, end_exclusive)`.
fn parse_byte_range(header_val: &str, total_len: u64) -> Option<(u64, u64)> {
    let spec = header_val.trim().strip_prefix("bytes=")?;
    let first = spec.split(',').next()?.trim();
    let (start_str, end_str) = first.split_once('-')?;

    if start_str.is_empty() {
        // Suffix range: bytes=-N
        let suffix = end_str.parse::<u64>().ok()?;
        if suffix == 0 || total_len == 0 {
            return None;
        }
        let start = total_len.saturating_sub(suffix);
        return Some((start, total_len));
    }

    let start = start_str.parse::<u64>().ok()?;
    let end_exclusive = if end_str.is_empty() {
        total_len
    } else {
        end_str.parse::<u64>().ok()?.saturating_add(1).min(total_len)
    };
    Some((start, end_exclusive))
}
