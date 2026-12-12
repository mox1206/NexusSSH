use std::fs::{self, OpenOptions};
use std::io::{ErrorKind, Write};
use std::path::Path;

use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use rand::RngCore;
use zeroize::Zeroizing;

const ENC_PREFIX: &str = "enc:v1:";

pub(crate) struct VaultKey(Zeroizing<[u8; 32]>);

pub(crate) fn is_sealed(value: &str) -> bool {
    value.starts_with(ENC_PREFIX)
}

impl VaultKey {
    /// The wrapping key lives in Keychain, Android Keystore or Secret Service.
    /// Never write a new unwrapped master key to disk during migration.
    pub(crate) fn load_wrapped(
        dir: &Path,
        encrypted: bool,
        wrapping: &[u8; 32],
    ) -> Result<Self, String> {
        let path = dir.join(".vault_master_v1.bin");
        let wrapper = Self(Zeroizing::new(*wrapping));
        let original = fs::read(&path);
        let key = match &original {
            Ok(blob) if blob.starts_with(ENC_PREFIX.as_bytes()) => {
                let s = std::str::from_utf8(&blob).map_err(|_| "主密钥文件损坏")?;
                let clear = Zeroizing::new(wrapper.open(s)?);
                let mut bytes = Zeroizing::new([0u8; 32]);
                if B64
                    .decode_slice(clear.as_bytes(), &mut bytes[..])
                    .map_err(|_| "主密钥文件损坏")?
                    != 32
                {
                    return Err("主密钥长度无效".into());
                }
                return Ok(Self(bytes));
            }
            Ok(blob) => Zeroizing::new(unprotect_key_blob(blob)?),
            Err(e) if e.kind() == ErrorKind::NotFound && !encrypted => {
                let mut bytes = Zeroizing::new([0u8; 32]);
                rand::thread_rng().fill_bytes(&mut *bytes);
                bytes
            }
            Err(_) => return Err("主密钥不可读，已保留凭据文件".into()),
        };
        let sealed = wrapper.seal(&Zeroizing::new(B64.encode(&*key)))?;
        // A second concurrent initialization must not replace a different master.
        let temp = dir.join(".vault_master_migration.tmp");
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&temp)
            .map_err(|e| format!("安全密钥正在迁移，无法写入: {e}"))?;
        let unchanged = match (&original, fs::read(&path)) {
            (Ok(a), Ok(b)) => a == &b,
            (Err(a), Err(b)) => a.kind() == ErrorKind::NotFound && b.kind() == ErrorKind::NotFound,
            _ => false,
        };
        if !unchanged {
            drop(file);
            let _ = fs::remove_file(&temp);
            return Err("安全密钥已由其他实例更新，请重新启动".into());
        }
        let result = file
            .write_all(sealed.as_bytes())
            .and_then(|_| file.sync_all());
        drop(file);
        let result = result.and_then(|_| fs::rename(&temp, path));
        if let Err(error) = result {
            let _ = fs::remove_file(temp);
            return Err(format!("无法升级安全密钥: {error}"));
        }
        Ok(Self(key))
    }

    pub(crate) fn load(data_dir: &Path, has_encrypted_data: bool) -> Result<Self, String> {
        let key_file = data_dir.join(".vault_master_v1.bin");
        match fs::read(&key_file) {
            Ok(blob) => unprotect_key_blob(&blob)
                .map(|key| Self(Zeroizing::new(key)))
                .map_err(|e| format!("无法解封本地安全密钥，已保留原始凭据文件: {e}")),
            Err(e) if e.kind() == ErrorKind::NotFound && !has_encrypted_data => {
                Self::create(&key_file)
            }
            Err(e) => Err(format!("无法读取本地安全密钥，已保留原始凭据文件: {e}")),
        }
    }

    fn create(key_file: &Path) -> Result<Self, String> {
        let mut raw_key = Zeroizing::new([0u8; 32]);
        rand::thread_rng().fill_bytes(&mut *raw_key);
        let sealed = protect_key_blob(&raw_key)?;
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options
            .open(key_file)
            .map_err(|e| format!("创建本地安全密钥失败: {e}"))?;
        if let Err(e) = file.write_all(&sealed).and_then(|_| file.sync_all()) {
            drop(file);
            let _ = fs::remove_file(key_file);
            return Err(format!("保存本地安全密钥失败: {e}"));
        }
        Ok(Self(raw_key))
    }

    pub(crate) fn seal(&self, plain: &str) -> Result<String, String> {
        if plain.is_empty() {
            return Ok(String::new());
        }
        let cipher = Aes256Gcm::new((&*self.0).into());
        let mut nonce = [0u8; 12];
        rand::thread_rng().fill_bytes(&mut nonce);
        let ciphertext = cipher
            .encrypt(Nonce::from_slice(&nonce), plain.as_bytes())
            .map_err(|_| "本地凭据加密失败".to_string())?;
        Ok(format!(
            "{ENC_PREFIX}{}:{}",
            B64.encode(nonce),
            B64.encode(ciphertext)
        ))
    }

    pub(crate) fn open(&self, stored: &str) -> Result<String, String> {
        let Some(rest) = stored.strip_prefix(ENC_PREFIX) else {
            return Ok(stored.to_string());
        };
        let invalid = || "无法解密本地凭据，请恢复原始主密钥和凭据文件".to_string();
        let (nonce_b64, ct_b64) = rest.split_once(':').ok_or_else(invalid)?;
        let nonce = B64.decode(nonce_b64).map_err(|_| invalid())?;
        let ciphertext = B64.decode(ct_b64).map_err(|_| invalid())?;
        if nonce.len() != 12 {
            return Err(invalid());
        }
        let cipher = Aes256Gcm::new((&*self.0).into());
        let plaintext = cipher
            .decrypt(Nonce::from_slice(&nonce), ciphertext.as_slice())
            .map_err(|_| invalid())?;
        String::from_utf8(plaintext).map_err(|_| invalid())
    }
}

#[cfg(windows)]
fn protect_key_blob(raw_key: &[u8; 32]) -> Result<Vec<u8>, String> {
    use std::ptr;
    use windows_sys::Win32::Foundation::LocalFree;
    use windows_sys::Win32::Security::Cryptography::{
        CryptProtectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    unsafe {
        let in_blob = CRYPT_INTEGER_BLOB {
            cbData: raw_key.len() as u32,
            pbData: raw_key.as_ptr() as *mut u8,
        };
        let mut out_blob = CRYPT_INTEGER_BLOB {
            cbData: 0,
            pbData: ptr::null_mut(),
        };

        let ok = CryptProtectData(
            &in_blob,
            ptr::null(),
            ptr::null(),
            ptr::null_mut(),
            ptr::null(),
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut out_blob,
        );
        if ok == 0 || out_blob.pbData.is_null() {
            return Err("Windows DPAPI 加密主密钥失败".to_string());
        }
        let result = std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize).to_vec();
        LocalFree(out_blob.pbData as _);
        Ok(result)
    }
}

#[cfg(windows)]
fn unprotect_key_blob(blob: &[u8]) -> Result<[u8; 32], String> {
    use std::ptr;
    use windows_sys::Win32::Foundation::LocalFree;
    use windows_sys::Win32::Security::Cryptography::{
        CryptUnprotectData, CRYPTPROTECT_UI_FORBIDDEN, CRYPT_INTEGER_BLOB,
    };

    unsafe {
        let in_blob = CRYPT_INTEGER_BLOB {
            cbData: blob.len() as u32,
            pbData: blob.as_ptr() as *mut u8,
        };
        let mut out_blob = CRYPT_INTEGER_BLOB {
            cbData: 0,
            pbData: ptr::null_mut(),
        };

        let ok = CryptUnprotectData(
            &in_blob,
            ptr::null_mut(),
            ptr::null(),
            ptr::null_mut(),
            ptr::null(),
            CRYPTPROTECT_UI_FORBIDDEN,
            &mut out_blob,
        );
        if ok == 0 || out_blob.pbData.is_null() {
            return Err("Windows DPAPI 解密主密钥失败".to_string());
        }
        let slice = std::slice::from_raw_parts(out_blob.pbData, out_blob.cbData as usize);
        if slice.len() != 32 {
            LocalFree(out_blob.pbData as _);
            return Err("主密钥长度不匹配".to_string());
        }
        let mut arr = [0u8; 32];
        arr.copy_from_slice(slice);
        LocalFree(out_blob.pbData as _);
        Ok(arr)
    }
}

#[cfg(not(windows))]
fn protect_key_blob(raw_key: &[u8; 32]) -> Result<Vec<u8>, String> {
    let mut obf = *raw_key;
    for (i, b) in obf.iter_mut().enumerate() {
        *b ^= 0xA5u8.wrapping_add((i as u8).wrapping_mul(17));
    }
    Ok(obf.to_vec())
}

#[cfg(not(windows))]
fn unprotect_key_blob(blob: &[u8]) -> Result<[u8; 32], String> {
    if blob.len() != 32 {
        return Err("Invalid key blob length".to_string());
    }
    let mut raw = [0u8; 32];
    raw.copy_from_slice(blob);
    for (i, b) in raw.iter_mut().enumerate() {
        *b ^= 0xA5u8.wrapping_add((i as u8).wrapping_mul(17));
    }
    Ok(raw)
}

#[cfg(test)]
pub(crate) static TEST_VAULT_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());

#[cfg(test)]
mod tests {
    use super::*;
    use uuid::Uuid;

    #[test]
    fn protected_vault_preserves_existing_data_and_rejects_another_key() {
        let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
        fs::create_dir_all(&dir).unwrap();
        let original = VaultKey::load(&dir, false).unwrap().seal("demo").unwrap();
        let wrapper = rand::random::<[u8; 32]>();
        let key = VaultKey::load_wrapped(&dir, true, &wrapper).unwrap();
        assert_eq!(key.open(&original).unwrap(), "demo");
        assert!(VaultKey::load_wrapped(&dir, true, &rand::random()).is_err());
        let key = VaultKey::load_wrapped(&dir, true, &wrapper).unwrap();
        assert_eq!(key.open(&original).unwrap(), "demo");
        let _ = fs::remove_dir_all(dir);
    }

    #[test]
    fn os_sealed_vault_encrypts_and_decrypts_secrets() {
        let _guard = TEST_VAULT_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let dir = std::env::temp_dir().join(format!("nexus_dpapi_{}", Uuid::new_v4()));
        fs::create_dir_all(&dir).unwrap();
        let key = VaultKey::load(&dir, false).unwrap();

        let sealed = key.seal("MySuperSecretSshPassword!").unwrap();
        assert!(sealed.starts_with("enc:v1:"));
        assert!(!sealed.contains("MySuperSecretSshPassword!"));
        assert_eq!(
            VaultKey::load(&dir, true).unwrap().open(&sealed).unwrap(),
            "MySuperSecretSshPassword!"
        );

        // Legacy plaintext passthrough
        assert_eq!(key.open("legacy_plain").unwrap(), "legacy_plain");
        let _ = fs::remove_dir_all(dir);
    }
}
