use crate::models::KnownHostEntry;

use super::{atomic_write_json, now_ms, vault, HostVault};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum KnownHostCheck {
    Trusted,
    Unknown,
    Mismatch { previous_fingerprint: String },
}

pub fn format_host_port_key(host: &str, port: u16) -> String {
    let h = host.trim().to_ascii_lowercase();
    if port == 22 {
        h
    } else {
        format!("[{h}]:{port}")
    }
}

pub fn check_known_host(host: &str, port: u16, fingerprint: &str) -> KnownHostCheck {
    let key = format_host_port_key(host, port);
    let Ok(guard) = vault().read() else {
        return KnownHostCheck::Unknown;
    };
    match guard.known_hosts.get(&key) {
        None => KnownHostCheck::Unknown,
        Some(entry) if entry.fingerprint == fingerprint => KnownHostCheck::Trusted,
        Some(entry) => KnownHostCheck::Mismatch {
            previous_fingerprint: entry.fingerprint.clone(),
        },
    }
}

pub fn trust_known_host(
    host: &str,
    port: u16,
    algorithm: &str,
    fingerprint: &str,
    public_key_base64: &str,
) -> Result<KnownHostEntry, String> {
    let host_key = format_host_port_key(host, port);
    let entry = KnownHostEntry {
        host_key: host_key.clone(),
        host: host.trim().to_string(),
        port,
        algorithm: algorithm.to_string(),
        fingerprint: fingerprint.to_string(),
        public_key_base64: public_key_base64.to_string(),
        trusted_at_ms: now_ms(),
    };

    let mut guard = vault()
        .write()
        .map_err(|_| "known_hosts 锁异常".to_string())?;
    let previous = guard.known_hosts.insert(host_key.clone(), entry.clone());
    if let Err(error) = persist_known_hosts_locked(&guard) {
        if let Some(old) = previous {
            guard.known_hosts.insert(host_key, old);
        } else {
            guard.known_hosts.remove(&host_key);
        }
        return Err(error);
    }
    Ok(entry)
}

pub fn list_known_hosts() -> Result<Vec<KnownHostEntry>, String> {
    let guard = vault()
        .read()
        .map_err(|_| "known_hosts 锁异常".to_string())?;
    let mut entries: Vec<KnownHostEntry> = guard.known_hosts.values().cloned().collect();
    entries.sort_by(|a, b| b.trusted_at_ms.cmp(&a.trusted_at_ms));
    Ok(entries)
}

pub fn delete_known_host(host_key: &str) -> Result<bool, String> {
    let mut guard = vault()
        .write()
        .map_err(|_| "known_hosts 锁异常".to_string())?;
    let removed = guard.known_hosts.remove(host_key).is_some();
    if removed {
        persist_known_hosts_locked(&guard)?;
    }
    Ok(removed)
}

pub(super) fn persist_known_hosts_locked(vault: &HostVault) -> Result<(), String> {
    if let Some(ref path) = vault.known_hosts_path {
        atomic_write_json(path, &vault.known_hosts)?;
    }
    Ok(())
}
