use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::models::{HostProfile, SnippetItem, WebDavConfig};

use super::{
    atomic_write_json, persist_hosts_locked, persist_snippet_tombstones_locked,
    persist_snippets_locked, persist_tombstones_locked, seal_webdav_for_disk, sorted_hosts,
    sorted_snippets, vault, HostVault,
};

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct SyncSnapshot {
    pub hosts: Vec<HostProfile>,
    #[serde(default)]
    pub deleted_tombstones: HashMap<String, i64>,
    #[serde(default)]
    pub snippets: Vec<SnippetItem>,
    #[serde(default)]
    pub deleted_snippet_tombstones: HashMap<String, i64>,
}

pub fn get_webdav_config() -> Result<WebDavConfig, String> {
    let guard = vault().read().map_err(|_| "主机配置锁异常".to_string())?;
    Ok(guard.webdav_config.clone())
}

pub fn get_webdav_config_redacted() -> Result<WebDavConfig, String> {
    Ok(get_webdav_config()?.redacted_for_ui())
}

fn fill_webdav_credentials(config: &mut WebDavConfig, saved: &WebDavConfig) {
    let (Ok(new), Ok(old)) = (
        reqwest::Url::parse(config.url.trim()),
        reqwest::Url::parse(saved.url.trim()),
    ) else {
        return;
    };
    if new.origin() != old.origin() || config.username.trim() != saved.username.trim() {
        return;
    }
    if config.password.is_empty() {
        config.password = saved.password.clone();
    }
    if config.encryption_password.is_empty() && !config.clear_encryption_password {
        config.encryption_password = saved.encryption_password.clone();
    }
}

pub fn hydrate_webdav_secrets(config: &mut WebDavConfig) {
    let Ok(guard) = vault().read() else {
        return;
    };
    fill_webdav_credentials(config, &guard.webdav_config);
}

pub fn save_webdav_config(mut config: WebDavConfig) -> Result<WebDavConfig, String> {
    config.url = config.url.trim().to_string();
    config.username = config.username.trim().to_string();
    if config.remote_path.trim().is_empty() {
        config.remote_path = "NexusSSH/hosts_sync.json".to_string();
    } else {
        config.remote_path = config.remote_path.trim().to_string();
    }
    if !config.url.is_empty() {
        config.validate()?;
    }

    let mut guard = vault().write().map_err(|_| "主机配置锁异常".to_string())?;
    fill_webdav_credentials(&mut config, &guard.webdav_config);
    if !config.url.is_empty()
        && config.password.is_empty()
        && !guard.webdav_config.password.is_empty()
    {
        return Err("WebDAV 服务或账号已更改，请重新输入密码".into());
    }
    config.sync_secret_flags();
    if config.last_sync_ms.is_none() {
        config.last_sync_ms = guard.webdav_config.last_sync_ms;
        config.last_sync_message = guard.webdav_config.last_sync_message.clone();
    }
    guard.webdav_config = config.clone();
    persist_webdav_locked(&guard)?;
    Ok(config)
}

pub fn record_webdav_sync_status(synced_at_ms: i64, message: String) {
    if let Ok(mut guard) = vault().write() {
        guard.webdav_config.last_sync_ms = Some(synced_at_ms);
        guard.webdav_config.last_sync_message = Some(message);
        let _ = persist_webdav_locked(&guard);
    }
}

fn snapshot_from_vault(vault: &HostVault) -> SyncSnapshot {
    SyncSnapshot {
        hosts: vault.hosts.clone(),
        deleted_tombstones: vault.deleted_tombstones.clone(),
        snippets: vault.snippets.clone(),
        deleted_snippet_tombstones: vault.deleted_snippet_tombstones.clone(),
    }
}

pub fn export_local_snapshot() -> Result<SyncSnapshot, String> {
    let guard = vault().read().map_err(|_| "主机配置锁异常".to_string())?;
    Ok(snapshot_from_vault(&guard))
}

pub fn replace_with_snapshot(
    snapshot: SyncSnapshot,
) -> Result<(Vec<HostProfile>, Vec<SnippetItem>), String> {
    let mut guard = vault().write().map_err(|_| "主机配置锁异常".to_string())?;
    // Only retain paths established on this device for the very same identity and key.
    let mut hosts = snapshot.hosts;
    for host in &mut hosts {
        host.private_key_path.clear();
        if let Some(old) = guard.hosts.iter().find(|old| {
            old.id == host.id
                && old.host == host.host
                && old.port == host.port
                && old.username == host.username
                && old.auth_method == host.auth_method
                && old.private_key == host.private_key
        }) {
            host.private_key_path.clone_from(&old.private_key_path);
        }
    }
    guard.hosts = hosts;
    guard
        .hosts
        .iter_mut()
        .for_each(HostProfile::sync_secret_flags);
    guard.deleted_tombstones = snapshot.deleted_tombstones;
    if !snapshot.snippets.is_empty() || !snapshot.deleted_snippet_tombstones.is_empty() {
        guard.snippets = snapshot.snippets;
        guard.deleted_snippet_tombstones = snapshot.deleted_snippet_tombstones;
    }
    persist_hosts_locked(&guard)?;
    persist_tombstones_locked(&guard)?;
    persist_snippets_locked(&guard)?;
    persist_snippet_tombstones_locked(&guard)?;
    Ok((sorted_hosts(&guard.hosts), sorted_snippets(&guard.snippets)))
}

/// Distinct host IDs remain distinct because ProxyJump and saved workspaces reference them.
pub(crate) fn merged_snapshot(local: SyncSnapshot, remote: SyncSnapshot) -> SyncSnapshot {
    // 1. Merge host tombstones
    let mut merged_tombstones = local.deleted_tombstones;
    for (id, del_ts) in remote.deleted_tombstones {
        let entry = merged_tombstones.entry(id).or_insert(0);
        if del_ts > *entry {
            *entry = del_ts;
        }
    }

    // 2. Merge hosts by ID
    let mut by_id: HashMap<String, HostProfile> = HashMap::new();
    for mut h in local.hosts.into_iter().chain(remote.hosts) {
        if h.id.trim().is_empty() {
            continue;
        }
        h.sync_secret_flags();
        let effective_updated = h.updated_at_ms.max(h.created_at_ms);
        if let Some(&del_ts) = merged_tombstones.get(&h.id) {
            if del_ts >= effective_updated {
                continue;
            }
        }
        match by_id.get(&h.id) {
            None => {
                by_id.insert(h.id.clone(), h);
            }
            Some(existing) => {
                let existing_ts = existing.updated_at_ms.max(existing.created_at_ms);
                if effective_updated > existing_ts {
                    let mut winner = h;
                    if winner.last_connected_ms.is_none() {
                        winner.last_connected_ms = existing.last_connected_ms;
                    }
                    by_id.insert(winner.id.clone(), winner);
                }
            }
        }
    }

    // 3. Merge snippets and their deletion records by ID
    let mut merged_snip_tombstones = local.deleted_snippet_tombstones;
    for (id, del_ts) in remote.deleted_snippet_tombstones {
        let entry = merged_snip_tombstones.entry(id).or_insert(0);
        if del_ts > *entry {
            *entry = del_ts;
        }
    }

    let mut snip_by_id: HashMap<String, SnippetItem> = HashMap::new();
    for s in local.snippets.into_iter().chain(remote.snippets) {
        if s.id.trim().is_empty() {
            continue;
        }
        let effective_updated = s.updated_at_ms.max(s.created_at_ms);
        if let Some(&del_ts) = merged_snip_tombstones.get(&s.id) {
            if del_ts >= effective_updated {
                continue;
            }
        }
        match snip_by_id.get(&s.id) {
            None => {
                snip_by_id.insert(s.id.clone(), s);
            }
            Some(existing) => {
                let existing_ts = existing.updated_at_ms.max(existing.created_at_ms);
                if effective_updated > existing_ts {
                    snip_by_id.insert(s.id.clone(), s);
                }
            }
        }
    }

    SyncSnapshot {
        hosts: by_id.into_values().collect(),
        deleted_tombstones: merged_tombstones,
        snippets: snip_by_id.into_values().collect(),
        deleted_snippet_tombstones: merged_snip_tombstones,
    }
}

pub fn merge_with_remote_snapshot(
    remote: SyncSnapshot,
) -> Result<(Vec<HostProfile>, Vec<SnippetItem>), String> {
    let mut guard = vault().write().map_err(|_| "主机配置锁异常".to_string())?;
    let merged = merged_snapshot(snapshot_from_vault(&guard), remote);
    guard.hosts = merged.hosts;
    guard.deleted_tombstones = merged.deleted_tombstones;
    guard.snippets = merged.snippets;
    guard.deleted_snippet_tombstones = merged.deleted_snippet_tombstones;

    persist_hosts_locked(&guard)?;
    persist_tombstones_locked(&guard)?;
    persist_snippets_locked(&guard)?;
    persist_snippet_tombstones_locked(&guard)?;
    Ok((sorted_hosts(&guard.hosts), sorted_snippets(&guard.snippets)))
}

pub(super) fn persist_webdav_locked(vault: &HostVault) -> Result<(), String> {
    if let Some(ref path) = vault.webdav_path {
        let key = vault.key.as_ref().ok_or("本地安全密钥未加载")?;
        let sealed_cfg = seal_webdav_for_disk(key, vault.webdav_config.clone())?;
        atomic_write_json(path, &sealed_cfg)?;
    }
    Ok(())
}
