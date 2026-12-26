mod auth;
mod exec;
mod keys;

pub use auth::answer_auth_request;
pub use exec::exec_command_blocking;
pub use keys::{discover_local_ssh_keys, inspect_private_key};

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use russh::client;
use russh::keys::{HashAlg, PublicKeyOrCertificate};
use russh::{ChannelMsg, Disconnect};
use tokio::runtime::{Builder, Runtime};
use tokio::sync::{mpsc, oneshot, watch};
use uuid::Uuid;
use zeroize::{Zeroize, Zeroizing};

use crate::models::{
    ConnectErrorKind, ConnectionTestResult, DisconnectKind, HostProfile, SessionStatusEvent,
};
use crate::store::{self, KnownHostCheck};

use auth::authenticate_session;

pub type OutputSinkFn = fn(&str, &[u8]);
pub type StatusSinkFn = fn(SessionStatusEvent);

#[derive(Debug, Clone)]
enum TofuRejection {
    UserRejected,
    UntrustedUnknown {
        fingerprint: String,
    },
    UntrustedMismatch {
        fingerprint: String,
        previous_fingerprint: String,
    },
}

pub struct ClientHandler {
    host: String,
    port: u16,
    session_id_for_tofu: Option<String>,
    fingerprint: Arc<Mutex<Option<String>>>,
    tofu_rejection: Arc<Mutex<Option<TofuRejection>>>,
    disconnect_tx: watch::Sender<Option<String>>,
}

struct ActiveSessionEntry {
    generation: u64,
    cmd_tx: mpsc::UnboundedSender<SessionCommand>,
    handle: Option<Arc<client::Handle<ClientHandler>>>,
    sudo_password: Option<Zeroizing<String>>,
}

struct PendingHostKeyDecision {
    host: String,
    port: u16,
    algorithm: String,
    fingerprint: String,
    public_key_openssh: String,
    responder: oneshot::Sender<bool>,
}

/// Consolidated runtime context for all SSH sessions, TOFU prompts, and callbacks.
struct SshCore {
    runtime: Runtime,
    sessions: Mutex<HashMap<String, ActiveSessionEntry>>,
    pending_tofu: Mutex<HashMap<String, PendingHostKeyDecision>>,
    sinks: Mutex<Option<(OutputSinkFn, StatusSinkFn)>>,
    interactive_tofu_enabled: AtomicBool,
    session_generation: AtomicU64,
}

static CORE: OnceLock<SshCore> = OnceLock::new();

fn core() -> &'static SshCore {
    CORE.get_or_init(|| SshCore {
        runtime: Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .thread_name("nexus-ssh-worker")
            .build()
            .expect("Failed to initialize Tokio runtime"),
        sessions: Mutex::new(HashMap::new()),
        pending_tofu: Mutex::new(HashMap::new()),
        sinks: Mutex::new(None),
        interactive_tofu_enabled: AtomicBool::new(false),
        session_generation: AtomicU64::new(1),
    })
}

pub fn runtime() -> &'static Runtime {
    &core().runtime
}

fn sessions() -> &'static Mutex<HashMap<String, ActiveSessionEntry>> {
    &core().sessions
}

fn pending_tofu() -> &'static Mutex<HashMap<String, PendingHostKeyDecision>> {
    &core().pending_tofu
}

fn sinks() -> &'static Mutex<Option<(OutputSinkFn, StatusSinkFn)>> {
    &core().sinks
}

pub(super) fn interactive_tofu_enabled() -> bool {
    core().interactive_tofu_enabled.load(Ordering::Acquire)
}

pub fn register_sinks(output_fn: OutputSinkFn, status_fn: StatusSinkFn, interactive_tofu: bool) {
    core()
        .interactive_tofu_enabled
        .store(interactive_tofu, Ordering::Release);
    if let Ok(mut guard) = sinks().lock() {
        *guard = Some((output_fn, status_fn));
    }
}

pub fn emit_output(session_id: &str, bytes: &[u8]) {
    if bytes.is_empty() {
        return;
    }
    let cb = sinks().lock().ok().and_then(|g| g.map(|pair| pair.0));
    if let Some(f) = cb {
        f(session_id, bytes);
    }
}

pub fn emit_status(event: SessionStatusEvent) {
    let cb = sinks().lock().ok().and_then(|g| g.map(|pair| pair.1));
    if let Some(f) = cb {
        f(event);
    }
}

pub fn respond_host_key_prompt(
    request_id: &str,
    accept: bool,
    persist: bool,
) -> Result<bool, String> {
    let pending = {
        let mut guard = pending_tofu()
            .lock()
            .map_err(|_| "TOFU 验证队列锁异常".to_string())?;
        guard.remove(request_id)
    };
    let Some(decision) = pending else {
        return Ok(false);
    };
    if accept && persist {
        store::trust_known_host(
            &decision.host,
            decision.port,
            &decision.algorithm,
            &decision.fingerprint,
            &decision.public_key_openssh,
        )?;
    }
    let _ = decision.responder.send(accept);
    Ok(true)
}

pub fn get_session_handle(session_id: &str) -> Result<Arc<client::Handle<ClientHandler>>, String> {
    let guard = sessions()
        .lock()
        .map_err(|_| "会话管理器锁异常".to_string())?;
    let entry = guard
        .get(session_id)
        .ok_or_else(|| "当前 SSH 会话未连接或已断开".to_string())?;
    entry
        .handle
        .as_ref()
        .cloned()
        .ok_or_else(|| "SSH 会话正在握手中，请稍候".to_string())
}

#[derive(Debug)]
enum SessionCommand {
    Write(Vec<u8>),
    Resize {
        cols: u32,
        rows: u32,
        pixel_width: u32,
        pixel_height: u32,
    },
    Disconnect,
}

impl client::Handler for ClientHandler {
    type Error = russh::Error;

    async fn check_server_key(
        &mut self,
        server_identity: &PublicKeyOrCertificate,
    ) -> Result<bool, Self::Error> {
        let server_public_key = server_identity.public_key();
        let fp = server_public_key.fingerprint(HashAlg::Sha256).to_string();
        if let Ok(mut guard) = self.fingerprint.lock() {
            *guard = Some(fp.clone());
        }

        let check = store::check_known_host(&self.host, self.port, &fp);
        let (status_label, prev_fp) = match check {
            KnownHostCheck::Trusted => return Ok(true),
            KnownHostCheck::Unknown => ("unknown".to_string(), None),
            KnownHostCheck::Mismatch {
                previous_fingerprint,
            } => ("mismatch".to_string(), Some(previous_fingerprint)),
        };

        let Some(sid) = self
            .session_id_for_tofu
            .as_ref()
            .filter(|_| interactive_tofu_enabled())
        else {
            let reason = match prev_fp {
                Some(previous_fingerprint) => TofuRejection::UntrustedMismatch {
                    fingerprint: fp,
                    previous_fingerprint,
                },
                None => TofuRejection::UntrustedUnknown { fingerprint: fp },
            };
            if let Ok(mut guard) = self.tofu_rejection.lock() {
                *guard = Some(reason);
            }
            return Ok(false);
        };

        let request_id = Uuid::new_v4().to_string();
        let alg = server_public_key.algorithm().to_string();
        let pk_openssh = server_public_key.to_openssh().unwrap_or_default();
        let (tx, rx) = oneshot::channel::<bool>();

        if let Ok(mut map) = pending_tofu().lock() {
            map.insert(
                request_id.clone(),
                PendingHostKeyDecision {
                    host: self.host.clone(),
                    port: self.port,
                    algorithm: alg.clone(),
                    fingerprint: fp.clone(),
                    public_key_openssh: pk_openssh,
                    responder: tx,
                },
            );
        }

        emit_status(SessionStatusEvent::VerifyHostKey {
            request_id: request_id.clone(),
            session_id: sid.clone(),
            host: self.host.clone(),
            port: self.port,
            algorithm: alg,
            fingerprint: fp,
            status: status_label,
            previous_fingerprint: prev_fp,
        });

        let accepted = match tokio::time::timeout(Duration::from_secs(90), rx).await {
            Ok(Ok(choice)) => choice,
            _ => {
                if let Ok(mut map) = pending_tofu().lock() {
                    map.remove(&request_id);
                }
                false
            }
        };

        if !accepted {
            if let Ok(mut guard) = self.tofu_rejection.lock() {
                *guard = Some(TofuRejection::UserRejected);
            }
        }
        Ok(accepted)
    }

    async fn auth_banner(
        &mut self,
        banner: &str,
        _session: &mut client::Session,
    ) -> Result<(), Self::Error> {
        if banner.is_empty() {
            return Ok(());
        }
        if let Some(ref sid) = self.session_id_for_tofu {
            let normalized = banner.replace("\r\n", "\n").replace('\n', "\r\n");
            emit_output(sid, normalized.as_bytes());
        }
        Ok(())
    }

    async fn disconnected(
        &mut self,
        reason: client::DisconnectReason<Self::Error>,
    ) -> Result<(), Self::Error> {
        let formatted = format_disconnect_reason(&reason);
        self.disconnect_tx.send_if_modified(|cur| {
            if cur.is_none() {
                *cur = Some(formatted);
                true
            } else {
                false
            }
        });
        match reason {
            client::DisconnectReason::ReceivedDisconnect(_) => Ok(()),
            client::DisconnectReason::Error(e) => Err(e),
        }
    }
}

fn format_disconnect_reason(reason: &client::DisconnectReason<russh::Error>) -> String {
    match reason {
        client::DisconnectReason::ReceivedDisconnect(info) => {
            let msg = info.message.trim();
            if msg.is_empty() {
                "远程服务器已关闭连接".to_string()
            } else {
                format!("远程服务器已关闭连接: {msg}")
            }
        }
        client::DisconnectReason::Error(err) => match err {
            russh::Error::KeepaliveTimeout => {
                "连接心跳超时（服务器可能已关机或网络中断）".to_string()
            }
            russh::Error::InactivityTimeout => "连接长时间无活动已自动断开".to_string(),
            russh::Error::IO(io_err) => match io_err.kind() {
                std::io::ErrorKind::ConnectionReset | std::io::ErrorKind::ConnectionAborted => {
                    "远程连接已重置（服务器可能已关机或重启）".to_string()
                }
                std::io::ErrorKind::BrokenPipe | std::io::ErrorKind::UnexpectedEof => {
                    "远程连接已中断（服务器可能已关闭）".to_string()
                }
                std::io::ErrorKind::TimedOut => "网络连接超时（服务器无响应）".to_string(),
                _ => format!("网络连接异常: {io_err}"),
            },
            russh::Error::Disconnect => "远程主机已断开连接".to_string(),
            other => format!("连接已断开: {other}"),
        },
    }
}

struct EstablishedSshChain {
    handle: client::Handle<ClientHandler>,
    jump_handles: Vec<client::Handle<ClientHandler>>,
    server_fingerprint: String,
    auth_used: String,
    latency_ms: u64,
    disconnect_rx: watch::Receiver<Option<String>>,
}

struct HopConnection {
    handle: client::Handle<ClientHandler>,
    server_fingerprint: String,
    auth_used: String,
    latency_ms: u64,
    disconnect_rx: watch::Receiver<Option<String>>,
}

fn build_client_config() -> Arc<client::Config> {
    let mut config = client::Config::default();
    // Detect powered-off / blackholed servers within ~15-20s (3 missed 5s keepalives)
    // instead of hanging for minutes.
    config.keepalive_interval = Some(Duration::from_secs(5));
    config.keepalive_max = 2;
    config.inactivity_timeout = Some(Duration::from_secs(3600));
    Arc::new(config)
}

fn effective_hop_timeout(connect_timeout: Duration) -> Duration {
    // Allow 95s outer timeout when interactive TOFU dialog may wait on user confirmation
    if interactive_tofu_enabled() {
        connect_timeout.max(Duration::from_secs(95))
    } else {
        connect_timeout
    }
}

async fn disconnect_jump_handles(jump_handles: Vec<client::Handle<ClientHandler>>) {
    for jh in jump_handles.into_iter().rev() {
        let _ = tokio::time::timeout(
            Duration::from_millis(500),
            jh.disconnect(Disconnect::ByApplication, "proxyjump closed", "en"),
        )
        .await;
    }
}

fn format_tofu_rejection(profile: &HostProfile, rejection: &TofuRejection) -> String {
    match rejection {
        TofuRejection::UserRejected => format!(
            "已取消连接：未信任主机 {}:{} 的公钥指纹",
            profile.host, profile.port
        ),
        TofuRejection::UntrustedUnknown { fingerprint } => format!(
            "未信任 {}:{} 的主机指纹 {fingerprint}，未进行认证。首次连接请使用「保存并连接」并核对指纹",
            profile.host, profile.port
        ),
        TofuRejection::UntrustedMismatch {
            fingerprint,
            previous_fingerprint,
        } => format!(
            "警告：主机 {}:{} 的公钥指纹已变更（原 {previous_fingerprint}，现 {fingerprint}），已阻止认证！请核实是否存在中间人攻击，或通过「保存并连接」重新确认指纹",
            profile.host, profile.port
        ),
    }
}

#[derive(Debug, Clone)]
struct ConnectFailure {
    kind: ConnectErrorKind,
    message: String,
}

impl ConnectFailure {
    fn network(message: impl Into<String>) -> Self {
        Self {
            kind: ConnectErrorKind::NetworkOrServer,
            message: message.into(),
        }
    }

    fn auth(message: impl Into<String>) -> Self {
        Self {
            kind: ConnectErrorKind::Authentication,
            message: message.into(),
        }
    }

    fn host_key(message: impl Into<String>) -> Self {
        Self {
            kind: ConnectErrorKind::HostKey,
            message: message.into(),
        }
    }

    fn config(message: impl Into<String>) -> Self {
        Self {
            kind: ConnectErrorKind::Configuration,
            message: message.into(),
        }
    }
}

fn classify_session_disconnect(
    user_initiated: bool,
    saw_exit_signal: bool,
    exit_code: Option<u32>,
    had_transport_disconnect: bool,
    had_write_failure: bool,
) -> DisconnectKind {
    if user_initiated {
        DisconnectKind::UserInitiated
    } else if had_write_failure || saw_exit_signal {
        DisconnectKind::NetworkOrServer
    } else if exit_code == Some(0) {
        DisconnectKind::ShellExited
    } else if had_transport_disconnect {
        DisconnectKind::NetworkOrServer
    } else if exit_code.is_some() {
        DisconnectKind::ShellExited
    } else {
        DisconnectKind::NetworkOrServer
    }
}

async fn connect_tcp_hop(
    profile: &HostProfile,
    session_id_for_tofu: Option<String>,
    connect_timeout: Duration,
) -> Result<HopConnection, ConnectFailure> {
    profile.validate().map_err(ConnectFailure::config)?;
    let config = build_client_config();
    let fingerprint_slot = Arc::new(Mutex::new(None));
    let tofu_rejection = Arc::new(Mutex::new(None));
    let (disconnect_tx, disconnect_rx) = watch::channel::<Option<String>>(None);
    let session_id_for_auth = session_id_for_tofu.clone();
    let handler = ClientHandler {
        host: profile.host.trim().to_string(),
        port: profile.port,
        session_id_for_tofu,
        fingerprint: Arc::clone(&fingerprint_slot),
        tofu_rejection: Arc::clone(&tofu_rejection),
        disconnect_tx,
    };

    let target_addr = (profile.host.trim(), profile.port);
    let started = Instant::now();
    let effective_timeout = effective_hop_timeout(connect_timeout);

    let tcp_connect_and_handshake = async {
        let stream = tokio::net::TcpStream::connect(target_addr)
            .await
            .map_err(russh::Error::from)?;
        let _ = stream.set_nodelay(true);
        client::connect_stream(config, stream, handler).await
    };

    let mut handle = tokio::time::timeout(effective_timeout, tcp_connect_and_handshake)
        .await
        .map_err(|_| {
            ConnectFailure::network(format!(
                "连接超时 ({}:{}，超过 {} 秒)",
                profile.host,
                profile.port,
                connect_timeout.as_secs()
            ))
        })?
        .map_err(|e| {
            if let Some(rejection) = tofu_rejection.lock().ok().and_then(|g| g.clone()) {
                ConnectFailure::host_key(format_tofu_rejection(profile, &rejection))
            } else {
                ConnectFailure::network(format!(
                    "无法连接到 {}:{}: {e}",
                    profile.host, profile.port
                ))
            }
        })?;

    let latency_ms = started.elapsed().as_millis() as u64;
    let auth_used = authenticate_session(&mut handle, profile, session_id_for_auth.as_deref())
        .await
        .map_err(ConnectFailure::auth)?;
    let server_fingerprint = fingerprint_slot
        .lock()
        .ok()
        .and_then(|g| g.clone())
        .unwrap_or_else(|| "SHA256:unknown".to_string());

    Ok(HopConnection {
        handle,
        server_fingerprint,
        auth_used,
        latency_ms,
        disconnect_rx,
    })
}

async fn connect_stream_hop<S>(
    stream: S,
    profile: &HostProfile,
    session_id_for_tofu: Option<String>,
    connect_timeout: Duration,
) -> Result<HopConnection, ConnectFailure>
where
    S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static,
{
    profile.validate().map_err(ConnectFailure::config)?;
    let config = build_client_config();
    let fingerprint_slot = Arc::new(Mutex::new(None));
    let tofu_rejection = Arc::new(Mutex::new(None));
    let (disconnect_tx, disconnect_rx) = watch::channel::<Option<String>>(None);
    let session_id_for_auth = session_id_for_tofu.clone();
    let handler = ClientHandler {
        host: profile.host.trim().to_string(),
        port: profile.port,
        session_id_for_tofu,
        fingerprint: Arc::clone(&fingerprint_slot),
        tofu_rejection: Arc::clone(&tofu_rejection),
        disconnect_tx,
    };

    let started = Instant::now();
    let effective_timeout = effective_hop_timeout(connect_timeout);

    let mut handle = tokio::time::timeout(
        effective_timeout,
        client::connect_stream(config, stream, handler),
    )
    .await
    .map_err(|_| {
        ConnectFailure::network(format!(
            "隧道握手超时 ({}:{}，超过 {} 秒)",
            profile.host,
            profile.port,
            connect_timeout.as_secs()
        ))
    })?
    .map_err(|e| {
        if let Some(rejection) = tofu_rejection.lock().ok().and_then(|g| g.clone()) {
            ConnectFailure::host_key(format_tofu_rejection(profile, &rejection))
        } else {
            ConnectFailure::network(format!(
                "经由 ProxyJump 握手 {}:{} 失败: {e}",
                profile.host, profile.port
            ))
        }
    })?;

    let latency_ms = started.elapsed().as_millis() as u64;
    let auth_used = authenticate_session(&mut handle, profile, session_id_for_auth.as_deref())
        .await
        .map_err(ConnectFailure::auth)?;
    let server_fingerprint = fingerprint_slot
        .lock()
        .ok()
        .and_then(|g| g.clone())
        .unwrap_or_else(|| "SHA256:unknown".to_string());

    Ok(HopConnection {
        handle,
        server_fingerprint,
        auth_used,
        latency_ms,
        disconnect_rx,
    })
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum ProxyJumpTransport {
    DirectTcpip,
    StdioExec,
}

/// Builds a shell-injection-safe POSIX `exec` stdio TCP forwarder command for
/// bastions that reject SSH `direct-tcpip` channels (e.g. Tailscale SSH or
/// servers configured with `AllowTcpForwarding no`).
pub fn build_stdio_forward_command(target_host: &str, target_port: u16) -> Result<String, String> {
    let host = target_host
        .trim()
        .trim_start_matches('[')
        .trim_end_matches(']');
    if host.is_empty()
        || host.starts_with('-')
        || !host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b':' | b'_'))
    {
        return Err(format!(
            "目标主机地址包含非法字符，无法建立 stdio 转发: {target_host}"
        ));
    }
    if target_port == 0 {
        return Err("目标端口号无效".to_string());
    }

    let socat_target = if host.contains(':') {
        format!("TCP6:[{host}]:{target_port}")
    } else {
        format!("TCP:{host}:{target_port}")
    };

    Ok(format!(
        "if command -v socat >/dev/null 2>&1; then exec socat - '{socat_target}'; \
         elif command -v ncat >/dev/null 2>&1; then exec ncat '{host}' {target_port}; \
         elif command -v nc >/dev/null 2>&1; then exec nc '{host}' {target_port}; \
         elif command -v python3 >/dev/null 2>&1; then exec python3 -u -c 'import os,select,socket,sys\n\
s=socket.create_connection((sys.argv[1],int(sys.argv[2])),12)\n\
s.settimeout(None)\n\
i=sys.stdin.fileno()\n\
w=sys.stdout.buffer\n\
while 1:\n\
 r=select.select([s,i],[],[])[0]\n\
 if s in r:\n\
  d=s.recv(65536)\n\
  if not d:break\n\
  w.write(d);w.flush()\n\
 if i in r:\n\
  d=os.read(i,65536)\n\
  if not d:break\n\
  s.sendall(d)' '{host}' {target_port}; \
         else exit 127; fi"
    ))
}

async fn open_proxy_jump_stdio_stream(
    jump_handle: &client::Handle<ClientHandler>,
    jump_label: &str,
    target_host: &str,
    target_port: u16,
    connect_timeout: Duration,
) -> Result<russh::ChannelStream<client::Msg>, String> {
    let cmd = build_stdio_forward_command(target_host, target_port)?;
    let channel = tokio::time::timeout(connect_timeout, jump_handle.channel_open_session())
        .await
        .map_err(|_| format!("ProxyJump ({jump_label}) 打开 stdio 转发会话超时"))?
        .map_err(|e| format!("ProxyJump ({jump_label}) 拒绝打开会话通道: {e}"))?;

    tokio::time::timeout(connect_timeout, channel.exec(true, cmd.as_bytes()))
        .await
        .map_err(|_| format!("ProxyJump ({jump_label}) 启动 stdio 转发命令超时"))?
        .map_err(|e| format!("ProxyJump ({jump_label}) 拒绝执行转发命令: {e}"))?;

    Ok(channel.into_stream())
}

async fn open_proxy_jump_stream(
    jump_handle: &client::Handle<ClientHandler>,
    jump_label: &str,
    target_host: &str,
    target_port: u16,
    connect_timeout: Duration,
    session_id: Option<&str>,
) -> Result<(russh::ChannelStream<client::Msg>, ProxyJumpTransport), String> {
    let direct_attempt = tokio::time::timeout(
        connect_timeout,
        jump_handle.channel_open_direct_tcpip(
            target_host.trim(),
            u32::from(target_port),
            "127.0.0.1",
            0,
        ),
    )
    .await;

    match direct_attempt {
        Ok(Ok(channel)) => Ok((channel.into_stream(), ProxyJumpTransport::DirectTcpip)),
        Err(_) => Err(format!(
            "ProxyJump ({jump_label}) 打开至 {target_host}:{target_port} 的转发隧道超时"
        )),
        Ok(Err(direct_err)) => {
            if let Some(sid) = session_id {
                let line = format!(
                    "\x1b[38;5;244m├─ direct-tcpip 不可用，已自动切换为 stdio 透明转发 → \x1b[36m{target_host}:{target_port}\x1b[0;38;5;244m ...\x1b[0m\r\n"
                );
                emit_output(sid, line.as_bytes());
            }
            match open_proxy_jump_stdio_stream(
                jump_handle,
                jump_label,
                target_host,
                target_port,
                connect_timeout,
            )
            .await
            {
                Ok(stream) => Ok((stream, ProxyJumpTransport::StdioExec)),
                Err(stdio_err) => Err(format!(
                    "ProxyJump ({jump_label}) 转发至 {target_host}:{target_port} 失败（direct-tcpip: {direct_err}；stdio 回退: {stdio_err}）"
                )),
            }
        }
    }
}

async fn establish_authenticated_chain(
    profile: &HostProfile,
    session_id_for_tofu: Option<String>,
    connect_timeout: Duration,
) -> Result<EstablishedSshChain, ConnectFailure> {
    profile.validate().map_err(ConnectFailure::config)?;
    let mut jump_chain = store::resolve_jump_chain(profile).map_err(ConnectFailure::config)?;

    if jump_chain.is_empty() {
        let hop = connect_tcp_hop(profile, session_id_for_tofu, connect_timeout).await?;
        return Ok(EstablishedSshChain {
            handle: hop.handle,
            jump_handles: Vec::new(),
            server_fingerprint: hop.server_fingerprint,
            auth_used: hop.auth_used,
            latency_ms: hop.latency_ms,
            disconnect_rx: hop.disconnect_rx,
        });
    }

    let total_started = Instant::now();
    let total_jumps = jump_chain.len();
    let mut jump_handles: Vec<client::Handle<ClientHandler>> = Vec::with_capacity(total_jumps);
    let mut prev_jump_name = String::new();

    for idx in 0..total_jumps {
        let mut hop = jump_chain[idx].clone();
        // Zeroize the copy still sitting in `jump_chain[idx]`
        jump_chain[idx].password.zeroize();
        jump_chain[idx].private_key.zeroize();
        jump_chain[idx].passphrase.zeroize();

        let hop_label = if hop.name.trim().is_empty() {
            format!("{}@{}", hop.username, hop.host)
        } else {
            hop.name.clone()
        };

        if let Some(ref sid) = session_id_for_tofu {
            emit_status(SessionStatusEvent::Connecting {
                session_id: sid.clone(),
                message: format!(
                    "ProxyJump [{}/{}] 正在连接 {} ...",
                    idx + 1,
                    total_jumps,
                    hop_label
                ),
            });
            let line = format!(
                "\x1b[38;5;244m├─ ProxyJump [{}/{}]: 正在连接 \x1b[36m{} ({}:{})\x1b[0;38;5;244m ...\x1b[0m\r\n",
                idx + 1,
                total_jumps,
                hop_label,
                hop.host,
                hop.port
            );
            emit_output(sid, line.as_bytes());
        }

        let hop_result = if idx == 0 {
            connect_tcp_hop(&hop, session_id_for_tofu.clone(), connect_timeout).await
        } else {
            match open_proxy_jump_stream(
                jump_handles.last().unwrap(),
                &prev_jump_name,
                &hop.host,
                hop.port,
                connect_timeout,
                session_id_for_tofu.as_deref(),
            )
            .await
            {
                Ok((stream, _transport)) => {
                    connect_stream_hop(stream, &hop, session_id_for_tofu.clone(), connect_timeout)
                        .await
                }
                Err(e) => Err(ConnectFailure::network(e)),
            }
        };

        hop.password.zeroize();
        hop.private_key.zeroize();
        hop.passphrase.zeroize();

        let hop_conn = match hop_result {
            Ok(v) => v,
            Err(err) => {
                // Zeroize any remaining jump profiles before returning
                for rest in jump_chain.iter_mut().skip(idx + 1) {
                    rest.password.zeroize();
                    rest.private_key.zeroize();
                    rest.passphrase.zeroize();
                }
                disconnect_jump_handles(jump_handles).await;
                return Err(ConnectFailure {
                    kind: err.kind,
                    message: format!("ProxyJump ({hop_label}) 连接失败: {}", err.message),
                });
            }
        };

        if let Some(ref sid) = session_id_for_tofu {
            let line = format!(
                "\x1b[38;5;244m├─ ProxyJump [{}/{}]: \x1b[32m{}\x1b[0;38;5;244m 已就绪 ({} ms)\x1b[0m\r\n",
                idx + 1,
                total_jumps,
                hop_label,
                hop_conn.latency_ms
            );
            emit_output(sid, line.as_bytes());
        }

        prev_jump_name = hop_label;
        jump_handles.push(hop_conn.handle);
    }

    if let Some(ref sid) = session_id_for_tofu {
        emit_status(SessionStatusEvent::Connecting {
            session_id: sid.clone(),
            message: format!(
                "经由 {} 连接 {}@{}:{} ...",
                prev_jump_name, profile.username, profile.host, profile.port
            ),
        });
        let line = format!(
            "\x1b[38;5;244m├─ 正在建立隧道 → \x1b[36m{}:{}\x1b[0;38;5;244m ...\x1b[0m\r\n",
            profile.host, profile.port
        );
        emit_output(sid, line.as_bytes());
    }

    let (target_stream, transport) = match open_proxy_jump_stream(
        jump_handles.last().unwrap(),
        &prev_jump_name,
        &profile.host,
        profile.port,
        connect_timeout,
        session_id_for_tofu.as_deref(),
    )
    .await
    {
        Ok(pair) => pair,
        Err(err) => {
            disconnect_jump_handles(jump_handles).await;
            return Err(ConnectFailure::network(err));
        }
    };

    let target_conn = match connect_stream_hop(
        target_stream,
        profile,
        session_id_for_tofu,
        connect_timeout,
    )
    .await
    {
        Ok(v) => v,
        Err(err) => {
            disconnect_jump_handles(jump_handles).await;
            if transport == ProxyJumpTransport::StdioExec {
                return Err(ConnectFailure {
                    kind: err.kind,
                    message: format!(
                        "{}（已通过跳板机 {prev_jump_name} 尝试 stdio 转发，请确认跳板机可连通目标 {}:{} 且已安装 nc/socat/python3）",
                        err.message, profile.host, profile.port
                    ),
                });
            }
            return Err(err);
        }
    };

    let total_latency = total_started.elapsed().as_millis() as u64;
    Ok(EstablishedSshChain {
        handle: target_conn.handle,
        jump_handles,
        server_fingerprint: target_conn.server_fingerprint,
        auth_used: target_conn.auth_used,
        latency_ms: total_latency,
        disconnect_rx: target_conn.disconnect_rx,
    })
}

pub fn test_connection_blocking(
    mut profile: HostProfile,
    timeout_secs: u64,
) -> ConnectionTestResult {
    store::hydrate_host_secrets(&mut profile);
    let hop_timeout = Duration::from_secs(timeout_secs.clamp(3, 30));
    let has_jump = profile
        .jump_host_id
        .as_deref()
        .map(str::trim)
        .is_some_and(|s| !s.is_empty());
    let outer_timeout = if has_jump {
        Duration::from_secs((timeout_secs.clamp(3, 30) * 3).min(45))
    } else {
        hop_timeout
    };
    runtime().block_on(async move {
        let attempt = tokio::time::timeout(
            outer_timeout,
            establish_authenticated_chain(&profile, None, hop_timeout),
        )
        .await;
        let res = match attempt {
            Err(_) => ConnectionTestResult {
                ok: false,
                latency_ms: 0,
                server_fingerprint: None,
                message: "测试超时（若为 Tailscale 浏览器验证主机，请直接点「保存并连接」在终端中完成验证）".to_string(),
            },
            Ok(Ok(chain)) => {
                let jump_count = chain.jump_handles.len();
                let _ = tokio::time::timeout(
                    Duration::from_millis(500),
                    chain
                        .handle
                        .disconnect(Disconnect::ByApplication, "connection test", "en"),
                )
                .await;
                disconnect_jump_handles(chain.jump_handles).await;
                let msg = if jump_count > 0 {
                    format!(
                        "连接成功 · ProxyJump ({jump_count} 跳) · {} · {} ms",
                        chain.auth_used, chain.latency_ms
                    )
                } else {
                    format!("连接成功 · {} · {} ms", chain.auth_used, chain.latency_ms)
                };
                ConnectionTestResult {
                    ok: true,
                    latency_ms: chain.latency_ms,
                    server_fingerprint: Some(chain.server_fingerprint),
                    message: msg,
                }
            }
            Ok(Err(err)) => ConnectionTestResult {
                ok: false,
                latency_ms: 0,
                server_fingerprint: None,
                message: err.message,
            },
        };
        profile.password.zeroize();
        profile.private_key.zeroize();
        profile.passphrase.zeroize();
        res
    })
}

async fn wait_for_transport_disconnect(
    disconnect_rx: &mut watch::Receiver<Option<String>>,
) -> Option<String> {
    match disconnect_rx.wait_for(|reason| reason.is_some()).await {
        Ok(guard) => guard.clone(),
        Err(_) => None,
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct PtyWindowSize {
    cols: u32,
    rows: u32,
    pixel_width: u32,
    pixel_height: u32,
}

impl PtyWindowSize {
    fn normalized(cols: u32, rows: u32, pixel_width: u32, pixel_height: u32) -> Self {
        Self {
            cols: cols.max(10),
            rows: rows.max(4),
            pixel_width,
            pixel_height,
        }
    }
}

async fn wait_for_disconnect_cmd(
    cmd_rx: &mut mpsc::UnboundedReceiver<SessionCommand>,
    latest_size: &mut PtyWindowSize,
) {
    loop {
        match cmd_rx.recv().await {
            Some(SessionCommand::Disconnect) | None => return,
            Some(SessionCommand::Resize {
                cols,
                rows,
                pixel_width,
                pixel_height,
            }) => {
                *latest_size = PtyWindowSize::normalized(cols, rows, pixel_width, pixel_height);
            }
            Some(SessionCommand::Write(_)) => {}
        }
    }
}

/// Drains queued commands before requesting the PTY so any `Resize` emitted by
/// the UI's first layout frame during SSH handshake is preserved instead of
/// lost. Returns `true` if a `Disconnect` was already queued.
fn drain_pending_handshake_cmds(
    cmd_rx: &mut mpsc::UnboundedReceiver<SessionCommand>,
    latest_size: &mut PtyWindowSize,
) -> bool {
    loop {
        match cmd_rx.try_recv() {
            Ok(SessionCommand::Disconnect) | Err(mpsc::error::TryRecvError::Disconnected) => {
                return true;
            }
            Ok(SessionCommand::Resize {
                cols,
                rows,
                pixel_width,
                pixel_height,
            }) => {
                *latest_size = PtyWindowSize::normalized(cols, rows, pixel_width, pixel_height);
            }
            Ok(SessionCommand::Write(_)) => {}
            Err(mpsc::error::TryRecvError::Empty) => return false,
        }
    }
}

/// Drains consecutive queued `Resize` commands so rapid window drags only send
/// a single `window_change` with the latest grid dimensions, while preserving
/// any following `Write` or `Disconnect` command in order.
fn coalesce_pending_resize(
    cmd_rx: &mut mpsc::UnboundedReceiver<SessionCommand>,
    initial: PtyWindowSize,
) -> (PtyWindowSize, Option<SessionCommand>) {
    let mut latest = initial;
    loop {
        match cmd_rx.try_recv() {
            Ok(SessionCommand::Resize {
                cols,
                rows,
                pixel_width,
                pixel_height,
            }) => {
                latest = PtyWindowSize::normalized(cols, rows, pixel_width, pixel_height);
            }
            Ok(other) => return (latest, Some(other)),
            Err(_) => return (latest, None),
        }
    }
}

fn posix_single_quote(raw: &str) -> String {
    let escaped = raw.replace('\'', r"'\''");
    format!("'{escaped}'")
}

/// Builds a shell-safe SSH `exec` command that silently changes into
/// `remote_dir` before replacing itself with the user's interactive login shell.
/// Works across `sh`/`bash`/`zsh`/`dash`/`ash`/`ksh`/`fish` without echoing a
/// `cd` command into the terminal or polluting shell history.
pub fn build_silent_cwd_exec_command(remote_dir: &str) -> Option<String> {
    let dir = remote_dir.trim();
    if dir.is_empty()
        || dir == "~"
        || dir == "."
        || dir.bytes().any(|b| b < 0x20 || b == 0x7f)
    {
        return None;
    }
    let cd_target = if let Some(suffix) = dir.strip_prefix("~/") {
        if suffix.is_empty() {
            return None;
        }
        format!(r#""$HOME"/{}"#, posix_single_quote(suffix))
    } else if dir.starts_with('/') {
        posix_single_quote(dir)
    } else {
        return None;
    };
    Some(format!(
        r#"cd {cd_target} 2>/dev/null; exec "$SHELL" -l || exec /bin/sh -l"#
    ))
}

pub fn start_session(
    session_id: String,
    profile: HostProfile,
    cols: u32,
    rows: u32,
) -> Result<(), String> {
    start_session_with_cwd(session_id, profile, cols, rows, None)
}

pub fn start_session_with_cwd(
    session_id: String,
    mut profile: HostProfile,
    cols: u32,
    rows: u32,
    initial_cwd: Option<String>,
) -> Result<(), String> {
    store::hydrate_host_secrets(&mut profile);
    profile.validate()?;

    let sudo_password = if !profile.password.is_empty() {
        Some(Zeroizing::new(profile.password.clone()))
    } else {
        None
    };

    let generation = core().session_generation.fetch_add(1, Ordering::Relaxed);
    let (cmd_tx, mut cmd_rx) = mpsc::unbounded_channel::<SessionCommand>();
    let replaced_old = {
        let mut map = sessions()
            .lock()
            .map_err(|_| "会话管理器锁异常".to_string())?;
        map.insert(
            session_id.clone(),
            ActiveSessionEntry {
                generation,
                cmd_tx,
                handle: None,
                sudo_password,
            },
        )
    };
    if let Some(old_entry) = replaced_old {
        crate::sftp::drop_cached_sftp(&session_id);
        crate::monitor::drop_cached_metrics(&session_id);
        let _ = old_entry.cmd_tx.send(SessionCommand::Disconnect);
    }

    let mut latest_pty_size = PtyWindowSize::normalized(cols.max(20), rows.max(8), 0, 0);

    runtime().spawn(async move {
        if is_current_generation(&session_id, generation) {
            emit_status(SessionStatusEvent::Connecting {
                session_id: session_id.clone(),
                message: format!(
                    "正在连接 {}@{}:{} ...",
                    profile.username, profile.host, profile.port
                ),
            });
        }

        let established = tokio::select! {
            res = establish_authenticated_chain(
                &profile,
                Some(session_id.clone()),
                Duration::from_secs(12),
            ) => Some(res),
            _ = wait_for_disconnect_cmd(&mut cmd_rx, &mut latest_pty_size) => None,
        };

        // Wipe authentication secrets from the spawned task stack immediately after handshake
        profile.password.zeroize();
        profile.private_key.zeroize();
        profile.passphrase.zeroize();

        let EstablishedSshChain {
            handle: raw_handle,
            jump_handles,
            server_fingerprint,
            auth_used,
            latency_ms,
            mut disconnect_rx,
        } = match established {
            None => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Disconnected {
                        session_id,
                        exit_code: None,
                        reason: "已取消连接".to_string(),
                        kind: Some(DisconnectKind::UserInitiated),
                    });
                }
                return;
            }
            Some(Ok(chain)) => chain,
            Some(Err(err)) => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Error {
                        session_id,
                        message: err.message,
                        retryable: err.kind.is_retryable(),
                        error_kind: Some(err.kind),
                    });
                }
                return;
            }
        };

        let handle = Arc::new(raw_handle);
        if let Ok(mut map) = sessions().lock() {
            if let Some(entry) = map.get_mut(&session_id) {
                if entry.generation == generation {
                    entry.handle = Some(Arc::clone(&handle));
                }
            }
        }

        let open_channel_res = tokio::select! {
            res = tokio::time::timeout(Duration::from_secs(10), handle.channel_open_session()) => Some(res),
            _ = wait_for_disconnect_cmd(&mut cmd_rx, &mut latest_pty_size) => None,
        };
        let mut channel = match open_channel_res {
            None => {
                let should_emit = cleanup_session_for_gen(&session_id, generation);
                drop(handle);
                if should_emit {
                    emit_status(SessionStatusEvent::Disconnected {
                        session_id,
                        exit_code: None,
                        reason: "已主动断开连接".to_string(),
                        kind: Some(DisconnectKind::UserInitiated),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
            Some(Ok(Ok(ch))) => ch,
            Some(Ok(Err(e))) => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Error {
                        session_id,
                        message: format!("打开 SSH 会话通道失败: {e}"),
                        retryable: true,
                        error_kind: Some(ConnectErrorKind::NetworkOrServer),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
            Some(Err(_)) => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Error {
                        session_id,
                        message: "打开 SSH 会话通道超时".to_string(),
                        retryable: true,
                        error_kind: Some(ConnectErrorKind::NetworkOrServer),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
        };

        if drain_pending_handshake_cmds(&mut cmd_rx, &mut latest_pty_size) {
            let should_emit = cleanup_session_for_gen(&session_id, generation);
            drop(handle);
            if should_emit {
                emit_status(SessionStatusEvent::Disconnected {
                    session_id,
                    exit_code: None,
                    reason: "已主动断开连接".to_string(),
                    kind: Some(DisconnectKind::UserInitiated),
                });
            }
            if !jump_handles.is_empty() {
                runtime().spawn(disconnect_jump_handles(jump_handles));
            }
            return;
        }

        let requested_pty_size = latest_pty_size;
        let pty_res = tokio::select! {
            res = tokio::time::timeout(
                Duration::from_secs(10),
                channel.request_pty(
                    true,
                    "xterm-256color",
                    requested_pty_size.cols,
                    requested_pty_size.rows,
                    requested_pty_size.pixel_width,
                    requested_pty_size.pixel_height,
                    &[],
                ),
            ) => Some(res),
            _ = wait_for_disconnect_cmd(&mut cmd_rx, &mut latest_pty_size) => None,
        };
        match pty_res {
            None => {
                let should_emit = cleanup_session_for_gen(&session_id, generation);
                drop(handle);
                if should_emit {
                    emit_status(SessionStatusEvent::Disconnected {
                        session_id,
                        exit_code: None,
                        reason: "已主动断开连接".to_string(),
                        kind: Some(DisconnectKind::UserInitiated),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
            Some(Ok(Ok(()))) => {}
            Some(Ok(Err(e))) => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Error {
                        session_id,
                        message: format!("请求 PTY 终端失败: {e}"),
                        retryable: true,
                        error_kind: Some(ConnectErrorKind::NetworkOrServer),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
            Some(Err(_)) => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Error {
                        session_id,
                        message: "请求 PTY 终端超时".to_string(),
                        retryable: true,
                        error_kind: Some(ConnectErrorKind::NetworkOrServer),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
        }

        // Best-effort truecolor hint for remote TUIs (e.g. Textual, btop, lazygit).
        // `want_reply = false` avoids stalling or failing when sshd's AcceptEnv
        // does not whitelist COLORTERM.
        let _ = tokio::time::timeout(
            Duration::from_secs(2),
            channel.set_env(false, "COLORTERM", "truecolor"),
        )
        .await;

        let silent_cwd_cmd = initial_cwd
            .as_deref()
            .and_then(build_silent_cwd_exec_command);

        let shell_res = if let Some(ref exec_cmd) = silent_cwd_cmd {
            let exec_res = tokio::select! {
                res = tokio::time::timeout(
                    Duration::from_secs(10),
                    channel.exec(true, exec_cmd.as_bytes()),
                ) => Some(res),
                _ = wait_for_disconnect_cmd(&mut cmd_rx, &mut latest_pty_size) => None,
            };
            match exec_res {
                // If the server explicitly rejects `exec` (e.g. restricted bastion
                // or appliance), fall back cleanly to an ordinary interactive shell.
                Some(Ok(Err(_))) => tokio::select! {
                    res = tokio::time::timeout(
                        Duration::from_secs(10),
                        channel.request_shell(true),
                    ) => Some(res),
                    _ = wait_for_disconnect_cmd(&mut cmd_rx, &mut latest_pty_size) => None,
                },
                other => other,
            }
        } else {
            tokio::select! {
                res = tokio::time::timeout(Duration::from_secs(10), channel.request_shell(true)) => Some(res),
                _ = wait_for_disconnect_cmd(&mut cmd_rx, &mut latest_pty_size) => None,
            }
        };
        match shell_res {
            None => {
                let should_emit = cleanup_session_for_gen(&session_id, generation);
                drop(handle);
                if should_emit {
                    emit_status(SessionStatusEvent::Disconnected {
                        session_id,
                        exit_code: None,
                        reason: "已主动断开连接".to_string(),
                        kind: Some(DisconnectKind::UserInitiated),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
            Some(Ok(Ok(()))) => {}
            Some(Ok(Err(e))) => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Error {
                        session_id,
                        message: format!("启动远程 Shell 失败: {e}"),
                        retryable: true,
                        error_kind: Some(ConnectErrorKind::NetworkOrServer),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
            Some(Err(_)) => {
                if cleanup_session_for_gen(&session_id, generation) {
                    emit_status(SessionStatusEvent::Error {
                        session_id,
                        message: "启动远程 Shell 超时".to_string(),
                        retryable: true,
                        error_kind: Some(ConnectErrorKind::NetworkOrServer),
                    });
                }
                if !jump_handles.is_empty() {
                    runtime().spawn(disconnect_jump_handles(jump_handles));
                }
                return;
            }
        }

        // If a Resize arrived while `request_pty` or `request_shell` was in flight,
        // flush the latest dimensions immediately so remote `$COLUMNS`/`$LINES`
        // stay in lockstep with the terminal canvas.
        if latest_pty_size != requested_pty_size && !handle.is_closed() {
            let _ = tokio::time::timeout(
                Duration::from_secs(2),
                channel.window_change(
                    latest_pty_size.cols,
                    latest_pty_size.rows,
                    latest_pty_size.pixel_width,
                    latest_pty_size.pixel_height,
                ),
            )
            .await;
        }

        if !is_current_generation(&session_id, generation) {
            drop(handle);
            if !jump_handles.is_empty() {
                runtime().spawn(disconnect_jump_handles(jump_handles));
            }
            return;
        }

        store::mark_host_connected(&profile.id);

        emit_status(SessionStatusEvent::Connected {
            session_id: session_id.clone(),
            server_fingerprint,
            auth_used,
            latency_ms,
        });

        let channel_id = channel.id();
        let mut exit_code: Option<u32> = None;
        let mut explicit_reason: Option<String> = None;
        let mut user_initiated = false;
        let mut saw_exit_signal = false;
        let mut had_transport_disconnect = false;
        let mut had_write_failure = false;
        let mut last_sent_pty_size = latest_pty_size;
        let mut queued_cmd: Option<SessionCommand> = None;
        // When a remote server executes `sudo shutdown now`, sshd often sends
        // ChannelMsg::Eof / ExitStatus / ExitSignal and then the host powers off
        // before ChannelMsg::Close can arrive. Give a short grace window to drain
        // any trailing output or exit status, then exit cleanly instead of hanging.
        let mut eof_grace_deadline: Option<tokio::time::Instant> = None;

        loop {
            let maybe_cmd = if let Some(cmd) = queued_cmd.take() {
                Some(cmd)
            } else {
                let eof_sleep = async {
                    match eof_grace_deadline {
                        Some(deadline) => tokio::time::sleep_until(deadline).await,
                        None => std::future::pending::<()>().await,
                    }
                };

                tokio::select! {
                    maybe_msg = channel.wait() => {
                        match maybe_msg {
                            Some(ChannelMsg::Data { ref data }) => {
                                if is_current_generation(&session_id, generation) {
                                    emit_output(&session_id, data);
                                }
                            }
                            Some(ChannelMsg::ExtendedData { ref data, .. }) => {
                                if is_current_generation(&session_id, generation) {
                                    emit_output(&session_id, data);
                                }
                            }
                            Some(ChannelMsg::ExitStatus { exit_status }) => {
                                exit_code = Some(exit_status);
                                eof_grace_deadline.get_or_insert_with(|| {
                                    tokio::time::Instant::now() + Duration::from_millis(1200)
                                });
                            }
                            Some(ChannelMsg::ExitSignal { signal_name, .. }) => {
                                saw_exit_signal = true;
                                explicit_reason = Some(format!("远程进程因信号 {:?} 退出", signal_name));
                                eof_grace_deadline.get_or_insert_with(|| {
                                    tokio::time::Instant::now() + Duration::from_millis(1200)
                                });
                            }
                            Some(ChannelMsg::Eof) => {
                                eof_grace_deadline.get_or_insert_with(|| {
                                    tokio::time::Instant::now() + Duration::from_millis(1200)
                                });
                            }
                            Some(ChannelMsg::Close) | None => {
                                break;
                            }
                            _ => {}
                        }
                        continue;
                    }
                    transport_reason = wait_for_transport_disconnect(&mut disconnect_rx) => {
                        had_transport_disconnect = true;
                        if explicit_reason.is_none() {
                            explicit_reason = transport_reason;
                        }
                        // Drain any already-buffered terminal output or exit status briefly
                        let drain_deadline = tokio::time::Instant::now() + Duration::from_millis(80);
                        while let Ok(Some(msg)) = tokio::time::timeout_at(drain_deadline, channel.wait()).await {
                            match msg {
                                ChannelMsg::Data { ref data } | ChannelMsg::ExtendedData { ref data, .. } => {
                                    if is_current_generation(&session_id, generation) {
                                        emit_output(&session_id, data);
                                    }
                                }
                                ChannelMsg::ExitStatus { exit_status } => {
                                    exit_code = Some(exit_status);
                                }
                                ChannelMsg::ExitSignal { signal_name, .. } => {
                                    saw_exit_signal = true;
                                    explicit_reason = Some(format!("远程进程因信号 {:?} 退出", signal_name));
                                }
                                ChannelMsg::Close => break,
                                _ => {}
                            }
                        }
                        break;
                    }
                    _ = eof_sleep => {
                        if explicit_reason.is_none() {
                            explicit_reason = Some(if exit_code.is_some() {
                                "远程会话已结束".to_string()
                            } else {
                                "远程主机已关闭会话".to_string()
                            });
                        }
                        break;
                    }
                    maybe_cmd = cmd_rx.recv() => maybe_cmd,
                }
            };

            match maybe_cmd {
                Some(SessionCommand::Write(bytes)) => {
                    if !bytes.is_empty() {
                        match tokio::time::timeout(
                            Duration::from_secs(5),
                            handle.data(channel_id, bytes),
                        )
                        .await
                        {
                            Ok(Ok(())) => {}
                            Ok(Err(_)) => {
                                had_write_failure = true;
                                explicit_reason = Some("写入通道失败，连接已断开".to_string());
                                break;
                            }
                            Err(_) => {
                                had_write_failure = true;
                                explicit_reason = Some("写入超时，远程主机可能已关机或失联".to_string());
                                break;
                            }
                        }
                    }
                }
                Some(SessionCommand::Resize { cols, rows, pixel_width, pixel_height }) => {
                    let initial = PtyWindowSize::normalized(cols, rows, pixel_width, pixel_height);
                    let (next_size, trailing) = coalesce_pending_resize(&mut cmd_rx, initial);
                    queued_cmd = trailing;
                    if (next_size.cols != last_sent_pty_size.cols
                        || next_size.rows != last_sent_pty_size.rows)
                        && !handle.is_closed()
                    {
                        last_sent_pty_size = next_size;
                        let _ = tokio::time::timeout(
                            Duration::from_secs(2),
                            channel.window_change(
                                next_size.cols,
                                next_size.rows,
                                next_size.pixel_width,
                                next_size.pixel_height,
                            ),
                        )
                        .await;
                    }
                }
                Some(SessionCommand::Disconnect) | None => {
                    user_initiated = true;
                    explicit_reason = Some("已主动断开连接".to_string());
                    if !handle.is_closed() {
                        let _ = tokio::time::timeout(
                            Duration::from_millis(200),
                            channel.eof(),
                        )
                        .await;
                        let _ = tokio::time::timeout(
                            Duration::from_millis(200),
                            channel.close(),
                        )
                        .await;
                        let _ = tokio::time::timeout(
                            Duration::from_millis(350),
                            handle.disconnect(
                                Disconnect::ByApplication,
                                "closed by user",
                                "en",
                            ),
                        )
                        .await;
                    }
                    break;
                }
            }
        }

        let transport_disconnect = disconnect_rx.borrow().clone();
        had_transport_disconnect = had_transport_disconnect || transport_disconnect.is_some();
        let disconnect_kind = classify_session_disconnect(
            user_initiated,
            saw_exit_signal,
            exit_code,
            had_transport_disconnect,
            had_write_failure,
        );
        let disconnect_reason = explicit_reason
            .or(transport_disconnect)
            .unwrap_or_else(|| "远程会话已关闭".to_string());

        let should_emit = cleanup_session_for_gen(&session_id, generation);
        drop(handle);
        if should_emit {
            emit_status(SessionStatusEvent::Disconnected {
                session_id,
                exit_code,
                reason: disconnect_reason,
                kind: Some(disconnect_kind),
            });
        }
        if !jump_handles.is_empty() {
            runtime().spawn(disconnect_jump_handles(jump_handles));
        }
    });

    Ok(())
}

pub fn write_to_session(session_id: &str, bytes: &[u8]) -> Result<(), String> {
    let guard = sessions()
        .lock()
        .map_err(|_| "会话管理器锁异常".to_string())?;
    let entry = guard
        .get(session_id)
        .ok_or_else(|| "会话不存在或已断开".to_string())?;
    entry
        .cmd_tx
        .send(SessionCommand::Write(bytes.to_vec()))
        .map_err(|_| "会话通道已关闭".to_string())
}

/// Sends the session's stored host password followed by `\r` directly inside Rust
/// so plaintext passwords never need to be held in Dart/UI memory for sudo autofill.
pub fn fill_sudo_password(session_id: &str) -> Result<bool, String> {
    let guard = sessions()
        .lock()
        .map_err(|_| "会话管理器锁异常".to_string())?;
    let entry = guard
        .get(session_id)
        .ok_or_else(|| "会话不存在或已断开".to_string())?;
    let Some(ref pass) = entry.sudo_password else {
        return Ok(false);
    };
    if pass.is_empty() {
        return Ok(false);
    }
    let mut payload = Zeroizing::new(Vec::with_capacity(pass.len() + 1));
    payload.extend_from_slice(pass.as_bytes());
    payload.push(b'\r');
    entry
        .cmd_tx
        .send(SessionCommand::Write(payload.to_vec()))
        .map_err(|_| "会话通道已关闭".to_string())?;
    Ok(true)
}

pub fn resize_session(
    session_id: &str,
    cols: u32,
    rows: u32,
    pixel_width: u32,
    pixel_height: u32,
) -> Result<(), String> {
    let guard = sessions()
        .lock()
        .map_err(|_| "会话管理器锁异常".to_string())?;
    if let Some(entry) = guard.get(session_id) {
        let _ = entry.cmd_tx.send(SessionCommand::Resize {
            cols,
            rows,
            pixel_width,
            pixel_height,
        });
    }
    Ok(())
}

pub fn disconnect_session(session_id: &str) -> Result<(), String> {
    let entry_opt = {
        let mut guard = sessions()
            .lock()
            .map_err(|_| "会话管理器锁异常".to_string())?;
        guard.remove(session_id)
    };
    crate::sftp::drop_cached_sftp(session_id);
    crate::monitor::drop_cached_metrics(session_id);
    if let Some(entry) = entry_opt {
        let _ = entry.cmd_tx.send(SessionCommand::Disconnect);
    }
    Ok(())
}

pub fn disconnect_all_sessions() {
    let drained: Vec<(String, ActiveSessionEntry)> = {
        let Ok(mut guard) = sessions().lock() else {
            return;
        };
        guard.drain().collect()
    };
    for (sid, entry) in drained {
        crate::sftp::drop_cached_sftp(&sid);
        crate::monitor::drop_cached_metrics(&sid);
        let _ = entry.cmd_tx.send(SessionCommand::Disconnect);
    }
}

fn is_current_generation(session_id: &str, generation: u64) -> bool {
    sessions()
        .lock()
        .ok()
        .and_then(|guard| guard.get(session_id).map(|e| e.generation == generation))
        .unwrap_or(false)
}

/// Cleans up a session task only if it has NOT been superseded by a newer
/// reconnect generation sharing the same `session_id`.
///
/// Returns `true` when this task should emit its final `Disconnected`/`Error`
/// status event, and `false` when a newer generation now owns `session_id`.
fn cleanup_session_for_gen(session_id: &str, generation: u64) -> bool {
    let superseded = if let Ok(mut guard) = sessions().lock() {
        match guard.get(session_id) {
            Some(entry) if entry.generation != generation => true,
            Some(_) => {
                guard.remove(session_id);
                false
            }
            None => false,
        }
    } else {
        false
    };
    if superseded {
        return false;
    }
    crate::sftp::drop_cached_sftp(session_id);
    crate::monitor::drop_cached_metrics(session_id);
    true
}

#[cfg(test)]
mod tests {
    use super::{
        build_silent_cwd_exec_command, build_stdio_forward_command, classify_session_disconnect,
        coalesce_pending_resize, format_tofu_rejection, PtyWindowSize, SessionCommand,
        TofuRejection,
    };
    use crate::models::{ConnectErrorKind, DisconnectKind, HostProfile, SessionStatusEvent};
    use tokio::sync::mpsc;

    #[test]
    fn coalesce_pending_resize_collapses_burst_and_preserves_trailing_command() {
        let (tx, mut rx) = mpsc::unbounded_channel();
        tx.send(SessionCommand::Resize {
            cols: 90,
            rows: 28,
            pixel_width: 720,
            pixel_height: 476,
        })
        .unwrap();
        tx.send(SessionCommand::Resize {
            cols: 120,
            rows: 34,
            pixel_width: 960,
            pixel_height: 578,
        })
        .unwrap();
        tx.send(SessionCommand::Write(b"ls\r".to_vec())).unwrap();

        let (latest, trailing) =
            coalesce_pending_resize(&mut rx, PtyWindowSize::normalized(80, 24, 640, 408));
        assert_eq!(latest, PtyWindowSize::normalized(120, 34, 960, 578));
        match trailing {
            Some(SessionCommand::Write(bytes)) => assert_eq!(bytes, b"ls\r"),
            other => panic!("expected trailing Write command, got {:?}", other),
        }
    }

    #[test]
    fn stdio_forward_command_handles_ipv4_ipv6_and_blocks_injection() {
        let ipv4 = build_stdio_forward_command("10.0.0.5", 22).expect("valid ipv4");
        assert!(ipv4.contains("TCP:10.0.0.5:22"));
        assert!(ipv4.contains("nc '10.0.0.5' 22"));
        assert!(ipv4.contains("python3 -u -c"));

        let ipv6 = build_stdio_forward_command("[2001:db8::1]", 2222).expect("valid ipv6");
        assert!(ipv6.contains("TCP6:[2001:db8::1]:2222"));

        assert!(build_stdio_forward_command("10.0.0.5; rm -rf /", 22).is_err());
        assert!(build_stdio_forward_command("-oProxyCommand=evil", 22).is_err());
        assert!(build_stdio_forward_command("10.0.0.5", 0).is_err());
    }

    #[test]
    fn tofu_rejection_messages_distinguish_cancel_unknown_and_mismatch() {
        let profile = HostProfile {
            host: "10.0.8.10".to_string(),
            port: 22,
            ..Default::default()
        };
        let cancel = format_tofu_rejection(&profile, &TofuRejection::UserRejected);
        assert!(cancel.contains("已取消连接"));
        assert!(!cancel.contains("首次连接"));

        let unknown = format_tofu_rejection(
            &profile,
            &TofuRejection::UntrustedUnknown {
                fingerprint: "SHA256:newfp".to_string(),
            },
        );
        assert!(unknown.contains("SHA256:newfp"));
        assert!(unknown.contains("首次连接"));

        let mismatch = format_tofu_rejection(
            &profile,
            &TofuRejection::UntrustedMismatch {
                fingerprint: "SHA256:newfp".to_string(),
                previous_fingerprint: "SHA256:oldfp".to_string(),
            },
        );
        assert!(mismatch.contains("已变更"));
        assert!(mismatch.contains("SHA256:oldfp"));
        assert!(mismatch.contains("SHA256:newfp"));
    }

    #[test]
    fn classify_session_disconnect_separates_user_shell_and_network_drops() {
        assert_eq!(
            classify_session_disconnect(true, false, None, true, true),
            DisconnectKind::UserInitiated
        );
        assert_eq!(
            classify_session_disconnect(false, false, Some(0), false, false),
            DisconnectKind::ShellExited
        );
        // Servers like Dropbear/Tailscale may close transport right after ExitStatus(0)
        assert_eq!(
            classify_session_disconnect(false, false, Some(0), true, false),
            DisconnectKind::ShellExited
        );
        // Normal `false; exit` on OpenSSH exits with non-zero code and no transport drop
        assert_eq!(
            classify_session_disconnect(false, false, Some(1), false, false),
            DisconnectKind::ShellExited
        );
        // Server reboot / keepalive timeout / TCP reset / write failure / signal kill
        assert_eq!(
            classify_session_disconnect(false, true, Some(0), false, false),
            DisconnectKind::NetworkOrServer
        );
        assert_eq!(
            classify_session_disconnect(false, false, Some(143), true, false),
            DisconnectKind::NetworkOrServer
        );
        assert_eq!(
            classify_session_disconnect(false, false, None, true, false),
            DisconnectKind::NetworkOrServer
        );
        assert_eq!(
            classify_session_disconnect(false, false, None, false, true),
            DisconnectKind::NetworkOrServer
        );
        assert_eq!(
            classify_session_disconnect(false, false, None, false, false),
            DisconnectKind::NetworkOrServer
        );
    }

    #[test]
    fn status_events_serialize_disconnect_kind_and_error_retryability() {
        assert!(ConnectErrorKind::NetworkOrServer.is_retryable());
        assert!(!ConnectErrorKind::Authentication.is_retryable());
        assert!(!ConnectErrorKind::HostKey.is_retryable());
        assert!(!ConnectErrorKind::Configuration.is_retryable());

        let disc_json = serde_json::to_value(SessionStatusEvent::Disconnected {
            session_id: "s1".to_string(),
            exit_code: None,
            reason: "连接心跳超时".to_string(),
            kind: Some(DisconnectKind::NetworkOrServer),
        })
        .unwrap();
        assert_eq!(disc_json["type"], "disconnected");
        assert_eq!(disc_json["kind"], "network_or_server");

        let err_json = serde_json::to_value(SessionStatusEvent::Error {
            session_id: "s1".to_string(),
            message: "认证被拒绝".to_string(),
            retryable: false,
            error_kind: Some(ConnectErrorKind::Authentication),
        })
        .unwrap();
        assert_eq!(err_json["type"], "error");
        assert_eq!(err_json["retryable"], false);
        assert_eq!(err_json["error_kind"], "authentication");
    }

    #[test]
    fn silent_cwd_exec_command_quotes_paths_and_rejects_unsafe_input() {
        assert_eq!(
            build_silent_cwd_exec_command("/var/log/nginx").as_deref(),
            Some(r#"cd '/var/log/nginx' 2>/dev/null; exec "$SHELL" -l || exec /bin/sh -l"#)
        );
        assert_eq!(
            build_silent_cwd_exec_command("/var/www/it's here").as_deref(),
            Some(r#"cd '/var/www/it'\''s here' 2>/dev/null; exec "$SHELL" -l || exec /bin/sh -l"#)
        );
        assert_eq!(
            build_silent_cwd_exec_command("~/deploy/my app").as_deref(),
            Some(r#"cd "$HOME"/'deploy/my app' 2>/dev/null; exec "$SHELL" -l || exec /bin/sh -l"#)
        );
        assert_eq!(build_silent_cwd_exec_command("~"), None);
        assert_eq!(build_silent_cwd_exec_command(""), None);
        assert_eq!(build_silent_cwd_exec_command("relative/path"), None);
        assert_eq!(build_silent_cwd_exec_command("/tmp\nrm -rf /"), None);
    }
}
