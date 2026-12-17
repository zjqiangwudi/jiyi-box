use std::{
    collections::{HashMap, HashSet},
    path::Path,
    sync::{Arc, Mutex},
    time::{SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result};
use rusqlite::{Connection, params};
use serde::Serialize;

#[derive(Debug, Clone, Serialize)]
pub struct AssetRecord {
    pub id: i64,
    pub rel_path: String,
    pub name: String,
    pub size_bytes: i64,
    pub mime_type: String,
    pub source: String,
    pub owner_id: String,
    pub owner_name: String,
    pub created_at: i64,
}

#[derive(Clone)]
pub struct Database {
    conn: Arc<Mutex<Connection>>,
}

impl Database {
    pub fn open(path: &Path) -> Result<Self> {
        let conn = Connection::open(path)
            .with_context(|| format!("打开 SQLite 数据库失败: {}", path.display()))?;
        conn.execute_batch(
            r#"
            PRAGMA journal_mode = WAL;
            PRAGMA foreign_keys = ON;

            CREATE TABLE IF NOT EXISTS assets (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                rel_path TEXT NOT NULL UNIQUE,
                name TEXT NOT NULL,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
                source TEXT NOT NULL DEFAULT 'upload',
                owner_id TEXT NOT NULL DEFAULT '',
                owner_name TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS upload_sessions (
                id TEXT PRIMARY KEY,
                filename TEXT NOT NULL,
                target_dir TEXT NOT NULL,
                total_size INTEGER NOT NULL,
                chunk_size INTEGER NOT NULL,
                total_chunks INTEGER NOT NULL,
                owner_id TEXT NOT NULL DEFAULT '',
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS upload_chunks (
                upload_id TEXT NOT NULL,
                chunk_index INTEGER NOT NULL,
                size_bytes INTEGER NOT NULL,
                PRIMARY KEY (upload_id, chunk_index),
                FOREIGN KEY (upload_id) REFERENCES upload_sessions(id) ON DELETE CASCADE
            );

            CREATE TABLE IF NOT EXISTS qbit_tasks (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                info_hash TEXT NOT NULL UNIQUE,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS torrent_owners (
                info_hash TEXT PRIMARY KEY,
                owner_id TEXT NOT NULL,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS shares (
                id TEXT PRIMARY KEY,
                owner_id TEXT NOT NULL,
                owner_name TEXT NOT NULL,
                title TEXT NOT NULL,
                note TEXT NOT NULL DEFAULT '',
                visibility TEXT NOT NULL DEFAULT 'both',
                allow_download INTEGER NOT NULL DEFAULT 1,
                passcode TEXT NOT NULL DEFAULT '',
                source_magnet TEXT NOT NULL DEFAULT '',
                expires_at INTEGER,
                revoked INTEGER NOT NULL DEFAULT 0,
                view_count INTEGER NOT NULL DEFAULT 0,
                save_count INTEGER NOT NULL DEFAULT 0,
                created_at INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS share_items (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                share_id TEXT NOT NULL,
                rel_path TEXT NOT NULL,
                name TEXT NOT NULL,
                size_bytes INTEGER NOT NULL DEFAULT 0,
                mime_type TEXT NOT NULL DEFAULT 'application/octet-stream',
                sort_order INTEGER NOT NULL DEFAULT 0,
                FOREIGN KEY (share_id) REFERENCES shares(id) ON DELETE CASCADE
            );

            CREATE INDEX IF NOT EXISTS idx_shares_created ON shares(created_at DESC);
            CREATE INDEX IF NOT EXISTS idx_shares_owner ON shares(owner_id, created_at DESC);
            CREATE INDEX IF NOT EXISTS idx_share_items_share ON share_items(share_id, sort_order ASC);
            "#,
        )
        .context("初始化 SQLite 数据表失败")?;

        // Safe schema upgrade for existing databases created before owner columns existed.
        let _ = conn.execute("ALTER TABLE assets ADD COLUMN owner_id TEXT NOT NULL DEFAULT ''", []);
        let _ = conn.execute("ALTER TABLE assets ADD COLUMN owner_name TEXT NOT NULL DEFAULT ''", []);
        let _ = conn.execute("ALTER TABLE upload_sessions ADD COLUMN owner_id TEXT NOT NULL DEFAULT ''", []);

        Ok(Self {
            conn: Arc::new(Mutex::new(conn)),
        })
    }

    pub fn upsert_asset(
        &self,
        rel_path: &str,
        name: &str,
        size_bytes: u64,
        mime_type: &str,
        source: &str,
        owner_id: &str,
        owner_name: &str,
    ) -> Result<AssetRecord> {
        let now = unix_now();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute(
            r#"
            INSERT INTO assets (rel_path, name, size_bytes, mime_type, source, owner_id, owner_name, created_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            ON CONFLICT(rel_path) DO UPDATE SET
                name = excluded.name,
                size_bytes = excluded.size_bytes,
                mime_type = excluded.mime_type,
                source = excluded.source,
                owner_id = excluded.owner_id,
                owner_name = excluded.owner_name,
                created_at = excluded.created_at
            "#,
            params![
                rel_path,
                name,
                size_bytes as i64,
                mime_type,
                source,
                owner_id,
                owner_name,
                now
            ],
        )?;
        let id: i64 = conn.query_row(
            "SELECT id FROM assets WHERE rel_path = ?1",
            params![rel_path],
            |row| row.get(0),
        )?;
        Ok(AssetRecord {
            id,
            rel_path: rel_path.to_string(),
            name: name.to_string(),
            size_bytes: size_bytes as i64,
            mime_type: mime_type.to_string(),
            source: source.to_string(),
            owner_id: owner_id.to_string(),
            owner_name: owner_name.to_string(),
            created_at: now,
        })
    }

    pub fn delete_assets_by_prefix(&self, rel_prefix: &str) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let like_pattern = format!("{}/%", escape_like_prefix(rel_prefix));
        conn.execute(
            "DELETE FROM assets WHERE rel_path = ?1 OR rel_path LIKE ?2 ESCAPE '\\'",
            params![rel_prefix, like_pattern],
        )?;
        Ok(())
    }

    /// Returns whether `rel_path` (or any child asset/share item under it) is owned by another user.
    pub fn has_foreign_owner_under_path(&self, rel_path: &str, caller_id: &str) -> Result<bool> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let like_pattern = format!("{}/%", escape_like_prefix(rel_path));
        let foreign_asset: i64 = conn.query_row(
            r#"
            SELECT COUNT(1) FROM assets
            WHERE (rel_path = ?1 OR rel_path LIKE ?2 ESCAPE '\')
              AND owner_id != ''
              AND owner_id != ?3
            "#,
            params![rel_path, like_pattern, caller_id],
            |row| row.get(0),
        )?;
        if foreign_asset > 0 {
            return Ok(true);
        }
        let foreign_share_item: i64 = conn.query_row(
            r#"
            SELECT COUNT(1) FROM share_items si
            INNER JOIN shares s ON s.id = si.share_id
            WHERE (si.rel_path = ?1 OR si.rel_path LIKE ?2 ESCAPE '\')
              AND s.owner_id != ''
              AND s.owner_id != ?3
            "#,
            params![rel_path, like_pattern, caller_id],
            |row| row.get(0),
        )?;
        Ok(foreign_share_item > 0)
    }

    /// Returns the `owner_id` of an exact asset record if tracked.
    pub fn get_asset_owner(&self, rel_path: &str) -> Result<Option<String>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare("SELECT owner_id FROM assets WHERE rel_path = ?1")?;
        let mut rows = stmt.query(params![rel_path])?;
        if let Some(row) = rows.next()? {
            Ok(Some(row.get(0)?))
        } else {
            Ok(None)
        }
    }

    /// Returns all tracked `rel_path`s owned by `owner_id` under `rel_prefix` (inclusive).
    pub fn list_owned_asset_paths_under(&self, rel_prefix: &str, owner_id: &str) -> Result<HashSet<String>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let like_pattern = format!("{}/%", escape_like_prefix(rel_prefix));
        let mut stmt = conn.prepare(
            r#"
            SELECT rel_path FROM assets
            WHERE (rel_path = ?1 OR rel_path LIKE ?2 ESCAPE '\')
              AND owner_id = ?3
            "#,
        )?;
        let mut rows = stmt.query(params![rel_prefix, like_pattern, owner_id])?;
        let mut set = HashSet::new();
        while let Some(row) = rows.next()? {
            set.insert(row.get::<_, String>(0)?);
        }
        Ok(set)
    }

    pub fn set_torrent_owner_if_absent(&self, info_hash_lower: &str, owner_id: &str) -> Result<()> {
        let hash = info_hash_lower.trim().to_ascii_lowercase();
        if hash.is_empty() || owner_id.trim().is_empty() {
            return Ok(());
        }
        let now = unix_now();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute(
            "INSERT OR IGNORE INTO torrent_owners (info_hash, owner_id, created_at) VALUES (?1, ?2, ?3)",
            params![hash, owner_id, now],
        )?;
        Ok(())
    }

    pub fn get_torrent_owner(&self, info_hash_lower: &str) -> Result<Option<String>> {
        let hash = info_hash_lower.trim().to_ascii_lowercase();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare("SELECT owner_id FROM torrent_owners WHERE info_hash = ?1")?;
        let mut rows = stmt.query(params![hash])?;
        if let Some(row) = rows.next()? {
            Ok(Some(row.get(0)?))
        } else {
            Ok(None)
        }
    }

    pub fn delete_torrent_owner(&self, info_hash_lower: &str) -> Result<()> {
        let hash = info_hash_lower.trim().to_ascii_lowercase();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute("DELETE FROM torrent_owners WHERE info_hash = ?1", params![hash])?;
        Ok(())
    }

    pub fn create_upload_session(
        &self,
        id: &str,
        filename: &str,
        target_dir: &str,
        total_size: u64,
        chunk_size: u64,
        total_chunks: u64,
        owner_id: &str,
    ) -> Result<()> {
        let now = unix_now();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute(
            r#"
            INSERT INTO upload_sessions (id, filename, target_dir, total_size, chunk_size, total_chunks, owner_id, created_at)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
            "#,
            params![
                id,
                filename,
                target_dir,
                total_size as i64,
                chunk_size as i64,
                total_chunks as i64,
                owner_id,
                now
            ],
        )?;
        Ok(())
    }

    pub fn get_upload_session(&self, id: &str) -> Result<Option<UploadSessionRecord>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare(
            "SELECT id, filename, target_dir, total_size, chunk_size, total_chunks, owner_id, created_at FROM upload_sessions WHERE id = ?1",
        )?;
        let mut rows = stmt.query(params![id])?;
        if let Some(row) = rows.next()? {
            Ok(Some(UploadSessionRecord {
                id: row.get(0)?,
                filename: row.get(1)?,
                target_dir: row.get(2)?,
                total_size: row.get::<_, i64>(3)? as u64,
                chunk_size: row.get::<_, i64>(4)? as u64,
                total_chunks: row.get::<_, i64>(5)? as u64,
                owner_id: row.get(6)?,
                created_at: row.get(7)?,
            }))
        } else {
            Ok(None)
        }
    }

    pub fn record_upload_chunk(&self, upload_id: &str, chunk_index: u64, size_bytes: u64) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute(
            r#"
            INSERT OR REPLACE INTO upload_chunks (upload_id, chunk_index, size_bytes)
            VALUES (?1, ?2, ?3)
            "#,
            params![upload_id, chunk_index as i64, size_bytes as i64],
        )?;
        Ok(())
    }

    pub fn upload_chunks_summary(&self, upload_id: &str) -> Result<(u64, u64)> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let (count, bytes): (i64, i64) = conn.query_row(
            "SELECT COUNT(1), COALESCE(SUM(size_bytes), 0) FROM upload_chunks WHERE upload_id = ?1",
            params![upload_id],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        Ok((count.max(0) as u64, bytes.max(0) as u64))
    }

    pub fn list_expired_upload_ids(&self, cutoff_ts: i64) -> Result<Vec<String>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare("SELECT id FROM upload_sessions WHERE created_at <= ?1")?;
        let mut rows = stmt.query(params![cutoff_ts])?;
        let mut ids = Vec::new();
        while let Some(row) = rows.next()? {
            ids.push(row.get(0)?);
        }
        Ok(ids)
    }

    pub fn list_all_upload_session_ids(&self) -> Result<HashSet<String>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare("SELECT id FROM upload_sessions")?;
        let mut rows = stmt.query([])?;
        let mut ids = HashSet::new();
        while let Some(row) = rows.next()? {
            ids.insert(row.get(0)?);
        }
        Ok(ids)
    }

    pub fn set_upload_session_created_at(&self, id: &str, created_at: i64) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute(
            "UPDATE upload_sessions SET created_at = ?2 WHERE id = ?1",
            params![id, created_at],
        )?;
        Ok(())
    }

    pub fn delete_upload_session(&self, id: &str) -> Result<()> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute("DELETE FROM upload_sessions WHERE id = ?1", params![id])?;
        Ok(())
    }

    pub fn get_or_create_qbit_id(&self, info_hash_lower: &str) -> Result<usize> {
        let hash = info_hash_lower.trim().to_ascii_lowercase();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        if let Ok(existing) = conn.query_row::<i64, _, _>(
            "SELECT id FROM qbit_tasks WHERE info_hash = ?1",
            params![&hash],
            |row| row.get(0),
        ) {
            return Ok(existing as usize);
        }
        let now = unix_now();
        conn.execute(
            "INSERT OR IGNORE INTO qbit_tasks (info_hash, created_at) VALUES (?1, ?2)",
            params![&hash, now],
        )?;
        let id: i64 = conn.query_row(
            "SELECT id FROM qbit_tasks WHERE info_hash = ?1",
            params![&hash],
            |row| row.get(0),
        )?;
        Ok(id as usize)
    }

    pub fn get_qbit_hash_by_id(&self, id: usize) -> Result<Option<String>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare("SELECT info_hash FROM qbit_tasks WHERE id = ?1")?;
        let mut rows = stmt.query(params![id as i64])?;
        if let Some(row) = rows.next()? {
            Ok(Some(row.get(0)?))
        } else {
            Ok(None)
        }
    }

    pub fn delete_qbit_mapping(&self, info_hash_lower: &str) -> Result<()> {
        let hash = info_hash_lower.trim().to_ascii_lowercase();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute("DELETE FROM qbit_tasks WHERE info_hash = ?1", params![&hash])?;
        Ok(())
    }

    pub fn create_share(
        &self,
        input: &NewShareInput,
        items: &[NewShareItemInput],
    ) -> Result<(ShareRecord, Vec<ShareItemRecord>)> {
        let now = unix_now();
        let mut conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let tx = conn.transaction()?;
        tx.execute(
            r#"
            INSERT INTO shares (
                id, owner_id, owner_name, title, note, visibility,
                allow_download, passcode, source_magnet, expires_at,
                revoked, view_count, save_count, created_at
            )
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 0, 0, 0, ?11)
            "#,
            params![
                input.id,
                input.owner_id,
                input.owner_name,
                input.title,
                input.note,
                input.visibility,
                if input.allow_download { 1i64 } else { 0i64 },
                input.passcode,
                input.source_magnet,
                input.expires_at,
                now,
            ],
        )?;

        let mut saved_items = Vec::with_capacity(items.len());
        for (idx, item) in items.iter().enumerate() {
            tx.execute(
                r#"
                INSERT INTO share_items (share_id, rel_path, name, size_bytes, mime_type, sort_order)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                "#,
                params![
                    input.id,
                    item.rel_path,
                    item.name,
                    item.size_bytes as i64,
                    item.mime_type,
                    idx as i64,
                ],
            )?;
            let item_id = tx.last_insert_rowid();
            saved_items.push(ShareItemRecord {
                id: item_id,
                share_id: input.id.clone(),
                rel_path: item.rel_path.clone(),
                name: item.name.clone(),
                size_bytes: item.size_bytes,
                mime_type: item.mime_type.clone(),
                sort_order: idx as i64,
            });
        }
        tx.commit()?;

        let share = ShareRecord {
            id: input.id.clone(),
            owner_id: input.owner_id.clone(),
            owner_name: input.owner_name.clone(),
            title: input.title.clone(),
            note: input.note.clone(),
            visibility: input.visibility.clone(),
            allow_download: input.allow_download,
            passcode: input.passcode.clone(),
            source_magnet: input.source_magnet.clone(),
            expires_at: input.expires_at,
            revoked: false,
            view_count: 0,
            save_count: 0,
            created_at: now,
        };
        Ok((share, saved_items))
    }

    pub fn get_share(&self, share_id: &str) -> Result<Option<(ShareRecord, Vec<ShareItemRecord>)>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare(
            r#"
            SELECT id, owner_id, owner_name, title, note, visibility,
                   allow_download, passcode, source_magnet, expires_at,
                   revoked, view_count, save_count, created_at
            FROM shares
            WHERE id = ?1
            "#,
        )?;
        let mut rows = stmt.query(params![share_id])?;
        let Some(row) = rows.next()? else {
            return Ok(None);
        };
        let share = map_share_row(row)?;
        drop(rows);
        drop(stmt);
        let items = load_share_items(&conn, share_id)?;
        Ok(Some((share, items)))
    }

    pub fn get_share_item(&self, share_id: &str, item_id: i64) -> Result<Option<ShareItemRecord>> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let mut stmt = conn.prepare(
            r#"
            SELECT id, share_id, rel_path, name, size_bytes, mime_type, sort_order
            FROM share_items
            WHERE share_id = ?1 AND id = ?2
            "#,
        )?;
        let mut rows = stmt.query(params![share_id, item_id])?;
        if let Some(row) = rows.next()? {
            Ok(Some(map_share_item_row(row)?))
        } else {
            Ok(None)
        }
    }

    pub fn list_shares(
        &self,
        owner_filter: Option<&str>,
        circle_only_active: bool,
        limit: usize,
        offset: usize,
    ) -> Result<Vec<(ShareRecord, Vec<ShareItemRecord>)>> {
        let now = unix_now();
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let lim = limit.clamp(1, 200) as i64;
        let off = offset as i64;

        let mut shares = Vec::new();
        if let Some(owner_id) = owner_filter {
            let mut stmt = conn.prepare(
                r#"
                SELECT id, owner_id, owner_name, title, note, visibility,
                       allow_download, passcode, source_magnet, expires_at,
                       revoked, view_count, save_count, created_at
                FROM shares
                WHERE owner_id = ?1
                ORDER BY created_at DESC
                LIMIT ?2 OFFSET ?3
                "#,
            )?;
            let mut rows = stmt.query(params![owner_id, lim, off])?;
            while let Some(row) = rows.next()? {
                shares.push(map_share_row(row)?);
            }
        } else if circle_only_active {
            let mut stmt = conn.prepare(
                r#"
                SELECT id, owner_id, owner_name, title, note, visibility,
                       allow_download, passcode, source_magnet, expires_at,
                       revoked, view_count, save_count, created_at
                FROM shares
                WHERE revoked = 0
                  AND visibility IN ('circle', 'both')
                  AND (expires_at IS NULL OR expires_at > ?1)
                ORDER BY created_at DESC
                LIMIT ?2 OFFSET ?3
                "#,
            )?;
            let mut rows = stmt.query(params![now, lim, off])?;
            while let Some(row) = rows.next()? {
                shares.push(map_share_row(row)?);
            }
        } else {
            let mut stmt = conn.prepare(
                r#"
                SELECT id, owner_id, owner_name, title, note, visibility,
                       allow_download, passcode, source_magnet, expires_at,
                       revoked, view_count, save_count, created_at
                FROM shares
                ORDER BY created_at DESC
                LIMIT ?1 OFFSET ?2
                "#,
            )?;
            let mut rows = stmt.query(params![lim, off])?;
            while let Some(row) = rows.next()? {
                shares.push(map_share_row(row)?);
            }
        }

        let mut items_by_share = load_share_items_batch(&conn, &shares)?;
        let mut out = Vec::with_capacity(shares.len());
        for s in shares {
            let items = items_by_share.remove(&s.id).unwrap_or_default();
            out.push((s, items));
        }
        Ok(out)
    }

    pub fn update_share(
        &self,
        share_id: &str,
        patch: &UpdateShareInput,
    ) -> Result<Option<(ShareRecord, Vec<ShareItemRecord>)>> {
        let Some((mut current, _)) = self.get_share(share_id)? else {
            return Ok(None);
        };
        if let Some(title) = &patch.title {
            current.title = title.clone();
        }
        if let Some(note) = &patch.note {
            current.note = note.clone();
        }
        if let Some(vis) = &patch.visibility {
            current.visibility = vis.clone();
        }
        if let Some(allow_dl) = patch.allow_download {
            current.allow_download = allow_dl;
        }
        if let Some(code) = &patch.passcode {
            current.passcode = code.clone();
        }
        if let Some(magnet) = &patch.source_magnet {
            current.source_magnet = magnet.clone();
        }
        if let Some(exp_opt) = patch.expires_at {
            current.expires_at = exp_opt;
        }
        if let Some(rev) = patch.revoked {
            current.revoked = rev;
        }

        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        conn.execute(
            r#"
            UPDATE shares
            SET title = ?2,
                note = ?3,
                visibility = ?4,
                allow_download = ?5,
                passcode = ?6,
                source_magnet = ?7,
                expires_at = ?8,
                revoked = ?9
            WHERE id = ?1
            "#,
            params![
                current.id,
                current.title,
                current.note,
                current.visibility,
                if current.allow_download { 1i64 } else { 0i64 },
                current.passcode,
                current.source_magnet,
                current.expires_at,
                if current.revoked { 1i64 } else { 0i64 },
            ],
        )?;
        let items = load_share_items(&conn, share_id)?;
        Ok(Some((current, items)))
    }

    pub fn delete_share(&self, share_id: &str) -> Result<bool> {
        let conn = self.conn.lock().map_err(|_| anyhow::anyhow!("数据库锁异常"))?;
        let changed = conn.execute("DELETE FROM shares WHERE id = ?1", params![share_id])?;
        Ok(changed > 0)
    }

    pub fn increment_share_views(&self, share_id: &str) {
        if let Ok(conn) = self.conn.lock() {
            let _ = conn.execute(
                "UPDATE shares SET view_count = view_count + 1 WHERE id = ?1",
                params![share_id],
            );
        }
    }

    pub fn increment_share_saves(&self, share_id: &str) {
        if let Ok(conn) = self.conn.lock() {
            let _ = conn.execute(
                "UPDATE shares SET save_count = save_count + 1 WHERE id = ?1",
                params![share_id],
            );
        }
    }
}

#[derive(Debug, Clone)]
pub struct ShareRecord {
    pub id: String,
    pub owner_id: String,
    pub owner_name: String,
    pub title: String,
    pub note: String,
    pub visibility: String,
    pub allow_download: bool,
    pub passcode: String,
    pub source_magnet: String,
    pub expires_at: Option<i64>,
    pub revoked: bool,
    pub view_count: i64,
    pub save_count: i64,
    pub created_at: i64,
}

#[derive(Debug, Clone)]
pub struct ShareItemRecord {
    pub id: i64,
    pub share_id: String,
    pub rel_path: String,
    pub name: String,
    pub size_bytes: u64,
    pub mime_type: String,
    pub sort_order: i64,
}

pub struct NewShareInput {
    pub id: String,
    pub owner_id: String,
    pub owner_name: String,
    pub title: String,
    pub note: String,
    pub visibility: String,
    pub allow_download: bool,
    pub passcode: String,
    pub source_magnet: String,
    pub expires_at: Option<i64>,
}

pub struct NewShareItemInput {
    pub rel_path: String,
    pub name: String,
    pub size_bytes: u64,
    pub mime_type: String,
}

#[derive(Default)]
pub struct UpdateShareInput {
    pub title: Option<String>,
    pub note: Option<String>,
    pub visibility: Option<String>,
    pub allow_download: Option<bool>,
    pub passcode: Option<String>,
    pub source_magnet: Option<String>,
    pub expires_at: Option<Option<i64>>,
    pub revoked: Option<bool>,
}

fn map_share_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<ShareRecord> {
    Ok(ShareRecord {
        id: row.get(0)?,
        owner_id: row.get(1)?,
        owner_name: row.get(2)?,
        title: row.get(3)?,
        note: row.get(4)?,
        visibility: row.get(5)?,
        allow_download: row.get::<_, i64>(6)? != 0,
        passcode: row.get(7)?,
        source_magnet: row.get(8)?,
        expires_at: row.get(9)?,
        revoked: row.get::<_, i64>(10)? != 0,
        view_count: row.get(11)?,
        save_count: row.get(12)?,
        created_at: row.get(13)?,
    })
}

fn map_share_item_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<ShareItemRecord> {
    Ok(ShareItemRecord {
        id: row.get(0)?,
        share_id: row.get(1)?,
        rel_path: row.get(2)?,
        name: row.get(3)?,
        size_bytes: row.get::<_, i64>(4)?.max(0) as u64,
        mime_type: row.get(5)?,
        sort_order: row.get(6)?,
    })
}

fn load_share_items(conn: &Connection, share_id: &str) -> Result<Vec<ShareItemRecord>> {
    let mut stmt = conn.prepare(
        r#"
        SELECT id, share_id, rel_path, name, size_bytes, mime_type, sort_order
        FROM share_items
        WHERE share_id = ?1
        ORDER BY sort_order ASC, id ASC
        "#,
    )?;
    let mut rows = stmt.query(params![share_id])?;
    let mut items = Vec::new();
    while let Some(row) = rows.next()? {
        items.push(map_share_item_row(row)?);
    }
    Ok(items)
}

fn load_share_items_batch(
    conn: &Connection,
    shares: &[ShareRecord],
) -> Result<HashMap<String, Vec<ShareItemRecord>>> {
    let mut grouped: HashMap<String, Vec<ShareItemRecord>> = HashMap::new();
    if shares.is_empty() {
        return Ok(grouped);
    }
    let placeholders = std::iter::repeat_n("?", shares.len())
        .collect::<Vec<_>>()
        .join(", ");
    let sql = format!(
        r#"
        SELECT id, share_id, rel_path, name, size_bytes, mime_type, sort_order
        FROM share_items
        WHERE share_id IN ({placeholders})
        ORDER BY sort_order ASC, id ASC
        "#
    );
    let mut stmt = conn.prepare(&sql)?;
    let params_vec: Vec<&dyn rusqlite::ToSql> = shares
        .iter()
        .map(|s| &s.id as &dyn rusqlite::ToSql)
        .collect();
    let mut rows = stmt.query(params_vec.as_slice())?;
    while let Some(row) = rows.next()? {
        let item = map_share_item_row(row)?;
        grouped.entry(item.share_id.clone()).or_default().push(item);
    }
    Ok(grouped)
}

fn escape_like_prefix(raw: &str) -> String {
    raw.replace('\\', "\\\\")
        .replace('%', "\\%")
        .replace('_', "\\_")
}

#[derive(Debug, Clone)]
pub struct UploadSessionRecord {
    pub id: String,
    pub filename: String,
    pub target_dir: String,
    pub total_size: u64,
    pub chunk_size: u64,
    pub total_chunks: u64,
    pub owner_id: String,
    #[allow(dead_code)]
    pub created_at: i64,
}

pub fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0)
}
