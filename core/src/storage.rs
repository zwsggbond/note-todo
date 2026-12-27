//! SQLite 存储层

use crate::error::Error;
use crate::models::{ClipboardEntry, Note};
use rusqlite::{params, Connection, Result as SqlResult};
use std::path::Path;
use std::sync::Mutex;

pub(crate) enum HistoryScope {
    Recent,
    Unstarred,
    Favorites,
}

/// 存储管理器
pub struct Storage {
    /// 数据库连接
    conn: Mutex<Connection>,
}

impl Storage {
    /// 创建新的存储管理器
    pub fn new<P: AsRef<Path>>(db_path: P) -> Result<Self, Error> {
        let path = db_path.as_ref();
        
        // 创建父目录
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent)
                .map_err(|e| Error::Database(format!("Failed to create directory: {}", e)))?;
        }
        
        // 打开数据库
        let conn = Connection::open(path)
            .map_err(|e| Error::Database(format!("Failed to open database: {}", e)))?;
        
        // WAL + a 2 MiB suggested page-cache budget, independent of database page size.
        conn.execute_batch(
            "PRAGMA journal_mode=WAL;
             PRAGMA synchronous=NORMAL;
             PRAGMA cache_size=-2048;
             PRAGMA foreign_keys=ON;"
        ).map_err(|e| Error::Database(format!("Failed to set pragmas: {}", e)))?;
        
        let storage = Self {
            conn: Mutex::new(conn),
        };
        
        // 初始化表
        storage.init_tables()?;
        
        Ok(storage)
    }
    
    /// Keep the connection lock across snapshot, durable locator commit and switch.
    pub fn relocate(&self, directory: &Path, locator: &Path) -> Result<(), Error> {
        let fail = |e: String| Error::Database(e);
        let mut conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        let old = std::path::PathBuf::from(conn.path().ok_or_else(|| fail("No database path".into()))?);
        let directory = directory.canonicalize().map_err(|e| fail(e.to_string()))?;
        let target = directory.join(old.file_name().ok_or_else(|| fail("No filename".into()))?);
        if old.canonicalize().map_err(|e| fail(e.to_string()))? == target { return Ok(()); }
        for suffix in ["-wal", "-shm", "-journal"] {
            if std::path::PathBuf::from(format!("{}{}", target.display(), suffix)).exists() {
                return Err(fail("Destination contains database sidecars".into()));
            }
        }
        // Reserve exclusively: never overwrite an existing database (even an empty one).
        std::fs::OpenOptions::new().write(true).create_new(true).open(&target)
            .map_err(|e| fail(e.to_string()))?;
        let result = (|| {
            conn.execute("VACUUM INTO ?1", [target.to_str().ok_or_else(|| fail("Invalid path".into()))?])
                .map_err(|e| fail(e.to_string()))?;
            let next = Storage::new(&target)?;
            let next = next.conn.into_inner().map_err(|_| fail("Lock poisoned".into()))?;
            let check: String = next.query_row("PRAGMA integrity_check", [], |r| r.get(0))
                .map_err(|e| fail(e.to_string()))?;
            if check != "ok" { return Err(fail(check)); }
            std::fs::OpenOptions::new().write(true).open(&target).and_then(|f| f.sync_all()).map_err(|e| fail(e.to_string()))?;
            #[cfg(unix)]
            std::fs::File::open(&directory).and_then(|f| f.sync_all()).map_err(|e| fail(e.to_string()))?;
            let config = Connection::open(locator).map_err(|e| fail(e.to_string()))?;
            config.execute_batch("PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS location (id INTEGER PRIMARY KEY CHECK(id=1), path TEXT NOT NULL);")
                .map_err(|e| fail(e.to_string()))?;
            config.execute("INSERT OR REPLACE INTO location VALUES (1, ?1)", [target.to_str().unwrap()])
                .map_err(|e| fail(e.to_string()))?;
            // No fallible operations after the committed pointer. Closing checkpoints WAL.
            let previous = std::mem::replace(&mut *conn, next);
            drop(previous);
            // A cleanup failure leaves a recoverable old copy, never rolls back the pointer.
            let _ = std::fs::remove_file(&old);
            Ok(())
        })();
        if result.is_err() { let _ = std::fs::remove_file(&target); }
        result
    }

    pub fn path(&self) -> Option<String> {
        self.conn.lock().ok()?.path().map(str::to_owned)
    }

    /// 初始化表结构
    fn init_tables(&self) -> Result<(), Error> {
        let mut conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        // 剪贴板历史表
        conn.execute_batch(
            "CREATE TABLE IF NOT EXISTS clipboard_entries (
                id TEXT PRIMARY KEY,
                kind TEXT NOT NULL,
                preview TEXT NOT NULL,
                body TEXT,
                content_hash TEXT NOT NULL,
                source_app TEXT,
                is_favorite INTEGER DEFAULT 0,
                created_at INTEGER NOT NULL,
                size_bytes INTEGER DEFAULT 0
            );
            
            CREATE INDEX IF NOT EXISTS idx_clipboard_created_at ON clipboard_entries(created_at DESC);
            CREATE INDEX IF NOT EXISTS idx_clipboard_content_hash ON clipboard_entries(content_hash);
            CREATE INDEX IF NOT EXISTS idx_clipboard_is_favorite ON clipboard_entries(is_favorite);
            CREATE INDEX IF NOT EXISTS idx_clipboard_scope_order ON clipboard_entries(is_favorite, created_at DESC, id ASC);
            
            -- 便签表
            CREATE TABLE IF NOT EXISTS notes (
                id TEXT PRIMARY KEY,
                title TEXT NOT NULL,
                body TEXT NOT NULL,
                color TEXT DEFAULT 'yellow',
                x REAL DEFAULT 100,
                y REAL DEFAULT 100,
                width REAL DEFAULT 280,
                height REAL DEFAULT 220,
                always_on_top INTEGER DEFAULT 0,
                visible INTEGER DEFAULT 1,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL,
                revision INTEGER DEFAULT 1,
                sort_position INTEGER NOT NULL DEFAULT 0
            );
            
            CREATE INDEX IF NOT EXISTS idx_notes_visible ON notes(visible);
            CREATE INDEX IF NOT EXISTS idx_notes_updated_at ON notes(updated_at DESC);"
        ).map_err(|e| Error::Database(format!("Failed to create tables: {}", e)))?;

        // Normal opens need no write lock. Recheck inside the transaction in
        // case another opener migrated a legacy database while we waited.
        let has_order = |db: &Connection| {
            db.query_row(
                "SELECT EXISTS(SELECT 1 FROM pragma_table_info('notes') WHERE name = 'sort_position')",
                [], |row| row.get::<_, bool>(0),
            ).map_err(|e| Error::Database(e.to_string()))
        };
        if has_order(&conn)? {
            return Ok(());
        }
        let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|e| Error::Database(e.to_string()))?;
        if !has_order(&tx)? {
            tx.execute("ALTER TABLE notes ADD COLUMN sort_position INTEGER NOT NULL DEFAULT 0", [])
                .map_err(|e| Error::Database(e.to_string()))?;
            let ids = {
                let mut stmt = tx.prepare("SELECT id FROM notes ORDER BY updated_at DESC, id ASC")
                    .map_err(|e| Error::Database(e.to_string()))?;
                let ids = stmt.query_map([], |row| row.get::<_, String>(0))
                    .map_err(|e| Error::Database(e.to_string()))?
                    .collect::<SqlResult<Vec<_>>>()
                    .map_err(|e| Error::Database(e.to_string()))?;
                ids
            };
            for (position, id) in ids.iter().enumerate() {
                tx.execute("UPDATE notes SET sort_position = ?1 WHERE id = ?2", params![position as i64, id])
                    .map_err(|e| Error::Database(e.to_string()))?;
            }
        }
        tx.commit().map_err(|e| Error::Database(e.to_string()))?;
        Ok(())
    }
    
    /// 添加剪贴板条目
    pub fn add_clipboard_entry(&self, entry: &ClipboardEntry) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        // 检查是否已存在相同内容
        let exists: bool = conn.query_row(
            "SELECT 1 FROM clipboard_entries WHERE content_hash = ?1 AND kind = ?2 AND body IS ?3 LIMIT 1",
            params![entry.content_hash, entry.kind, entry.body],
            |_| Ok(true)
        ).unwrap_or(false);
        
        if exists {
            // 更新时间戳
            conn.execute(
                "UPDATE clipboard_entries SET created_at = ?1 WHERE content_hash = ?2 AND kind = ?3 AND body IS ?4",
                params![entry.created_at, entry.content_hash, entry.kind, entry.body],
            ).map_err(|e| Error::Database(e.to_string()))?;
            return Ok(());
        }
        
        // 插入新条目
        conn.execute(
            "INSERT INTO clipboard_entries 
             (id, kind, preview, body, content_hash, source_app, is_favorite, created_at, size_bytes)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
            params![
                entry.id,
                entry.kind,
                entry.preview,
                entry.body,
                entry.content_hash,
                entry.source_app,
                entry.is_favorite as i32,
                entry.created_at,
                entry.size_bytes,
            ],
        ).map_err(|e| Error::Database(e.to_string()))?;
        
        Self::trim_unstarred(&conn, 5000)
    }

    /// 按用户设置裁剪未收藏的剪贴板历史。
    pub fn trim_history(&self, limit: usize) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        Self::trim_unstarred(&conn, limit.max(1))
    }

    fn trim_unstarred(conn: &Connection, limit: usize) -> Result<(), Error> {
        // The ordered scope index covers the probe. In particular, opening a
        // database within quota never needs to start a write transaction.
        let over_limit: bool = conn.prepare_cached(
            "SELECT EXISTS(SELECT 1 FROM clipboard_entries
             WHERE is_favorite = 0 ORDER BY created_at DESC, id ASC LIMIT 1 OFFSET ?1)"
        ).and_then(|mut stmt| stmt.query_row([limit], |row| row.get(0)))
            .map_err(|e| Error::Database(e.to_string()))?;
        if over_limit {
            // Recompute the excess in the DELETE itself, including timestamp ties.
            conn.prepare_cached(
                "DELETE FROM clipboard_entries WHERE rowid IN (
                    SELECT rowid FROM clipboard_entries WHERE is_favorite = 0
                    ORDER BY created_at DESC, id ASC LIMIT -1 OFFSET ?1
                 )"
            ).and_then(|mut stmt| stmt.execute([limit]))
                .map_err(|e| Error::Database(e.to_string()))?;
        }
        Ok(())
    }

    /// 搜索剪贴板历史
    pub fn search_history(&self, query: &str, limit: usize) -> Result<Vec<ClipboardEntry>, Error> {
        self.search_history_scope(query, limit, HistoryScope::Recent)
    }

    /// 收藏过滤必须先于数量限制，避免旧收藏被普通历史挤出结果。
    pub fn search_favorites(&self, query: &str, limit: usize) -> Result<Vec<ClipboardEntry>, Error> {
        self.search_history_scope(query, limit, HistoryScope::Favorites)
    }

    pub(crate) fn search_history_scope(&self, query: &str, limit: usize, scope: HistoryScope) -> Result<Vec<ClipboardEntry>, Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        // A literal scope predicate lets SQLite use the ordered favorites index.
        // Empty lists do not need LIKE '%%' or to inspect the text payload.
        let scope = match scope {
            HistoryScope::Recent => "1",
            HistoryScope::Unstarred => "is_favorite = 0",
            HistoryScope::Favorites => "is_favorite = 1",
        };
        let search = if query.is_empty() { "1" } else { "(preview LIKE ?2 OR (kind = 'text' AND body LIKE ?2))" };
        let sql = format!(
            "SELECT id, kind, preview, body, content_hash, source_app, is_favorite, created_at, size_bytes
             FROM clipboard_entries WHERE {scope} AND {search}
             ORDER BY created_at DESC, id ASC LIMIT ?1"
        );
        let mut stmt = conn.prepare_cached(&sql).map_err(|e| Error::Database(e.to_string()))?;
        let limit = limit as i64;
        let read = |row: &rusqlite::Row<'_>| {
            Ok(ClipboardEntry {
                id: row.get(0)?,
                kind: row.get(1)?,
                preview: row.get(2)?,
                body: row.get(3)?,
                content_hash: row.get(4)?,
                source_app: row.get(5)?,
                is_favorite: row.get::<_, i32>(6)? != 0,
                created_at: row.get(7)?,
                size_bytes: row.get(8)?,
            })
        };
        let entries = if query.is_empty() {
            stmt.query_map([limit], read)
        } else {
            stmt.query_map(params![limit, format!("%{query}%")], read)
        }.map_err(|e| Error::Database(e.to_string()))?
        .collect::<SqlResult<Vec<_>>>()
        .map_err(|e| Error::Database(e.to_string()))?;
        
        Ok(entries)
    }
    
    /// 保存便签
    pub fn save_note(&self, note: &Note) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        conn.execute(
            "INSERT INTO notes 
             (id, title, body, color, x, y, width, height, always_on_top, visible, created_at, updated_at, revision, sort_position)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13,
                     (SELECT COALESCE(MIN(sort_position), 0) - 1 FROM notes))
             ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                body = excluded.body,
                color = excluded.color,
                x = excluded.x,
                y = excluded.y,
                width = excluded.width,
                height = excluded.height,
                always_on_top = excluded.always_on_top,
                visible = excluded.visible,
                updated_at = excluded.updated_at,
                revision = notes.revision + 1",
            params![
                note.id,
                note.title,
                note.body,
                note.color,
                note.x,
                note.y,
                note.width,
                note.height,
                note.always_on_top as i32,
                note.visible as i32,
                note.created_at,
                note.updated_at,
                note.revision,
            ],
        ).map_err(|e| Error::Database(e.to_string()))?;
        
        Ok(())
    }
    
    /// Update content without changing window metadata, visibility or list order.
    pub fn update_note_body(&self, id: &str, body: &str) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        let title: String = body.lines().next().unwrap_or("").chars().take(50).collect();
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        let changed = conn.execute(
            "UPDATE notes SET title = ?1, body = ?2, updated_at = ?3, revision = revision + 1 WHERE id = ?4",
            params![title, body, now, id],
        ).map_err(|e| Error::Database(e.to_string()))?;
        if changed == 0 {
            return Err(Error::NotFound(id.to_string()));
        }
        Ok(())
    }

    /// Recolor an existing note without rewriting a draft, window state or sort keys.
    pub fn update_note_color(&self, id: &str, color: &str) -> Result<(), Error> {
        if !matches!(color, "yellow" | "blue" | "green" | "pink") {
            return Err(Error::InvalidArgument("Unknown note color".into()));
        }
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        let changed = conn.execute(
            "UPDATE notes SET color = ?1, revision = revision + 1 WHERE id = ?2",
            params![color, id],
        ).map_err(|e| Error::Database(e.to_string()))?;
        if changed == 0 { return Err(Error::NotFound(id.to_string())); }
        Ok(())
    }

    /// Update geometry independently so an older window snapshot cannot overwrite text/order.
    pub fn update_note_window(&self, id: &str, x: f64, y: f64, width: f64, height: f64, top: bool) -> Result<(), Error> {
        if ![x, y, width, height].iter().all(|v| v.is_finite()) || width <= 0.0 || height <= 0.0 {
            return Err(Error::InvalidArgument("Invalid window geometry".into()));
        }
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        let changed = conn.execute(
            "UPDATE notes SET x = ?1, y = ?2, width = ?3, height = ?4, always_on_top = ?5, revision = revision + 1 WHERE id = ?6",
            params![x, y, width, height, top as i32, id],
        ).map_err(|e| Error::Database(e.to_string()))?;
        if changed == 0 { return Err(Error::NotFound(id.to_string())); }
        Ok(())
    }

    /// Move a visible note before another visible note, or append it when absent.
    pub fn move_note(&self, id: &str, before_id: Option<&str>) -> Result<(), Error> {
        let mut conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        let tx = conn.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)
            .map_err(|e| Error::Database(e.to_string()))?;
        let mut ids = {
            let mut stmt = tx.prepare("SELECT id FROM notes WHERE visible = 1 ORDER BY sort_position ASC, id ASC")
                .map_err(|e| Error::Database(e.to_string()))?;
            let ids = stmt.query_map([], |row| row.get::<_, String>(0))
                .map_err(|e| Error::Database(e.to_string()))?
                .collect::<SqlResult<Vec<_>>>()
                .map_err(|e| Error::Database(e.to_string()))?;
            ids
        };
        let from = ids.iter().position(|candidate| candidate == id)
            .ok_or_else(|| Error::NotFound(id.to_string()))?;
        if let Some(target) = before_id {
            if !ids.iter().any(|candidate| candidate == target) {
                return Err(Error::NotFound(target.to_string()));
            }
            if target == id {
                return Ok(());
            }
        }
        let moved = ids.remove(from);
        let to = before_id.and_then(|target| ids.iter().position(|candidate| candidate == target))
            .unwrap_or(ids.len());
        ids.insert(to, moved);
        for (position, note_id) in ids.iter().enumerate() {
            tx.execute("UPDATE notes SET sort_position = ?1 WHERE id = ?2", params![position as i64, note_id])
                .map_err(|e| Error::Database(e.to_string()))?;
        }
        tx.commit().map_err(|e| Error::Database(e.to_string()))?;
        Ok(())
    }

    /// 获取所有可见便签
    pub fn get_visible_notes(&self) -> Result<Vec<Note>, Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        let mut stmt = conn.prepare(
            "SELECT id, title, body, color, x, y, width, height, always_on_top, visible, created_at, updated_at, revision
             FROM notes
             WHERE visible = 1
             ORDER BY sort_position ASC, id ASC"
        ).map_err(|e| Error::Database(e.to_string()))?;
        
        let notes = stmt.query_map([], |row| {
            Ok(Note {
                id: row.get(0)?,
                title: row.get(1)?,
                body: row.get(2)?,
                color: row.get(3)?,
                x: row.get(4)?,
                y: row.get(5)?,
                width: row.get(6)?,
                height: row.get(7)?,
                always_on_top: row.get::<_, i32>(8)? != 0,
                visible: row.get::<_, i32>(9)? != 0,
                created_at: row.get(10)?,
                updated_at: row.get(11)?,
                revision: row.get(12)?,
            })
        }).map_err(|e| Error::Database(e.to_string()))?
        .collect::<SqlResult<Vec<_>>>()
        .map_err(|e| Error::Database(e.to_string()))?;
        
        Ok(notes)
    }
    
    /// 删除便签
    pub fn delete_note(&self, id: &str) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        conn.execute("DELETE FROM notes WHERE id = ?1", params![id])
            .map_err(|e| Error::Database(e.to_string()))?;
        
        Ok(())
    }
    
    /// 获取历史总数
    pub fn get_history_count(&self) -> Result<i64, Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        let count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM clipboard_entries",
            [],
            |row| row.get(0)
        ).map_err(|e| Error::Database(e.to_string()))?;
        
        Ok(count)
    }
    
    /// 收藏/取消收藏，不改变内容、时间或记录标识。
    pub fn set_history_favorite(&self, id: &str, favorite: bool) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        let changed = conn.execute(
            "UPDATE clipboard_entries SET is_favorite = ?1 WHERE id = ?2",
            params![favorite as i32, id],
        ).map_err(|e| Error::Database(e.to_string()))?;
        if changed == 0 { return Err(Error::NotFound(id.into())); }
        Ok(())
    }

    /// 删除指定历史记录，包括用户明确选择的收藏记录。
    pub fn delete_history_entry(&self, id: &str) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        conn.execute("DELETE FROM clipboard_entries WHERE id = ?1", params![id])
            .map_err(|e| Error::Database(e.to_string()))?;
        Ok(())
    }

    /// 清空历史（保留收藏）
    pub fn clear_history(&self) -> Result<(), Error> {
        let conn = self.conn.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        conn.execute("DELETE FROM clipboard_entries WHERE is_favorite = 0", [])
            .map_err(|e| Error::Database(e.to_string()))?;
        
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn create_test_storage() -> Storage {
        let storage = Storage { conn: Mutex::new(Connection::open_in_memory().unwrap()) };
        storage.init_tables().unwrap();
        storage
    }

    fn note(id: &str) -> Note {
        let mut note = Note::new(id.to_string());
        note.id = id.to_string();
        note.created_at = 10;
        note.updated_at = 20;
        note
    }

    fn ids(storage: &Storage) -> Vec<String> {
        storage.get_visible_notes().unwrap().into_iter().map(|note| note.id).collect()
    }

    #[test]
    fn test_body_update_preserves_metadata_and_order() {
        let storage = create_test_storage();
        let mut original = note("a");
        original.color = "blue".into();
        original.x = 42.0;
        original.y = 43.0;
        original.width = 321.0;
        original.height = 123.0;
        original.always_on_top = true;
        original.revision = 7;
        storage.save_note(&original).unwrap();
        storage.save_note(&note("b")).unwrap();
        let body = format!("{}\r\n第二行\n\tquoted \"text\"\\\0", "界".repeat(55));
        storage.update_note_body("a", &body).unwrap();
        let notes = storage.get_visible_notes().unwrap();
        assert_eq!(ids(&storage), ["b", "a"]);
        let updated = &notes[1];
        assert_eq!(updated.title, "界".repeat(50));
        assert_eq!(updated.body, body);
        assert_eq!(updated.color, original.color);
        assert_eq!((updated.x, updated.y, updated.width, updated.height),
                   (original.x, original.y, original.width, original.height));
        assert_eq!(updated.always_on_top, original.always_on_top);
        assert_eq!(updated.visible, original.visible);
        assert_eq!(updated.created_at, original.created_at);
        assert!(updated.updated_at > original.updated_at);
        assert_eq!(updated.revision, 8);
        storage.update_note_body("a", "").unwrap();
        let notes = storage.get_visible_notes().unwrap();
        assert_eq!(notes[1].body, "");
        assert_eq!(notes[1].title, "");
        assert_eq!(notes[1].revision, 9);
        assert!(matches!(storage.update_note_body("missing", "no insert"), Err(Error::NotFound(_))));
        assert_eq!(ids(&storage), ["b", "a"]);

        let mut hidden = note("hidden");
        hidden.visible = false;
        storage.save_note(&hidden).unwrap();
        storage.update_note_body("hidden", "still hidden").unwrap();
        assert_eq!(ids(&storage), ["b", "a"]);
        let visible: i32 = storage.conn.lock().unwrap().query_row(
            "SELECT visible FROM notes WHERE id = 'hidden'", [], |row| row.get(0)
        ).unwrap();
        assert_eq!(visible, 0);
    }

    #[test]
    fn test_moves_and_upserts_preserve_order_and_metadata() {
        let storage = create_test_storage();
        for id in ["a", "b", "c", "d"] {
            storage.save_note(&note(id)).unwrap();
        }
        assert_eq!(ids(&storage), ["d", "c", "b", "a"]);
        storage.move_note("a", Some("c")).unwrap();
        assert_eq!(ids(&storage), ["d", "a", "c", "b"]);
        storage.move_note("d", Some("b")).unwrap();
        assert_eq!(ids(&storage), ["a", "c", "d", "b"]);
        storage.move_note("a", None).unwrap();
        assert_eq!(ids(&storage), ["c", "d", "b", "a"]);
        storage.move_note("a", None).unwrap();
        storage.move_note("d", Some("d")).unwrap();
        assert_eq!(ids(&storage), ["c", "d", "b", "a"]);
        for current in storage.get_visible_notes().unwrap() {
            assert_eq!(current.updated_at, 20);
            assert_eq!(current.revision, 1);
            assert_eq!(current.body, current.id);
        }
        let mut edited = note("b");
        edited.update("upserted".into());
        storage.save_note(&edited).unwrap();
        assert_eq!(ids(&storage), ["c", "d", "b", "a"]);
        storage.save_note(&note("new")).unwrap();
        assert_eq!(ids(&storage), ["new", "c", "d", "b", "a"]);
    }

    #[test]
    fn test_move_rejects_missing_and_hidden_ids_without_changes() {
        let storage = create_test_storage();
        storage.save_note(&note("a")).unwrap();
        storage.save_note(&note("b")).unwrap();
        let mut hidden = note("hidden");
        hidden.visible = false;
        storage.save_note(&hidden).unwrap();
        for (id, before) in [
            ("missing", None), ("missing", Some("missing")),
            ("a", Some("missing")), ("hidden", None),
            ("hidden", Some("hidden")), ("a", Some("hidden")),
        ] {
            assert!(matches!(storage.move_note(id, before), Err(Error::NotFound(_))));
            assert_eq!(ids(&storage), ["b", "a"]);
        }
    }

    #[test]
    fn test_move_rolls_back_on_database_error() {
        let storage = create_test_storage();
        for id in ["a", "b", "c"] {
            storage.save_note(&note(id)).unwrap();
        }
        storage.conn.lock().unwrap().execute_batch(
            "CREATE TRIGGER fail_reorder BEFORE UPDATE OF sort_position ON notes
             WHEN OLD.id = 'c' BEGIN SELECT RAISE(ABORT, 'test failure'); END;"
        ).unwrap();
        assert!(matches!(storage.move_note("a", Some("c")), Err(Error::Database(_))));
        assert_eq!(ids(&storage), ["c", "b", "a"]);
        let position: i64 = storage.conn.lock().unwrap().query_row(
            "SELECT sort_position FROM notes WHERE id = 'a'", [], |row| row.get(0)
        ).unwrap();
        assert_eq!(position, -1);
    }

    #[test]
    fn test_legacy_migration_and_reopen_persistence() {
        // Exclusive, uniquely named test directory; never touch another test's DB.
        struct TestDirectory(std::path::PathBuf);
        impl Drop for TestDirectory {
            fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); }
        }
        let unique = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos();
        let dir = std::env::temp_dir().join(format!("cbn_migration_{}_{}", std::process::id(), unique));
        std::fs::create_dir(&dir).unwrap();
        let dir = TestDirectory(dir);
        let path = dir.0.join("notes.db");
        {
            let conn = Connection::open(&path).unwrap();
            conn.execute_batch(
                "CREATE TABLE notes (
                    id TEXT PRIMARY KEY, title TEXT NOT NULL, body TEXT NOT NULL,
                    color TEXT DEFAULT 'yellow', x REAL DEFAULT 100, y REAL DEFAULT 100,
                    width REAL DEFAULT 280, height REAL DEFAULT 220,
                    always_on_top INTEGER DEFAULT 0, visible INTEGER DEFAULT 1,
                    created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL, revision INTEGER DEFAULT 1
                 );
                 INSERT INTO notes (id,title,body,created_at,updated_at,revision) VALUES
                    ('a','a','original',1,10,7), ('c','c','c',2,20,1), ('b','b','b',3,20,1);
                 INSERT INTO notes (id,title,body,created_at,updated_at,visible) VALUES
                    ('hidden','hidden','hidden',4,30,0);"
            ).unwrap();
        }
        {
            let storage = Storage::new(&path).unwrap();
            assert_eq!(ids(&storage), ["b", "c", "a"]);
            let migrated = storage.get_visible_notes().unwrap();
            assert_eq!(migrated[2].body, "original");
            assert_eq!(migrated[2].created_at, 1);
            assert_eq!(migrated[2].updated_at, 10);
            assert_eq!(migrated[2].revision, 7);
            storage.update_note_body("a", "持久化\nsecond line").unwrap();
            storage.move_note("a", Some("b")).unwrap();
            storage.init_tables().unwrap();
            assert_eq!(ids(&storage), ["a", "b", "c"]);
        }
        {
            let storage = Storage::new(&path).unwrap();
            assert_eq!(ids(&storage), ["a", "b", "c"]);
            let notes = storage.get_visible_notes().unwrap();
            assert_eq!(notes[0].body, "持久化\nsecond line");
            assert_eq!(notes[0].revision, 8);
            storage.save_note(&note("new")).unwrap();
            assert_eq!(ids(&storage), ["new", "a", "b", "c"]);
            storage.move_note("new", None).unwrap();
        }
        let storage = Storage::new(&path).unwrap();
        assert_eq!(ids(&storage), ["a", "b", "c", "new"]);
    }

    #[test]
    fn test_storage_init() {
        let storage = create_test_storage();
        assert!(storage.get_history_count().is_ok());
    }

    #[test]
    fn test_add_and_search() {
        let storage = create_test_storage();
        
        let entry = ClipboardEntry::new_text("Hello, World!", None);
        storage.add_clipboard_entry(&entry).unwrap();
        
        let results = storage.search_history("Hello", 10).unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].preview, "Hello, World!");
    }

    #[test]
    fn delete_history_entry_only_removes_requested_record() {
        let storage = create_test_storage();
        let mut text = ClipboardEntry::new_text("text to delete", None);
        text.id = "delete-text".into();
        let mut image = ClipboardEntry::new_text("image payload", None);
        image.id = "delete-image".into();
        image.kind = "image".into();
        image.body = Some("image payload".into());
        image.is_favorite = true;
        let mut kept = ClipboardEntry::new_text("keep me", None);
        kept.id = "keep-entry".into();
        for entry in [&text, &image, &kept] {
            storage.add_clipboard_entry(entry).unwrap();
        }
        storage.save_note(&note("keep-note")).unwrap();
        storage.delete_history_entry(&text.id).unwrap();
        let rows = storage.search_history("", 50).unwrap();
        assert_eq!(rows.len(), 2);
        assert!(!rows.iter().any(|row| row.id == text.id));
        storage.delete_history_entry(&image.id).unwrap();
        storage.delete_history_entry(&image.id).unwrap();
        storage.delete_history_entry("' OR 1=1 --").unwrap();
        let rows = storage.search_history("", 50).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, kept.id);
        assert_eq!(ids(&storage), ["keep-note"]);
    }

    #[test]
    fn quota_probe_is_read_only_and_trim_respects_display_order() {
        let storage = create_test_storage();
        for id in ["c", "b", "a", "favorite"] {
            let mut entry = ClipboardEntry::new_text(id, None);
            entry.id = id.into();
            entry.created_at = 123;
            entry.is_favorite = id == "favorite";
            storage.add_clipboard_entry(&entry).unwrap();
        }
        // A newer favorite must not consume an unstarred slot.
        storage.conn.lock().unwrap().execute(
            "UPDATE clipboard_entries SET created_at = 456 WHERE id = 'favorite'", []
        ).unwrap();
        let first = storage.search_history_scope("", 1, HistoryScope::Unstarred).unwrap();
        assert_eq!(first[0].id, "a");
        storage.conn.lock().unwrap().execute_batch("PRAGMA query_only = ON").unwrap();
        storage.init_tables().unwrap();
        storage.trim_history(3).unwrap();
        assert!(storage.trim_history(2).is_err());
        storage.conn.lock().unwrap().execute_batch("PRAGMA query_only = OFF").unwrap();
        storage.trim_history(2).unwrap();
        let kept = storage.search_history("", 10).unwrap();
        assert_eq!(kept.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(), ["favorite", "a", "b"]);
        storage.trim_history(0).unwrap();
        assert_eq!(storage.get_history_count().unwrap(), 2);
        assert_eq!(storage.search_favorites("", 1).unwrap()[0].id, "favorite");
    }

    #[test]
    fn favorites_survive_quota_clear_recopy_and_reopen() {
        struct TestDirectory(std::path::PathBuf);
        impl Drop for TestDirectory {
            fn drop(&mut self) { let _ = std::fs::remove_dir_all(&self.0); }
        }
        let unique = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos();
        let dir = TestDirectory(std::env::temp_dir().join(format!("cbn_favorites_{}_{}", std::process::id(), unique)));
        let path = dir.0.join("notes.db");
        let mut text = ClipboardEntry::new_text("重要信息", None);
        text.body = Some(format!("{}正文末尾关键字", "长文本".repeat(80)));
        text.created_at = 1;
        let mut image = ClipboardEntry::new_text("图片", None);
        image.kind = "image".into();
        image.body = Some("image-payload".into());
        image.created_at = 2;
        {
            let storage = Storage::new(&path).unwrap();
            for entry in [&text, &image] {
                storage.add_clipboard_entry(entry).unwrap();
                storage.set_history_favorite(&entry.id, true).unwrap();
                // An explicit setter is idempotent.
                storage.set_history_favorite(&entry.id, true).unwrap();
            }
            for i in 0..5 {
                let mut entry = ClipboardEntry::new_text(&format!("new-{i}"), None);
                entry.id = format!("new-{i}");
                entry.created_at = 10 + i;
                storage.add_clipboard_entry(&entry).unwrap();
            }
            let favorites = storage.search_favorites("", 1).unwrap();
            assert_eq!(favorites[0].id, image.id, "Filter favorites before LIMIT");
            assert_eq!(storage.search_favorites("正文末尾关键字", 1).unwrap()[0].id, text.id);
            assert!(storage.search_favorites("new-", 50).unwrap().is_empty());
            storage.trim_history(1).unwrap();
            assert_eq!(storage.get_history_count().unwrap(), 3);
            storage.clear_history().unwrap();
            assert_eq!(storage.search_favorites("", 50).unwrap().len(), 2);
            let mut repeated = text.clone();
            repeated.id = "recopied-id".into();
            repeated.created_at = 100;
            repeated.is_favorite = false;
            storage.add_clipboard_entry(&repeated).unwrap();
            let rows = storage.search_favorites("", 50).unwrap();
            assert_eq!(rows[0].id, text.id);
            assert_eq!(rows[0].body, text.body);
            assert_eq!(rows[0].created_at, 100);
        }
        let storage = Storage::new(&path).unwrap();
        assert_eq!(storage.search_favorites("", 50).unwrap().len(), 2);
        storage.set_history_favorite(&text.id, false).unwrap();
        assert_eq!(storage.search_favorites("", 50).unwrap()[0].id, image.id);
        storage.clear_history().unwrap();
        assert_eq!(storage.search_history("", 50).unwrap()[0].body, image.body);
        assert_eq!(storage.get_history_count().unwrap(), 1);
        assert!(matches!(storage.set_history_favorite("missing", true), Err(Error::NotFound(_))));
        assert!(matches!(storage.set_history_favorite("' OR 1=1 --", false), Err(Error::NotFound(_))));
        storage.delete_history_entry(&image.id).unwrap();
        assert_eq!(storage.get_history_count().unwrap(), 0);
    }

    #[test]
    fn test_deduplication() {
        let storage = create_test_storage();
        
        let entry = ClipboardEntry::new_text("test", None);
        
        // 第一次插入
        storage.add_clipboard_entry(&entry).unwrap();
        let count1 = storage.get_history_count().unwrap();
        assert_eq!(count1, 1);
        
        // 相同内容再次添加（更新时间戳，不新增）
        let entry2 = ClipboardEntry::new_text("test", None);
        storage.add_clipboard_entry(&entry2).unwrap();
        let count2 = storage.get_history_count().unwrap();
        assert_eq!(count2, 1); // 去重成功
    }

    #[test]
    fn dedup_preserves_id_and_favorite_and_checks_payload() {
        let storage = create_test_storage();
        let mut first = ClipboardEntry::new_text("payload", None);
        first.body = Some("payload".into());
        first.kind = "image".into();
        first.is_favorite = true;
        storage.add_clipboard_entry(&first).unwrap();
        let mut repeated = first.clone();
        repeated.id = "new-id".into();
        repeated.is_favorite = false;
        repeated.created_at += 100;
        storage.add_clipboard_entry(&repeated).unwrap();
        let rows = storage.search_history("", 50).unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, first.id);
        assert!(rows[0].is_favorite);
        assert_eq!(rows[0].created_at, repeated.created_at);
        repeated.id = "collision".into();
        repeated.body = Some("different bytes with same hash".into());
        storage.add_clipboard_entry(&repeated).unwrap();
        repeated.id = "text-kind".into();
        repeated.kind = "text".into();
        storage.add_clipboard_entry(&repeated).unwrap();
        assert_eq!(storage.get_history_count().unwrap(), 3);
    }

    #[test]
    fn test_note_crud() {
        let storage = create_test_storage();
        
        let note = Note::new("Test note".to_string());
        storage.save_note(&note).unwrap();
        
        let notes = storage.get_visible_notes().unwrap();
        assert_eq!(notes.len(), 1);
        assert_eq!(notes[0].body, "Test note");
        
        storage.delete_note(&note.id).unwrap();
        let notes = storage.get_visible_notes().unwrap();
        assert_eq!(notes.len(), 0);
    }
}
