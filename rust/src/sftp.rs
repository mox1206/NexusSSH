use std::collections::HashMap;
use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use russh_sftp::client::{error::Error as SftpError, fs::File as RemoteFile, SftpSession};
use russh_sftp::protocol::{FileAttributes, FileType, OpenFlags, StatusCode};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::Mutex as AsyncMutex;
use uuid::Uuid;

use crate::models::{SessionStatusEvent, SftpDirListing, SftpEntry, SftpTextFile};
use crate::ssh;

static SFTP_CACHE: OnceLock<Mutex<HashMap<String, Arc<AsyncMutex<SftpSession>>>>> = OnceLock::new();

fn sftp_cache() -> &'static Mutex<HashMap<String, Arc<AsyncMutex<SftpSession>>>> {
    SFTP_CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

pub fn drop_cached_sftp(session_id: &str) {
    if let Ok(mut guard) = sftp_cache().lock() {
        guard.remove(session_id);
    }
}

async fn open_sftp_channel(session_id: &str, timeout_secs: u64) -> Result<SftpSession, String> {
    let handle = ssh::get_session_handle(session_id)?;
    if handle.is_closed() {
        return Err("当前 SSH 会话已断开".to_string());
    }
    let channel = tokio::time::timeout(Duration::from_secs(10), handle.channel_open_session())
        .await
        .map_err(|_| "打开 SFTP 通道超时".to_string())?
        .map_err(|e| format!("打开 SFTP 通道失败: {e}"))?;
    tokio::time::timeout(
        Duration::from_secs(10),
        channel.request_subsystem(true, "sftp"),
    )
    .await
    .map_err(|_| "启动 SFTP 子系统超时".to_string())?
    .map_err(|e| format!("服务端拒绝启动 SFTP 子系统: {e}"))?;

    let sftp = tokio::time::timeout(
        Duration::from_secs(10),
        SftpSession::new(channel.into_stream()),
    )
    .await
    .map_err(|_| "初始化 SFTP 会话超时".to_string())?
    .map_err(|e| format!("初始化 SFTP 会话失败: {e}"))?;
    sftp.set_timeout(timeout_secs);
    Ok(sftp)
}

async fn open_fresh_sftp(session_id: &str) -> Result<Arc<AsyncMutex<SftpSession>>, String> {
    let sftp = open_sftp_channel(session_id, 30).await?;
    let arc = Arc::new(AsyncMutex::new(sftp));
    if let Ok(mut guard) = sftp_cache().lock() {
        guard.insert(session_id.to_string(), Arc::clone(&arc));
    }
    Ok(arc)
}

async fn get_or_open_sftp(session_id: &str) -> Result<Arc<AsyncMutex<SftpSession>>, String> {
    let cached = sftp_cache()
        .lock()
        .ok()
        .and_then(|g| g.get(session_id).cloned());
    if let Some(existing) = cached {
        return Ok(existing);
    }
    open_fresh_sftp(session_id).await
}

pub fn list_dir_blocking(session_id: &str, path: &str) -> Result<SftpDirListing, String> {
    let sid = session_id.to_string();
    let requested = path.trim().to_string();

    ssh::runtime().block_on(async move {
        let sftp_arc = get_or_open_sftp(&sid).await?;
        let attempt = list_dir_inner(&sftp_arc, &requested).await;
        match attempt {
            Ok(listing) => Ok(listing),
            Err(_) => {
                // Retry once with a fresh SFTP channel in case subsystem timed out
                drop_cached_sftp(&sid);
                let fresh = open_fresh_sftp(&sid).await?;
                list_dir_inner(&fresh, &requested).await
            }
        }
    })
}

async fn list_dir_inner(
    sftp_arc: &Arc<AsyncMutex<SftpSession>>,
    requested: &str,
) -> Result<SftpDirListing, String> {
    let sftp = sftp_arc.lock().await;
    let resolved_path = if requested.is_empty() || requested == "." || requested == "~" {
        sftp.canonicalize(".")
            .await
            .unwrap_or_else(|_| "/".to_string())
    } else if let Some(suffix) = requested.strip_prefix("~/") {
        let home = sftp
            .canonicalize(".")
            .await
            .unwrap_or_else(|_| "/".to_string());
        let joined = if suffix.is_empty() {
            home
        } else {
            format!("{}/{}", home.trim_end_matches('/'), suffix)
        };
        sftp.canonicalize(&joined).await.unwrap_or(joined)
    } else {
        sftp.canonicalize(requested)
            .await
            .unwrap_or_else(|_| requested.to_string())
    };

    let read_dir = sftp
        .read_dir(&resolved_path)
        .await
        .map_err(|e| format!("无法读取目录 ({resolved_path}): {e}"))?;

    let mut entries: Vec<SftpEntry> = Vec::new();
    for entry in read_dir {
        let name = entry.file_name();
        if name == "." || name == ".." {
            continue;
        }
        let meta = entry.metadata();
        let file_type = entry.file_type();
        let (kind, type_char) = match file_type {
            FileType::Dir => ("dir", 'd'),
            FileType::File => ("file", '-'),
            FileType::Symlink => ("symlink", 'l'),
            FileType::Other => ("other", '?'),
        };
        let raw_perm = meta.permissions.unwrap_or(0);
        let octal = raw_perm & 0o7777;
        let rwx = format!("{type_char}{}", meta.permissions());

        entries.push(SftpEntry {
            name,
            path: entry.path(),
            kind: kind.to_string(),
            size: meta.len(),
            permissions_octal: octal,
            permissions_rwx: rwx,
            modified_sec: meta.mtime.map(u64::from),
        });
    }

    entries.sort_by(|a, b| {
        let a_is_dir = a.kind == "dir";
        let b_is_dir = b.kind == "dir";
        b_is_dir
            .cmp(&a_is_dir)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });

    Ok(SftpDirListing {
        current_path: resolved_path,
        entries,
    })
}

pub fn create_dir_blocking(session_id: &str, path: &str) -> Result<(), String> {
    let sid = session_id.to_string();
    let target = path.trim().to_string();
    ssh::runtime().block_on(async move {
        let sftp_arc = get_or_open_sftp(&sid).await?;
        let sftp = sftp_arc.lock().await;
        sftp.create_dir(&target)
            .await
            .map_err(|e| format!("创建目录失败: {e}"))
    })
}

pub fn rename_blocking(session_id: &str, old_path: &str, new_path: &str) -> Result<(), String> {
    let sid = session_id.to_string();
    let from = old_path.trim().to_string();
    let to = new_path.trim().to_string();
    ssh::runtime().block_on(async move {
        let sftp_arc = get_or_open_sftp(&sid).await?;
        let sftp = sftp_arc.lock().await;
        sftp.rename(&from, &to)
            .await
            .map_err(|e| format!("重命名失败: {e}"))
    })
}

pub fn delete_blocking(session_id: &str, path: &str, is_dir: bool) -> Result<(), String> {
    let sid = session_id.to_string();
    let target = path.trim().to_string();
    ssh::runtime().block_on(async move {
        let sftp_arc = get_or_open_sftp(&sid).await?;
        let sftp = sftp_arc.lock().await;
        if is_dir {
            delete_dir_recursive(&sftp, &target).await
        } else {
            sftp.remove_file(&target)
                .await
                .map_err(|e| format!("删除文件失败: {e}"))
        }
    })
}

fn delete_dir_recursive<'a>(
    sftp: &'a SftpSession,
    dir_path: &'a str,
) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<(), String>> + Send + 'a>> {
    Box::pin(async move {
        let entries = sftp
            .read_dir(dir_path)
            .await
            .map_err(|e| format!("读取待删除目录失败: {e}"))?;
        for entry in entries {
            let child_path = entry.path();
            if entry.file_type().is_dir() {
                delete_dir_recursive(sftp, &child_path).await?;
            } else {
                sftp.remove_file(&child_path)
                    .await
                    .map_err(|e| format!("删除子文件失败 ({child_path}): {e}"))?;
            }
        }
        sftp.remove_dir(dir_path)
            .await
            .map_err(|e| format!("删除目录失败 ({dir_path}): {e}"))
    })
}

pub fn chmod_blocking(session_id: &str, path: &str, mode_octal: u32) -> Result<(), String> {
    let sid = session_id.to_string();
    let target = path.trim().to_string();
    ssh::runtime().block_on(async move {
        let sftp_arc = get_or_open_sftp(&sid).await?;
        let sftp = sftp_arc.lock().await;
        let mut attrs = FileAttributes::empty();
        attrs.permissions = Some(mode_octal & 0o7777);
        sftp.set_metadata(&target, attrs)
            .await
            .map_err(|e| format!("修改权限失败: {e}"))
    })
}

struct TransferProgress<'a> {
    session_id: &'a str,
    transfer_id: &'a str,
    file_name: &'a str,
    direction: &'static str,
    expected_size: Option<u64>,
    transferred: u64,
}

impl TransferProgress<'_> {
    fn emit(&self, done: bool, error: Option<String>) {
        ssh::emit_status(SessionStatusEvent::SftpProgress {
            transfer_id: self.transfer_id.to_string(),
            session_id: self.session_id.to_string(),
            direction: self.direction.to_string(),
            file_name: self.file_name.to_string(),
            transferred_bytes: self.transferred,
            total_bytes: self.expected_size.unwrap_or_default().max(self.transferred),
            done,
            error,
        });
    }
}

async fn stream_transfer(
    reader: &mut (impl AsyncRead + Unpin),
    writer: &mut (impl AsyncWrite + Unpin),
    progress: &mut TransferProgress<'_>,
) -> Result<(), String> {
    let mut buffer = vec![0u8; 64 * 1024];
    let mut last_emit = Instant::now();
    loop {
        let count = reader
            .read(&mut buffer)
            .await
            .map_err(|e| format!("读取文件失败: {e}"))?;
        if count == 0 {
            break;
        }
        writer
            .write_all(&buffer[..count])
            .await
            .map_err(|e| format!("写入文件失败: {e}"))?;
        progress.transferred += count as u64;
        if last_emit.elapsed() >= Duration::from_millis(80) {
            last_emit = Instant::now();
            progress.emit(false, None);
        }
    }
    Ok(())
}

pub fn download_file_blocking(
    session_id: &str,
    transfer_id: &str,
    remote_path: &str,
    local_path: &str,
) -> Result<u64, String> {
    let remote_path = remote_path.trim();
    let local_path = local_path.trim();
    ssh::runtime().block_on(async {
        let sftp = open_sftp_channel(session_id, 60).await?;
        let mut source = sftp
            .open(remote_path)
            .await
            .map_err(|e| format!("打开远程文件失败: {e}"))?;
        let expected_size = sftp
            .metadata(remote_path)
            .await
            .ok()
            .and_then(|metadata| metadata.size);
        let target = Path::new(local_path);
        let parent = target
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        let file_name = target.file_name().ok_or("缺少本地文件名")?;
        tokio::fs::create_dir_all(parent)
            .await
            .map_err(|e| format!("创建本地目录失败: {e}"))?;
        let parent = tokio::fs::canonicalize(parent)
            .await
            .map_err(|e| format!("无法定位本地目录: {e}"))?;
        let target = parent.join(file_name);
        if tokio::fs::symlink_metadata(&target)
            .await
            .is_ok_and(|meta| !meta.is_file() || meta.file_type().is_symlink())
        {
            return Err("下载目标已存在且不是普通文件".to_string());
        }
        let staged = parent.join(format!(".nexus-{}.part", Uuid::new_v4()));
        let mut options = tokio::fs::OpenOptions::new();
        options.write(true).create_new(true);
        let mut destination = options
            .open(&staged)
            .await
            .map_err(|e| format!("创建下载临时文件失败: {e}"))?;
        let mut progress = TransferProgress {
            session_id,
            transfer_id,
            file_name: remote_path.rsplit('/').next().unwrap_or(remote_path),
            direction: "download",
            expected_size,
            transferred: 0,
        };
        progress.emit(false, None);
        let result = async {
            stream_transfer(&mut source, &mut destination, &mut progress).await?;
            destination
                .flush()
                .await
                .map_err(|e| format!("刷新本地文件失败: {e}"))?;
            destination
                .sync_all()
                .await
                .map_err(|e| format!("保存本地文件失败: {e}"))?;
            drop(destination);
            tokio::fs::rename(&staged, &target)
                .await
                .map_err(|e| format!("替换本地文件失败: {e}"))
        }
        .await;
        if result.is_err() {
            let _ = tokio::fs::remove_file(&staged).await;
        }
        drop(source);
        let _ = sftp.close().await;
        progress.emit(true, result.as_ref().err().cloned());
        result.map(|()| progress.transferred)
    })
}

pub fn upload_file_blocking(
    session_id: &str,
    transfer_id: &str,
    local_path: &str,
    remote_path: &str,
) -> Result<u64, String> {
    let local_path = local_path.trim();
    let remote_path = remote_path.trim();
    ssh::runtime().block_on(async {
        let mut source = tokio::fs::File::open(local_path)
            .await
            .map_err(|e| format!("打开本地文件失败: {e}"))?;
        let size = source
            .metadata()
            .await
            .map_err(|e| format!("读取本地文件信息失败: {e}"))?
            .len();
        let sftp = open_sftp_channel(session_id, 60).await?;
        let mut target_writer = open_remote_write_target(&sftp, remote_path).await?;
        let mut progress = TransferProgress {
            session_id,
            transfer_id,
            file_name: Path::new(local_path)
                .file_name()
                .and_then(|name| name.to_str())
                .unwrap_or("upload.bin"),
            direction: "upload",
            expected_size: Some(size),
            transferred: 0,
        };
        progress.emit(false, None);
        let staged_cleanup = target_writer.staged_path().map(str::to_string);
        let result = async {
            stream_transfer(&mut source, target_writer.file_mut(), &mut progress).await?;
            finish_remote_write(&sftp, remote_path, target_writer, None).await
        }
        .await;
        if result.is_err() {
            if let Some(staged) = staged_cleanup {
                let _ = sftp.remove_file(&staged).await;
            }
        }
        let _ = sftp.close().await;
        progress.emit(true, result.as_ref().err().cloned());
        result.map(|()| progress.transferred)
    })
}

enum RemoteWriteTarget {
    Staged {
        staged_path: String,
        existing_mode: Option<u32>,
        target_existed: bool,
        file: RemoteFile,
    },
    Direct {
        file: RemoteFile,
    },
}

impl RemoteWriteTarget {
    fn file_mut(&mut self) -> &mut RemoteFile {
        match self {
            Self::Staged { file, .. } | Self::Direct { file } => file,
        }
    }

    fn staged_path(&self) -> Option<&str> {
        match self {
            Self::Staged { staged_path, .. } => Some(staged_path.as_str()),
            Self::Direct { .. } => None,
        }
    }
}

async fn stage_remote_file(
    sftp: &SftpSession,
    target: &str,
    existing_mode: Option<u32>,
) -> Result<(String, RemoteFile), String> {
    let name = format!(".nexus-{}.part", Uuid::new_v4());
    let staged = match target.rsplit_once('/') {
        Some((parent, _)) => format!("{parent}/{name}"),
        None => name,
    };
    let mut attrs = FileAttributes::empty();
    if let Some(mode) = existing_mode {
        attrs.permissions = Some(mode & 0o777);
    }
    let file = sftp
        .open_with_flags_and_attributes(
            &staged,
            OpenFlags::WRITE | OpenFlags::CREATE | OpenFlags::EXCLUDE,
            attrs,
        )
        .await
        .map_err(|e| format!("创建远端临时文件失败: {e}"))?;
    Ok((staged, file))
}

async fn open_remote_write_target(
    sftp: &SftpSession,
    target: &str,
) -> Result<RemoteWriteTarget, String> {
    match sftp.symlink_metadata(target).await {
        Ok(metadata) => {
            if metadata.is_dir() {
                return Err("上传目标已存在且是目录".to_string());
            }
            if metadata.is_symlink() {
                if sftp
                    .metadata(target)
                    .await
                    .is_ok_and(|resolved| resolved.is_dir())
                {
                    return Err("上传目标符号链接指向目录".to_string());
                }
                let file = sftp
                    .create(target)
                    .await
                    .map_err(|e| format!("打开远端文件失败 ({target}): {e}"))?;
                return Ok(RemoteWriteTarget::Direct { file });
            }
            if metadata.permissions.is_some() && metadata.file_type() != FileType::File {
                return Err("上传目标已存在且不是普通文件".to_string());
            }
            match stage_remote_file(sftp, target, metadata.permissions).await {
                Ok((staged_path, file)) => Ok(RemoteWriteTarget::Staged {
                    staged_path,
                    existing_mode: metadata.permissions,
                    target_existed: true,
                    file,
                }),
                Err(_) => {
                    // Fall back to direct in-place write when parent dir is not writable
                    // (e.g. user owns target file inside a root-owned directory).
                    let file = sftp
                        .create(target)
                        .await
                        .map_err(|e| format!("打开远端文件失败 ({target}): {e}"))?;
                    Ok(RemoteWriteTarget::Direct { file })
                }
            }
        }
        Err(SftpError::Status(status)) if status.status_code == StatusCode::NoSuchFile => {
            match stage_remote_file(sftp, target, None).await {
                Ok((staged_path, file)) => Ok(RemoteWriteTarget::Staged {
                    staged_path,
                    existing_mode: None,
                    target_existed: false,
                    file,
                }),
                Err(_) => {
                    let file = sftp
                        .create(target)
                        .await
                        .map_err(|e| format!("创建远端文件失败 ({target}): {e}"))?;
                    Ok(RemoteWriteTarget::Direct { file })
                }
            }
        }
        Err(_) => {
            // Minimal SFTP servers may not support LSTAT; fall back to direct create/truncate.
            let file = sftp
                .create(target)
                .await
                .map_err(|e| format!("创建远端文件失败 ({target}): {e}"))?;
            Ok(RemoteWriteTarget::Direct { file })
        }
    }
}

async fn finish_remote_write(
    sftp: &SftpSession,
    target: &str,
    write_target: RemoteWriteTarget,
    direct_fallback_bytes: Option<&[u8]>,
) -> Result<(), String> {
    match write_target {
        RemoteWriteTarget::Direct { mut file } => {
            file.flush()
                .await
                .map_err(|e| format!("刷新远端文件失败: {e}"))?;
            file.shutdown()
                .await
                .map_err(|e| format!("关闭远端文件失败: {e}"))
        }
        RemoteWriteTarget::Staged {
            staged_path,
            existing_mode,
            target_existed,
            mut file,
        } => {
            file.flush()
                .await
                .map_err(|e| format!("刷新远端文件失败: {e}"))?;
            file.shutdown()
                .await
                .map_err(|e| format!("关闭远端文件失败: {e}"))?;
            if let Some(mode) = existing_mode {
                let mut attrs = FileAttributes::empty();
                attrs.permissions = Some(mode & 0o777);
                // Best-effort: Windows OpenSSH / SMB / FAT / S3FS may reject chmod.
                let _ = sftp.set_metadata(&staged_path, attrs).await;
            }
            if sftp
                .posix_rename(&staged_path, target)
                .await
                .map_err(|e| format!("替换远端文件失败: {e}"))?
            {
                return Ok(());
            }
            // Server does not advertise `posix-rename@openssh.com`.
            if sftp.rename(&staged_path, target).await.is_ok() {
                return Ok(());
            }
            if !target_existed {
                return Err("保存远端文件失败".to_string());
            }
            if let Some(bytes) = direct_fallback_bytes {
                // In-memory text write: overwrite in place so target is never absent.
                let mut direct = sftp
                    .create(target)
                    .await
                    .map_err(|e| format!("覆盖远端文件失败 ({target}): {e}"))?;
                direct
                    .write_all(bytes)
                    .await
                    .map_err(|e| format!("写入远端文件失败 ({target}): {e}"))?;
                direct
                    .flush()
                    .await
                    .map_err(|e| format!("刷新远端文件失败: {e}"))?;
                direct
                    .shutdown()
                    .await
                    .map_err(|e| format!("关闭远端文件失败: {e}"))?;
                let _ = sftp.remove_file(&staged_path).await;
                return Ok(());
            }
            // Large upload on strict SFTP v3 without posix-rename: swap staged file in.
            sftp.remove_file(target)
                .await
                .map_err(|e| format!("替换远端文件失败（移除旧文件失败）: {e}"))?;
            sftp.rename(&staged_path, target)
                .await
                .map_err(|e| format!("保存远端文件失败: {e}"))
        }
    }
}

pub fn read_file_text_blocking(
    session_id: &str,
    remote_path: &str,
    max_bytes: usize,
) -> Result<SftpTextFile, String> {
    let sid = session_id.trim().to_string();
    let target = remote_path.trim().to_string();
    if sid.is_empty() {
        return Err("会话 ID 不能为空".to_string());
    }
    if target.is_empty() {
        return Err("远端文件路径不能为空".to_string());
    }
    let limit = max_bytes.clamp(1024, 2 * 1024 * 1024);

    ssh::runtime().block_on(async move {
        let sftp_arc = get_or_open_sftp(&sid).await?;
        match read_file_text_inner(&sftp_arc, &target, limit).await {
            Ok(file) => Ok(file),
            Err(_) => {
                drop_cached_sftp(&sid);
                let fresh = open_fresh_sftp(&sid).await?;
                read_file_text_inner(&fresh, &target, limit).await
            }
        }
    })
}

async fn read_file_text_inner(
    sftp_arc: &Arc<AsyncMutex<SftpSession>>,
    target: &str,
    limit: usize,
) -> Result<SftpTextFile, String> {
    let sftp = sftp_arc.lock().await;
    let resolved = sftp
        .canonicalize(target)
        .await
        .unwrap_or_else(|_| target.to_string());
    let meta = sftp
        .metadata(&resolved)
        .await
        .map_err(|e| format!("无法获取文件信息 ({resolved}): {e}"))?;
    if meta.is_dir() {
        return Err(format!("目标路径是目录而非文件: {resolved}"));
    }
    let total_size = meta.len();

    let mut file = sftp
        .open(&resolved)
        .await
        .map_err(|e| format!("打开远端文件失败 ({resolved}): {e}"))?;

    let mut out = Vec::with_capacity(limit.min(total_size as usize).min(65536));
    let mut chunk = vec![0u8; 32768];
    let mut truncated = false;

    loop {
        let remaining = limit.saturating_sub(out.len());
        if remaining == 0 {
            let mut probe = [0u8; 1];
            if matches!(file.read(&mut probe).await, Ok(n) if n > 0) {
                truncated = true;
            }
            break;
        }
        let to_read = remaining.min(chunk.len());
        let n = file
            .read(&mut chunk[..to_read])
            .await
            .map_err(|e| format!("读取远端文件失败 ({resolved}): {e}"))?;
        if n == 0 {
            break;
        }
        out.extend_from_slice(&chunk[..n]);
    }

    let is_binary = out.iter().take(8192).any(|&b| b == 0);
    let content = if is_binary {
        String::new()
    } else {
        String::from_utf8_lossy(&out).to_string()
    };

    Ok(SftpTextFile {
        path: resolved,
        content,
        size: total_size,
        truncated,
        is_binary,
    })
}

pub fn write_file_text_blocking(
    session_id: &str,
    remote_path: &str,
    content: &str,
    create_parents: bool,
) -> Result<u64, String> {
    let sid = session_id.trim().to_string();
    let target = remote_path.trim().to_string();
    if sid.is_empty() {
        return Err("会话 ID 不能为空".to_string());
    }
    if target.is_empty() {
        return Err("远端文件路径不能为空".to_string());
    }
    let bytes = content.as_bytes().to_vec();
    if bytes.len() > 4 * 1024 * 1024 {
        return Err("写入内容超过单次 4MB 限制".to_string());
    }

    ssh::runtime().block_on(async move {
        let sftp_arc = get_or_open_sftp(&sid).await?;
        match write_file_text_inner(&sftp_arc, &target, &bytes, create_parents).await {
            Ok(written) => Ok(written),
            Err(_) => {
                drop_cached_sftp(&sid);
                let fresh = open_fresh_sftp(&sid).await?;
                write_file_text_inner(&fresh, &target, &bytes, create_parents).await
            }
        }
    })
}

async fn write_file_text_inner(
    sftp_arc: &Arc<AsyncMutex<SftpSession>>,
    target: &str,
    bytes: &[u8],
    create_parents: bool,
) -> Result<u64, String> {
    let sftp = sftp_arc.lock().await;
    if create_parents {
        if let Some((parent, _)) = target.rsplit_once('/') {
            if !parent.is_empty() {
                ensure_remote_dir_chain(&sftp, parent).await;
            }
        }
    }

    let mut target_writer = open_remote_write_target(&sftp, target).await?;
    let staged_cleanup = target_writer.staged_path().map(str::to_string);
    let result = async {
        target_writer
            .file_mut()
            .write_all(bytes)
            .await
            .map_err(|e| format!("写入远端文件失败: {e}"))?;
        finish_remote_write(&sftp, target, target_writer, Some(bytes)).await
    }
    .await;
    if result.is_err() {
        if let Some(staged) = staged_cleanup {
            let _ = sftp.remove_file(&staged).await;
        }
    }
    result.map(|()| bytes.len() as u64)
}

async fn ensure_remote_dir_chain(sftp: &SftpSession, dir_path: &str) {
    let is_abs = dir_path.starts_with('/');
    let mut current = if is_abs {
        String::from("/")
    } else {
        String::new()
    };
    for part in dir_path.split('/').filter(|p| !p.is_empty()) {
        if !current.is_empty() && !current.ends_with('/') {
            current.push('/');
        }
        current.push_str(part);
        let _ = sftp.create_dir(&current).await;
    }
}
