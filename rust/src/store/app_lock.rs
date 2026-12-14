use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use pbkdf2::pbkdf2_hmac;
use rand::RngCore;
use sha2::Sha256;

use crate::models::AppLockConfig;

use super::{atomic_write_json, vault, HostVault};

const APP_LOCK_PBKDF2_ROUNDS: u32 = 200_000;

fn derive_passcode_hash(passcode: &str, salt: &[u8]) -> [u8; 32] {
    let mut out = [0u8; 32];
    pbkdf2_hmac::<Sha256>(passcode.as_bytes(), salt, APP_LOCK_PBKDF2_ROUNDS, &mut out);
    out
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn verify_passcode_against_config(cfg: &AppLockConfig, passcode: &str) -> bool {
    if cfg.salt_b64.is_empty() || cfg.hash_b64.is_empty() || passcode.is_empty() {
        return false;
    }
    let Ok(salt) = B64.decode(cfg.salt_b64.as_bytes()) else {
        return false;
    };
    let Ok(expected) = B64.decode(cfg.hash_b64.as_bytes()) else {
        return false;
    };
    let actual = derive_passcode_hash(passcode, &salt);
    constant_time_eq(&actual, &expected)
}

pub fn get_app_lock_config_redacted() -> Result<AppLockConfig, String> {
    let guard = vault()
        .read()
        .map_err(|_| "应用锁配置读锁异常".to_string())?;
    Ok(guard.app_lock.redacted_for_ui())
}

pub fn set_app_lock_passcode(
    passcode: &str,
    biometrics_enabled: bool,
    lock_on_startup: bool,
    auto_lock_minutes: i32,
) -> Result<AppLockConfig, String> {
    if passcode.chars().count() < 4 {
        return Err("应用锁密码至少需要 4 位字符".to_string());
    }
    let mut salt = [0u8; 16];
    rand::thread_rng().fill_bytes(&mut salt);
    let hash = derive_passcode_hash(passcode, &salt);

    let mut guard = vault()
        .write()
        .map_err(|_| "应用锁配置写锁异常".to_string())?;
    guard.app_lock = AppLockConfig {
        enabled: true,
        biometrics_enabled,
        lock_on_startup,
        auto_lock_minutes,
        has_passcode: true,
        salt_b64: B64.encode(salt),
        hash_b64: B64.encode(hash),
    };
    persist_app_lock_locked(&guard)?;
    Ok(guard.app_lock.redacted_for_ui())
}

pub fn verify_app_lock_passcode(passcode: &str) -> Result<bool, String> {
    let guard = vault()
        .read()
        .map_err(|_| "应用锁配置读锁异常".to_string())?;
    Ok(verify_passcode_against_config(&guard.app_lock, passcode))
}

pub fn update_app_lock_settings(
    biometrics_enabled: bool,
    lock_on_startup: bool,
    auto_lock_minutes: i32,
) -> Result<AppLockConfig, String> {
    let mut guard = vault()
        .write()
        .map_err(|_| "应用锁配置写锁异常".to_string())?;
    if !guard.app_lock.enabled || guard.app_lock.hash_b64.is_empty() {
        return Err("尚未开启应用锁".to_string());
    }
    guard.app_lock.biometrics_enabled = biometrics_enabled;
    guard.app_lock.lock_on_startup = lock_on_startup;
    guard.app_lock.auto_lock_minutes = auto_lock_minutes;
    persist_app_lock_locked(&guard)?;
    Ok(guard.app_lock.redacted_for_ui())
}

pub fn disable_app_lock(
    current_passcode: &str,
    bypass_verified: bool,
) -> Result<AppLockConfig, String> {
    let mut guard = vault()
        .write()
        .map_err(|_| "应用锁配置写锁异常".to_string())?;
    if guard.app_lock.enabled && !bypass_verified {
        if !verify_passcode_against_config(&guard.app_lock, current_passcode) {
            return Err("当前应用密码不正确".to_string());
        }
    }
    guard.app_lock = AppLockConfig::default();
    persist_app_lock_locked(&guard)?;
    Ok(guard.app_lock.redacted_for_ui())
}

pub(super) fn persist_app_lock_locked(vault: &HostVault) -> Result<(), String> {
    if let Some(ref path) = vault.app_lock_path {
        atomic_write_json(path, &vault.app_lock)?;
    }
    Ok(())
}
