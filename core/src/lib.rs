//! note-todo Core Library
//!
//! 提供跨平台的剪贴板历史与便签核心功能。
//! 通过 C ABI 暴露给 macOS (Swift) 和 Windows (C++) 使用。

mod stitch;
mod ocr;
mod error;
mod ffi;
mod models;
mod storage;
mod queue;

pub use error::Error;
pub use models::{ClipboardEntry, Note};

/// 库版本号
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

/// 初始化日志（仅调试模式）
#[cfg(debug_assertions)]
pub fn init_logging() {
    // P0 阶段简单实现
    eprintln!("note-todo Core v{} initialized", VERSION);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_version() {
        assert!(!VERSION.is_empty());
    }
}
