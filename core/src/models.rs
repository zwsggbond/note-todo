//! 数据模型定义

use std::time::{SystemTime, UNIX_EPOCH};

/// 剪贴板条目
#[derive(Debug, Clone)]
pub struct ClipboardEntry {
    /// 唯一 ID
    pub id: String,
    /// 内容类型（text, image, file）
    pub kind: String,
    /// 内容摘要（列表显示用）
    pub preview: String,
    /// 完整内容（按需加载）
    pub body: Option<String>,
    /// 内容哈希（去重用）
    pub content_hash: String,
    /// 来源应用
    pub source_app: Option<String>,
    /// 是否收藏
    pub is_favorite: bool,
    /// 创建时间（Unix 时间戳，毫秒）
    pub created_at: i64,
    /// 内容大小（字节）
    pub size_bytes: i64,
}

impl ClipboardEntry {
    /// 创建新的文本条目
    pub fn new_text(text: &str, source_app: Option<String>) -> Self {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        
        let content_hash = Self::hash_text(text);
        let preview = Self::make_preview(text);
        
        Self {
            id: Self::generate_id(),
            kind: "text".to_string(),
            preview,
            body: None, // 按需加载
            content_hash,
            source_app,
            is_favorite: false,
            created_at: now,
            size_bytes: text.len() as i64,
        }
    }

    /// 生成唯一 ID（简化版，P0 使用）
    fn generate_id() -> String {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        format!("{:x}-{:x}", now.as_secs(), now.subsec_nanos())
    }

    /// 计算文本哈希
    fn hash_text(text: &str) -> String {
        // P0 简单实现，后续可用 SHA-256
        let mut hash: u64 = 0;
        for b in text.bytes() {
            hash = hash.wrapping_mul(31).wrapping_add(b as u64);
        }
        format!("{:016x}", hash)
    }

    /// 生成预览（截断长文本）
    fn make_preview(text: &str) -> String {
        let max_len = 100;
        if text.len() <= max_len {
            text.to_string()
        } else {
            // 按字符边界截断
            let mut end = max_len;
            while !text.is_char_boundary(end) && end > 0 {
                end -= 1;
            }
            format!("{}...", &text[..end])
        }
    }
}

/// 便签
#[derive(Debug, Clone)]
pub struct Note {
    /// 唯一 ID
    pub id: String,
    /// 标题（从内容第一行提取）
    pub title: String,
    /// 完整内容
    pub body: String,
    /// 颜色主题
    pub color: String,
    /// 窗口位置
    pub x: f64,
    pub y: f64,
    /// 窗口大小
    pub width: f64,
    pub height: f64,
    /// 是否置顶
    pub always_on_top: bool,
    /// 是否可见
    pub visible: bool,
    /// 创建时间
    pub created_at: i64,
    /// 更新时间
    pub updated_at: i64,
    /// 版本号（乐观锁）
    pub revision: i64,
}

impl Note {
    /// 创建新便签
    pub fn new(body: String) -> Self {
        let now = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        
        let title = body.lines().next().unwrap_or("").chars().take(50).collect();
        
        Self {
            id: ClipboardEntry::generate_id(),
            title,
            body,
            color: "yellow".to_string(),
            x: 100.0,
            y: 100.0,
            width: 280.0,
            height: 220.0,
            always_on_top: false,
            visible: true,
            created_at: now,
            updated_at: now,
            revision: 1,
        }
    }

    /// 更新内容，增加版本号
    pub fn update(&mut self, body: String) {
        self.title = body.lines().next().unwrap_or("").chars().take(50).collect();
        self.body = body;
        self.updated_at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        self.revision += 1;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_clipboard_entry_preview() {
        let short = "short text";
        let entry = ClipboardEntry::new_text(short, None);
        assert_eq!(entry.preview, short);

        let long = "a".repeat(200);
        let entry = ClipboardEntry::new_text(&long, None);
        assert!(entry.preview.len() <= 103); // 100 + "..."
        assert!(entry.preview.ends_with("..."));
    }

    #[test]
    fn test_note_title() {
        let note = Note::new("First line\nSecond line".to_string());
        assert_eq!(note.title, "First line");
    }

    #[test]
    fn test_note_update() {
        let mut note = Note::new("old".to_string());
        let old_revision = note.revision;
        note.update("new content".to_string());
        assert_eq!(note.body, "new content");
        assert_eq!(note.revision, old_revision + 1);
    }
}
