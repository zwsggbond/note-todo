//! 错误类型定义

use thiserror::Error;

/// 核心错误类型
#[derive(Error, Debug)]
pub enum Error {
    /// 数据库错误
    #[error("Database error: {0}")]
    Database(String),
    
    /// 无效参数
    #[error("Invalid argument: {0}")]
    InvalidArgument(String),
    
    /// 未找到
    #[error("Not found: {0}")]
    NotFound(String),
    
    /// 配额超限
    #[error("Quota exceeded: {0}")]
    QuotaExceeded(String),
    
    /// 内部错误
    #[error("Internal error: {0}")]
    Internal(String),
}

/// FFI 错误码
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CbnErrorCode {
    /// 成功
    Success = 0,
    /// 无效参数
    InvalidArgument = 1,
    /// 数据库错误
    Database = 2,
    /// 未找到
    NotFound = 3,
    /// 配额超限
    QuotaExceeded = 4,
    /// 内部错误
    Internal = 5,
}

impl From<&Error> for CbnErrorCode {
    fn from(e: &Error) -> Self {
        match e {
            Error::Database(_) => CbnErrorCode::Database,
            Error::InvalidArgument(_) => CbnErrorCode::InvalidArgument,
            Error::NotFound(_) => CbnErrorCode::NotFound,
            Error::QuotaExceeded(_) => CbnErrorCode::QuotaExceeded,
            Error::Internal(_) => CbnErrorCode::Internal,
        }
    }
}
