use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use anyhow::{Context, Result, anyhow};
use rand::Rng;
use serde::{Deserialize, Serialize};

use crate::{
    auth::AuthUser,
    db::{
        Database, NewShareInput, NewShareItemInput, ShareItemRecord, ShareRecord, UpdateShareInput,
        unix_now,
    },
    storage::{NasStorage, guess_mime},
};

const MAX_SHARE_ITEMS: usize = 200;
const RATE_LIMIT_WINDOW: Duration = Duration::from_secs(300);
const RATE_LIMIT_MAX_FAILS: usize = 15;
const MAX_RATE_LIMIT_BUCKETS: usize = 4096;
const ID_ALPHABET: &[u8] = b"23456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

pub const WEB_SHARE_HTML: &str = include_str!("web_share.html");

#[derive(Clone)]
pub struct ShareService {
    db: Database,
    storage: NasStorage,
    rate_limits: Arc<Mutex<HashMap<String, Vec<Instant>>>>,
}

#[derive(Debug, Deserialize)]
pub struct CreateShareRequest {
    #[serde(default)]
    pub title: String,
    #[serde(default)]
    pub note: String,
    pub paths: Vec<String>,
    #[serde(default = "default_visibility")]
    pub visibility: String,
    #[serde(default = "default_true")]
    pub allow_download: bool,
    #[serde(default)]
    pub passcode: String,
    #[serde(default)]
    pub source_magnet: String,
    #[serde(default)]
    pub expires_in_hours: Option<i64>,
}

#[derive(Debug, Deserialize)]
pub struct UpdateShareRequest {
    pub title: Option<String>,
    pub note: Option<String>,
    pub visibility: Option<String>,
    pub allow_download: Option<bool>,
    pub passcode: Option<String>,
    pub source_magnet: Option<String>,
    /// Set `Some(0)` or `Some(-1)` to clear expiry (make permanent); `Some(h > 0)` sets expiry `h` hours from now.
    pub expires_in_hours: Option<i64>,
    pub revoked: Option<bool>,
}

#[derive(Debug, Deserialize)]
pub struct SaveShareRequest {
    #[serde(default)]
    pub item_ids: Vec<i64>,
}

#[derive(Debug, Clone, Serialize)]
pub struct ShareItemDto {
    pub id: i64,
    pub name: String,
    pub size_bytes: u64,
    pub mime_type: String,
    pub media_kind: String,
}

#[derive(Debug, Clone, Serialize)]
pub struct ShareDto {
    pub id: String,
    pub owner_id: String,
    pub owner_name: String,
    pub is_owner: bool,
    pub title: String,
    pub note: String,
    pub visibility: String,
    pub allow_download: bool,
    pub has_passcode: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub passcode: Option<String>,
    pub source_magnet: String,
    pub expires_at: Option<i64>,
    pub is_expired: bool,
    pub revoked: bool,
    pub view_count: i64,
    pub save_count: i64,
    pub created_at: i64,
    pub share_path: String,
    pub item_count: usize,
    pub total_bytes: u64,
    pub media_kinds: Vec<String>,
    pub items: Vec<ShareItemDto>,
}

#[derive(Debug, Clone, Serialize)]
pub struct PublicLockedDto {
    pub id: String,
    pub locked: bool,
    pub title: String,
    pub owner_name: String,
    pub has_passcode: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[derive(Debug, Clone, Serialize)]
pub struct SaveShareResultDto {
    pub saved_dir: String,
    pub saved_count: usize,
    pub total_bytes: u64,
}

#[derive(Debug)]
pub enum ShareAccessError {
    NotFound(String),
    Gone(String),
    Forbidden(String),
    Locked(PublicLockedDto),
    TooManyRequests(String),
    BadRequest(String),
    Internal(String),
}

impl ShareService {
    pub fn new(db: Database, storage: NasStorage) -> Self {
        Self {
            db,
            storage,
            rate_limits: Arc::new(Mutex::new(HashMap::new())),
        }
    }

    pub fn create_share(
        &self,
        user: &AuthUser,
        req: CreateShareRequest,
    ) -> Result<ShareDto, ShareAccessError> {
        if req.paths.is_empty() {
            return Err(ShareAccessError::BadRequest("请至少选择一个文件或文件夹进行分享".into()));
        }
        let visibility = normalize_visibility(&req.visibility)
            .map_err(|e| ShareAccessError::BadRequest(e.to_string()))?;

        let passcode = req.passcode.trim().to_string();
        if passcode.chars().count() > 16 {
            return Err(ShareAccessError::BadRequest("访问口令长度不能超过 16 位".into()));
        }

        let items = self
            .expand_paths_to_items(&req.paths, &user.account_id)
            .map_err(|e| ShareAccessError::BadRequest(format!("{e:#}")))?;
        if items.is_empty() {
            return Err(ShareAccessError::BadRequest("所选目录中没有可分享的文件".into()));
        }

        let default_title = req
            .paths
            .first()
            .and_then(|p| p.trim_matches('/').rsplit('/').next())
            .filter(|s| !s.is_empty())
            .map(ToOwned::to_owned)
            .unwrap_or_else(|| items[0].name.clone());
        let title = if req.title.trim().is_empty() {
            default_title
        } else {
            req.title.trim().to_string()
        };

        let expires_at = match req.expires_in_hours {
            Some(h) if h > 0 => Some(unix_now() + h.saturating_mul(3600)),
            _ => None,
        };

        let share_id = generate_share_id(10);
        let input = NewShareInput {
            id: share_id,
            owner_id: user.account_id.clone(),
            owner_name: user.name.clone(),
            title,
            note: req.note.trim().to_string(),
            visibility: visibility.to_string(),
            allow_download: req.allow_download,
            passcode,
            source_magnet: req.source_magnet.trim().to_string(),
            expires_at,
        };

        let (share, saved_items) = self
            .db
            .create_share(&input, &items)
            .map_err(|e| ShareAccessError::Internal(format!("保存分享记录失败: {e:#}")))?;

        Ok(build_share_dto(&share, &saved_items, Some(user)))
    }

    pub fn list_feed(
        &self,
        user: &AuthUser,
        query_text: Option<&str>,
        media_filter: Option<&str>,
        mine: bool,
        limit: usize,
        offset: usize,
    ) -> Result<Vec<ShareDto>, ShareAccessError> {
        let rows = if mine {
            self.db.list_shares(Some(&user.account_id), false, 200, 0)
        } else {
            self.db.list_shares(None, true, 200, 0)
        }
        .map_err(|e| ShareAccessError::Internal(format!("读取分享列表失败: {e:#}")))?;

        let kw = query_text
            .map(|s| s.trim().to_lowercase())
            .filter(|s| !s.is_empty());
        let kind_filter = media_filter
            .map(|s| s.trim().to_lowercase())
            .filter(|s| !s.is_empty() && s != "all");

        let mut filtered: Vec<ShareDto> = rows
            .into_iter()
            .map(|(share, items)| build_share_dto(&share, &items, Some(user)))
            .filter(|dto| {
                if let Some(ref k) = kw {
                    let in_meta = dto.title.to_lowercase().contains(k)
                        || dto.note.to_lowercase().contains(k)
                        || dto.owner_name.to_lowercase().contains(k);
                    let in_items = dto.items.iter().any(|it| it.name.to_lowercase().contains(k));
                    if !in_meta && !in_items {
                        return false;
                    }
                }
                if let Some(ref mf) = kind_filter
                    && !dto.media_kinds.iter().any(|k| k == mf)
                {
                    return false;
                }
                true
            })
            .collect();

        let start = offset.min(filtered.len());
        let end = (start + limit.clamp(1, 100)).min(filtered.len());
        Ok(filtered.drain(start..end).collect())
    }

    pub fn get_authed_share(
        &self,
        user: &AuthUser,
        share_id: &str,
    ) -> Result<ShareDto, ShareAccessError> {
        let (share, items) = self.require_share_record(share_id)?;
        let privileged = can_manage(&share, user);

        if !privileged {
            ensure_active(&share)?;
            if share.visibility == "link" {
                return Err(ShareAccessError::Forbidden(
                    "该分享仅限外链访问，未发布到小圈子".into(),
                ));
            }
            self.db.increment_share_views(&share.id);
        }

        Ok(build_share_dto(&share, &items, Some(user)))
    }

    pub fn update_share(
        &self,
        user: &AuthUser,
        share_id: &str,
        req: UpdateShareRequest,
    ) -> Result<ShareDto, ShareAccessError> {
        let (share, _) = self.require_share_record(share_id)?;
        if !can_manage(&share, user) {
            return Err(ShareAccessError::Forbidden("只有分享者或管理员可以修改此分享".into()));
        }

        let visibility = match req.visibility {
            Some(v) => Some(
                normalize_visibility(&v)
                    .map_err(|e| ShareAccessError::BadRequest(e.to_string()))?
                    .to_string(),
            ),
            None => None,
        };

        let passcode = match req.passcode {
            Some(c) => {
                let trimmed = c.trim().to_string();
                if trimmed.chars().count() > 16 {
                    return Err(ShareAccessError::BadRequest("访问口令长度不能超过 16 位".into()));
                }
                Some(trimmed)
            }
            None => None,
        };

        let expires_at = req.expires_in_hours.map(|h| {
            if h > 0 {
                Some(unix_now() + h.saturating_mul(3600))
            } else {
                None
            }
        });

        let patch = UpdateShareInput {
            title: req.title.map(|s| s.trim().to_string()).filter(|s| !s.is_empty()),
            note: req.note.map(|s| s.trim().to_string()),
            visibility,
            allow_download: req.allow_download,
            passcode,
            source_magnet: req.source_magnet.map(|s| s.trim().to_string()),
            expires_at,
            revoked: req.revoked,
        };

        let (updated, items) = self
            .db
            .update_share(share_id, &patch)
            .map_err(|e| ShareAccessError::Internal(format!("更新分享失败: {e:#}")))?
            .ok_or_else(|| ShareAccessError::NotFound("分享不存在".into()))?;

        Ok(build_share_dto(&updated, &items, Some(user)))
    }

    pub fn delete_share(
        &self,
        user: &AuthUser,
        share_id: &str,
    ) -> Result<(), ShareAccessError> {
        let (share, _) = self.require_share_record(share_id)?;
        if !can_manage(&share, user) {
            return Err(ShareAccessError::Forbidden("只有分享者或管理员可以删除此分享".into()));
        }
        self.db
            .delete_share(share_id)
            .map_err(|e| ShareAccessError::Internal(format!("删除分享失败: {e:#}")))?;
        Ok(())
    }

    pub fn resolve_authed_item_path(
        &self,
        user: &AuthUser,
        share_id: &str,
        item_id: i64,
        require_download_perm: bool,
    ) -> Result<(ShareItemRecord, PathBuf), ShareAccessError> {
        let (share, _) = self.require_share_record(share_id)?;
        let privileged = can_manage(&share, user);
        if !privileged {
            ensure_active(&share)?;
            if share.visibility == "link" {
                return Err(ShareAccessError::Forbidden("该分享仅限外链访问".into()));
            }
            if require_download_perm && !share.allow_download {
                return Err(ShareAccessError::Forbidden("分享者已设置为「仅在线预览」，不允许下载保存".into()));
            }
        }
        let item = self
            .db
            .get_share_item(share_id, item_id)
            .map_err(|e| ShareAccessError::Internal(format!("查询分享文件失败: {e:#}")))?
            .ok_or_else(|| ShareAccessError::NotFound("分享中不存在该文件".into()))?;
        let (_, abs_path, _) = self
            .storage
            .resolve_canonical_path(&item.rel_path)
            .map_err(|_| ShareAccessError::NotFound("源文件已被移动或删除".into()))?;
        if !abs_path.is_file() {
            return Err(ShareAccessError::NotFound("源文件已不在磁盘上".into()));
        }
        Ok((item, abs_path))
    }

    pub fn save_share_to_nas(
        &self,
        user: &AuthUser,
        share_id: &str,
        req: SaveShareRequest,
    ) -> Result<SaveShareResultDto, ShareAccessError> {
        let (share, items) = self.require_share_record(share_id)?;
        let privileged = can_manage(&share, user);
        if !privileged {
            ensure_active(&share)?;
            if share.visibility == "link" {
                return Err(ShareAccessError::Forbidden("该分享未对小圈子开放".into()));
            }
            if !share.allow_download {
                return Err(ShareAccessError::Forbidden("分享者已关闭保存下载权限（仅限在线预览）".into()));
            }
        }

        let target_items: Vec<&ShareItemRecord> = if req.item_ids.is_empty() {
            items.iter().collect()
        } else {
            let wanted: HashSet<i64> = req.item_ids.iter().copied().collect();
            items.iter().filter(|it| wanted.contains(&it.id)).collect()
        };
        if target_items.is_empty() {
            return Err(ShareAccessError::BadRequest("未找到可转存的文件".into()));
        }

        let folder_label = sanitize_folder_segment(&format!("{}_{}", share.owner_name, share.title));
        let dest_rel_dir = format!("uploads/圈子保存/{folder_label}");
        self.storage
            .create_dir(&dest_rel_dir, &user.account_id)
            .map_err(|e| ShareAccessError::Internal(format!("创建转存目录失败: {e:#}")))?;

        let mut saved_count = 0usize;
        let mut total_bytes = 0u64;
        for item in target_items {
            let Ok((_, src_abs, _)) = self.storage.resolve_canonical_path(&item.rel_path) else {
                continue;
            };
            if !src_abs.is_file() {
                continue;
            }
            let safe_sub = sanitize_relative_item_path(&item.name);
            let dst_rel = format!("{dest_rel_dir}/{safe_sub}");
            let dst_resolved = self
                .storage
                .resolve_user_path(&dst_rel, &user.account_id)
                .map_err(|e| ShareAccessError::Internal(format!("计算转存路径失败: {e:#}")))?;
            if let Some(parent) = dst_resolved.abs_path.parent() {
                std::fs::create_dir_all(parent)
                    .map_err(|e| ShareAccessError::Internal(format!("创建子目录失败: {e}")))?;
            }
            if src_abs != dst_resolved.abs_path {
                std::fs::copy(&src_abs, &dst_resolved.abs_path)
                    .map_err(|e| ShareAccessError::Internal(format!("复制文件失败: {e}")))?;
            }
            let size = std::fs::metadata(&dst_resolved.abs_path)
                .map(|m| m.len())
                .unwrap_or(item.size_bytes);
            let file_name = dst_resolved
                .abs_path
                .file_name()
                .map(|s| s.to_string_lossy().into_owned())
                .unwrap_or_else(|| item.name.clone());
            let _ = self.db.upsert_asset(
                &dst_resolved.canonical_rel,
                &file_name,
                size,
                &item.mime_type,
                "circle_save",
                &user.account_id,
                &user.name,
            );
            saved_count += 1;
            total_bytes = total_bytes.saturating_add(size);
        }

        if saved_count == 0 {
            return Err(ShareAccessError::NotFound("源文件均已不存在，无法转存".into()));
        }

        self.db.increment_share_saves(&share.id);
        Ok(SaveShareResultDto {
            saved_dir: dest_rel_dir,
            saved_count,
            total_bytes,
        })
    }

    // -----------------------------------------------------------------------
    // Public / H5 link access (unauthenticated, visibility = link | both)
    // -----------------------------------------------------------------------

    pub fn get_public_share(
        &self,
        share_id: &str,
        provided_code: Option<&str>,
        client_key: &str,
    ) -> Result<ShareDto, ShareAccessError> {
        let (share, items) = self.require_public_share_record(share_id)?;
        self.verify_public_passcode(&share, provided_code, client_key)?;
        self.db.increment_share_views(&share.id);
        Ok(build_share_dto(&share, &items, None))
    }

    pub fn resolve_public_item_path(
        &self,
        share_id: &str,
        item_id: i64,
        provided_code: Option<&str>,
        client_key: &str,
        require_download_perm: bool,
    ) -> Result<(ShareItemRecord, PathBuf), ShareAccessError> {
        let (share, _) = self.require_public_share_record(share_id)?;
        self.verify_public_passcode(&share, provided_code, client_key)?;
        if require_download_perm && !share.allow_download {
            return Err(ShareAccessError::Forbidden(
                "分享者已关闭保存下载权限（仅限在线预览）".into(),
            ));
        }
        let item = self
            .db
            .get_share_item(share_id, item_id)
            .map_err(|e| ShareAccessError::Internal(format!("查询分享文件失败: {e:#}")))?
            .ok_or_else(|| ShareAccessError::NotFound("分享中不存在该文件".into()))?;
        let (_, abs_path, _) = self
            .storage
            .resolve_canonical_path(&item.rel_path)
            .map_err(|_| ShareAccessError::NotFound("源文件已被移动或删除".into()))?;
        if !abs_path.is_file() {
            return Err(ShareAccessError::NotFound("源文件已不在磁盘上".into()));
        }
        Ok((item, abs_path))
    }

    fn require_share_record(
        &self,
        share_id: &str,
    ) -> Result<(ShareRecord, Vec<ShareItemRecord>), ShareAccessError> {
        self.db
            .get_share(share_id)
            .map_err(|e| ShareAccessError::Internal(format!("读取分享记录失败: {e:#}")))?
            .ok_or_else(|| ShareAccessError::NotFound("分享不存在或已被删除".into()))
    }

    fn require_public_share_record(
        &self,
        share_id: &str,
    ) -> Result<(ShareRecord, Vec<ShareItemRecord>), ShareAccessError> {
        let (share, items) = self.require_share_record(share_id)?;
        if share.visibility == "circle" {
            return Err(ShareAccessError::NotFound("该分享仅限小圈子成员在客户端内查看".into()));
        }
        ensure_active(&share)?;
        Ok((share, items))
    }

    fn verify_public_passcode(
        &self,
        share: &ShareRecord,
        provided_code: Option<&str>,
        client_key: &str,
    ) -> Result<(), ShareAccessError> {
        if share.passcode.is_empty() {
            return Ok(());
        }
        let candidate = provided_code.unwrap_or("").trim();
        if candidate.is_empty() {
            return Err(ShareAccessError::Locked(PublicLockedDto {
                id: share.id.clone(),
                locked: true,
                title: share.title.clone(),
                owner_name: share.owner_name.clone(),
                has_passcode: true,
                error: None,
            }));
        }

        let rl_key = format!("{client_key}:{}", share.id);
        if self.is_rate_limited(&rl_key) {
            return Err(ShareAccessError::TooManyRequests(
                "提取码输错次数过多，请 5 分钟后再试".into(),
            ));
        }

        if constant_time_eq_case_insensitive(&share.passcode, candidate) {
            self.clear_rate_limit(&rl_key);
            return Ok(());
        }

        self.record_rate_limit_fail(&rl_key);
        Err(ShareAccessError::Locked(PublicLockedDto {
            id: share.id.clone(),
            locked: true,
            title: share.title.clone(),
            owner_name: share.owner_name.clone(),
            has_passcode: true,
            error: Some("提取码不正确，请重新输入".into()),
        }))
    }

    fn is_rate_limited(&self, key: &str) -> bool {
        let Ok(mut guard) = self.rate_limits.lock() else {
            return false;
        };
        let now = Instant::now();
        let Some(entry) = guard.get_mut(key) else {
            return false;
        };
        entry.retain(|t| now.duration_since(*t) < RATE_LIMIT_WINDOW);
        if entry.is_empty() {
            guard.remove(key);
            return false;
        }
        entry.len() >= RATE_LIMIT_MAX_FAILS
    }

    fn record_rate_limit_fail(&self, key: &str) {
        if let Ok(mut guard) = self.rate_limits.lock() {
            let now = Instant::now();
            if guard.len() >= 256 {
                guard.retain(|_, list| {
                    list.retain(|t| now.duration_since(*t) < RATE_LIMIT_WINDOW);
                    !list.is_empty()
                });
            }
            if guard.len() >= MAX_RATE_LIMIT_BUCKETS && !guard.contains_key(key) {
                if let Some(oldest_key) = guard
                    .iter()
                    .min_by_key(|(_, list)| list.last().copied().unwrap_or(now))
                    .map(|(k, _)| k.clone())
                {
                    guard.remove(&oldest_key);
                }
            }
            let entry = guard.entry(key.to_string()).or_default();
            entry.retain(|t| now.duration_since(*t) < RATE_LIMIT_WINDOW);
            entry.push(now);
        }
    }

    fn clear_rate_limit(&self, key: &str) {
        if let Ok(mut guard) = self.rate_limits.lock() {
            guard.remove(key);
        }
    }

    fn expand_paths_to_items(
        &self,
        raw_paths: &[String],
        account_id: &str,
    ) -> Result<Vec<NewShareItemInput>> {
        let mut out = Vec::new();
        let mut seen = HashSet::new();

        for raw in raw_paths {
            let resolved = self.storage.resolve_user_path(raw, account_id)?;
            if resolved.is_top_root {
                return Err(anyhow!(
                    "不能直接分享整个根目录（private/uploads/downloads），请选择具体文件或子文件夹"
                ));
            }
            if !resolved.abs_path.exists() {
                return Err(anyhow!("目标不存在: {}", resolved.virtual_rel));
            }
            if resolved.abs_path.is_file() {
                if seen.insert(resolved.canonical_rel.clone()) {
                    let meta = std::fs::metadata(&resolved.abs_path)
                        .with_context(|| format!("读取文件信息失败: {}", resolved.virtual_rel))?;
                    let name = resolved
                        .abs_path
                        .file_name()
                        .map(|s| s.to_string_lossy().into_owned())
                        .unwrap_or_else(|| resolved.virtual_rel.clone());
                    let mime = guess_mime(&name);
                    out.push(NewShareItemInput {
                        rel_path: resolved.canonical_rel,
                        name,
                        size_bytes: meta.len(),
                        mime_type: mime,
                    });
                }
            } else if resolved.abs_path.is_dir() {
                let root_name = resolved
                    .abs_path
                    .file_name()
                    .map(|s| s.to_string_lossy().into_owned())
                    .unwrap_or_else(|| "folder".to_string());
                collect_dir_items(
                    &resolved.abs_path,
                    &resolved.canonical_rel,
                    &root_name,
                    &mut seen,
                    &mut out,
                )?;
            }
            if out.len() >= MAX_SHARE_ITEMS {
                break;
            }
        }
        Ok(out)
    }
}

fn collect_dir_items(
    abs_dir: &Path,
    rel_dir: &str,
    display_prefix: &str,
    seen: &mut HashSet<String>,
    out: &mut Vec<NewShareItemInput>,
) -> Result<()> {
    let mut entries: Vec<_> = std::fs::read_dir(abs_dir)?
        .flatten()
        .collect();
    entries.sort_by_key(|e| e.file_name().to_string_lossy().to_lowercase());

    for entry in entries {
        if out.len() >= MAX_SHARE_ITEMS {
            break;
        }
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with('.') {
            continue;
        }
        let path = entry.path();
        let Ok(meta) = std::fs::metadata(&path) else {
            continue;
        };
        let child_rel = format!("{rel_dir}/{name}");
        let child_display = format!("{display_prefix}/{name}");
        if meta.is_dir() {
            collect_dir_items(&path, &child_rel, &child_display, seen, out)?;
        } else if meta.is_file() && seen.insert(child_rel.clone()) {
            let mime = guess_mime(&name);
            out.push(NewShareItemInput {
                rel_path: child_rel,
                name: child_display,
                size_bytes: meta.len(),
                mime_type: mime,
            });
        }
    }
    Ok(())
}

fn build_share_dto(
    share: &ShareRecord,
    items: &[ShareItemRecord],
    viewer: Option<&AuthUser>,
) -> ShareDto {
    let now = unix_now();
    let is_expired = share.expires_at.is_some_and(|exp| exp <= now);
    let is_owner = viewer.is_some_and(|u| u.account_id == share.owner_id);
    let can_see_code = viewer.is_some_and(|u| can_manage(share, u));

    let mut total_bytes = 0u64;
    let mut kinds_set = Vec::new();
    let mut item_dtos = Vec::with_capacity(items.len());
    for it in items {
        total_bytes = total_bytes.saturating_add(it.size_bytes);
        let kind = classify_media_kind(&it.name, &it.mime_type);
        if !kinds_set.iter().any(|k| k == kind) {
            kinds_set.push(kind.to_string());
        }
        item_dtos.push(ShareItemDto {
            id: it.id,
            name: it.name.clone(),
            size_bytes: it.size_bytes,
            mime_type: it.mime_type.clone(),
            media_kind: kind.to_string(),
        });
    }

    ShareDto {
        id: share.id.clone(),
        owner_id: share.owner_id.clone(),
        owner_name: share.owner_name.clone(),
        is_owner,
        title: share.title.clone(),
        note: share.note.clone(),
        visibility: share.visibility.clone(),
        allow_download: share.allow_download,
        has_passcode: !share.passcode.is_empty(),
        passcode: if can_see_code && !share.passcode.is_empty() {
            Some(share.passcode.clone())
        } else {
            None
        },
        source_magnet: share.source_magnet.clone(),
        expires_at: share.expires_at,
        is_expired,
        revoked: share.revoked,
        view_count: share.view_count,
        save_count: share.save_count,
        created_at: share.created_at,
        share_path: format!("/s/{}", share.id),
        item_count: item_dtos.len(),
        total_bytes,
        media_kinds: kinds_set,
        items: item_dtos,
    }
}

fn can_manage(share: &ShareRecord, user: &AuthUser) -> bool {
    user.admin || share.owner_id == user.account_id
}

fn ensure_active(share: &ShareRecord) -> Result<(), ShareAccessError> {
    if share.revoked {
        return Err(ShareAccessError::Gone("该分享已被分享者撤回".into()));
    }
    if share.expires_at.is_some_and(|exp| exp <= unix_now()) {
        return Err(ShareAccessError::Gone("该分享已超过有效期".into()));
    }
    Ok(())
}

fn normalize_visibility(raw: &str) -> Result<&'static str> {
    match raw.trim().to_lowercase().as_str() {
        "circle" => Ok("circle"),
        "link" => Ok("link"),
        "both" | "" => Ok("both"),
        other => Err(anyhow!("无效的分享范围: {other}（仅支持 circle / link / both）")),
    }
}

fn classify_media_kind(name: &str, mime: &str) -> &'static str {
    let m = mime.to_lowercase();
    let lower = name.to_lowercase();
    if m.starts_with("video/")
        || [".mp4", ".mkv", ".mov", ".webm", ".avi", ".m4v", ".ts", ".flv"]
            .iter()
            .any(|ext| lower.ends_with(ext))
    {
        return "video";
    }
    if m.starts_with("audio/")
        || [".mp3", ".flac", ".wav", ".aac", ".ogg", ".m4a", ".opus"]
            .iter()
            .any(|ext| lower.ends_with(ext))
    {
        return "audio";
    }
    if m.starts_with("image/")
        || [".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp", ".avif"]
            .iter()
            .any(|ext| lower.ends_with(ext))
    {
        return "image";
    }
    if m.starts_with("text/")
        || [
            ".txt", ".md", ".srt", ".ass", ".vtt", ".json", ".log", ".nfo", ".xml", ".csv",
            ".yaml", ".yml", ".ini",
        ]
        .iter()
        .any(|ext| lower.ends_with(ext))
    {
        return "text";
    }
    "file"
}

fn generate_share_id(len: usize) -> String {
    let mut rng = rand::rng();
    (0..len)
        .map(|_| {
            let idx = rng.random_range(0..ID_ALPHABET.len());
            ID_ALPHABET[idx] as char
        })
        .collect()
}

fn constant_time_eq_case_insensitive(a: &str, b: &str) -> bool {
    let ab = a.to_ascii_lowercase();
    let bb = b.to_ascii_lowercase();
    let ax = ab.as_bytes();
    let bx = bb.as_bytes();
    if ax.len() != bx.len() {
        return false;
    }
    let mut diff = 0u8;
    for (&x, &y) in ax.iter().zip(bx.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn sanitize_folder_segment(raw: &str) -> String {
    let cleaned: String = raw
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\0' => '_',
            _ => c,
        })
        .collect();
    let trimmed = cleaned.trim().trim_matches('.');
    if trimmed.is_empty() {
        "未命名分享".to_string()
    } else {
        trimmed.chars().take(60).collect()
    }
}

fn sanitize_relative_item_path(raw: &str) -> String {
    let parts: Vec<String> = raw
        .replace('\\', "/")
        .split('/')
        .map(sanitize_folder_segment)
        .filter(|s| !s.is_empty() && s != "." && s != "..")
        .collect();
    if parts.is_empty() {
        "file".to_string()
    } else {
        parts.join("/")
    }
}

fn default_visibility() -> String {
    "both".to_string()
}

fn default_true() -> bool {
    true
}
