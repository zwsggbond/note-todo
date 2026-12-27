//! 任务队列（有界）

use crate::error::Error;
use std::collections::VecDeque;
use std::sync::{Arc, Mutex, Condvar};
use std::thread;

/// 任务类型
pub enum Task {
    /// 保存剪贴板条目
    SaveClipboardEntry(crate::models::ClipboardEntry),
    /// 保存便签
    SaveNote(crate::models::Note),
    /// 关闭队列
    Shutdown,
}

/// 有界任务队列
pub struct TaskQueue {
    /// 队列容量
    capacity: usize,
    /// 内部队列
    inner: Arc<Mutex<VecDeque<Task>>>,
    /// 条件变量
    condvar: Arc<Condvar>,
    /// 是否已关闭
    shutdown: Arc<Mutex<bool>>,
}

impl TaskQueue {
    /// 创建新队列
    pub fn new(capacity: usize) -> Self {
        Self {
            capacity,
            inner: Arc::new(Mutex::new(VecDeque::new())),
            condvar: Arc::new(Condvar::new()),
            shutdown: Arc::new(Mutex::new(false)),
        }
    }

    /// 推送任务（非阻塞，队列满时失败）
    pub fn push(&self, task: Task) -> Result<(), Error> {
        let mut queue = self.inner.lock().map_err(|_| Error::Internal("Lock poisoned".into()))?;
        
        if queue.len() >= self.capacity {
            return Err(Error::QuotaExceeded("Task queue full".into()));
        }
        
        queue.push_back(task);
        self.condvar.notify_one();
        Ok(())
    }

    /// 启动工作线程
    pub fn start_worker<F>(&self, handler: F) -> thread::JoinHandle<()>
    where
        F: Fn(Task) + Send + 'static,
    {
        let inner = Arc::clone(&self.inner);
        let condvar = Arc::clone(&self.condvar);
        let shutdown = Arc::clone(&self.shutdown);
        
        thread::spawn(move || {
            loop {
                let task = {
                    let mut queue = inner.lock().unwrap();
                    while queue.is_empty() && !*shutdown.lock().unwrap() {
                        queue = condvar.wait(queue).unwrap();
                    }
                    
                    if *shutdown.lock().unwrap() && queue.is_empty() {
                        return;
                    }
                    
                    queue.pop_front()
                };
                
                if let Some(task) = task {
                    handler(task);
                }
            }
        })
    }

    /// 关闭队列
    pub fn shutdown(&self) {
        let mut shutdown = self.shutdown.lock().unwrap();
        *shutdown = true;
        self.condvar.notify_all();
    }
}

impl Drop for TaskQueue {
    fn drop(&mut self) {
        self.shutdown();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[test]
    fn test_queue_push() {
        let queue = TaskQueue::new(10);
        let entry = crate::models::ClipboardEntry::new_text("test", None);
        assert!(queue.push(Task::SaveClipboardEntry(entry)).is_ok());
    }

    #[test]
    fn test_queue_full() {
        let queue = TaskQueue::new(1);
        let entry1 = crate::models::ClipboardEntry::new_text("test1", None);
        let entry2 = crate::models::ClipboardEntry::new_text("test2", None);
        
        assert!(queue.push(Task::SaveClipboardEntry(entry1)).is_ok());
        assert!(queue.push(Task::SaveClipboardEntry(entry2)).is_err());
    }

    #[test]
    fn test_worker() {
        let queue = TaskQueue::new(10);
        let counter = Arc::new(AtomicUsize::new(0));
        let counter_clone = Arc::clone(&counter);
        
        let handle = queue.start_worker(move |task| {
            if let Task::SaveClipboardEntry(_) = task {
                counter_clone.fetch_add(1, Ordering::SeqCst);
            }
        });
        
        let entry = crate::models::ClipboardEntry::new_text("test", None);
        queue.push(Task::SaveClipboardEntry(entry)).unwrap();
        
        // 等待处理
        std::thread::sleep(std::time::Duration::from_millis(10));
        queue.shutdown();
        handle.join().unwrap();
        
        assert_eq!(counter.load(Ordering::SeqCst), 1);
    }
}
