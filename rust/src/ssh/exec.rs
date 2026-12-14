use std::time::Duration;

use russh::ChannelMsg;

use crate::models::SshExecResult;

use super::{get_session_handle, runtime};

/// Executes a single command over an independent SSH `exec` channel on an
/// already-connected session, without interfering with the interactive PTY.
pub fn exec_command_blocking(
    session_id: &str,
    command: &str,
    timeout_secs: u32,
    max_output_bytes: usize,
) -> Result<SshExecResult, String> {
    let sid = session_id.trim().to_string();
    let cmd = command.to_string();
    if sid.is_empty() {
        return Err("会话 ID 不能为空".to_string());
    }
    if cmd.trim().is_empty() {
        return Err("执行命令不能为空".to_string());
    }
    let timeout = Duration::from_secs(timeout_secs.clamp(1, 300) as u64);
    let max_bytes = max_output_bytes.clamp(1024, 1024 * 1024);

    runtime().block_on(async move {
        let handle = get_session_handle(&sid)?;
        if handle.is_closed() {
            return Err("当前 SSH 会话已断开".to_string());
        }

        let mut channel =
            tokio::time::timeout(Duration::from_secs(10), handle.channel_open_session())
                .await
                .map_err(|_| "打开 SSH exec 通道超时".to_string())?
                .map_err(|e| format!("打开 SSH exec 通道失败: {e}"))?;

        tokio::time::timeout(Duration::from_secs(10), channel.exec(true, cmd.as_bytes()))
            .await
            .map_err(|_| "发送远程执行命令超时".to_string())?
            .map_err(|e| format!("远程服务器拒绝执行命令: {e}"))?;

        let mut stdout_buf: Vec<u8> = Vec::with_capacity(4096);
        let mut stderr_buf: Vec<u8> = Vec::with_capacity(1024);
        let mut exit_code: Option<u32> = None;
        let mut truncated = false;

        let wait_res = tokio::time::timeout(timeout, async {
            while let Some(msg) = channel.wait().await {
                match msg {
                    ChannelMsg::Data { ref data } => {
                        let remaining =
                            max_bytes.saturating_sub(stdout_buf.len() + stderr_buf.len());
                        if remaining == 0 {
                            truncated = true;
                            break;
                        }
                        if data.len() > remaining {
                            stdout_buf.extend_from_slice(&data[..remaining]);
                            truncated = true;
                            break;
                        }
                        stdout_buf.extend_from_slice(data);
                    }
                    ChannelMsg::ExtendedData { ref data, ext } => {
                        if ext == 1 {
                            let remaining =
                                max_bytes.saturating_sub(stdout_buf.len() + stderr_buf.len());
                            if remaining == 0 {
                                truncated = true;
                                break;
                            }
                            if data.len() > remaining {
                                stderr_buf.extend_from_slice(&data[..remaining]);
                                truncated = true;
                                break;
                            }
                            stderr_buf.extend_from_slice(data);
                        }
                    }
                    ChannelMsg::ExitStatus { exit_status } => {
                        exit_code = Some(exit_status);
                    }
                    ChannelMsg::Close => break,
                    _ => {}
                }
            }
        })
        .await;

        let timed_out = wait_res.is_err();
        if timed_out || truncated {
            let _ = channel.close().await;
        }

        Ok(SshExecResult {
            stdout: String::from_utf8_lossy(&stdout_buf).to_string(),
            stderr: String::from_utf8_lossy(&stderr_buf).to_string(),
            exit_code,
            timed_out,
            truncated,
        })
    })
}
