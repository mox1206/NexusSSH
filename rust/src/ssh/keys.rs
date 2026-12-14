use russh::keys::{self, decode_secret_key, HashAlg};

use crate::models::{DiscoveredSshKey, KeyInspectionResult};

pub fn inspect_private_key(
    pem_content: &str,
    file_path: &str,
    passphrase: &str,
) -> KeyInspectionResult {
    let raw = if !file_path.trim().is_empty() {
        match std::fs::read_to_string(file_path.trim()) {
            Ok(s) => s,
            Err(e) => {
                if !pem_content.trim().is_empty() {
                    pem_content.to_string()
                } else {
                    return KeyInspectionResult {
                        valid: false,
                        encrypted: false,
                        algorithm: None,
                        fingerprint: None,
                        message: format!("无法读取密钥文件: {e}"),
                    };
                }
            }
        }
    } else {
        pem_content.to_string()
    };

    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return KeyInspectionResult {
            valid: false,
            encrypted: false,
            algorithm: None,
            fingerprint: None,
            message: "密钥内容为空".to_string(),
        };
    }

    if trimmed.starts_with("ssh-") || trimmed.starts_with("ecdsa-") {
        return KeyInspectionResult {
            valid: false,
            encrypted: false,
            algorithm: None,
            fingerprint: None,
            message: "检测到这是公钥文件 (.pub)，请选择对应的私钥文件".to_string(),
        };
    }

    let pass_opt = if passphrase.is_empty() {
        None
    } else {
        Some(passphrase)
    };

    match decode_secret_key(trimmed, pass_opt) {
        Ok(key) => {
            let alg = key.algorithm().to_string();
            let fp = key.public_key().fingerprint(HashAlg::Sha256).to_string();
            KeyInspectionResult {
                valid: true,
                encrypted: !passphrase.is_empty() || trimmed.contains("ENCRYPTED"),
                algorithm: Some(alg.clone()),
                fingerprint: Some(fp.clone()),
                message: format!("{alg} · {fp}"),
            }
        }
        Err(err) => {
            let is_encrypted_err = matches!(
                err,
                keys::Error::KeyIsEncrypted | keys::Error::SshKey(keys::ssh_key::Error::Encrypted)
            ) || (passphrase.is_empty() && trimmed.contains("ENCRYPTED"));

            if is_encrypted_err {
                let msg = if passphrase.is_empty() {
                    "该私钥受口令保护，请在下方输入口令".to_string()
                } else {
                    "私钥口令不正确，请重新输入".to_string()
                };
                KeyInspectionResult {
                    valid: false,
                    encrypted: true,
                    algorithm: None,
                    fingerprint: None,
                    message: msg,
                }
            } else {
                KeyInspectionResult {
                    valid: false,
                    encrypted: false,
                    algorithm: None,
                    fingerprint: None,
                    message: format!("无法识别的私钥格式: {err}"),
                }
            }
        }
    }
}

pub fn discover_local_ssh_keys() -> Vec<DiscoveredSshKey> {
    let home = std::env::var_os("USERPROFILE")
        .or_else(|| std::env::var_os("HOME"))
        .map(std::path::PathBuf::from);
    let Some(ssh_dir) = home.map(|h| h.join(".ssh")) else {
        return Vec::new();
    };
    if !ssh_dir.is_dir() {
        return Vec::new();
    }

    let Ok(entries) = std::fs::read_dir(&ssh_dir) else {
        return Vec::new();
    };

    let mut found = Vec::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if !path.is_file() {
            continue;
        }
        let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        let lower = name.to_ascii_lowercase();
        if lower.ends_with(".pub")
            || lower.starts_with("known_hosts")
            || lower.starts_with("authorized_keys")
            || lower.starts_with("config")
            || lower.ends_with(".bak")
            || lower.ends_with(".old")
        {
            continue;
        }

        let Ok(meta) = entry.metadata() else {
            continue;
        };
        if meta.len() == 0 || meta.len() > 65536 {
            continue;
        }

        let Ok(content) = std::fs::read_to_string(&path) else {
            continue;
        };
        let trimmed = content.trim_start();
        if !trimmed.starts_with("-----BEGIN ") {
            continue;
        }

        let probe = inspect_private_key(trimmed, "", "");
        if probe.valid || probe.encrypted {
            found.push(DiscoveredSshKey {
                name: name.to_string(),
                path: path.to_string_lossy().to_string(),
                encrypted: probe.encrypted,
            });
        }
    }

    found.sort_by(|a, b| a.name.cmp(&b.name));
    found
}
