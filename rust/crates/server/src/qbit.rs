use std::{
    collections::{HashMap, HashSet},
    path::{Component, Path, PathBuf},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, Ordering},
    },
    time::{Duration, Instant},
};

use anyhow::{Context, Result, anyhow};
use bytes::Bytes;
use jiyi_box_core::engine::{
    DEFAULT_PUBLIC_TRACKERS, FileInfoDto, InspectResponseDto, TorrentDetailDto, TorrentSummaryDto,
    fetch_torrent_from_public_cache, inspect_from_torrent_bytes, parse_and_normalize_magnet,
};
use reqwest::{StatusCode, Url, header};
use serde::Deserialize;
use tokio::sync::{Mutex as AsyncMutex, RwLock};

use crate::{config::QbitConfig, db::Database};

const INSPECT_TIMEOUT: Duration = Duration::from_secs(75);
const PUBLIC_CACHE_DIRECT_WAIT: Duration = Duration::from_secs(4);
const MAX_CACHED_TORRENTS: usize = 64;

#[derive(Clone)]
pub struct QbitBackend {
    cfg: QbitConfig,
    origin_header: String,
    referer_header: String,
    downloads_dir: PathBuf,
    db: Database,
    http: reqwest::Client,
    public_http: reqwest::Client,
    sid_cookie: Arc<RwLock<Option<String>>>,
    login_lock: Arc<AsyncMutex<()>>,
    torrent_cache: Arc<Mutex<HashMap<String, Bytes>>>,
    prefs_tuned: Arc<AtomicBool>,
}

#[derive(Debug, Deserialize)]
struct QbitTorrentInfo {
    hash: String,
    #[serde(default)]
    name: String,
    #[serde(default)]
    state: String,
    #[serde(default)]
    progress: f64,
    #[serde(default)]
    size: i64,
    #[serde(default)]
    total_size: i64,
    #[serde(default)]
    completed: i64,
    #[serde(default)]
    downloaded: i64,
    #[serde(default)]
    uploaded: i64,
    #[serde(default)]
    dlspeed: i64,
    #[serde(default)]
    upspeed: i64,
    #[serde(default)]
    num_seeds: i64,
    #[serde(default)]
    num_leechs: i64,
    #[serde(default)]
    num_complete: i64,
    #[serde(default)]
    num_incomplete: i64,
    #[serde(default)]
    save_path: String,
    #[serde(default)]
    content_path: String,
    #[serde(default)]
    is_private: Option<bool>,
    #[serde(default)]
    seq_dl: bool,
}

#[derive(Debug, Deserialize)]
struct QbitFileEntry {
    #[serde(default)]
    index: Option<usize>,
    #[serde(default)]
    name: String,
    #[serde(default)]
    size: i64,
    #[serde(default)]
    progress: f64,
    #[serde(default)]
    priority: i32,
}

impl QbitBackend {
    pub fn new(cfg: QbitConfig, downloads_dir: PathBuf, db: Database) -> Self {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(25))
            .connect_timeout(Duration::from_secs(8))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        let public_http = reqwest::Client::builder()
            .timeout(Duration::from_secs(12))
            .connect_timeout(Duration::from_secs(6))
            .user_agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) JiyiBox/0.1")
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());

        let origin_header = Url::parse(&cfg.url)
            .ok()
            .map(|u| u.origin().ascii_serialization())
            .filter(|o| o != "null")
            .unwrap_or_else(|| cfg.url.trim_end_matches('/').to_string());
        let referer_header = format!("{}/", cfg.url.trim_end_matches('/'));

        Self {
            cfg,
            origin_header,
            referer_header,
            downloads_dir,
            db,
            http,
            public_http,
            sid_cookie: Arc::new(RwLock::new(None)),
            login_lock: Arc::new(AsyncMutex::new(())),
            torrent_cache: Arc::new(Mutex::new(HashMap::new())),
            prefs_tuned: Arc::new(AtomicBool::new(false)),
        }
    }

    pub fn url(&self) -> &str {
        &self.cfg.url
    }

    /// Best-effort one-time tuning on qBittorrent preferences:
    /// - `announce_to_all_trackers` + `announce_to_all_tiers`: qBittorrent defaults to false,
    ///   which skips 70+ trackers in Tier 0 as soon as the first tracker returns 200 OK (even with 0 seeds).
    /// - `upnp`: helps open the BitTorrent listening port on home routers.
    /// - `web_ui_max_auth_fail_count: 0` + `web_ui_ban_duration: 0`: disables qBittorrent's WebUI IP
    ///   ban so internal Docker/LAN requests from jiyi-box-server are never locked out for 1 hour.
    async fn ensure_optimal_preferences(&self) {
        if self.prefs_tuned.load(Ordering::Relaxed) {
            return;
        }
        let payload = r#"{"announce_to_all_trackers":true,"announce_to_all_tiers":true,"upnp":true,"utp_tcp_mixed_mode":1,"limit_utp_rate":true,"max_connec":600,"max_connec_per_torrent":200,"connection_speed":60,"enable_coalesce_read_write":true,"web_ui_max_auth_fail_count":0,"web_ui_ban_duration":0}"#;
        match self
            .post_form_authed("/api/v2/app/setPreferences", &[("json", payload)])
            .await
        {
            Ok(resp) if resp.status().is_success() => {
                self.prefs_tuned.store(true, Ordering::Relaxed);
                tracing::info!("已自动开启 qBittorrent 全 Tracker 汇报与 UPnP 优化");
            }
            Ok(resp) => {
                tracing::debug!(
                    "自动优化 qBittorrent 参数返回 HTTP {}（已忽略，不影响正常使用）",
                    resp.status().as_u16()
                );
            }
            Err(err) => {
                tracing::debug!("自动优化 qBittorrent 参数暂未成功：{err}");
            }
        }
    }

    /// Queries qBittorrent `/api/v2/app/version` (returns e.g. `"v5.0.4"` when reachable).
    pub async fn fetch_version(&self) -> Option<String> {
        let resp = self.get_authed("/api/v2/app/version", &[]).await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let text = resp.text().await.ok()?;
        let trimmed = text.trim();
        if trimmed.is_empty() {
            None
        } else {
            self.ensure_optimal_preferences().await;
            Some(trimmed.to_string())
        }
    }

    pub async fn inspect_magnet(&self, raw_magnet: &str) -> Result<InspectResponseDto> {
        let parsed = parse_and_normalize_magnet(raw_magnet)?;
        let hash = parsed.info_hash.clone();

        // 1. Already present in qBittorrent with files resolved
        if let Ok(files) = self.fetch_qbit_files(&hash).await
            && !files.is_empty()
        {
            let name = self
                .fetch_qbit_torrent(&hash)
                .await
                .ok()
                .flatten()
                .map(|t| t.name)
                .filter(|s| !s.trim().is_empty());
            return Ok(dto_from_qbit_files(&hash, name, &files));
        }

        // 2. Cached .torrent bytes in memory
        if let Some(bytes) = self.get_cached_torrent(&hash)
            && let Ok(dto) = inspect_from_torrent_bytes(&bytes, &hash)
        {
            return Ok(dto);
        }

        // 3. Fast public .torrent cache check (up to 4s) before asking qBittorrent to fetch P2P metadata
        if let Ok(Ok(bytes)) = tokio::time::timeout(
            PUBLIC_CACHE_DIRECT_WAIT,
            fetch_torrent_from_public_cache(&self.public_http, &hash),
        )
        .await
            && let Ok(dto) = inspect_from_torrent_bytes(&bytes, &hash)
        {
            self.put_cached_torrent(&hash, bytes);
            return Ok(dto);
        }

        // 4. Ask qBittorrent (libtorrent with MSE encryption + full uTP + DHT + 40 trackers) to resolve metadata
        self.ensure_optimal_preferences().await;
        let already_exists = self.fetch_qbit_torrent(&hash).await.ok().flatten().is_some();
        if !already_exists {
            self.submit_magnet_to_qbit(&parsed.magnet_url, false, true)
                .await
                .context("向 qBittorrent 提交元数据解析任务失败")?;
            let _ = self.attach_extra_trackers(&hash, &parsed.trackers).await;
        }

        let deadline = Instant::now() + INSPECT_TIMEOUT;
        let resolved = loop {
            if let Ok(files) = self.fetch_qbit_files(&hash).await
                && !files.is_empty()
            {
                let name = self
                    .fetch_qbit_torrent(&hash)
                    .await
                    .ok()
                    .flatten()
                    .map(|t| t.name)
                    .filter(|s| !s.trim().is_empty());
                break Ok(dto_from_qbit_files(&hash, name, &files));
            }
            if Instant::now() >= deadline {
                break Err(anyhow!(
                    "qBittorrent 解析磁力元数据超时（{}秒），该资源可能做种源极少；也可直接点击「直接离线下载」交给 qBittorrent 后台持续挂机找源",
                    INSPECT_TIMEOUT.as_secs()
                ));
            }
            tokio::time::sleep(Duration::from_millis(500)).await;
        };

        // If we added a temporary torrent just for inspection, export its .torrent into memory cache and clean up
        if !already_exists {
            if resolved.is_ok()
                && let Ok(exported) = self.export_torrent_bytes(&hash).await
            {
                self.put_cached_torrent(&hash, exported);
            }
            let _ = self.delete_by_hash(&hash, false).await;
        }

        resolved
    }

    pub async fn add_torrent(
        &self,
        raw_magnet: &str,
        only_files: Option<Vec<usize>>,
    ) -> Result<TorrentSummaryDto> {
        self.ensure_optimal_preferences().await;
        let parsed = parse_and_normalize_magnet(raw_magnet)?;
        let hash = parsed.info_hash.clone();
        let cleaned_files = only_files.filter(|v| !v.is_empty());

        let mut cached_bytes = self.get_cached_torrent(&hash);
        if cached_bytes.is_none() && cleaned_files.is_some() {
            if let Ok(Ok(bytes)) = tokio::time::timeout(
                PUBLIC_CACHE_DIRECT_WAIT,
                fetch_torrent_from_public_cache(&self.public_http, &hash),
            )
            .await
            {
                self.put_cached_torrent(&hash, bytes.clone());
                cached_bytes = Some(bytes);
            }
        }

        let start_paused = cleaned_files.is_some();
        if let Some(bytes) = cached_bytes {
            self.submit_torrent_bytes_to_qbit(&hash, &bytes, start_paused)
                .await
                .context("向 qBittorrent 上传种子文件失败")?;
        } else {
            self.submit_magnet_to_qbit(&parsed.magnet_url, start_paused, false)
                .await
                .context("向 qBittorrent 提交离线磁力失败")?;
        }

        // Wait briefly for qBittorrent to index the newly added torrent
        let mut info = None;
        for _ in 0..20 {
            if let Ok(Some(t)) = self.fetch_qbit_torrent(&hash).await {
                info = Some(t);
                break;
            }
            tokio::time::sleep(Duration::from_millis(150)).await;
        }

        // Attach our full public tracker pool + magnet trackers
        let _ = self.attach_extra_trackers(&hash, &parsed.trackers).await;

        // Apply selective file priorities if user checked a subset of files
        if let Some(selected_ids) = cleaned_files {
            let selected_set: HashSet<usize> = selected_ids.into_iter().collect();
            let deadline = Instant::now() + Duration::from_secs(20);
            let mut files = Vec::new();
            while Instant::now() < deadline {
                if let Ok(f) = self.fetch_qbit_files(&hash).await
                    && !f.is_empty()
                {
                    files = f;
                    break;
                }
                tokio::time::sleep(Duration::from_millis(250)).await;
            }

            if !files.is_empty() {
                let mut skip_ids = Vec::new();
                let mut want_ids = Vec::new();
                for (pos, f) in files.iter().enumerate() {
                    let idx = f.index.unwrap_or(pos);
                    if selected_set.contains(&idx) {
                        want_ids.push(idx.to_string());
                    } else {
                        skip_ids.push(idx.to_string());
                    }
                }
                if !skip_ids.is_empty() {
                    let _ = self.set_file_priority(&hash, &skip_ids.join("|"), 0).await;
                }
                if !want_ids.is_empty() {
                    let _ = self.set_file_priority(&hash, &want_ids.join("|"), 1).await;
                }
            }
            let _ = self.resume_by_hash(&hash).await;
            if let Ok(Some(t)) = self.fetch_qbit_torrent(&hash).await {
                info = Some(t);
            }
        }

        let id = self.db.get_or_create_qbit_id(&hash)?;
        if let Some(t) = info {
            let file_count = self.fetch_qbit_files(&hash).await.map(|f| f.len()).unwrap_or(0);
            Ok(summary_from_qbit(id, &t, file_count))
        } else {
            Ok(TorrentSummaryDto {
                id,
                info_hash: hash.clone(),
                name: hash,
                state: "initializing".to_string(),
                finished: false,
                output_folder: self.effective_save_path(),
                total_bytes: 0,
                progress_bytes: 0,
                uploaded_bytes: 0,
                download_speed_bps: 0.0,
                upload_speed_bps: 0.0,
                peers_live: 0,
                peers_seen: 0,
                peers_connecting: 0,
                peers_queued: 0,
                peers_dead: 0,
                peers_not_needed: 0,
                peers_live_tcp: 0,
                peers_live_utp: 0,
                peers_live_seeders: 0,
                is_private: false,
                file_count: 0,
                error: None,
            })
        }
    }

    pub async fn list_torrents(&self) -> Result<Vec<TorrentSummaryDto>> {
        let resp = self
            .get_authed("/api/v2/torrents/info", &[("sort", "added_on"), ("reverse", "true")])
            .await
            .context("读取 qBittorrent 任务列表失败")?;
        if !resp.status().is_success() {
            return Err(anyhow!(
                "qBittorrent 返回错误（HTTP {}）",
                resp.status().as_u16()
            ));
        }
        let items: Vec<QbitTorrentInfo> = resp
            .json()
            .await
            .context("解析 qBittorrent 任务列表失败")?;

        let mut out = Vec::with_capacity(items.len());
        for t in items {
            let id = self.db.get_or_create_qbit_id(&t.hash)?;
            out.push(summary_from_qbit(id, &t, 0));
        }
        Ok(out)
    }

    pub async fn get_torrent_detail(&self, id: usize) -> Result<TorrentDetailDto> {
        let hash = self.require_hash(id)?;
        let t = self
            .fetch_qbit_torrent(&hash)
            .await?
            .ok_or_else(|| anyhow!("qBittorrent 中未找到该任务"))?;
        let raw_files = self.fetch_qbit_files(&hash).await.unwrap_or_default();

        let files: Vec<FileInfoDto> = raw_files
            .iter()
            .enumerate()
            .map(|(pos, f)| {
                let idx = f.index.unwrap_or(pos);
                let size = f.size.max(0) as u64;
                let progress_bytes = ((size as f64) * f.progress.clamp(0.0, 1.0)).round() as u64;
                let display_name = f
                    .name
                    .rsplit(['/', '\\'])
                    .next()
                    .unwrap_or(&f.name)
                    .to_string();
                FileInfoDto {
                    id: idx,
                    name: display_name,
                    path: f.name.clone(),
                    length: size,
                    included: f.priority > 0,
                    progress_bytes,
                }
            })
            .collect();

        let summary = summary_from_qbit(id, &t, files.len());
        Ok(TorrentDetailDto { summary, files })
    }

    pub async fn pause_torrent(&self, id: usize) -> Result<()> {
        let hash = self.require_hash(id)?;
        self.pause_by_hash(&hash).await
    }

    pub async fn resume_torrent(&self, id: usize) -> Result<()> {
        let hash = self.require_hash(id)?;
        self.resume_by_hash(&hash).await
    }

    pub async fn reannounce_torrent(&self, id: usize) -> Result<()> {
        let hash = self.require_hash(id)?;
        let resp = self
            .post_form_authed("/api/v2/torrents/reannounce", &[("hashes", hash.as_str())])
            .await
            .context("请求 qBittorrent 重新搜源失败")?;
        if !resp.status().is_success() {
            return Err(anyhow!(
                "qBittorrent 重新搜源失败（HTTP {}）",
                resp.status().as_u16()
            ));
        }
        Ok(())
    }

    pub async fn delete_torrent(&self, id: usize, delete_files: bool) -> Result<()> {
        let hash = self.require_hash(id)?;
        self.delete_by_hash(&hash, delete_files).await?;
        let _ = self.db.delete_qbit_mapping(&hash);
        Ok(())
    }

    /// Maps a qBittorrent torrent file onto the shared local `downloads_dir` for HTTP Range streaming.
    pub async fn resolve_file_disk_path(&self, id: usize, file_id: usize) -> Result<PathBuf> {
        let hash = self.require_hash(id)?;
        let info = self
            .fetch_qbit_torrent(&hash)
            .await?
            .ok_or_else(|| anyhow!("qBittorrent 中未找到该任务"))?;
        // Only enable sequential download on-demand when actively streaming an incomplete torrent,
        // preserving BitTorrent's faster rarest-first piece selection during regular downloads.
        if info.progress < 0.99 && !info.seq_dl {
            let _ = self
                .post_form_authed(
                    "/api/v2/torrents/toggleSequentialDownload",
                    &[("hashes", hash.as_str())],
                )
                .await;
        }
        let files = self.fetch_qbit_files(&hash).await?;
        let target = files
            .iter()
            .enumerate()
            .find(|(pos, f)| f.index.unwrap_or(*pos) == file_id)
            .map(|(_, f)| f)
            .ok_or_else(|| anyhow!("未找到指定文件索引: {file_id}"))?;

        let mut candidates = Vec::new();

        // Candidate 1: map qbit's save_path relative to configured QBIT_DOWNLOAD_PATH onto downloads_dir
        let sub_prefix = self.extract_relative_save_subdir(&info.save_path);
        let mut base = self.downloads_dir.clone();
        if let Some(sub) = sub_prefix {
            push_sanitized_rel(&mut base, &sub)?;
        }
        let mut p1 = base;
        push_sanitized_rel(&mut p1, &target.name)?;
        candidates.push(p1.clone());
        candidates.push(append_qb_ext(&p1));

        // Candidate 2: directly under downloads_dir/<file.name>
        let mut p2 = self.downloads_dir.clone();
        push_sanitized_rel(&mut p2, &target.name)?;
        if p2 != p1 {
            candidates.push(p2.clone());
            candidates.push(append_qb_ext(&p2));
        }

        // Candidate 3: if qBittorrent runs on the exact same host with direct path matching inside downloads_dir
        if !info.content_path.is_empty() {
            let cp = PathBuf::from(&info.content_path);
            if cp.is_file() && cp.starts_with(&self.downloads_dir) {
                candidates.push(cp);
            }
        }

        for cand in candidates {
            if cand.is_file() {
                if let Ok(canon) = std::fs::canonicalize(&cand)
                    && canon.starts_with(&self.downloads_dir)
                {
                    return Ok(canon);
                }
                return Ok(cand);
            }
        }

        Err(anyhow!(
            "文件尚未落盘或尚未下载到共享目录（请确认 qBittorrent 与磁匣挂载了同一 downloads 目录）"
        ))
    }

    fn effective_save_path(&self) -> String {
        self.cfg
            .download_path
            .clone()
            .unwrap_or_else(|| self.downloads_dir.to_string_lossy().into_owned())
    }

    fn extract_relative_save_subdir(&self, save_path: &str) -> Option<String> {
        let norm_save = save_path.trim().replace('\\', "/").trim_end_matches('/').to_string();
        let configured = self
            .cfg
            .download_path
            .as_deref()
            .map(|s| s.trim().replace('\\', "/").trim_end_matches('/').to_string())?;
        if norm_save.len() > configured.len() && norm_save.starts_with(&configured) {
            let rest = norm_save[configured.len()..].trim_start_matches('/');
            if !rest.is_empty() {
                return Some(rest.to_string());
            }
        }
        None
    }

    fn require_hash(&self, id: usize) -> Result<String> {
        self.db
            .get_qbit_hash_by_id(id)?
            .ok_or_else(|| anyhow!("无效的任务 ID: {id}"))
    }

    async fn fetch_qbit_torrent(&self, hash: &str) -> Result<Option<QbitTorrentInfo>> {
        let resp = self
            .get_authed("/api/v2/torrents/info", &[("hashes", hash)])
            .await
            .context("查询 qBittorrent 任务状态失败")?;
        if !resp.status().is_success() {
            return Err(anyhow!("qBittorrent 查询失败（HTTP {}）", resp.status().as_u16()));
        }
        let list: Vec<QbitTorrentInfo> = resp.json().await.context("解析 qBittorrent 任务详情失败")?;
        Ok(list.into_iter().next())
    }

    async fn fetch_qbit_files(&self, hash: &str) -> Result<Vec<QbitFileEntry>> {
        let resp = self
            .get_authed("/api/v2/torrents/files", &[("hash", hash)])
            .await
            .context("查询 qBittorrent 文件列表失败")?;
        if resp.status() == StatusCode::NOT_FOUND {
            return Ok(Vec::new());
        }
        if !resp.status().is_success() {
            return Err(anyhow!(
                "查询 qBittorrent 文件列表失败（HTTP {}）",
                resp.status().as_u16()
            ));
        }
        let files: Vec<QbitFileEntry> = resp.json().await.unwrap_or_default();
        Ok(files)
    }

    async fn export_torrent_bytes(&self, hash: &str) -> Result<Bytes> {
        let resp = self
            .get_authed("/api/v2/torrents/export", &[("hash", hash)])
            .await?;
        if !resp.status().is_success() {
            return Err(anyhow!("导出种子失败"));
        }
        let bytes = resp.bytes().await?;
        if bytes.is_empty() {
            return Err(anyhow!("导出的种子为空"));
        }
        Ok(bytes)
    }

    async fn submit_magnet_to_qbit(
        &self,
        magnet_url: &str,
        start_paused: bool,
        for_inspect: bool,
    ) -> Result<()> {
        let save_path = self.effective_save_path();
        let paused_str = if start_paused { "true" } else { "false" };
        let first_last_str = if for_inspect { "false" } else { "true" };
        let form = vec![
            ("urls", magnet_url),
            ("savepath", save_path.as_str()),
            ("paused", paused_str),
            ("stopped", paused_str),
            ("sequentialDownload", "false"),
            ("firstLastPiecePrio", first_last_str),
        ];
        let resp = self.post_form_authed("/api/v2/torrents/add", &form).await?;
        if !resp.status().is_success() {
            let status = resp.status().as_u16();
            let text = resp.text().await.unwrap_or_default();
            return Err(anyhow!("qBittorrent 拒绝磁力任务（HTTP {status}）: {text}"));
        }
        Ok(())
    }

    async fn submit_torrent_bytes_to_qbit(
        &self,
        hash: &str,
        torrent_bytes: &[u8],
        start_paused: bool,
    ) -> Result<()> {
        let save_path = self.effective_save_path();
        let paused_str = if start_paused { "true" } else { "false" };
        let boundary = "----JiyiBoxQbitBoundary7f9a3e2c";
        let mut body = Vec::with_capacity(torrent_bytes.len() + 1024);

        let text_fields = [
            ("savepath", save_path.as_str()),
            ("paused", paused_str),
            ("stopped", paused_str),
            ("sequentialDownload", "false"),
            ("firstLastPiecePrio", "true"),
        ];
        for (name, val) in text_fields {
            body.extend_from_slice(
                format!(
                    "--{boundary}\r\nContent-Disposition: form-data; name=\"{name}\"\r\n\r\n{val}\r\n"
                )
                .as_bytes(),
            );
        }

        body.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Disposition: form-data; name=\"torrents\"; filename=\"{hash}.torrent\"\r\nContent-Type: application/x-bittorrent\r\n\r\n"
            )
            .as_bytes(),
        );
        body.extend_from_slice(torrent_bytes);
        body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());

        let content_type = format!("multipart/form-data; boundary={boundary}");
        let resp = self
            .post_raw_authed("/api/v2/torrents/add", &content_type, Bytes::from(body))
            .await?;
        if !resp.status().is_success() {
            let status = resp.status().as_u16();
            let text = resp.text().await.unwrap_or_default();
            return Err(anyhow!("qBittorrent 拒绝种子文件（HTTP {status}）: {text}"));
        }
        Ok(())
    }

    async fn attach_extra_trackers(&self, hash: &str, extra: &[String]) -> Result<()> {
        let mut all = Vec::with_capacity(DEFAULT_PUBLIC_TRACKERS.len() + extra.len());
        let mut seen = HashSet::new();
        for t in extra.iter().map(String::as_str).chain(DEFAULT_PUBLIC_TRACKERS.iter().copied()) {
            let trimmed = t.trim();
            if !trimmed.is_empty() && seen.insert(trimmed.to_string()) {
                all.push(trimmed);
            }
        }
        let joined = all.join("\n");
        let _ = self
            .post_form_authed(
                "/api/v2/torrents/addTrackers",
                &[("hash", hash), ("urls", joined.as_str())],
            )
            .await;
        Ok(())
    }

    async fn set_file_priority(&self, hash: &str, ids_pipe: &str, priority: i32) -> Result<()> {
        let prio_str = priority.to_string();
        let resp = self
            .post_form_authed(
                "/api/v2/torrents/filePrio",
                &[("hash", hash), ("id", ids_pipe), ("priority", prio_str.as_str())],
            )
            .await?;
        if !resp.status().is_success() {
            return Err(anyhow!("设置文件下载优先级失败"));
        }
        Ok(())
    }

    async fn pause_by_hash(&self, hash: &str) -> Result<()> {
        // qBittorrent 5.x uses `/stop`; 4.x uses `/pause`
        let resp = self
            .post_form_authed("/api/v2/torrents/stop", &[("hashes", hash)])
            .await?;
        if resp.status() == StatusCode::NOT_FOUND {
            let fallback = self
                .post_form_authed("/api/v2/torrents/pause", &[("hashes", hash)])
                .await?;
            if !fallback.status().is_success() {
                return Err(anyhow!("暂停 qBittorrent 任务失败（HTTP {}）", fallback.status().as_u16()));
            }
            return Ok(());
        }
        if !resp.status().is_success() {
            return Err(anyhow!("暂停 qBittorrent 任务失败（HTTP {}）", resp.status().as_u16()));
        }
        Ok(())
    }

    async fn resume_by_hash(&self, hash: &str) -> Result<()> {
        // qBittorrent 5.x uses `/start`; 4.x uses `/resume`
        let resp = self
            .post_form_authed("/api/v2/torrents/start", &[("hashes", hash)])
            .await?;
        if resp.status() == StatusCode::NOT_FOUND {
            let fallback = self
                .post_form_authed("/api/v2/torrents/resume", &[("hashes", hash)])
                .await?;
            if !fallback.status().is_success() {
                return Err(anyhow!("恢复 qBittorrent 任务失败（HTTP {}）", fallback.status().as_u16()));
            }
            return Ok(());
        }
        if !resp.status().is_success() {
            return Err(anyhow!("恢复 qBittorrent 任务失败（HTTP {}）", resp.status().as_u16()));
        }
        Ok(())
    }

    async fn delete_by_hash(&self, hash: &str, delete_files: bool) -> Result<()> {
        let del = if delete_files { "true" } else { "false" };
        let resp = self
            .post_form_authed(
                "/api/v2/torrents/delete",
                &[("hashes", hash), ("deleteFiles", del)],
            )
            .await?;
        if !resp.status().is_success() {
            return Err(anyhow!(
                "删除 qBittorrent 任务失败（HTTP {}）",
                resp.status().as_u16()
            ));
        }
        Ok(())
    }

    async fn login(&self, failed_cookie: Option<&str>) -> Result<()> {
        let _guard = self.login_lock.lock().await;
        // If another concurrent request already refreshed the session cookie, reuse it.
        {
            let current = self.sid_cookie.read().await;
            if let Some(ref cur) = *current
                && failed_cookie != Some(cur.as_str())
            {
                return Ok(());
            }
        }

        let url = format!("{}/api/v2/auth/login", self.cfg.url);
        let resp = self
            .http
            .post(&url)
            .header(header::ORIGIN, &self.origin_header)
            .header(header::REFERER, &self.referer_header)
            .form(&[
                ("username", self.cfg.username.as_str()),
                ("password", self.cfg.password.as_str()),
            ])
            .send()
            .await
            .with_context(|| format!("连接 qBittorrent 登录接口失败: {url}"))?;

        let status = resp.status();
        let cookies: Vec<String> = resp
            .headers()
            .get_all(header::SET_COOKIE)
            .iter()
            .filter_map(|v| v.to_str().ok())
            .filter_map(|raw| {
                let first = raw.split(';').next()?.trim();
                let (name, value) = first.split_once('=')?;
                let name = name.trim();
                let value = value.trim();
                if !name.is_empty() && !value.is_empty() {
                    Some(format!("{name}={value}"))
                } else {
                    None
                }
            })
            .collect();
        let body = resp.text().await.unwrap_or_default();
        let trimmed_body = body.trim();

        if !status.is_success() {
            if status == StatusCode::FORBIDDEN && trimmed_body.to_ascii_lowercase().contains("banned")
            {
                return Err(anyhow!(
                    "qBittorrent 登录失败（HTTP 403：来源 IP 已被 qBittorrent 暂时封禁），请重启 qBittorrent 容器解除封禁，并在 qBittorrent.conf 中设置 WebUI\\MaxAuthenticationFailCount=0 关闭封禁"
                ));
            }
            if status == StatusCode::UNAUTHORIZED {
                return Err(anyhow!(
                    "qBittorrent 登录失败（HTTP 401：用户名/密码不匹配或 CSRF 校验被拒），请核对 QBIT_USERNAME / QBIT_PASSWORD"
                ));
            }
            let detail = if trimmed_body.is_empty() {
                String::new()
            } else {
                format!("（{trimmed_body}）")
            };
            return Err(anyhow!(
                "qBittorrent 登录失败（HTTP {}）{detail}，请检查 QBIT_USERNAME / QBIT_PASSWORD 或重启 qBittorrent 容器",
                status.as_u16()
            ));
        }

        if trimmed_body.eq_ignore_ascii_case("Fails.") {
            return Err(anyhow!("qBittorrent 用户名或密码错误，请核对 QBIT_USERNAME / QBIT_PASSWORD"));
        }

        // qBittorrent <= 5.1 uses `SID=...` (200 OK "Ok.");
        // qBittorrent >= 5.2 uses `QBT_SID_<port>=...` (204 No Content).
        let sid = cookies
            .iter()
            .find(|c| c.starts_with("QBT_SID_") || c.starts_with("SID="))
            .cloned()
            .or_else(|| {
                if cookies.is_empty() {
                    None
                } else {
                    Some(cookies.join("; "))
                }
            });

        if let Some(cookie) = sid {
            let mut guard = self.sid_cookie.write().await;
            *guard = Some(cookie);
        }
        Ok(())
    }

    async fn get_authed(&self, path: &str, query: &[(&str, &str)]) -> Result<reqwest::Response> {
        let url = format!("{}{}", self.cfg.url, path);
        for attempt in 0..2 {
            let cookie_snap = self.sid_cookie.read().await.clone();
            let mut req = self
                .http
                .get(&url)
                .header(header::ORIGIN, &self.origin_header)
                .header(header::REFERER, &self.referer_header)
                .query(query);
            if let Some(ref cookie) = cookie_snap {
                req = req.header(header::COOKIE, cookie);
            }
            let resp = req
                .send()
                .await
                .with_context(|| format!("请求 qBittorrent 失败: {url}"))?;
            if (resp.status() == StatusCode::FORBIDDEN || resp.status() == StatusCode::UNAUTHORIZED)
                && attempt == 0
            {
                self.login(cookie_snap.as_deref()).await?;
                continue;
            }
            return Ok(resp);
        }
        Err(anyhow!("qBittorrent 鉴权失败，请检查账号密码或重启 qBittorrent 容器"))
    }

    async fn post_form_authed(
        &self,
        path: &str,
        form: &[(&str, &str)],
    ) -> Result<reqwest::Response> {
        let url = format!("{}{}", self.cfg.url, path);
        for attempt in 0..2 {
            let cookie_snap = self.sid_cookie.read().await.clone();
            let mut req = self
                .http
                .post(&url)
                .header(header::ORIGIN, &self.origin_header)
                .header(header::REFERER, &self.referer_header)
                .form(form);
            if let Some(ref cookie) = cookie_snap {
                req = req.header(header::COOKIE, cookie);
            }
            let resp = req
                .send()
                .await
                .with_context(|| format!("请求 qBittorrent 失败: {url}"))?;
            if (resp.status() == StatusCode::FORBIDDEN || resp.status() == StatusCode::UNAUTHORIZED)
                && attempt == 0
            {
                self.login(cookie_snap.as_deref()).await?;
                continue;
            }
            return Ok(resp);
        }
        Err(anyhow!("qBittorrent 鉴权失败，请检查账号密码或重启 qBittorrent 容器"))
    }

    async fn post_raw_authed(
        &self,
        path: &str,
        content_type: &str,
        body: Bytes,
    ) -> Result<reqwest::Response> {
        let url = format!("{}{}", self.cfg.url, path);
        for attempt in 0..2 {
            let cookie_snap = self.sid_cookie.read().await.clone();
            let mut req = self
                .http
                .post(&url)
                .header(header::ORIGIN, &self.origin_header)
                .header(header::REFERER, &self.referer_header)
                .header(header::CONTENT_TYPE, content_type)
                .body(body.clone());
            if let Some(ref cookie) = cookie_snap {
                req = req.header(header::COOKIE, cookie);
            }
            let resp = req
                .send()
                .await
                .with_context(|| format!("上传种子到 qBittorrent 失败: {url}"))?;
            if (resp.status() == StatusCode::FORBIDDEN || resp.status() == StatusCode::UNAUTHORIZED)
                && attempt == 0
            {
                self.login(cookie_snap.as_deref()).await?;
                continue;
            }
            return Ok(resp);
        }
        Err(anyhow!("qBittorrent 鉴权失败，请检查账号密码或重启 qBittorrent 容器"))
    }

    fn get_cached_torrent(&self, info_hash_lower: &str) -> Option<Bytes> {
        self.torrent_cache
            .lock()
            .ok()
            .and_then(|g| g.get(info_hash_lower).cloned())
    }

    fn put_cached_torrent(&self, info_hash_lower: &str, bytes: Bytes) {
        if let Ok(mut guard) = self.torrent_cache.lock() {
            if guard.len() >= MAX_CACHED_TORRENTS && !guard.contains_key(info_hash_lower) {
                if let Some(first_key) = guard.keys().next().cloned() {
                    guard.remove(&first_key);
                }
            }
            guard.insert(info_hash_lower.to_string(), bytes);
        }
    }
}

fn dto_from_qbit_files(
    hash: &str,
    torrent_name: Option<String>,
    raw_files: &[QbitFileEntry],
) -> InspectResponseDto {
    let mut total_bytes = 0u64;
    let files: Vec<FileInfoDto> = raw_files
        .iter()
        .enumerate()
        .map(|(pos, f)| {
            let len = f.size.max(0) as u64;
            total_bytes = total_bytes.saturating_add(len);
            let display_name = f
                .name
                .rsplit(['/', '\\'])
                .next()
                .unwrap_or(&f.name)
                .to_string();
            FileInfoDto {
                id: f.index.unwrap_or(pos),
                name: display_name,
                path: f.name.clone(),
                length: len,
                included: true,
                progress_bytes: 0,
            }
        })
        .collect();

    let name = torrent_name
        .or_else(|| files.first().map(|f| f.name.clone()))
        .unwrap_or_else(|| hash.to_string());

    InspectResponseDto {
        info_hash: hash.to_string(),
        name,
        total_bytes,
        files,
    }
}

fn summary_from_qbit(id: usize, t: &QbitTorrentInfo, file_count: usize) -> TorrentSummaryDto {
    let raw_state = t.state.as_str();
    let total_bytes = if t.size > 0 {
        t.size as u64
    } else if t.total_size > 0 {
        t.total_size as u64
    } else {
        0
    };
    let finished = t.progress >= 0.9999 && total_bytes > 0
        || matches!(
            raw_state,
            "uploading" | "stalledUP" | "queuedUP" | "forcedUP" | "pausedUP" | "stoppedUP" | "checkingUP"
        );

    let state = match raw_state {
        "metaDL" | "forcedMetaDL" | "allocating" | "checkingDL" | "checkingResumeData" | "moving" => {
            "initializing"
        }
        "pausedDL" | "stoppedDL" | "pausedUP" | "stoppedUP" => "paused",
        "error" | "missingFiles" => "error",
        _ => "live",
    }
    .to_string();

    let progress_bytes = if finished && total_bytes > 0 {
        total_bytes
    } else if t.completed > 0 {
        t.completed as u64
    } else if t.downloaded > 0 {
        (t.downloaded as u64).min(total_bytes.max(t.downloaded as u64))
    } else {
        ((total_bytes as f64) * t.progress.clamp(0.0, 1.0)).round() as u64
    };

    let peers_live = (t.num_seeds.max(0) + t.num_leechs.max(0)) as u32;
    let peers_live_seeders = t.num_seeds.max(0) as u32;
    let swarm_total = (t.num_complete.max(0) + t.num_incomplete.max(0)) as u32;
    let peers_seen = swarm_total.max(peers_live);

    let output_folder = if !t.content_path.trim().is_empty() {
        t.content_path.clone()
    } else {
        t.save_path.clone()
    };

    let error = if raw_state == "error" {
        Some("qBittorrent 报告任务错误，请检查磁盘空间或权限".to_string())
    } else if raw_state == "missingFiles" {
        Some("qBittorrent 报告本地文件丢失".to_string())
    } else {
        None
    };

    TorrentSummaryDto {
        id,
        info_hash: t.hash.to_ascii_lowercase(),
        name: if t.name.trim().is_empty() {
            t.hash.clone()
        } else {
            t.name.clone()
        },
        state,
        finished,
        output_folder,
        total_bytes,
        progress_bytes,
        uploaded_bytes: t.uploaded.max(0) as u64,
        download_speed_bps: t.dlspeed.max(0) as f64,
        upload_speed_bps: t.upspeed.max(0) as f64,
        peers_live,
        peers_seen,
        peers_connecting: 0,
        peers_queued: 0,
        peers_dead: 0,
        peers_not_needed: 0,
        peers_live_tcp: 0,
        peers_live_utp: 0,
        peers_live_seeders,
        is_private: t.is_private.unwrap_or(false),
        file_count,
        error,
    }
}

fn push_sanitized_rel(base: &mut PathBuf, rel: &str) -> Result<()> {
    let cleaned = rel.trim().replace('\\', "/");
    for seg in cleaned.split('/') {
        if seg.is_empty() || seg == "." {
            continue;
        }
        if seg == ".." || seg.contains('\0') {
            return Err(anyhow!("检测到非法路径段: {seg}"));
        }
        let p = Path::new(seg);
        if p.components().any(|c| !matches!(c, Component::Normal(_))) {
            return Err(anyhow!("检测到越界路径段: {seg}"));
        }
        base.push(seg);
    }
    Ok(())
}

fn append_qb_ext(path: &Path) -> PathBuf {
    let mut os = path.as_os_str().to_os_string();
    os.push(".!qB");
    PathBuf::from(os)
}
