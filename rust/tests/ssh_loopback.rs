use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::Duration;

use nexus_ssh_core::models::{AuthMethod, HostProfile, SessionStatusEvent};
use nexus_ssh_core::{ssh, store};
use russh::keys::ssh_encoding::bytes::Bytes;
use russh::keys::{Algorithm, HashAlg, PrivateKey};
use russh::server::{self, Auth, ChannelOpenHandle, Msg, Session};
use russh::{Channel, ChannelId, Pty};
use tokio::net::TcpListener;

static STORE_TEST_LOCK: Mutex<()> = Mutex::new(());

struct TestVault {
    _lock: MutexGuard<'static, ()>,
    path: std::path::PathBuf,
}

impl TestVault {
    fn open() -> Self {
        let lock = STORE_TEST_LOCK
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        let path = std::env::temp_dir().join(format!("nexus_loopback_{}", uuid::Uuid::new_v4()));
        store::init_store(path.to_str().unwrap()).expect("initialize loopback vault");
        Self { _lock: lock, path }
    }
}

impl Drop for TestVault {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.path);
    }
}

fn trust_loopback(port: u16, host_key: &PrivateKey) {
    let key = host_key.public_key();
    store::trust_known_host(
        "127.0.0.1",
        port,
        &key.algorithm().to_string(),
        &key.fingerprint(HashAlg::Sha256).to_string(),
        &key.to_openssh().unwrap(),
    )
    .expect("trust the loopback fixture");
}

struct EchoSshHandler;

impl server::Handler for EchoSshHandler {
    type Error = russh::Error;

    async fn auth_password(&mut self, user: &str, password: &str) -> Result<Auth, Self::Error> {
        if user == "tester" && password == "s3cr3t!" {
            Ok(Auth::Accept)
        } else {
            Ok(Auth::reject())
        }
    }

    async fn auth_keyboard_interactive<'a>(
        &'a mut self,
        user: &str,
        _submethods: &str,
        response: Option<server::Response<'a>>,
    ) -> Result<Auth, Self::Error> {
        if user != "interactive" {
            return Ok(Auth::reject());
        }
        if let Some(mut values) = response {
            return Ok(
                if values.next().as_deref() == Some(&b"demo"[..])
                    && values.next().as_deref() == Some(&b"one-time-test"[..])
                {
                    Auth::Accept
                } else {
                    Auth::reject()
                },
            );
        }
        Ok(Auth::Partial {
            name: "Verification".into(),
            instructions: "Complete verification".into(),
            prompts: vec![("Account".into(), true), ("One-time code".into(), false)].into(),
        })
    }

    async fn auth_publickey(
        &mut self,
        user: &str,
        _public_key: server::VerifiedPublicKey<'_>,
    ) -> Result<Auth, Self::Error> {
        if user == "keyuser" {
            Ok(Auth::Accept)
        } else {
            Ok(Auth::reject())
        }
    }

    async fn channel_open_session(
        &mut self,
        _channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        reply.accept().await;
        Ok(())
    }

    async fn pty_request(
        &mut self,
        channel: ChannelId,
        _term: &str,
        _col_width: u32,
        _row_height: u32,
        _pix_width: u32,
        _pix_height: u32,
        _modes: &[(Pty, u32)],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        Ok(())
    }

    async fn shell_request(
        &mut self,
        channel: ChannelId,
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        session.data(channel, Bytes::copy_from_slice(b"NEXUS_READY$ "))?;
        Ok(())
    }

    async fn window_change_request(
        &mut self,
        channel: ChannelId,
        col_width: u32,
        row_height: u32,
        _pix_width: u32,
        _pix_height: u32,
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        let msg = format!("[RESIZE:{col_width}x{row_height}]");
        session.data(channel, Bytes::copy_from_slice(msg.as_bytes()))?;
        Ok(())
    }

    async fn data(
        &mut self,
        channel: ChannelId,
        data: &[u8],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        let mut reply = b"ECHO:".to_vec();
        reply.extend_from_slice(data);
        session.data(channel, Bytes::copy_from_slice(&reply))?;
        Ok(())
    }
}

static CAPTURED_OUTPUT: OnceLock<Mutex<Vec<u8>>> = OnceLock::new();
static CAPTURED_EVENTS: OnceLock<Mutex<Vec<SessionStatusEvent>>> = OnceLock::new();

fn on_test_output(_sid: &str, bytes: &[u8]) {
    if let Ok(mut buf) = CAPTURED_OUTPUT
        .get_or_init(|| Mutex::new(Vec::new()))
        .lock()
    {
        buf.extend_from_slice(bytes);
    }
}

fn on_test_status(ev: SessionStatusEvent) {
    if let Ok(mut list) = CAPTURED_EVENTS
        .get_or_init(|| Mutex::new(Vec::new()))
        .lock()
    {
        list.push(ev);
    }
}

#[test]
fn end_to_end_ssh_handshake_pty_echo_and_resize() {
    let _vault = TestVault::open();
    let listener = ssh::runtime()
        .block_on(TcpListener::bind("127.0.0.1:0"))
        .expect("bind loopback");
    let port = listener.local_addr().unwrap().port();

    let host_key =
        PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).expect("generate ed25519");
    let server_cfg_key = host_key.clone();
    let mut server_cfg = server::Config::default();
    server_cfg.auth_rejection_time = Duration::from_millis(20);
    server_cfg.keys.push(host_key);
    let server_cfg = Arc::new(server_cfg);

    ssh::runtime().spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let cfg = Arc::clone(&server_cfg);
            tokio::spawn(async move {
                if let Ok(session) = server::run_stream(cfg, stream, EchoSshHandler).await {
                    let _ = session.await;
                }
            });
        }
    });

    let profile = HostProfile {
        name: "Loopback".to_string(),
        host: "127.0.0.1".to_string(),
        port,
        username: "tester".to_string(),
        auth_method: AuthMethod::Password,
        password: "s3cr3t!".to_string(),
        group: "Test".to_string(),
        accent_hex: "#10B981".to_string(),
        ..Default::default()
    };

    // The test action cannot authenticate before the host is trusted.
    assert!(!ssh::test_connection_blocking(profile.clone(), 5).ok);
    trust_loopback(port, &server_cfg_key);
    let probe = ssh::test_connection_blocking(profile.clone(), 5);
    assert!(probe.ok, "probe failed: {}", probe.message);
    assert!(probe
        .server_fingerprint
        .as_deref()
        .unwrap_or_default()
        .starts_with("SHA256:"));

    // 2. Verify interactive PTY session streaming, write, resize, and disconnect
    ssh::register_sinks(on_test_output, on_test_status, false);
    ssh::start_session("loopback_sess".to_string(), profile, 80, 24).expect("start session");

    // Wait for shell greeting
    for _ in 0..50 {
        let text = {
            let guard = CAPTURED_OUTPUT
                .get_or_init(|| Mutex::new(Vec::new()))
                .lock()
                .unwrap();
            String::from_utf8_lossy(&guard).to_string()
        };
        if text.contains("NEXUS_READY$") {
            break;
        }
        std::thread::sleep(Duration::from_millis(40));
    }

    ssh::write_to_session("loopback_sess", b"uname -a\n").expect("write command");
    ssh::resize_session("loopback_sess", 132, 42, 0, 0).expect("resize pty");

    let mut final_output = String::new();
    for _ in 0..50 {
        final_output = {
            let guard = CAPTURED_OUTPUT
                .get_or_init(|| Mutex::new(Vec::new()))
                .lock()
                .unwrap();
            String::from_utf8_lossy(&guard).to_string()
        };
        if final_output.contains("ECHO:uname -a") && final_output.contains("[RESIZE:132x42]") {
            break;
        }
        std::thread::sleep(Duration::from_millis(40));
    }

    assert!(
        final_output.contains("NEXUS_READY$"),
        "missing prompt in: {final_output}"
    );
    assert!(
        final_output.contains("ECHO:uname -a"),
        "missing echo in: {final_output}"
    );
    assert!(
        final_output.contains("[RESIZE:132x42]"),
        "missing resize confirmation in: {final_output}"
    );

    ssh::disconnect_session("loopback_sess").expect("disconnect");

    let interactive = HostProfile {
        host: "127.0.0.1".into(),
        port,
        username: "interactive".into(),
        password: "mock-stored-value".into(),
        ..Default::default()
    };
    // Noninteractive tests must never invent an answer to a second factor.
    assert!(!ssh::test_connection_blocking(interactive.clone(), 5).ok);
    ssh::register_sinks(on_test_output, on_test_status, true);
    let sid = "interactive-test";
    ssh::start_session(sid.into(), interactive, 80, 24).unwrap();
    let mut answered = false;
    let mut connected = false;
    for _ in 0..120 {
        let events = CAPTURED_EVENTS.get().unwrap().lock().unwrap().clone();
        for event in events {
            match event {
                SessionStatusEvent::AuthPrompt {
                    session_id,
                    request_id,
                    prompts,
                    ..
                } if session_id == sid && !answered => {
                    assert_eq!(
                        prompts,
                        vec![("Account".into(), true), ("One-time code".into(), false)]
                    );
                    answered = ssh::answer_auth_request(
                        &request_id,
                        Some(vec!["demo".into(), "one-time-test".into()]),
                    );
                    assert!(!ssh::answer_auth_request(&request_id, None));
                }
                SessionStatusEvent::Connected { session_id, .. } if session_id == sid => {
                    connected = true
                }
                _ => {}
            }
        }
        if connected {
            break;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    assert!(answered && connected);
    ssh::disconnect_session(sid).unwrap();
    ssh::register_sinks(on_test_output, on_test_status, false);

    // 3. Verify file-based SSH PrivateKey authentication (private_key_path on disk, empty private_key text)
    let client_key =
        PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).expect("gen client key");
    let openssh_pem = client_key
        .to_openssh(russh::keys::ssh_key::LineEnding::LF)
        .expect("encode openssh")
        .to_string();
    let key_file_path =
        std::env::temp_dir().join(format!("nexus_test_id_ed25519_{}", std::process::id()));
    std::fs::write(&key_file_path, &openssh_pem).expect("write temp key file");

    let inspect_ok = ssh::inspect_private_key("", key_file_path.to_str().unwrap(), "");
    assert!(
        inspect_ok.valid,
        "expected valid key file: {:?}",
        inspect_ok
    );
    assert_eq!(inspect_ok.algorithm.as_deref(), Some("ssh-ed25519"));

    let pub_warn =
        ssh::inspect_private_key("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA test@host", "", "");
    assert!(!pub_warn.valid);
    assert!(pub_warn.message.contains(".pub"));

    let key_profile = HostProfile {
        name: "KeyFileHost".to_string(),
        host: "127.0.0.1".to_string(),
        port,
        username: "keyuser".to_string(),
        auth_method: AuthMethod::PrivateKey,
        private_key_path: key_file_path.to_str().unwrap().to_string(),
        private_key_label: "id_ed25519".to_string(),
        group: "Test".to_string(),
        accent_hex: "#2AD882".to_string(),
        ..Default::default()
    };
    let key_probe = ssh::test_connection_blocking(key_profile, 5);
    let _ = std::fs::remove_file(&key_file_path);
    assert!(
        key_probe.ok,
        "file-based key auth failed: {}",
        key_probe.message
    );
}

struct TailscaleLikeNoneAuthHandler;

impl server::Handler for TailscaleLikeNoneAuthHandler {
    type Error = russh::Error;

    async fn auth_none(&mut self, _user: &str) -> Result<Auth, Self::Error> {
        Ok(Auth::Accept)
    }

    async fn channel_open_session(
        &mut self,
        _channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        reply.accept().await;
        Ok(())
    }

    async fn pty_request(
        &mut self,
        channel: ChannelId,
        _term: &str,
        _col_width: u32,
        _row_height: u32,
        _pix_width: u32,
        _pix_height: u32,
        _modes: &[(Pty, u32)],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        Ok(())
    }

    async fn shell_request(
        &mut self,
        channel: ChannelId,
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        session.data(
            channel,
            Bytes::copy_from_slice(
                b"# Tailscale SSH requires an additional check.\r\n# To authenticate, visit: https://login.tailscale.com/a/testcheck123\r\n",
            ),
        )?;
        Ok(())
    }
}

struct TailscaleServerFactory;

impl server::Server for TailscaleServerFactory {
    type Handler = TailscaleLikeNoneAuthHandler;

    fn new_client(&mut self, _: Option<std::net::SocketAddr>) -> Self::Handler {
        TailscaleLikeNoneAuthHandler
    }
}

#[test]
fn tailscale_style_none_auth_works_for_both_none_and_private_key_profiles() {
    let _vault = TestVault::open();
    let host_key =
        PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).expect("gen host key");
    let mut srv_cfg = server::Config::default();
    srv_cfg.keys.push(host_key);
    let srv_cfg = Arc::new(srv_cfg);

    let port = ssh::runtime().block_on(async move {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let port = listener.local_addr().unwrap().port();
        trust_loopback(port, &srv_cfg.keys[0]);
        tokio::spawn(async move {
            let mut factory = TailscaleServerFactory;
            loop {
                if let Ok((stream, addr)) = listener.accept().await {
                    let handler = server::Server::new_client(&mut factory, Some(addr));
                    let cfg = Arc::clone(&srv_cfg);
                    tokio::spawn(async move {
                        let _ = server::run_stream(cfg, stream, handler).await;
                    });
                }
            }
        });
        port
    });

    // 1. Explicit AuthMethod::None succeeds immediately
    let none_profile = HostProfile {
        name: "Tailscale None".to_string(),
        host: "127.0.0.1".to_string(),
        port,
        username: "ubuntu".to_string(),
        auth_method: AuthMethod::None,
        ..Default::default()
    };
    let probe1 = ssh::test_connection_blocking(none_profile, 5);
    assert!(probe1.ok, "none auth failed: {}", probe1.message);

    // 2. Existing host profile that still has a PrivateKey configured ALSO succeeds
    // via `none` probe first (no more `Channel send error`!)
    let dummy_key =
        PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).expect("gen dummy key");
    let dummy_pem = dummy_key
        .to_openssh(russh::keys::ssh_key::LineEnding::LF)
        .unwrap()
        .to_string();
    let legacy_key_profile = HostProfile {
        name: "Tailscale Legacy Key".to_string(),
        host: "127.0.0.1".to_string(),
        port,
        username: "ubuntu".to_string(),
        auth_method: AuthMethod::PrivateKey,
        private_key: dummy_pem,
        ..Default::default()
    };
    let probe2 = ssh::test_connection_blocking(legacy_key_profile, 5);
    assert!(
        probe2.ok,
        "tailscale none fallback with legacy key failed: {}",
        probe2.message
    );
}

struct BastionTcpipHandler {
    forward_hits: Arc<std::sync::atomic::AtomicUsize>,
}

impl server::Handler for BastionTcpipHandler {
    type Error = russh::Error;

    async fn auth_password(&mut self, user: &str, password: &str) -> Result<Auth, Self::Error> {
        if user == "bastion" && password == "jump-pass!" {
            Ok(Auth::Accept)
        } else {
            Ok(Auth::reject())
        }
    }

    async fn channel_open_direct_tcpip(
        &mut self,
        channel: Channel<Msg>,
        host_to_connect: &str,
        port_to_connect: u32,
        _originator_address: &str,
        _originator_port: u32,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        let mut upstream =
            tokio::net::TcpStream::connect((host_to_connect, port_to_connect as u16))
                .await
                .map_err(|_| russh::Error::Disconnect)?;
        self.forward_hits
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        reply.accept().await;
        tokio::spawn(async move {
            let mut ch_stream = channel.into_stream();
            let _ = tokio::io::copy_bidirectional(&mut ch_stream, &mut upstream).await;
        });
        Ok(())
    }
}

struct BastionServerFactory {
    forward_hits: Arc<std::sync::atomic::AtomicUsize>,
}

impl server::Server for BastionServerFactory {
    type Handler = BastionTcpipHandler;

    fn new_client(&mut self, _: Option<std::net::SocketAddr>) -> Self::Handler {
        BastionTcpipHandler {
            forward_hits: Arc::clone(&self.forward_hits),
        }
    }
}

struct NoDirectTcpipBastionHandler {
    target_port: u16,
    stdio_hits: Arc<std::sync::atomic::AtomicUsize>,
    channels: std::collections::HashMap<ChannelId, Channel<Msg>>,
}

impl server::Handler for NoDirectTcpipBastionHandler {
    type Error = russh::Error;

    async fn auth_none(&mut self, _user: &str) -> Result<Auth, Self::Error> {
        Ok(Auth::Accept)
    }

    async fn channel_open_direct_tcpip(
        &mut self,
        _channel: Channel<Msg>,
        _host_to_connect: &str,
        _port_to_connect: u32,
        _originator_address: &str,
        _originator_port: u32,
        _reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        // Simulate Tailscale SSH / `AllowTcpForwarding no` rejecting direct-tcpip
        Ok(())
    }

    async fn channel_open_session(
        &mut self,
        channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        self.channels.insert(channel.id(), channel);
        reply.accept().await;
        Ok(())
    }

    async fn exec_request(
        &mut self,
        channel_id: ChannelId,
        data: &[u8],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        let cmd = String::from_utf8_lossy(data);
        assert!(
            cmd.contains(&format!("127.0.0.1' {}", self.target_port)),
            "unexpected stdio forwarder command: {cmd}"
        );
        let Some(channel) = self.channels.remove(&channel_id) else {
            return Err(russh::Error::Disconnect);
        };
        let mut upstream = tokio::net::TcpStream::connect(("127.0.0.1", self.target_port))
            .await
            .map_err(|_| russh::Error::Disconnect)?;
        self.stdio_hits
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        session.channel_success(channel_id)?;
        tokio::spawn(async move {
            let mut ch_stream = channel.into_stream();
            let _ = tokio::io::copy_bidirectional(&mut ch_stream, &mut upstream).await;
        });
        Ok(())
    }
}

#[test]
fn proxy_jump_direct_tcpip_tunnel_and_cycle_guard() {
    let _vault = TestVault::open();
    let forward_hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let hits_for_srv = Arc::clone(&forward_hits);
    let stdio_hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let stdio_hits_for_srv = Arc::clone(&stdio_hits);

    let (bastion_port, tailscale_bastion_port, target_port) = ssh::runtime().block_on(async move {
        // 1. Target SSH server (accepts tester / s3cr3t!)
        let target_key = PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).unwrap();
        let mut target_cfg = server::Config::default();
        target_cfg.keys.push(target_key);
        let target_cfg = Arc::new(target_cfg);
        let target_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let target_port = target_listener.local_addr().unwrap().port();
        trust_loopback(target_port, &target_cfg.keys[0]);
        tokio::spawn(async move {
            while let Ok((stream, _)) = target_listener.accept().await {
                let cfg = Arc::clone(&target_cfg);
                tokio::spawn(async move {
                    if let Ok(session) = server::run_stream(cfg, stream, EchoSshHandler).await {
                        let _ = session.await;
                    }
                });
            }
        });

        // 2. Standard Bastion SSH server (accepts bastion / jump-pass!, forwards direct-tcpip)
        let bastion_key = PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).unwrap();
        let mut bastion_cfg = server::Config::default();
        bastion_cfg.auth_rejection_time = Duration::from_millis(20);
        bastion_cfg.keys.push(bastion_key);
        let bastion_cfg = Arc::new(bastion_cfg);
        let bastion_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let bastion_port = bastion_listener.local_addr().unwrap().port();
        trust_loopback(bastion_port, &bastion_cfg.keys[0]);
        tokio::spawn(async move {
            let mut factory = BastionServerFactory {
                forward_hits: hits_for_srv,
            };
            while let Ok((stream, addr)) = bastion_listener.accept().await {
                let handler = server::Server::new_client(&mut factory, Some(addr));
                let cfg = Arc::clone(&bastion_cfg);
                tokio::spawn(async move {
                    if let Ok(session) = server::run_stream(cfg, stream, handler).await {
                        let _ = session.await;
                    }
                });
            }
        });

        // 3. Tailscale-style Bastion (none auth, rejects direct-tcpip, allows exec stdio forward)
        let ts_key = PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).unwrap();
        let mut ts_cfg = server::Config::default();
        ts_cfg.keys.push(ts_key);
        let ts_cfg = Arc::new(ts_cfg);
        let ts_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let ts_port = ts_listener.local_addr().unwrap().port();
        trust_loopback(ts_port, &ts_cfg.keys[0]);
        tokio::spawn(async move {
            while let Ok((stream, _)) = ts_listener.accept().await {
                let handler = NoDirectTcpipBastionHandler {
                    target_port,
                    stdio_hits: Arc::clone(&stdio_hits_for_srv),
                    channels: std::collections::HashMap::new(),
                };
                let cfg = Arc::clone(&ts_cfg);
                tokio::spawn(async move {
                    if let Ok(session) = server::run_stream(cfg, stream, handler).await {
                        let _ = session.await;
                    }
                });
            }
        });

        (bastion_port, ts_port, target_port)
    });

    // Save bastion & target (pointing jump_host_id -> bastion.id) into vault
    let bastion = nexus_ssh_core::store::upsert_host(HostProfile {
        name: "Edge Bastion".to_string(),
        host: "127.0.0.1".to_string(),
        port: bastion_port,
        username: "bastion".to_string(),
        auth_method: AuthMethod::Password,
        password: "jump-pass!".to_string(),
        ..Default::default()
    })
    .expect("save bastion");

    let target = nexus_ssh_core::store::upsert_host(HostProfile {
        name: "Internal App".to_string(),
        host: "127.0.0.1".to_string(),
        port: target_port,
        username: "tester".to_string(),
        auth_method: AuthMethod::Password,
        password: "s3cr3t!".to_string(),
        jump_host_id: Some(bastion.id.clone()),
        ..Default::default()
    })
    .expect("save target with ProxyJump");

    // Verify cycle guard blocks Bastion -> Target loop
    let mut cyclic_bastion = bastion.clone();
    cyclic_bastion.jump_host_id = Some(target.id.clone());
    let cycle_err = nexus_ssh_core::store::upsert_host(cyclic_bastion).unwrap_err();
    assert!(
        cycle_err.contains("循环引用"),
        "expected cycle rejection error, got: {cycle_err}"
    );

    // 1) Connect target through standard bastion (direct-tcpip)
    let probe = ssh::test_connection_blocking(target.redacted_for_ui(), 8);
    assert!(probe.ok, "ProxyJump test failed: {}", probe.message);
    assert!(
        probe.message.contains("ProxyJump (1 跳)"),
        "expected ProxyJump badge in probe message: {}",
        probe.message
    );
    assert_eq!(
        forward_hits.load(std::sync::atomic::Ordering::SeqCst),
        1,
        "expected target connection to tunnel through bastion direct-tcpip"
    );

    // 2) Connect target through Tailscale-style bastion (direct-tcpip rejected -> auto stdio exec fallback)
    let ts_bastion = nexus_ssh_core::store::upsert_host(HostProfile {
        name: "Tailscale Bastion".to_string(),
        host: "127.0.0.1".to_string(),
        port: tailscale_bastion_port,
        username: "ubuntu".to_string(),
        auth_method: AuthMethod::None,
        ..Default::default()
    })
    .expect("save tailscale bastion");

    let target_via_ts = nexus_ssh_core::store::upsert_host(HostProfile {
        name: "Target via Tailscale".to_string(),
        host: "127.0.0.1".to_string(),
        port: target_port,
        username: "tester".to_string(),
        auth_method: AuthMethod::Password,
        password: "s3cr3t!".to_string(),
        jump_host_id: Some(ts_bastion.id.clone()),
        ..Default::default()
    })
    .expect("save target via tailscale bastion");

    let ts_probe = ssh::test_connection_blocking(target_via_ts.redacted_for_ui(), 8);

    assert!(
        ts_probe.ok,
        "ProxyJump stdio fallback test failed: {}",
        ts_probe.message
    );
    assert_eq!(
        stdio_hits.load(std::sync::atomic::Ordering::SeqCst),
        1,
        "expected target connection to fall back to exec stdio forwarding"
    );
}

struct ShutdownEofOnlyHandler;

impl server::Handler for ShutdownEofOnlyHandler {
    type Error = russh::Error;

    async fn auth_password(&mut self, user: &str, password: &str) -> Result<Auth, Self::Error> {
        if user == "tester" && password == "s3cr3t!" {
            Ok(Auth::Accept)
        } else {
            Ok(Auth::reject())
        }
    }

    async fn channel_open_session(
        &mut self,
        _channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        reply.accept().await;
        Ok(())
    }

    async fn pty_request(
        &mut self,
        channel: ChannelId,
        _term: &str,
        _col_width: u32,
        _row_height: u32,
        _pix_width: u32,
        _pix_height: u32,
        _modes: &[(Pty, u32)],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        Ok(())
    }

    async fn shell_request(
        &mut self,
        channel: ChannelId,
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        session.data(channel, Bytes::copy_from_slice(b"SHUTDOWN_READY$ "))?;
        Ok(())
    }

    async fn data(
        &mut self,
        channel: ChannelId,
        data: &[u8],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        if std::str::from_utf8(data)
            .unwrap_or_default()
            .contains("shutdown")
        {
            session.data(
                channel,
                Bytes::copy_from_slice(b"Broadcast message: system is going down NOW!\r\n"),
            )?;
            // Simulate `sudo shutdown now` where sshd sends EOF right before host poweroff
            // and never gets a chance to send ChannelMsg::Close.
            session.eof(channel)?;
        }
        Ok(())
    }
}

#[test]
fn server_eof_without_close_exits_gracefully_without_hanging() {
    let _vault = TestVault::open();
    let listener = ssh::runtime()
        .block_on(TcpListener::bind("127.0.0.1:0"))
        .expect("bind shutdown loopback");
    let port = listener.local_addr().unwrap().port();

    let host_key =
        PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).expect("generate ed25519");
    trust_loopback(port, &host_key);
    let mut server_cfg = server::Config::default();
    server_cfg.auth_rejection_time = Duration::from_millis(20);
    server_cfg.keys.push(host_key);
    let server_cfg = Arc::new(server_cfg);

    ssh::runtime().spawn(async move {
        if let Ok((stream, _)) = listener.accept().await {
            let cfg = Arc::clone(&server_cfg);
            tokio::spawn(async move {
                if let Ok(session) = server::run_stream(cfg, stream, ShutdownEofOnlyHandler).await {
                    let _ = session.await;
                }
            });
        }
    });

    ssh::register_sinks(on_test_output, on_test_status, false);

    let sid = "shutdown_eof_sess".to_string();
    let profile = HostProfile {
        name: "ShutdownTest".to_string(),
        host: "127.0.0.1".to_string(),
        port,
        username: "tester".to_string(),
        auth_method: AuthMethod::Password,
        password: "s3cr3t!".to_string(),
        ..Default::default()
    };

    ssh::start_session(sid.clone(), profile, 80, 24).expect("start shutdown session");

    // Wait for Connected event
    let mut connected = false;
    for _ in 0..80 {
        let events = CAPTURED_EVENTS
            .get_or_init(|| Mutex::new(Vec::new()))
            .lock()
            .unwrap();
        if events.iter().any(
            |e| matches!(e, SessionStatusEvent::Connected { session_id, .. } if session_id == &sid),
        ) {
            connected = true;
            break;
        }
        drop(events);
        std::thread::sleep(Duration::from_millis(30));
    }
    assert!(connected, "session failed to reach Connected state");

    let started = std::time::Instant::now();
    ssh::write_to_session(&sid, b"sudo shutdown now\r").expect("write shutdown");

    let mut disconnected_reason: Option<String> = None;
    for _ in 0..100 {
        let events = CAPTURED_EVENTS
            .get_or_init(|| Mutex::new(Vec::new()))
            .lock()
            .unwrap();
        for ev in events.iter() {
            if let SessionStatusEvent::Disconnected {
                session_id, reason, ..
            } = ev
            {
                if session_id == &sid {
                    disconnected_reason = Some(reason.clone());
                    break;
                }
            }
        }
        drop(events);
        if disconnected_reason.is_some() {
            break;
        }
        std::thread::sleep(Duration::from_millis(50));
    }

    let elapsed = started.elapsed();
    assert!(
        disconnected_reason.is_some(),
        "expected graceful Disconnected after EOF without Close within 5s"
    );
    assert!(
        elapsed < Duration::from_secs(4),
        "disconnect took too long after EOF: {:?}",
        elapsed
    );
}

struct DelayedHandshakeResizeHandler {
    pty_sizes: Arc<Mutex<Vec<(u32, u32)>>>,
    window_changes: Arc<Mutex<Vec<(u32, u32)>>>,
    auth_entered: Arc<tokio::sync::Notify>,
    pty_entered: Arc<tokio::sync::Notify>,
}

impl server::Handler for DelayedHandshakeResizeHandler {
    type Error = russh::Error;

    async fn auth_password(&mut self, user: &str, password: &str) -> Result<Auth, Self::Error> {
        self.auth_entered.notify_waiters();
        tokio::time::sleep(Duration::from_millis(120)).await;
        if user == "tester" && password == "s3cr3t!" {
            Ok(Auth::Accept)
        } else {
            Ok(Auth::reject())
        }
    }

    async fn channel_open_session(
        &mut self,
        _channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        reply.accept().await;
        Ok(())
    }

    async fn pty_request(
        &mut self,
        channel: ChannelId,
        _term: &str,
        col_width: u32,
        row_height: u32,
        _pix_width: u32,
        _pix_height: u32,
        _modes: &[(Pty, u32)],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        self.pty_sizes.lock().unwrap().push((col_width, row_height));
        self.pty_entered.notify_waiters();
        tokio::time::sleep(Duration::from_millis(120)).await;
        session.channel_success(channel)?;
        Ok(())
    }

    async fn shell_request(
        &mut self,
        channel: ChannelId,
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        session.data(channel, Bytes::copy_from_slice(b"RESIZE_READY$ "))?;
        Ok(())
    }

    async fn window_change_request(
        &mut self,
        _channel: ChannelId,
        col_width: u32,
        row_height: u32,
        _pix_width: u32,
        _pix_height: u32,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        self.window_changes
            .lock()
            .unwrap()
            .push((col_width, row_height));
        Ok(())
    }
}

#[test]
fn handshake_and_pty_inflight_resizes_are_not_dropped() {
    let _vault = TestVault::open();
    let pty_sizes = Arc::new(Mutex::new(Vec::new()));
    let window_changes = Arc::new(Mutex::new(Vec::new()));
    let auth_entered = Arc::new(tokio::sync::Notify::new());
    let pty_entered = Arc::new(tokio::sync::Notify::new());

    let listener = ssh::runtime()
        .block_on(TcpListener::bind("127.0.0.1:0"))
        .expect("bind resize loopback");
    let port = listener.local_addr().unwrap().port();

    let host_key =
        PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).expect("generate ed25519");
    trust_loopback(port, &host_key);
    let mut server_cfg = server::Config::default();
    server_cfg.auth_rejection_time = Duration::from_millis(20);
    server_cfg.keys.push(host_key);
    let server_cfg = Arc::new(server_cfg);

    let pty_sizes_srv = Arc::clone(&pty_sizes);
    let window_changes_srv = Arc::clone(&window_changes);
    let auth_entered_srv = Arc::clone(&auth_entered);
    let pty_entered_srv = Arc::clone(&pty_entered);

    ssh::runtime().spawn(async move {
        if let Ok((stream, _)) = listener.accept().await {
            let cfg = Arc::clone(&server_cfg);
            let handler = DelayedHandshakeResizeHandler {
                pty_sizes: pty_sizes_srv,
                window_changes: window_changes_srv,
                auth_entered: auth_entered_srv,
                pty_entered: pty_entered_srv,
            };
            tokio::spawn(async move {
                if let Ok(session) = server::run_stream(cfg, stream, handler).await {
                    let _ = session.await;
                }
            });
        }
    });

    ssh::register_sinks(on_test_output, on_test_status, false);

    let sid = "handshake_resize_sess".to_string();
    let profile = HostProfile {
        name: "ResizeTest".to_string(),
        host: "127.0.0.1".to_string(),
        port,
        username: "tester".to_string(),
        auth_method: AuthMethod::Password,
        password: "s3cr3t!".to_string(),
        ..Default::default()
    };

    let auth_wait = ssh::runtime().spawn({
        let auth_entered = Arc::clone(&auth_entered);
        let sid = sid.clone();
        async move {
            auth_entered.notified().await;
            // Simulates TerminalView's first layout frame firing onResize during SSH auth
            ssh::resize_session(&sid, 146, 38, 0, 0).expect("resize during auth");
        }
    });
    let pty_wait = ssh::runtime().spawn({
        let pty_entered = Arc::clone(&pty_entered);
        let sid = sid.clone();
        async move {
            pty_entered.notified().await;
            // Simulates another resize arriving while request_pty is still in flight
            ssh::resize_session(&sid, 162, 44, 0, 0).expect("resize during pty_request");
        }
    });

    // Start with default 80x24 before layout completes
    ssh::start_session(sid.clone(), profile, 80, 24).expect("start resize session");

    ssh::runtime().block_on(async move {
        let _ = tokio::time::timeout(Duration::from_secs(5), auth_wait).await;
        let _ = tokio::time::timeout(Duration::from_secs(5), pty_wait).await;
    });

    let mut reached_latest = false;
    for _ in 0..80 {
        let pty_seen = pty_sizes.lock().unwrap().clone();
        let wc_seen = window_changes.lock().unwrap().clone();
        if pty_seen.contains(&(146, 38)) && wc_seen.contains(&(162, 44)) {
            reached_latest = true;
            break;
        }
        std::thread::sleep(Duration::from_millis(30));
    }

    ssh::disconnect_session(&sid).expect("disconnect resize session");

    let pty_seen = pty_sizes.lock().unwrap().clone();
    let wc_seen = window_changes.lock().unwrap().clone();
    assert!(
        reached_latest,
        "expected remote PTY to receive handshake resize (146x38) and post-pty window_change (162x44), got pty_sizes={pty_seen:?}, window_changes={wc_seen:?}"
    );
}

struct ReconnectEchoHandler;

impl server::Handler for ReconnectEchoHandler {
    type Error = russh::Error;

    async fn auth_password(&mut self, user: &str, password: &str) -> Result<Auth, Self::Error> {
        if user == "tester" && password == "s3cr3t!" {
            Ok(Auth::Accept)
        } else {
            Ok(Auth::reject())
        }
    }

    async fn channel_open_session(
        &mut self,
        _channel: Channel<Msg>,
        reply: ChannelOpenHandle,
        _session: &mut Session,
    ) -> Result<(), Self::Error> {
        reply.accept().await;
        Ok(())
    }

    async fn pty_request(
        &mut self,
        channel: ChannelId,
        _term: &str,
        _col_width: u32,
        _row_height: u32,
        _pix_width: u32,
        _pix_height: u32,
        _modes: &[(Pty, u32)],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        Ok(())
    }

    async fn shell_request(
        &mut self,
        channel: ChannelId,
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        session.channel_success(channel)?;
        session.data(channel, Bytes::copy_from_slice(b"RECONNECT_READY$ "))?;
        Ok(())
    }

    async fn data(
        &mut self,
        channel: ChannelId,
        data: &[u8],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        let mut reply = b"ECHO:".to_vec();
        reply.extend_from_slice(data);
        session.data(channel, Bytes::copy_from_slice(&reply))?;
        Ok(())
    }
}

#[test]
fn reconnect_same_session_id_does_not_evict_new_session_or_emit_stale_disconnect() {
    let _vault = TestVault::open();
    let listener = ssh::runtime()
        .block_on(TcpListener::bind("127.0.0.1:0"))
        .expect("bind loopback");
    let port = listener.local_addr().unwrap().port();

    let host_key =
        PrivateKey::random(&mut rand_10::rng(), Algorithm::Ed25519).expect("generate ed25519");
    trust_loopback(port, &host_key);
    let mut server_cfg = server::Config::default();
    server_cfg.auth_rejection_time = Duration::from_millis(20);
    server_cfg.keys.push(host_key);
    let server_cfg = Arc::new(server_cfg);

    ssh::runtime().spawn(async move {
        while let Ok((stream, _)) = listener.accept().await {
            let cfg = Arc::clone(&server_cfg);
            tokio::spawn(async move {
                if let Ok(session) = server::run_stream(cfg, stream, ReconnectEchoHandler).await {
                    let _ = session.await;
                }
            });
        }
    });

    ssh::register_sinks(on_test_output, on_test_status, false);

    let sid = "reconnect_same_sid".to_string();
    let profile = HostProfile {
        name: "ReconnectTest".to_string(),
        host: "127.0.0.1".to_string(),
        port,
        username: "tester".to_string(),
        auth_method: AuthMethod::Password,
        password: "s3cr3t!".to_string(),
        ..Default::default()
    };

    let count_connected = |target: &str| -> usize {
        CAPTURED_EVENTS
            .get_or_init(|| Mutex::new(Vec::new()))
            .lock()
            .unwrap()
            .iter()
            .filter(|ev| {
                matches!(
                    ev,
                    SessionStatusEvent::Connected { session_id, .. } if session_id == target
                )
            })
            .count()
    };
    let count_disconnected = |target: &str| -> usize {
        CAPTURED_EVENTS
            .get_or_init(|| Mutex::new(Vec::new()))
            .lock()
            .unwrap()
            .iter()
            .filter(|ev| {
                matches!(
                    ev,
                    SessionStatusEvent::Disconnected { session_id, .. } if session_id == target
                )
            })
            .count()
    };

    // 1. Connect initial session
    ssh::start_session(sid.clone(), profile.clone(), 80, 24).expect("start initial session");
    for _ in 0..80 {
        if count_connected(&sid) >= 1 {
            break;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    assert_eq!(count_connected(&sid), 1, "initial session should connect");

    // 2. Reconnect directly with the same session_id while still connected
    ssh::start_session(sid.clone(), profile, 100, 30).expect("reconnect same session_id");
    for _ in 0..80 {
        if count_connected(&sid) >= 2 {
            break;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    assert_eq!(
        count_connected(&sid),
        2,
        "reconnected session should connect"
    );

    // Allow the superseded session's async teardown to finish completely
    std::thread::sleep(Duration::from_millis(350));
    assert_eq!(
        count_disconnected(&sid),
        0,
        "superseded session must not emit a stale Disconnected event for the reconnected session_id"
    );

    // 3. New session must still be registered and responsive
    ssh::write_to_session(&sid, b"RECONNECT_OK\n").expect("write to reconnected session");
    let mut saw_echo = false;
    for _ in 0..60 {
        let out = String::from_utf8_lossy(
            &CAPTURED_OUTPUT
                .get_or_init(|| Mutex::new(Vec::new()))
                .lock()
                .unwrap(),
        )
        .to_string();
        if out.contains("ECHO:RECONNECT_OK") {
            saw_echo = true;
            break;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    assert!(
        saw_echo,
        "reconnected session should stay live and echo writes"
    );

    // 4. Explicit disconnect on the active generation still emits Disconnected cleanly
    ssh::disconnect_session(&sid).expect("explicit disconnect");
    for _ in 0..60 {
        if count_disconnected(&sid) >= 1 {
            break;
        }
        std::thread::sleep(Duration::from_millis(25));
    }
    assert_eq!(
        count_disconnected(&sid),
        1,
        "explicit disconnect should emit Disconnected"
    );
}
