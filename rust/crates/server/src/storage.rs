use std::{
    path::{Component, Path, PathBuf},
    time::UNIX_EPOCH,
};

use anyhow::{Context, Result, anyhow};
use serde::Serialize;

/// Virtual root layout inside NAS `data_dir`:
/// - `private`   -> `<data_dir>/private/<owner_dir(account_id)>` (per-user private vault, default for uploads)
/// - `uploads`   -> `<data_dir>/uploads` (shared public upload space)
/// - `downloads` -> `<data_dir>/downloads` (offline magnet downloads)
#[derive(Clone)]
pub struct NasStorage {
    downloads_dir: PathBuf,
    uploads_dir: PathBuf,
    private_dir: PathBuf,
    tmp_uploads_dir: PathBuf,
}

#[derive(Debug, Clone)]
pub struct ResolvedNasPath {
    /// Virtual path shown to clients (e.g. `private/photos/a.jpg`, `uploads/a.txt`).
    pub virtual_rel: String,
    /// Canonical internal storage key stored in SQLite (e.g. `private/u_acc_alice/photos/a.jpg`).
    pub canonical_rel: String,
    /// Absolute path on disk.
    pub abs_path: PathBuf,
    /// True when pointing directly at a protected virtual root (`private`, `uploads`, `downloads`).
    pub is_top_root: bool,
    /// True when located inside the caller's personal private vault.
    pub is_private: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct NasEntryDto {
    pub name: String,
    pub rel_path: String,
    pub is_dir: bool,
    pub size_bytes: u64,
    pub child_count: u64,
    pub modified_ts: i64,
    pub mime_type: String,
    pub protected: bool,
    pub is_private: bool,
}

#[derive(Debug, Clone, Serialize)]
pub struct NasListResponseDto {
    pub current_path: String,
    pub entries: Vec<NasEntryDto>,
}

#[derive(Debug, Clone, Serialize)]
pub struct NasTextChunkDto {
    pub rel_path: String,
    pub name: String,
    pub content: String,
    pub offset: u64,
    pub loaded_bytes: u64,
    pub total_bytes: u64,
    pub has_more: bool,
}

impl NasStorage {
    pub fn new(
        downloads_dir: PathBuf,
        uploads_dir: PathBuf,
        private_dir: PathBuf,
        tmp_uploads_dir: PathBuf,
    ) -> Result<Self> {
        std::fs::create_dir_all(&downloads_dir)?;
        std::fs::create_dir_all(&uploads_dir)?;
        std::fs::create_dir_all(&private_dir)?;
        std::fs::create_dir_all(&tmp_uploads_dir)?;
        Ok(Self {
            downloads_dir: std::fs::canonicalize(&downloads_dir).unwrap_or(downloads_dir),
            uploads_dir: std::fs::canonicalize(&uploads_dir).unwrap_or(uploads_dir),
            private_dir: std::fs::canonicalize(&private_dir).unwrap_or(private_dir),
            tmp_uploads_dir: std::fs::canonicalize(&tmp_uploads_dir).unwrap_or(tmp_uploads_dir),
        })
    }

    pub fn downloads_dir(&self) -> &PathBuf {
        &self.downloads_dir
    }

    pub fn uploads_dir(&self) -> &PathBuf {
        &self.uploads_dir
    }

    pub fn private_dir(&self) -> &PathBuf {
        &self.private_dir
    }

    pub fn tmp_uploads_dir(&self) -> &PathBuf {
        &self.tmp_uploads_dir
    }

    /// Deterministically maps an `account_id` into a filesystem-safe, collision-free subfolder name.
    pub fn owner_dir_name(account_id: &str) -> Result<String> {
        let trimmed = account_id.trim();
        if trimmed.is_empty() {
            return Err(anyhow!("无效的账号标识，无法定位私密空间"));
        }
        let is_simple_ascii = trimmed.len() <= 64
            && trimmed
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-');
        if is_simple_ascii {
            Ok(format!("u_{trimmed}"))
        } else {
            Ok(format!("hex_{}", hex::encode(trimmed.as_bytes())))
        }
    }

    fn ensure_user_private_root(&self, account_id: &str) -> Result<(String, PathBuf)> {
        let owner_seg = Self::owner_dir_name(account_id)?;
        let dir = self.private_dir.join(&owner_seg);
        if !dir.exists() {
            std::fs::create_dir_all(&dir)?;
        }
        let canon = std::fs::canonicalize(&dir).unwrap_or(dir);
        if !canon.starts_with(&self.private_dir) {
            return Err(anyhow!("检测到越界私密空间访问"));
        }
        Ok((owner_seg, canon))
    }

    /// Normalizes a virtual relative path like `private/photos/a.jpg` into clean forward-slash form.
    /// Rejects any path traversal (`..`, root prefixes, NUL bytes).
    pub fn normalize_rel_path(raw: &str) -> Result<String> {
        let trimmed = raw.trim().replace('\\', "/");
        let trimmed = trimmed.trim_matches('/');
        if trimmed.is_empty() {
            return Ok(String::new());
        }
        let mut parts = Vec::new();
        for seg in trimmed.split('/') {
            if seg.is_empty() || seg == "." {
                continue;
            }
            if seg == ".." || seg.contains('\0') {
                return Err(anyhow!("非法路径：不允许包含越界目录段"));
            }
            let p = Path::new(seg);
            if p.components().any(|c| !matches!(c, Component::Normal(_))) {
                return Err(anyhow!("非法路径段: {seg}"));
            }
            parts.push(seg);
        }
        Ok(parts.join("/"))
    }

    /// Resolves a client-facing virtual path (`private/...`, `uploads/...`, or `downloads/...`)
    /// strictly scoped to `account_id` for `private/...`.
    pub fn resolve_user_path(&self, raw_rel: &str, account_id: &str) -> Result<ResolvedNasPath> {
        let norm = Self::normalize_rel_path(raw_rel)?;
        if norm.is_empty() {
            return Err(anyhow!("路径不能为空"));
        }
        let (root_name, rest) = match norm.split_once('/') {
            Some((r, rest)) => (r, rest),
            None => (norm.as_str(), ""),
        };

        let (base_root, canonical_rel, is_private) = match root_name {
            "private" => {
                let (owner_seg, user_root) = self.ensure_user_private_root(account_id)?;
                let canonical = if rest.is_empty() {
                    format!("private/{owner_seg}")
                } else {
                    format!("private/{owner_seg}/{rest}")
                };
                (user_root, canonical, true)
            }
            "downloads" => (self.downloads_dir.clone(), norm.clone(), false),
            "uploads" => (self.uploads_dir.clone(), norm.clone(), false),
            _ => {
                return Err(anyhow!(
                    "路径必须位于 private、uploads 或 downloads 目录下"
                ));
            }
        };

        let mut target = base_root.clone();
        if !rest.is_empty() {
            for seg in rest.split('/') {
                target.push(seg);
            }
        }
        if target.exists() {
            let canon = std::fs::canonicalize(&target)?;
            if !canon.starts_with(&base_root) {
                return Err(anyhow!("检测到越界路径访问"));
            }
        }

        let is_top_root = rest.is_empty();
        Ok(ResolvedNasPath {
            virtual_rel: norm,
            canonical_rel,
            abs_path: target,
            is_top_root,
            is_private,
        })
    }

    /// Resolves an internal canonical storage path stored in SQLite (`share_items.rel_path`, etc.):
    /// - `downloads/...`
    /// - `uploads/...`
    /// - `private/<owner_seg>/...`
    pub fn resolve_canonical_path(&self, raw_canonical: &str) -> Result<(String, PathBuf, bool)> {
        let norm = Self::normalize_rel_path(raw_canonical)?;
        if norm.is_empty() {
            return Err(anyhow!("路径不能为空"));
        }
        let (root_name, rest) = match norm.split_once('/') {
            Some((r, rest)) => (r, rest),
            None => (norm.as_str(), ""),
        };

        let (base_root, is_top_root) = match root_name {
            "downloads" => (&self.downloads_dir, rest.is_empty()),
            "uploads" => (&self.uploads_dir, rest.is_empty()),
            "private" => {
                if rest.is_empty() || !rest.contains('/') {
                    // `private` or `private/<owner_seg>` is considered top root
                    (&self.private_dir, true)
                } else {
                    (&self.private_dir, false)
                }
            }
            _ => {
                return Err(anyhow!(
                    "非法内部存储路径：必须位于 private、uploads 或 downloads 下"
                ));
            }
        };

        let mut target = base_root.clone();
        if !rest.is_empty() {
            for seg in rest.split('/') {
                target.push(seg);
            }
        }
        if target.exists() {
            let canon = std::fs::canonicalize(&target)?;
            if !canon.starts_with(base_root) {
                return Err(anyhow!("检测到越界路径访问"));
            }
        }

        Ok((norm, target, is_top_root))
    }

    pub fn list_dir(&self, raw_rel: &str, account_id: &str) -> Result<NasListResponseDto> {
        let norm = Self::normalize_rel_path(raw_rel)?;
        if norm.is_empty() {
            let (_, user_private_root) = self.ensure_user_private_root(account_id)?;
            let entries = vec![
                self.build_root_entry("我的私密文件 (不公开)", "private", &user_private_root, true),
                self.build_root_entry("公共共享区 (uploads)", "uploads", &self.uploads_dir, false),
                self.build_root_entry("离线下载 (downloads)", "downloads", &self.downloads_dir, false),
            ];
            return Ok(NasListResponseDto {
                current_path: String::new(),
                entries,
            });
        }

        let resolved = self.resolve_user_path(&norm, account_id)?;
        if !resolved.abs_path.exists() {
            std::fs::create_dir_all(&resolved.abs_path)?;
        }
        if !resolved.abs_path.is_dir() {
            return Err(anyhow!("目标不是文件夹: {}", resolved.virtual_rel));
        }

        let mut entries = Vec::new();
        for entry in std::fs::read_dir(&resolved.abs_path)
            .with_context(|| format!("读取 NAS 目录失败: {}", resolved.virtual_rel))?
        {
            let Ok(entry) = entry else { continue };
            let name = entry.file_name().to_string_lossy().into_owned();
            if name.starts_with('.') {
                continue;
            }
            let path = entry.path();
            let Ok(meta) = std::fs::metadata(&path) else {
                continue;
            };
            let is_dir = meta.is_dir();
            let (child_count, size_bytes) = if is_dir {
                summarize_dir(&path)
            } else {
                (0, meta.len())
            };
            let modified_ts = meta
                .modified()
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_secs() as i64)
                .unwrap_or(0);
            let mime_type = if is_dir {
                "inode/directory".to_string()
            } else {
                guess_mime(&name)
            };
            entries.push(NasEntryDto {
                rel_path: format!("{}/{name}", resolved.virtual_rel),
                name,
                is_dir,
                size_bytes,
                child_count,
                modified_ts,
                mime_type,
                protected: false,
                is_private: resolved.is_private,
            });
        }

        entries.sort_by(|a, b| match (a.is_dir, b.is_dir) {
            (true, false) => std::cmp::Ordering::Less,
            (false, true) => std::cmp::Ordering::Greater,
            _ => b
                .modified_ts
                .cmp(&a.modified_ts)
                .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase())),
        });

        Ok(NasListResponseDto {
            current_path: resolved.virtual_rel,
            entries,
        })
    }

    pub fn create_dir(&self, raw_rel: &str, account_id: &str) -> Result<String> {
        let resolved = self.resolve_user_path(raw_rel, account_id)?;
        if resolved.is_top_root {
            return Err(anyhow!("根目录已存在"));
        }
        std::fs::create_dir_all(&resolved.abs_path)
            .with_context(|| format!("创建文件夹失败: {}", resolved.virtual_rel))?;
        Ok(resolved.virtual_rel)
    }

    /// Deletes user-visible paths and returns `(succeeded, failed, deleted_canonical_paths)`.
    pub fn delete_paths(&self, raw_paths: &[String], account_id: &str) -> (usize, usize, Vec<String>) {
        let mut ok = 0usize;
        let mut failed = 0usize;
        let mut deleted_canonical = Vec::new();
        for raw in raw_paths {
            match self.resolve_user_path(raw, account_id) {
                Ok(resolved) => {
                    if resolved.is_top_root {
                        failed += 1;
                        continue;
                    }
                    let res = if !resolved.abs_path.exists() {
                        Ok(())
                    } else if resolved.abs_path.is_dir() {
                        std::fs::remove_dir_all(&resolved.abs_path)
                    } else {
                        std::fs::remove_file(&resolved.abs_path)
                    };
                    match res {
                        Ok(()) => {
                            ok += 1;
                            deleted_canonical.push(resolved.canonical_rel);
                        }
                        Err(_) => failed += 1,
                    }
                }
                Err(_) => failed += 1,
            }
        }
        (ok, failed, deleted_canonical)
    }

    pub fn read_text_chunk_for_user(
        &self,
        raw_rel: &str,
        account_id: &str,
        offset: u64,
        limit: u64,
    ) -> Result<NasTextChunkDto> {
        let resolved = self.resolve_user_path(raw_rel, account_id)?;
        read_text_chunk_from_path(&resolved.abs_path, &resolved.virtual_rel, offset, limit)
    }

    pub fn read_text_chunk_canonical(
        &self,
        canonical_rel: &str,
        offset: u64,
        limit: u64,
    ) -> Result<NasTextChunkDto> {
        let (norm, abs_path, _) = self.resolve_canonical_path(canonical_rel)?;
        read_text_chunk_from_path(&abs_path, &norm, offset, limit)
    }

    fn build_root_entry(
        &self,
        display: &str,
        rel: &str,
        abs: &Path,
        is_private: bool,
    ) -> NasEntryDto {
        let (child_count, size_bytes) = summarize_dir(abs);
        let modified_ts = std::fs::metadata(abs)
            .ok()
            .and_then(|m| m.modified().ok())
            .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        NasEntryDto {
            name: display.to_string(),
            rel_path: rel.to_string(),
            is_dir: true,
            size_bytes,
            child_count,
            modified_ts,
            mime_type: "inode/directory".to_string(),
            protected: true,
            is_private,
        }
    }
}

fn read_text_chunk_from_path(
    abs_path: &Path,
    display_rel: &str,
    offset: u64,
    limit: u64,
) -> Result<NasTextChunkDto> {
    use std::io::{Read, Seek, SeekFrom};

    if !abs_path.is_file() {
        return Err(anyhow!("文件不存在: {display_rel}"));
    }
    let mut file = std::fs::File::open(abs_path)?;
    let total_bytes = file.metadata()?.len();
    let clamped_offset = offset.min(total_bytes);
    let max_limit = limit.clamp(1024, 1024 * 1024);
    let to_read = (total_bytes - clamped_offset).min(max_limit) as usize;

    file.seek(SeekFrom::Start(clamped_offset))?;
    let mut buf = vec![0u8; to_read];
    file.read_exact(&mut buf)?;

    let slice = if clamped_offset == 0 && buf.starts_with(&[0xEF, 0xBB, 0xBF]) {
        &buf[3..]
    } else {
        &buf[..]
    };

    let content = String::from_utf8_lossy(slice).into_owned();
    let loaded_bytes = clamped_offset + to_read as u64;
    let name = abs_path
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_else(|| display_rel.to_string());

    Ok(NasTextChunkDto {
        rel_path: display_rel.to_string(),
        name,
        content,
        offset: clamped_offset,
        loaded_bytes,
        total_bytes,
        has_more: loaded_bytes < total_bytes,
    })
}

pub fn guess_mime(filename: &str) -> String {
    let lower = filename.to_lowercase();
    if lower.ends_with(".mkv") {
        return "video/x-matroska".to_string();
    }
    if lower.ends_with(".srt")
        || lower.ends_with(".ass")
        || lower.ends_with(".vtt")
        || lower.ends_with(".nfo")
        || lower.ends_with(".md")
    {
        return "text/plain; charset=utf-8".to_string();
    }
    mime_guess::from_path(filename)
        .first_or_octet_stream()
        .essence_str()
        .to_string()
}

fn summarize_dir(dir: &Path) -> (u64, u64) {
    let mut stack = vec![dir.to_path_buf()];
    let mut count = 0u64;
    let mut bytes = 0u64;
    while let Some(cur) = stack.pop() {
        let Ok(rd) = std::fs::read_dir(&cur) else {
            continue;
        };
        for entry in rd.flatten() {
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if meta.is_dir() {
                stack.push(entry.path());
            } else {
                count += 1;
                bytes = bytes.saturating_add(meta.len());
                if count >= 2000 {
                    return (count, bytes);
                }
            }
        }
    }
    (count, bytes)
}
