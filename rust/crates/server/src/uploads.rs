use std::{
    path::{Path, PathBuf},
    time::{Duration, SystemTime},
};

use anyhow::{Context, Result, anyhow};
use rand::RngCore;
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncSeekExt, AsyncWriteExt};

use crate::{
    auth::AuthUser,
    db::{AssetRecord, Database, UploadSessionRecord, unix_now},
    storage::{NasStorage, guess_mime},
};

const DEFAULT_CHUNK_SIZE: u64 = 4 * 1024 * 1024; // 4 MiB
const MAX_CHUNK_SIZE: u64 = 16 * 1024 * 1024; // 16 MiB

#[derive(Debug)]
pub enum UploadError {
    BadRequest(String),
    Forbidden(String),
    NotFound(String),
    Internal(String),
}

#[derive(Debug, Default, Clone, Copy)]
pub struct UploadCleanupStats {
    pub expired_sessions: usize,
    pub orphan_part_files: usize,
}

#[derive(Debug, Deserialize)]
pub struct InitUploadRequest {
    pub filename: String,
    #[serde(default)]
    pub target_dir: Option<String>,
    pub total_size: u64,
    #[serde(default)]
    pub chunk_size: Option<u64>,
}

#[derive(Debug, Serialize)]
pub struct InitUploadResponse {
    pub upload_id: String,
    pub chunk_size: u64,
    pub total_chunks: u64,
    pub target_dir: String,
}

#[derive(Debug, Serialize)]
pub struct ChunkUploadResponse {
    pub ok: bool,
    pub index: u64,
    pub received_bytes: usize,
}

#[derive(Debug, Serialize)]
pub struct CompleteUploadResponse {
    pub ok: bool,
    pub asset: AssetRecord,
}

#[derive(Clone)]
pub struct UploadManager {
    db: Database,
    storage: NasStorage,
}

impl UploadManager {
    pub fn new(db: Database, storage: NasStorage) -> Self {
        Self { db, storage }
    }

    pub async fn init_upload(
        &self,
        req: InitUploadRequest,
        owner_id: &str,
    ) -> Result<InitUploadResponse, UploadError> {
        let filename =
            sanitize_filename(&req.filename).map_err(|e| UploadError::BadRequest(e.to_string()))?;
        let raw_dir = req
            .target_dir
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("private");
        let resolved = self
            .storage
            .resolve_user_path(raw_dir, owner_id)
            .map_err(|e| UploadError::BadRequest(format!("{e:#}")))?;
        tokio::fs::create_dir_all(&resolved.abs_path)
            .await
            .with_context(|| format!("无法创建目标目录: {}", resolved.virtual_rel))
            .map_err(|e| UploadError::Internal(format!("{e:#}")))?;

        let chunk_size = req
            .chunk_size
            .unwrap_or(DEFAULT_CHUNK_SIZE)
            .clamp(64 * 1024, MAX_CHUNK_SIZE);
        let total_chunks = if req.total_size == 0 {
            0
        } else {
            req.total_size.div_ceil(chunk_size)
        };

        let mut rand_bytes = [0u8; 12];
        rand::rng().fill_bytes(&mut rand_bytes);
        let upload_id = hex::encode(rand_bytes);

        // Persist session before creating the staging `.part` file so orphan sweepers
        // never see an untracked `.part` file belonging to an in-flight `init_upload`.
        self.db
            .create_upload_session(
                &upload_id,
                &filename,
                &resolved.virtual_rel,
                req.total_size,
                chunk_size,
                total_chunks,
                owner_id,
            )
            .map_err(|e| UploadError::Internal(format!("保存上传会话失败: {e:#}")))?;

        let part_path = self.part_file_path(&upload_id);
        let init_file_res = async {
            let file = tokio::fs::File::create(&part_path)
                .await
                .context("创建上传临时文件失败")?;
            if req.total_size > 0 {
                file.set_len(req.total_size)
                    .await
                    .context("预分配上传文件大小失败")?;
            }
            Ok::<(), anyhow::Error>(())
        }
        .await;

        if let Err(err) = init_file_res {
            let _ = tokio::fs::remove_file(&part_path).await;
            let _ = self.db.delete_upload_session(&upload_id);
            return Err(UploadError::Internal(format!("{err:#}")));
        }

        Ok(InitUploadResponse {
            upload_id,
            chunk_size,
            total_chunks,
            target_dir: resolved.virtual_rel,
        })
    }

    pub async fn write_chunk(
        &self,
        upload_id: &str,
        index: u64,
        data: &[u8],
        user: &AuthUser,
    ) -> Result<ChunkUploadResponse, UploadError> {
        let session = self.require_owned_session(upload_id, user)?;
        if index >= session.total_chunks {
            return Err(UploadError::BadRequest(format!(
                "分片序号越界: {index} >= {}",
                session.total_chunks
            )));
        }

        let offset = index.saturating_mul(session.chunk_size);
        let expected_len = (session.total_size.saturating_sub(offset)).min(session.chunk_size);
        if data.len() as u64 != expected_len {
            return Err(UploadError::BadRequest(format!(
                "分片体积与预期不符: 实际 {} 字节 != 预期 {} 字节",
                data.len(),
                expected_len
            )));
        }

        let part_path = self.part_file_path(upload_id);
        let mut file = tokio::fs::OpenOptions::new()
            .write(true)
            .open(&part_path)
            .await
            .context("打开上传暂存文件失败")
            .map_err(|e| UploadError::Internal(format!("{e:#}")))?;
        file.seek(std::io::SeekFrom::Start(offset))
            .await
            .map_err(|e| UploadError::Internal(format!("定位上传暂存文件失败: {e}")))?;
        file.write_all(data)
            .await
            .map_err(|e| UploadError::Internal(format!("写入上传分片失败: {e}")))?;
        file.flush()
            .await
            .map_err(|e| UploadError::Internal(format!("刷新上传分片失败: {e}")))?;

        self.db
            .record_upload_chunk(upload_id, index, data.len() as u64)
            .map_err(|e| UploadError::Internal(format!("记录分片状态失败: {e:#}")))?;

        Ok(ChunkUploadResponse {
            ok: true,
            index,
            received_bytes: data.len(),
        })
    }

    pub async fn complete_upload(
        &self,
        upload_id: &str,
        user: &AuthUser,
    ) -> Result<CompleteUploadResponse, UploadError> {
        let session = self.require_owned_session(upload_id, user)?;

        let (received_chunks, received_bytes) = self
            .db
            .upload_chunks_summary(upload_id)
            .map_err(|e| UploadError::Internal(format!("校验分片记录失败: {e:#}")))?;
        if received_chunks != session.total_chunks || received_bytes != session.total_size {
            return Err(UploadError::BadRequest(format!(
                "上传分片不完整：已接收 {received_chunks}/{} 个分片（{received_bytes}/{} 字节），请补传缺失分片后再完成合并",
                session.total_chunks, session.total_size
            )));
        }

        let part_path = self.part_file_path(upload_id);
        if !part_path.exists() {
            return Err(UploadError::NotFound("上传暂存文件已丢失，请重新上传".into()));
        }

        let actual_len = tokio::fs::metadata(&part_path)
            .await
            .map_err(|e| UploadError::Internal(format!("读取暂存文件元信息失败: {e}")))?
            .len();
        if actual_len != session.total_size {
            return Err(UploadError::BadRequest(format!(
                "文件大小校验失败: 实际 {actual_len} != 预期 {}",
                session.total_size
            )));
        }

        let effective_owner = if session.owner_id.is_empty() {
            user.account_id.as_str()
        } else {
            session.owner_id.as_str()
        };
        let resolved_dir = self
            .storage
            .resolve_user_path(&session.target_dir, effective_owner)
            .map_err(|e| UploadError::BadRequest(format!("{e:#}")))?;
        tokio::fs::create_dir_all(&resolved_dir.abs_path)
            .await
            .map_err(|e| UploadError::Internal(format!("创建目标目录失败: {e}")))?;

        let final_name = resolve_unique_filename(&resolved_dir.abs_path, &session.filename);
        let final_abs = resolved_dir.abs_path.join(&final_name);
        let final_virtual_rel = format!("{}/{final_name}", resolved_dir.virtual_rel);
        let final_canonical_rel = format!("{}/{final_name}", resolved_dir.canonical_rel);

        // Move into destination; fall back to copy+remove if crossing mount points.
        if tokio::fs::rename(&part_path, &final_abs).await.is_err() {
            tokio::fs::copy(&part_path, &final_abs)
                .await
                .map_err(|e| UploadError::Internal(format!("保存上传文件失败: {e}")))?;
            let _ = tokio::fs::remove_file(&part_path).await;
        }

        let mime = guess_mime(&final_name);
        let mut asset = self
            .db
            .upsert_asset(
                &final_canonical_rel,
                &final_name,
                session.total_size,
                &mime,
                "upload",
                effective_owner,
                &user.name,
            )
            .map_err(|e| UploadError::Internal(format!("保存资产索引失败: {e:#}")))?;
        // Return client-facing virtual rel_path (`private/...` or `uploads/...`) to the uploader.
        asset.rel_path = final_virtual_rel;
        let _ = self.db.delete_upload_session(upload_id);

        Ok(CompleteUploadResponse { ok: true, asset })
    }

    pub async fn abort_upload(&self, upload_id: &str, user: &AuthUser) -> Result<(), UploadError> {
        if let Some(session) = self
            .db
            .get_upload_session(upload_id)
            .map_err(|e| UploadError::Internal(format!("查询上传会话失败: {e:#}")))?
        {
            if !can_manage_upload(&session, user) {
                return Err(UploadError::Forbidden("无权中止其他成员的上传任务".into()));
            }
        }
        let part_path = self.part_file_path(upload_id);
        if part_path.exists() {
            let _ = tokio::fs::remove_file(&part_path).await;
        }
        self.db
            .delete_upload_session(upload_id)
            .map_err(|e| UploadError::Internal(format!("删除上传会话失败: {e:#}")))?;
        Ok(())
    }

    /// Cleans up expired upload sessions (older than `ttl_secs`) and any orphaned `.part` files
    /// in `tmp_uploads/` that have no matching session record in SQLite.
    pub async fn cleanup_expired_uploads(
        &self,
        ttl_secs: u64,
        orphan_grace_secs: u64,
    ) -> UploadCleanupStats {
        let mut stats = UploadCleanupStats::default();
        let cutoff = unix_now().saturating_sub(ttl_secs as i64);

        if let Ok(expired_ids) = self.db.list_expired_upload_ids(cutoff) {
            for id in expired_ids {
                let part_path = self.part_file_path(&id);
                if part_path.exists() {
                    let _ = tokio::fs::remove_file(&part_path).await;
                }
                if self.db.delete_upload_session(&id).is_ok() {
                    stats.expired_sessions += 1;
                }
            }
        }

        let active_ids = match self.db.list_all_upload_session_ids() {
            Ok(ids) => ids,
            Err(_) => return stats,
        };

        let tmp_dir = self.storage.tmp_uploads_dir().clone();
        let grace = Duration::from_secs(orphan_grace_secs);
        let now_sys = SystemTime::now();

        if let Ok(mut rd) = tokio::fs::read_dir(&tmp_dir).await {
            while let Ok(Some(entry)) = rd.next_entry().await {
                let file_name = entry.file_name().to_string_lossy().into_owned();
                let Some(upload_id) = file_name.strip_suffix(".part") else {
                    continue;
                };
                if active_ids.contains(upload_id) {
                    continue;
                }
                let path = entry.path();
                if orphan_grace_secs > 0
                    && let Ok(meta) = tokio::fs::metadata(&path).await
                    && let Ok(modified) = meta.modified()
                    && let Ok(age) = now_sys.duration_since(modified)
                    && age < grace
                {
                    continue;
                }
                if tokio::fs::remove_file(&path).await.is_ok() {
                    stats.orphan_part_files += 1;
                }
            }
        }

        if stats.expired_sessions > 0 || stats.orphan_part_files > 0 {
            tracing::info!(
                expired_sessions = stats.expired_sessions,
                orphan_part_files = stats.orphan_part_files,
                "已清理过期上传会话与孤儿暂存文件"
            );
        }

        stats
    }

    fn require_owned_session(
        &self,
        upload_id: &str,
        user: &AuthUser,
    ) -> Result<UploadSessionRecord, UploadError> {
        let session = self
            .db
            .get_upload_session(upload_id)
            .map_err(|e| UploadError::Internal(format!("查询上传会话失败: {e:#}")))?
            .ok_or_else(|| UploadError::NotFound("上传会话不存在或已过期".into()))?;
        if !can_manage_upload(&session, user) {
            return Err(UploadError::Forbidden("无权操作其他成员的上传会话".into()));
        }
        Ok(session)
    }

    fn part_file_path(&self, upload_id: &str) -> PathBuf {
        self.storage.tmp_uploads_dir().join(format!("{upload_id}.part"))
    }
}

fn can_manage_upload(session: &UploadSessionRecord, user: &AuthUser) -> bool {
    user.admin || session.owner_id.is_empty() || session.owner_id == user.account_id
}

fn sanitize_filename(raw: &str) -> Result<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Err(anyhow!("文件名不能为空"));
    }
    let leaf = Path::new(trimmed)
        .file_name()
        .map(|s| s.to_string_lossy().into_owned())
        .ok_or_else(|| anyhow!("无效文件名"))?;
    let cleaned: String = leaf
        .chars()
        .map(|c| match c {
            '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\0' => '_',
            _ => c,
        })
        .collect();
    if cleaned.is_empty() || cleaned == "." || cleaned == ".." {
        return Err(anyhow!("非法文件名"));
    }
    Ok(cleaned)
}

fn resolve_unique_filename(dir: &Path, filename: &str) -> String {
    if !dir.join(filename).exists() {
        return filename.to_string();
    }
    let path = Path::new(filename);
    let stem = path
        .file_stem()
        .map(|s| s.to_string_lossy().into_owned())
        .unwrap_or_else(|| filename.to_string());
    let ext = path
        .extension()
        .map(|s| format!(".{}", s.to_string_lossy()))
        .unwrap_or_default();

    for idx in 1..1000 {
        let candidate = format!("{stem} ({idx}){ext}");
        if !dir.join(&candidate).exists() {
            return candidate;
        }
    }
    filename.to_string()
}
