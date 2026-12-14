use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use russh::client::{self, KeyboardInteractiveAuthResponse};
use russh::keys::{decode_secret_key, HashAlg, PrivateKeyWithHashAlg};
use tokio::sync::oneshot;
use uuid::Uuid;

use crate::models::{AuthMethod, HostProfile, SessionStatusEvent};

use super::{emit_output, emit_status, interactive_tofu_enabled, ClientHandler};

pub type AuthReplies = Option<Vec<String>>;
type PendingAuth = Mutex<HashMap<String, oneshot::Sender<AuthReplies>>>;

fn pending_auth() -> &'static PendingAuth {
    static REQUESTS: OnceLock<PendingAuth> = OnceLock::new();
    REQUESTS.get_or_init(|| Mutex::new(HashMap::new()))
}

// Also runs when the connect future is dropped by disconnect or reconnect.
struct AuthRequest(String);
impl Drop for AuthRequest {
    fn drop(&mut self) {
        if let Ok(mut requests) = pending_auth().lock() {
            requests.remove(&self.0);
        }
    }
}

pub fn answer_auth_request(id: &str, replies: AuthReplies) -> bool {
    pending_auth()
        .lock()
        .ok()
        .and_then(|mut requests| requests.remove(id))
        .is_some_and(|tx| tx.send(replies).is_ok())
}

fn password_only(prompts: &[client::Prompt], username: &str) -> bool {
    let [p] = prompts else { return false };
    if p.echo {
        return false;
    }
    let normalized = p
        .prompt
        .trim()
        .trim_end_matches([':', '：'])
        .trim()
        .to_ascii_lowercase();
    if matches!(normalized.as_str(), "password" | "密码" | "登录密码") {
        return true;
    }
    if let Some(prefix) = normalized.strip_suffix("'s password") {
        let user = username.trim().to_ascii_lowercase();
        return !user.is_empty() && (prefix == user || prefix.starts_with(&format!("{user}@")));
    }
    false
}

async fn keyboard_auth(
    handle: &mut client::Handle<ClientHandler>,
    profile: &HostProfile,
    session_id: Option<&str>,
    allow_password: bool,
) -> Result<String, String> {
    let mut reply = handle
        .authenticate_keyboard_interactive_start(&profile.username, None::<String>)
        .await
        .map_err(|_| "服务器未接受交互认证")?;
    for round in 0..=8 {
        match reply {
            KeyboardInteractiveAuthResponse::Success => return Ok("keyboard-interactive".into()),
            KeyboardInteractiveAuthResponse::Failure { .. } => break,
            KeyboardInteractiveAuthResponse::InfoRequest {
                instructions,
                prompts,
                ..
            } => {
                if round == 8 || prompts.len() > 12 {
                    return Err("SSH 交互认证请求超出限制".into());
                }
                let answers = if prompts.is_empty() {
                    if let Some(sid) = session_id {
                        let normalized = instructions.replace("\r\n", "\n");
                        let message: String = normalized
                            .chars()
                            .filter(|c| !c.is_control() || *c == '\n' || *c == '\t')
                            .take(2048)
                            .collect();
                        if !message.trim().is_empty() {
                            let crlf = message.replace('\n', "\r\n");
                            emit_output(sid, format!("{crlf}\r\n").as_bytes());
                        }
                    }
                    Vec::new()
                } else if round == 0
                    && allow_password
                    && !profile.password.is_empty()
                    && instructions.trim().is_empty()
                    && password_only(&prompts, &profile.username)
                {
                    vec![profile.password.clone()]
                } else {
                    let sid = session_id
                        .filter(|_| interactive_tofu_enabled())
                        .ok_or("需要交互认证，请使用「保存并连接」完成验证")?;
                    let request = AuthRequest(Uuid::new_v4().to_string());
                    let (tx, rx) = oneshot::channel();
                    pending_auth()
                        .lock()
                        .map_err(|_| "认证队列不可用")?
                        .insert(request.0.clone(), tx);
                    let count = prompts.len();
                    emit_status(SessionStatusEvent::AuthPrompt {
                        session_id: sid.into(),
                        request_id: request.0.clone(),
                        target: format!("{}@{}:{}", profile.username, profile.host, profile.port),
                        instructions: instructions.chars().take(2048).collect(),
                        prompts: prompts
                            .into_iter()
                            .map(|p| (p.prompt.chars().take(512).collect(), p.echo))
                            .collect(),
                    });
                    tokio::time::timeout(Duration::from_secs(120), rx)
                        .await
                        .map_err(|_| "交互认证超时")?
                        .ok()
                        .flatten()
                        .filter(|a| a.len() == count)
                        .ok_or("交互认证已取消")?
                };
                reply = handle
                    .authenticate_keyboard_interactive_respond(answers)
                    .await
                    .map_err(|_| "交互认证失败")?;
            }
        }
    }
    Err("SSH 认证被服务器拒绝".into())
}

pub(super) async fn authenticate_session(
    handle: &mut client::Handle<ClientHandler>,
    profile: &HostProfile,
    session_id: Option<&str>,
) -> Result<String, String> {
    // Follow OpenSSH (RFC 4252 §5.2): always probe SSH `none` auth first.
    // Tailscale SSH (`NoClientAuth`) and ZeroTrust gateways accept `none`
    // immediately (and may display a browser check URL via banner or session).
    match handle.authenticate_none(&profile.username).await {
        Ok(result) if result.success() => return Ok("none".to_string()),
        Ok(_) => {}
        Err(e) => {
            if profile.auth_method == AuthMethod::None {
                return Err(format!("免密认证失败: {e}"));
            }
        }
    }

    if handle.is_closed() {
        return Err(match profile.auth_method {
            AuthMethod::None => "免密认证被服务器拒绝或连接已关闭".to_string(),
            AuthMethod::Password => "认证被服务器关闭：请检查用户名或服务端认证方式".to_string(),
            AuthMethod::PrivateKey => {
                "服务器在认证阶段关闭了连接（请确认服务端允许公钥认证）".to_string()
            }
        });
    }

    match profile.auth_method {
        AuthMethod::None => keyboard_auth(handle, profile, session_id, false).await,
        AuthMethod::Password => {
            let result = handle
                .authenticate_password(&profile.username, &profile.password)
                .await
                .map_err(|e| format!("密码认证请求失败: {e}"))?;
            if result.success() {
                return Ok("password".into());
            }
            let partial = matches!(
                result,
                client::AuthResult::Failure {
                    partial_success: true,
                    ..
                }
            );
            if handle.is_closed() {
                return Err("认证被拒绝：用户名或密码错误".into());
            }
            keyboard_auth(handle, profile, session_id, !partial).await
        }
        AuthMethod::PrivateKey => {
            let pem_text = profile.resolve_private_key_pem()?;
            let passphrase = if profile.passphrase.is_empty() {
                None
            } else {
                Some(profile.passphrase.as_str())
            };
            let key = decode_secret_key(pem_text.trim(), passphrase)
                .map_err(|e| format!("私钥解析失败（请检查文件格式或密钥口令）: {e}"))?;
            let key_arc = Arc::new(key);

            let candidates: Vec<Option<HashAlg>> = if key_arc.algorithm().is_rsa() {
                vec![Some(HashAlg::Sha512), Some(HashAlg::Sha256), None]
            } else {
                vec![None]
            };

            for hash_alg in candidates {
                if handle.is_closed() {
                    break;
                }
                let key_with_alg = PrivateKeyWithHashAlg::new(Arc::clone(&key_arc), hash_alg);
                match handle
                    .authenticate_publickey(&profile.username, key_with_alg)
                    .await
                {
                    Ok(result) if result.success() => {
                        let alg_label = key_arc.algorithm().to_string();
                        return Ok(format!("publickey ({alg_label})"));
                    }
                    Ok(client::AuthResult::Failure {
                        partial_success: true,
                        ..
                    }) => {
                        return keyboard_auth(handle, profile, session_id, false).await;
                    }
                    Ok(_) => continue,
                    Err(e) => return Err(format!("公钥认证异常: {e}")),
                }
            }

            Err("私钥认证被服务器拒绝（请确认公钥已写入 ~/.ssh/authorized_keys）".to_string())
        }
    }
}

#[test]
fn only_unambiguous_hidden_password_can_use_saved_secret() {
    let prompt = |label: &str, echo| client::Prompt {
        prompt: label.into(),
        echo,
    };
    assert!(password_only(&[prompt("Password: ", false)], "alice"));
    assert!(password_only(
        &[prompt("alice@10.0.0.1's password: ", false)],
        "alice"
    ));
    assert!(!password_only(
        &[prompt("root@10.0.0.1's password: ", false)],
        "alice"
    ));
    assert!(!password_only(&[prompt("Password:", true)], "alice"));
    assert!(!password_only(&[prompt("New password:", false)], "alice"));
    assert!(!password_only(
        &[prompt("Verification code:", false)],
        "alice"
    ));
    assert!(!password_only(
        &[prompt("Password:", false), prompt("OTP:", false)],
        "alice"
    ));
}
