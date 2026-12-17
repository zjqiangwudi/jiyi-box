use std::{
    collections::{HashMap, HashSet},
    net::SocketAddr,
    path::PathBuf,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use anyhow::{Context, Result, anyhow};
use base64::Engine as _;
use bytes::Bytes;
use librqbit::{
    AddTorrent, AddTorrentOptions, AddTorrentResponse, Api, ConnectionOptions, DhtSessionConfig,
    ListenerMode, ListenerOptions, PeerConnectionOptions, Session, SessionOptions,
    SessionPersistenceConfig, TorrentStats, TorrentStatsState,
    api::{ApiTorrentListOpts, TorrentIdOrHash},
    dht::DhtPersistenceConfig,
};
use librqbit_core::{
    magnet::Magnet,
    torrent_metainfo::{ValidatedTorrentMetaV1Info, torrent_from_bytes},
};
use serde::Serialize;

const INSPECT_TIMEOUT: Duration = Duration::from_secs(75);
const PUBLIC_CACHE_DIRECT_WAIT: Duration = Duration::from_secs(4);
const MAX_P2P_PANIC_RETRIES: usize = 3;
const MAX_CACHED_TORRENTS: usize = 64;

/// High-availability global & China-friendly public trackers.
/// Injected into `SessionOptions.trackers` so `librqbit` actually attaches them to ALL magnet links
/// (upstream `librqbit 9.1` ignores `AddTorrentOptions.trackers` for magnet URLs!).
pub const DEFAULT_PUBLIC_TRACKERS: &[&str] = &[
    "udp://tracker.opentrackr.org:1337/announce",
    "http://tracker.opentrackr.org:1337/announce",
    "udp://open.stealth.si:80/announce",
    "udp://tracker.torrent.eu.org:451/announce",
    "udp://exodus.desync.com:6969/announce",
    "udp://open.demonii.com:1337/announce",
    "udp://tracker.openbittorrent.com:6969/announce",
    "http://tracker.openbittorrent.com:80/announce",
    "udp://tracker.dler.org:6969/announce",
    "http://tracker.dler.org:6969/announce",
    "udp://tracker.bittor.pw:1337/announce",
    "udp://opentracker.io:6969/announce",
    "udp://tracker.tiny-vps.com:6969/announce",
    "udp://retracker01-msk-virt.corbina.net:80/announce",
    "udp://tracker.moeking.me:6969/announce",
    "udp://explodie.org:6969/announce",
    "udp://tracker.theoks.net:6969/announce",
    "udp://tracker-udp.gbitt.info:80/announce",
    "udp://uploads.gamecoast.net:6969/announce",
    "udp://tracker.tryhackx.org:6969/announce",
    "udp://p4p.arenabg.com:1337/announce",
    "udp://tracker.srv00.com:6969/announce",
    "udp://tracker.qu.ax:6969/announce",
    "udp://www.torrent.eu.org:451/announce",
    "udp://tracker.filemail.com:6969/announce",
    "https://tracker.tamersunion.org:443/announce",
    "https://tracker.bt4g.com:443/announce",
    "https://tracker.gbitt.info:443/announce",
    "https://tracker.lilithraws.org:443/announce",
    "https://tr.burnabyhighstar.com:443/announce",
    "https://tracker.yemekyedim.com:443/announce",
    "http://tracker.gbitt.info:80/announce",
    "http://tracker.bt4g.com:2095/announce",
    "http://tracker.mywaifu.best:6969/announce",
    "http://tracker.files.fm:6969/announce",
    "http://open.acgnxtracker.com:80/announce",
    "http://tracker.renfei.net:8080/announce",
    "https://tracker.renfei.net:443/announce",
    "udp://tracker.0x7c0.com:6969/announce",
    "udp://open.demonoid.ch:6969/announce",
];

const DEFAULT_DHT_BOOTSTRAP: &[&str] = &[
    "router.bittorrent.com:6881",
    "router.utorrent.com:6881",
    "dht.transmissionbt.com:6881",
    "dht.aelitis.com:6881",
    "dht.libtorrent.org:25401",
    "router.silotis.us:6881",
];

#[derive(Debug, Clone, Serialize)]
pub struct FileInfoDto {
    pub id: usize,
    pub name: String,
    pub path: String,
    pub length: u64,
    pub included: bool,
    pub progress_bytes: u64,
}

#[derive(Debug, Clone, Serialize)]
pub struct InspectResponseDto {
    pub info_hash: String,
    pub name: String,
    pub total_bytes: u64,
    pub files: Vec<FileInfoDto>,
}

#[derive(Debug, Clone, Serialize)]
pub struct TorrentSummaryDto {
    pub id: usize,
    pub info_hash: String,
    pub name: String,
    pub state: String,
    pub finished: bool,
    pub output_folder: String,
    pub total_bytes: u64,
    pub progress_bytes: u64,
    pub uploaded_bytes: u64,
    pub download_speed_bps: f64,
    pub upload_speed_bps: f64,
    pub peers_live: u32,
    pub peers_seen: u32,
    pub peers_connecting: u32,
    pub peers_queued: u32,
    pub peers_dead: u32,
    pub peers_not_needed: u32,
    pub peers_live_tcp: u32,
    pub peers_live_utp: u32,
    pub peers_live_seeders: u32,
    pub is_private: bool,
    pub file_count: usize,
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct TorrentDetailDto {
    #[serde(flatten)]
    pub summary: TorrentSummaryDto,
    pub files: Vec<FileInfoDto>,
}

#[derive(Debug, Clone)]
pub struct ParsedMagnet {
    pub magnet_url: String,
    pub info_hash: String,
    pub trackers: Vec<String>,
}

/// Automatically aborts an inner spawned Tokio task when dropped (e.g. on timeout or race cancel).
struct AbortOnDrop(tokio::task::AbortHandle);

impl Drop for AbortOnDrop {
    fn drop(&mut self) {
        self.0.abort();
    }
}

#[derive(Clone)]
pub struct MagnetEngine {
    session: Arc<Session>,
    api: Api,
    download_dir: PathBuf,
    http: reqwest::Client,
    torrent_cache: Arc<Mutex<HashMap<String, Bytes>>>,
}

impl MagnetEngine {
    pub async fn new(download_dir: PathBuf, persistence_dir: PathBuf) -> Result<Self> {
        tokio::fs::create_dir_all(&download_dir)
            .await
            .with_context(|| format!("创建下载目录失败: {}", download_dir.display()))?;
        tokio::fs::create_dir_all(&persistence_dir)
            .await
            .with_context(|| format!("创建持久化目录失败: {}", persistence_dir.display()))?;

        let dht_file = persistence_dir.join("dht.json");
        let session_dir = persistence_dir.join("session");
        tokio::fs::create_dir_all(&session_dir).await.ok();

        let opts = SessionOptions {
            dht: Some(DhtSessionConfig {
                bootstrap_addrs: Some(
                    DEFAULT_DHT_BOOTSTRAP
                        .iter()
                        .map(|s| (*s).to_string())
                        .collect(),
                ),
                port: None,
                persistence: Some(DhtPersistenceConfig {
                    dump_interval: Some(Duration::from_secs(60)),
                    config_filename: Some(dht_file),
                }),
            }),
            listen: Some(ListenerOptions {
                mode: ListenerMode::TcpAndUtp,
                enable_upnp_port_forwarding: true,
                ..Default::default()
            }),
            connect: Some(ConnectionOptions {
                enable_tcp: true,
                proxy_url: None,
                peer_opts: Some(PeerConnectionOptions {
                    connect_timeout: Some(Duration::from_secs(15)),
                    read_write_timeout: Some(Duration::from_secs(20)),
                    ..Default::default()
                }),
            }),
            trackers: default_tracker_urls(),
            peer_limit: Some(200),
            fastresume: true,
            persistence: Some(SessionPersistenceConfig::Json {
                folder: Some(session_dir),
            }),
            // Keep default matching peer_id (`-rQ...`) and client name (`rqbit ...`) so
            // PeerBanHelper / qBittorrent-EE anti-leech filters don't kick us for ID mismatch.
            client_name_and_version: None,
            ..Default::default()
        };

        let session = Session::new_with_opts(download_dir.clone(), opts)
            .await
            .context("初始化 librqbit 会话失败")?;
        let api = Api::new(session.clone(), None);

        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(12))
            .connect_timeout(Duration::from_secs(6))
            .user_agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) JiyiBox/0.1")
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());

        Ok(Self {
            session,
            api,
            download_dir,
            http,
            torrent_cache: Arc::new(Mutex::new(HashMap::new())),
        })
    }

    pub fn download_dir(&self) -> &PathBuf {
        &self.download_dir
    }

    pub fn api(&self) -> &Api {
        &self.api
    }

    pub async fn inspect_magnet(&self, magnet: &str) -> Result<InspectResponseDto> {
        self.inspect_magnet_with_peers(magnet, None).await
    }

    pub async fn inspect_magnet_with_peers(
        &self,
        magnet: &str,
        initial_peers: Option<Vec<SocketAddr>>,
    ) -> Result<InspectResponseDto> {
        let parsed = parse_and_normalize_magnet(magnet)?;

        // 1. Fast path: already managed in session
        if let Some(id) = self.find_managed_id_by_hash(&parsed.info_hash)
            && let Ok(detail) = self.get_torrent_detail(id)
        {
            let total_bytes = detail.files.iter().map(|f| f.length).sum();
            return Ok(InspectResponseDto {
                info_hash: detail.summary.info_hash,
                name: detail.summary.name,
                total_bytes,
                files: detail.files,
            });
        }

        // 2. Fast path: already resolved & cached in memory
        if let Some(cached_bytes) = self.get_cached_torrent(&parsed.info_hash)
            && let Ok(dto) = inspect_from_torrent_bytes(&cached_bytes, &parsed.info_hash)
        {
            return Ok(dto);
        }

        // 3. Direct peer test path (unit tests with local seeder)
        if initial_peers.is_some() {
            let (dto, maybe_bytes) = self
                .inspect_p2p_with_retry(&parsed.magnet_url, initial_peers, INSPECT_TIMEOUT)
                .await?;
            if let Some(bytes) = maybe_bytes {
                self.put_cached_torrent(&parsed.info_hash, bytes);
            }
            return Ok(dto);
        }

        // 4. Production path: race public .torrent cache against panic-isolated P2P resolution
        let http = self.http.clone();
        let hash_for_cache = parsed.info_hash.clone();
        let mut cache_handle = tokio::spawn(async move {
            fetch_torrent_from_public_cache(&http, &hash_for_cache).await
        });
        let _cache_guard = AbortOnDrop(cache_handle.abort_handle());

        let engine_for_p2p = self.clone();
        let url_for_p2p = parsed.magnet_url.clone();
        let mut p2p_handle = tokio::spawn(async move {
            engine_for_p2p
                .inspect_p2p_with_retry(&url_for_p2p, None, INSPECT_TIMEOUT)
                .await
        });
        let _p2p_guard = AbortOnDrop(p2p_handle.abort_handle());

        let mut cache_done = false;
        loop {
            tokio::select! {
                res = &mut cache_handle, if !cache_done => {
                    cache_done = true;
                    if let Ok(Ok(bytes)) = res
                        && let Ok(dto) = inspect_from_torrent_bytes(&bytes, &parsed.info_hash)
                    {
                        tracing::info!(info_hash = %parsed.info_hash, "通过公共种子缓存快速解析成功");
                        self.put_cached_torrent(&parsed.info_hash, bytes);
                        p2p_handle.abort();
                        return Ok(dto);
                    }
                    // Public cache missed or unreachable -> let P2P continue cleanly
                }
                res = &mut p2p_handle => {
                    cache_handle.abort();
                    match res {
                        Ok(Ok((dto, maybe_bytes))) => {
                            if let Some(bytes) = maybe_bytes {
                                self.put_cached_torrent(&parsed.info_hash, bytes);
                            }
                            return Ok(dto);
                        }
                        Ok(Err(e)) => return Err(e),
                        Err(join_err) => {
                            return Err(anyhow!(
                                "解析磁力元数据时遇到异常节点已拦截（{join_err}），请重试"
                            ));
                        }
                    }
                }
            }
        }
    }

    async fn inspect_p2p_with_retry(
        &self,
        magnet_url: &str,
        initial_peers: Option<Vec<SocketAddr>>,
        total_timeout: Duration,
    ) -> Result<(InspectResponseDto, Option<Bytes>)> {
        let deadline = Instant::now() + total_timeout;
        let disable_trackers = initial_peers.is_some();

        for attempt in 1..=MAX_P2P_PANIC_RETRIES {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }

            let session = self.session.clone();
            let url = magnet_url.to_string();
            let peers = initial_peers.clone();

            // Run inside `tokio::spawn` so any panic in upstream `librqbit`'s `peer_info_reader`
            // (triggered by malformed `ut_metadata` packets from non-standard peers) is caught cleanly
            // instead of aborting the Axum HTTP connection!
            let task = tokio::spawn(async move {
                let opts = AddTorrentOptions {
                    list_only: true,
                    overwrite: true,
                    disable_trackers,
                    initial_peers: peers,
                    ..Default::default()
                };
                session.add_torrent(AddTorrent::from_url(url), Some(opts)).await
            });
            let _guard = AbortOnDrop(task.abort_handle());

            let joined = match tokio::time::timeout(remaining, task).await {
                Ok(j) => j,
                Err(_) => {
                    return Err(anyhow!(
                        "解析磁力元数据超时（{}秒），该资源可能做种节点过少或已失效",
                        total_timeout.as_secs()
                    ));
                }
            };

            match joined {
                Ok(Ok(AddTorrentResponse::ListOnly(list))) => {
                    let dto = dto_from_validated_info(&list.info, list.info_hash.as_string());
                    let bytes = if list.torrent_bytes.is_empty() {
                        None
                    } else {
                        Some(list.torrent_bytes)
                    };
                    return Ok((dto, bytes));
                }
                Ok(Ok(
                    AddTorrentResponse::AlreadyManaged(id, _) | AddTorrentResponse::Added(id, _),
                )) => {
                    let detail = self.get_torrent_detail(id)?;
                    let total_bytes = detail.files.iter().map(|f| f.length).sum();
                    return Ok((
                        InspectResponseDto {
                            info_hash: detail.summary.info_hash,
                            name: detail.summary.name,
                            total_bytes,
                            files: detail.files,
                        },
                        None,
                    ));
                }
                Ok(Err(e)) => {
                    return Err(anyhow!("解析磁力链接失败: {e:#}"));
                }
                Err(join_err) if join_err.is_panic() && attempt < MAX_P2P_PANIC_RETRIES => {
                    tracing::warn!(
                        attempt,
                        "P2P 元数据解析遇到异常节点导致内部 Panic，自动重试"
                    );
                    tokio::time::sleep(Duration::from_millis(300)).await;
                    continue;
                }
                Err(join_err) => {
                    return Err(anyhow!(
                        "远端做种节点返回了异常元数据导致解析中断（{join_err}），请稍后重试"
                    ));
                }
            }
        }

        Err(anyhow!(
            "解析磁力元数据超时（{}秒），请检查网络或确认资源有活跃做种节点",
            total_timeout.as_secs()
        ))
    }

    pub async fn add_torrent(
        &self,
        magnet: &str,
        only_files: Option<Vec<usize>>,
        output_folder: Option<String>,
    ) -> Result<TorrentSummaryDto> {
        self.add_torrent_with_peers(magnet, only_files, output_folder, None)
            .await
    }

    pub async fn add_torrent_with_peers(
        &self,
        magnet: &str,
        only_files: Option<Vec<usize>>,
        output_folder: Option<String>,
        initial_peers: Option<Vec<SocketAddr>>,
    ) -> Result<TorrentSummaryDto> {
        let parsed = parse_and_normalize_magnet(magnet)?;
        let cleaned_output = output_folder
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .filter(|s| PathBuf::from(s) != self.download_dir);

        if let Some(ref folder) = cleaned_output {
            tokio::fs::create_dir_all(folder)
                .await
                .with_context(|| format!("无法创建目标下载目录: {folder}"))?;
        }

        let cleaned_files = only_files.filter(|v| !v.is_empty());
        let disable_trackers = initial_peers.is_some();

        // Try memory cache first (0ms start after inspect_magnet!).
        // If user skipped inspect ("直接全部下载"), give public cache a brief 4s head-start
        // so cold torrents can also start instantaneously without hitting P2P metadata wait.
        let mut cached_torrent_bytes = self.get_cached_torrent(&parsed.info_hash);
        if cached_torrent_bytes.is_none() && initial_peers.is_none() {
            if let Ok(Ok(bytes)) = tokio::time::timeout(
                PUBLIC_CACHE_DIRECT_WAIT,
                fetch_torrent_from_public_cache(&self.http, &parsed.info_hash),
            )
            .await
            {
                self.put_cached_torrent(&parsed.info_hash, bytes.clone());
                cached_torrent_bytes = Some(bytes);
            }
        }

        let deadline = Instant::now() + INSPECT_TIMEOUT;

        for attempt in 1..=MAX_P2P_PANIC_RETRIES {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                break;
            }

            let session = self.session.clone();
            let magnet_url = parsed.magnet_url.clone();
            let extra_trackers = parsed.trackers.clone();
            let files_opt = cleaned_files.clone();
            let output_opt = cleaned_output.clone();
            let peers_opt = initial_peers.clone();
            let bytes_opt = cached_torrent_bytes.clone();

            let task = tokio::spawn(async move {
                let opts = AddTorrentOptions {
                    overwrite: true,
                    only_files: files_opt,
                    output_folder: output_opt,
                    disable_trackers,
                    initial_peers: peers_opt,
                    trackers: if disable_trackers || extra_trackers.is_empty() {
                        None
                    } else {
                        Some(extra_trackers)
                    },
                    ..Default::default()
                };
                let add = match bytes_opt {
                    Some(bytes) => AddTorrent::TorrentFileBytes(bytes),
                    None => AddTorrent::from_url(magnet_url),
                };
                session.add_torrent(add, Some(opts)).await
            });
            let _guard = AbortOnDrop(task.abort_handle());

            let joined = match tokio::time::timeout(remaining, task).await {
                Ok(j) => j,
                Err(_) => {
                    return Err(anyhow!(
                        "添加磁力任务超时（{}秒），未能连接到有效做种节点",
                        INSPECT_TIMEOUT.as_secs()
                    ));
                }
            };

            match joined {
                Ok(Ok(resp)) => {
                    let id = match resp {
                        AddTorrentResponse::Added(id, _) => id,
                        AddTorrentResponse::AlreadyManaged(id, h) => {
                            if let Some(files) = cleaned_files {
                                let set = files.into_iter().collect();
                                let _ = self.session.update_only_files(&h, &set).await;
                            }
                            let _ = self.session.unpause(&h).await;
                            id
                        }
                        AddTorrentResponse::ListOnly(_) => {
                            return Err(anyhow!("内部错误：添加任务返回了只读列表状态"));
                        }
                    };
                    let detail = self.get_torrent_detail(id)?;
                    return Ok(detail.summary);
                }
                Ok(Err(e)) => {
                    // If cached torrent bytes failed for any unexpected reason, fall back to magnet URL
                    if cached_torrent_bytes.is_some() {
                        cached_torrent_bytes = None;
                        continue;
                    }
                    return Err(anyhow!("添加磁力任务失败: {e:#}"));
                }
                Err(join_err) if join_err.is_panic() && attempt < MAX_P2P_PANIC_RETRIES => {
                    tracing::warn!(
                        attempt,
                        "添加磁力任务遇到异常节点导致内部 Panic，自动重试"
                    );
                    tokio::time::sleep(Duration::from_millis(300)).await;
                    continue;
                }
                Err(join_err) => {
                    return Err(anyhow!(
                        "远端节点元数据异常导致添加任务中断（{join_err}），请重试"
                    ));
                }
            }
        }

        Err(anyhow!(
            "添加磁力任务超时（{}秒），未能连接到有效节点",
            INSPECT_TIMEOUT.as_secs()
        ))
    }

    pub fn list_torrents(&self) -> Vec<TorrentSummaryDto> {
        let mut items = self
            .api
            .api_torrent_list_ext(ApiTorrentListOpts { with_stats: true })
            .torrents
            .into_iter()
            .filter_map(|item| {
                let id = item.id?;
                let stats = item.stats?;
                let (file_count, is_private) = self
                    .session
                    .get(TorrentIdOrHash::Id(id))
                    .and_then(|h| {
                        h.metadata.load().as_ref().map(|m| {
                            (
                                m.info.iter_file_lengths().count(),
                                m.info.info().private,
                            )
                        })
                    })
                    .unwrap_or((0, false));
                Some(build_summary(
                    id,
                    item.info_hash,
                    item.name,
                    item.output_folder,
                    file_count,
                    is_private,
                    &stats,
                ))
            })
            .collect::<Vec<_>>();

        items.sort_by(|a, b| b.id.cmp(&a.id));
        items
    }

    pub fn get_torrent_detail(&self, id: usize) -> Result<TorrentDetailDto> {
        let idx = TorrentIdOrHash::Id(id);
        let details = self
            .api
            .api_torrent_details(idx)
            .map_err(|e| anyhow!("{e}"))?;
        let stats = self.api.api_stats_v1(idx).map_err(|e| anyhow!("{e}"))?;

        let files = details
            .files
            .unwrap_or_default()
            .into_iter()
            .enumerate()
            .map(|(file_id, f)| {
                let display_name = f
                    .components
                    .last()
                    .cloned()
                    .unwrap_or_else(|| f.name.clone());
                let progress_bytes = stats.file_progress.get(file_id).copied().unwrap_or(0);
                FileInfoDto {
                    id: file_id,
                    name: display_name,
                    path: f.name,
                    length: f.length,
                    included: f.included,
                    progress_bytes,
                }
            })
            .collect::<Vec<_>>();

        let is_private = self
            .session
            .get(idx)
            .and_then(|h| h.metadata.load().as_ref().map(|m| m.info.info().private))
            .unwrap_or(false);

        let summary = build_summary(
            id,
            details.info_hash,
            details.name,
            details.output_folder,
            files.len(),
            is_private,
            &stats,
        );

        Ok(TorrentDetailDto { summary, files })
    }

    pub async fn pause_torrent(&self, id: usize) -> Result<()> {
        self.api
            .api_torrent_action_pause(TorrentIdOrHash::Id(id))
            .await
            .map_err(|e| anyhow!("{e}"))?;
        Ok(())
    }

    pub async fn resume_torrent(&self, id: usize) -> Result<()> {
        self.api
            .api_torrent_action_start(TorrentIdOrHash::Id(id))
            .await
            .map_err(|e| anyhow!("{e}"))?;
        Ok(())
    }

    /// Refreshes trackers, DHT peer lookups, and retries previously dead peers.
    pub async fn reannounce_torrent(&self, id: usize) -> Result<()> {
        let idx = TorrentIdOrHash::Id(id);
        let _ = self.api.api_torrent_action_pause(idx).await;
        tokio::time::sleep(Duration::from_millis(150)).await;
        self.api
            .api_torrent_action_start(idx)
            .await
            .map_err(|e| anyhow!("{e}"))?;
        Ok(())
    }

    pub async fn delete_torrent(&self, id: usize, delete_files: bool) -> Result<()> {
        if delete_files {
            self.api
                .api_torrent_action_delete(TorrentIdOrHash::Id(id))
                .await
                .map_err(|e| anyhow!("{e}"))?;
        } else {
            self.api
                .api_torrent_action_forget(TorrentIdOrHash::Id(id))
                .await
                .map_err(|e| anyhow!("{e}"))?;
        }
        Ok(())
    }

    pub async fn stop(&self) {
        self.session.stop().await;
    }

    fn find_managed_id_by_hash(&self, info_hash_lower: &str) -> Option<usize> {
        self.api
            .api_torrent_list_ext(ApiTorrentListOpts { with_stats: false })
            .torrents
            .into_iter()
            .find(|t| t.info_hash.eq_ignore_ascii_case(info_hash_lower))
            .and_then(|t| t.id)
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

fn default_tracker_urls() -> HashSet<url::Url> {
    DEFAULT_PUBLIC_TRACKERS
        .iter()
        .filter_map(|s| url::Url::parse(s).ok())
        .collect()
}

pub async fn fetch_torrent_from_public_cache(
    http: &reqwest::Client,
    info_hash_lower: &str,
) -> Result<Bytes> {
    let upper = info_hash_lower.to_ascii_uppercase();
    let url = format!("https://itorrents.org/torrent/{upper}.torrent");
    let resp = http
        .get(&url)
        .header(reqwest::header::ACCEPT, "application/x-bittorrent,*/*")
        .send()
        .await
        .with_context(|| format!("访问公共种子缓存失败: {url}"))?;

    if !resp.status().is_success() {
        return Err(anyhow!("公共缓存未命中（HTTP {}）", resp.status().as_u16()));
    }

    let bytes = resp.bytes().await.context("读取种子缓存响应失败")?;
    if bytes.is_empty() || bytes.len() > 32 * 1024 * 1024 {
        return Err(anyhow!("缓存返回数据大小异常"));
    }

    // Cryptographically validate bencode structure + SHA-1 info_hash match!
    let meta = torrent_from_bytes(&bytes).map_err(|e| anyhow!("缓存内容不是有效种子: {e}"))?;
    if !meta.info_hash.as_string().eq_ignore_ascii_case(info_hash_lower) {
        return Err(anyhow!("缓存种子 InfoHash 校验不匹配"));
    }
    let _ = meta
        .info
        .data
        .validate()
        .map_err(|e| anyhow!("缓存种子元数据校验失败: {e:#}"))?;

    Ok(bytes)
}

pub fn inspect_from_torrent_bytes(bytes: &[u8], expected_hash: &str) -> Result<InspectResponseDto> {
    let meta = torrent_from_bytes(bytes).map_err(|e| anyhow!("解析种子字节失败: {e}"))?;
    if !meta.info_hash.as_string().eq_ignore_ascii_case(expected_hash) {
        return Err(anyhow!("种子 InfoHash 不匹配"));
    }
    let validated = meta
        .info
        .data
        .validate()
        .map_err(|e| anyhow!("种子元数据无效: {e:#}"))?;
    Ok(dto_from_validated_info(&validated, meta.info_hash.as_string()))
}

fn dto_from_validated_info<B: AsRef<[u8]>>(
    info: &ValidatedTorrentMetaV1Info<B>,
    info_hash: String,
) -> InspectResponseDto {
    let mut total_bytes = 0u64;
    let files = info
        .iter_file_details()
        .enumerate()
        .map(|(id, details)| {
            total_bytes = total_bytes.saturating_add(details.len);
            let rel_path = details.filename.to_string();
            let display_name = details
                .filename
                .iter_components()
                .last()
                .map(|c| c.to_string())
                .unwrap_or_else(|| rel_path.clone());
            FileInfoDto {
                id,
                name: display_name,
                path: rel_path,
                length: details.len,
                included: true,
                progress_bytes: 0,
            }
        })
        .collect::<Vec<_>>();

    let name = info
        .name()
        .map(|n| n.into_owned())
        .filter(|s| !s.trim().is_empty())
        .or_else(|| files.first().map(|f| f.name.clone()))
        .unwrap_or_else(|| info_hash.clone());

    InspectResponseDto {
        info_hash,
        name,
        total_bytes,
        files,
    }
}

/// Smart magnet parser: handles noisy text containing `magnet:?`, case-insensitive `MAGNET:?` / `URN:BTIH:`,
/// `thunder://` Base64 wrappers, 40-char hex or 32-char Base32 bare infohashes, and unescaped spaces.
pub fn parse_and_normalize_magnet(raw: &str) -> Result<ParsedMagnet> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(anyhow!("磁力链接不能为空"));
    }

    // Decode `thunder://...` wrapper if present
    let lower_trimmed = trimmed.to_ascii_lowercase();
    if let Some(pos) = lower_trimmed.find("thunder://") {
        let encoded_part = trimmed[pos + "thunder://".len()..]
            .split_whitespace()
            .next()
            .unwrap_or("")
            .trim_end_matches('/');
        if let Ok(decoded_bytes) = base64::engine::general_purpose::STANDARD.decode(encoded_part)
            && let Ok(decoded_str) = String::from_utf8(decoded_bytes)
        {
            let inner = decoded_str
                .strip_prefix("AA")
                .unwrap_or(&decoded_str)
                .strip_suffix("ZZ")
                .unwrap_or(&decoded_str);
            return parse_and_normalize_magnet(inner);
        }
        return Err(anyhow!("迅雷链接（thunder://）解码失败，请确认链接完整"));
    }

    if lower_trimmed.contains("ed2k://") && !lower_trimmed.contains("magnet:?") {
        return Err(anyhow!(
            "暂不支持电驴链接（ed2k://），当前仅支持标准 BT 磁力链接（magnet:?）或 40 位 InfoHash"
        ));
    }

    let candidate = if let Some(pos) = lower_trimmed.find("magnet:?") {
        // Extract from `magnet:?` until first newline or whitespace-separated trailing text
        let slice = &trimmed[pos..];
        let single_line = slice
            .lines()
            .next()
            .unwrap_or(slice)
            .trim()
            .trim_matches(|c| c == '"' || c == '\'' || c == '<' || c == '>');
        // Normalize scheme & `urn:btih:` casing because `librqbit_core::Magnet::parse` is case-sensitive
        let normalized_scheme = format!("magnet:?{}", &single_line["magnet:?".len()..]);
        replace_case_insensitive(&normalized_scheme, "urn:btih:", "urn:btih:")
            .replace(' ', "%20")
    } else {
        let compact: String = trimmed.chars().filter(|c| !c.is_whitespace()).collect();
        let is_hex_40 = compact.len() == 40 && compact.bytes().all(|b| b.is_ascii_hexdigit());
        let is_b32_32 = compact.len() == 32
            && compact
                .bytes()
                .all(|b| b.is_ascii_alphabetic() || (b'2'..=b'7').contains(&b));
        if is_hex_40 || is_b32_32 {
            format!("magnet:?xt=urn:btih:{compact}")
        } else {
            return Err(anyhow!(
                "无效的磁力链接格式（请粘贴包含 magnet:? 的链接，或 40 位/32 位 InfoHash）"
            ));
        }
    };

    let parsed = Magnet::parse(&candidate)
        .map_err(|e| anyhow!("磁力链接格式有误，请检查是否复制完整（{e}）"))?;

    let id20 = match parsed.as_id20() {
        Some(id) => id,
        None if parsed.as_id32().is_some() => {
            return Err(anyhow!(
                "该链接为纯 BitTorrent v2 磁力（urn:btmh），当前 BT 内核暂仅支持 BT v1 / 混合磁力（urn:btih）"
            ));
        }
        None => return Err(anyhow!("磁力链接中缺少有效的 InfoHash（xt=urn:btih:...）")),
    };

    Ok(ParsedMagnet {
        magnet_url: candidate,
        info_hash: id20.as_string().to_ascii_lowercase(),
        trackers: parsed.trackers,
    })
}

fn replace_case_insensitive(input: &str, needle_lower: &str, replacement: &str) -> String {
    let lower = input.to_ascii_lowercase();
    let mut out = String::with_capacity(input.len());
    let mut last = 0;
    while let Some(idx) = lower[last..].find(needle_lower) {
        let abs = last + idx;
        out.push_str(&input[last..abs]);
        out.push_str(replacement);
        last = abs + needle_lower.len();
    }
    out.push_str(&input[last..]);
    out
}

fn build_summary(
    id: usize,
    info_hash: String,
    name: Option<String>,
    output_folder: String,
    file_count: usize,
    is_private: bool,
    stats: &TorrentStats,
) -> TorrentSummaryDto {
    let state = match stats.state {
        TorrentStatsState::Initializing { .. } => "initializing",
        TorrentStatsState::Live => "live",
        TorrentStatsState::Paused => "paused",
        TorrentStatsState::Error => "error",
    }
    .to_string();

    let (
        download_speed_bps,
        upload_speed_bps,
        peers_live,
        peers_seen,
        peers_connecting,
        peers_queued,
        peers_dead,
        peers_not_needed,
        peers_live_tcp,
        peers_live_utp,
        peers_live_seeders,
    ) = if let Some(live) = &stats.live {
        let ps = &live.snapshot.peer_stats;
        (
            live.download_speed.mbps * 1024.0 * 1024.0,
            live.upload_speed.mbps * 1024.0 * 1024.0,
            ps.live,
            ps.seen,
            ps.connecting,
            ps.queued,
            ps.dead,
            ps.not_needed,
            ps.live_tcp,
            ps.live_utp,
            ps.live_seeders,
        )
    } else {
        (0.0, 0.0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    };

    TorrentSummaryDto {
        id,
        info_hash: info_hash.clone(),
        name: name
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(info_hash),
        state,
        finished: stats.finished,
        output_folder,
        total_bytes: stats.total_bytes,
        progress_bytes: stats.progress_bytes,
        uploaded_bytes: stats.uploaded_bytes,
        download_speed_bps,
        upload_speed_bps,
        peers_live,
        peers_seen,
        peers_connecting,
        peers_queued,
        peers_dead,
        peers_not_needed,
        peers_live_tcp,
        peers_live_utp,
        peers_live_seeders,
        is_private,
        file_count,
        error: stats.error.clone(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_noisy_and_thunder_and_uppercase_magnets() {
        let hash = "dd8255ecdc7ca55fb0bbf81323d87062db1f6d1c";
        let noisy = format!("资源分享：MAGNET:?xt=URN:BTIH:{hash}&dn=Big Buck Bunny");
        let parsed = parse_and_normalize_magnet(&noisy).unwrap();
        assert_eq!(parsed.info_hash, hash);
        assert!(parsed.magnet_url.starts_with("magnet:?xt=urn:btih:"));
        assert!(!parsed.magnet_url.contains(' '));

        let thunder_payload =
            base64::engine::general_purpose::STANDARD.encode(format!("AAmagnet:?xt=urn:btih:{hash}ZZ"));
        let thunder = format!("thunder://{thunder_payload}");
        let parsed_thunder = parse_and_normalize_magnet(&thunder).unwrap();
        assert_eq!(parsed_thunder.info_hash, hash);

        let bare = parse_and_normalize_magnet(&hash.to_ascii_uppercase()).unwrap();
        assert_eq!(bare.info_hash, hash);

        let ed2k_err = parse_and_normalize_magnet("ed2k://|file|test.mkv|1234|abcd|/").unwrap_err();
        assert!(ed2k_err.to_string().contains("ed2k"));
    }
}
