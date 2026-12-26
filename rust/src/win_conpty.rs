#![cfg(windows)]

use std::collections::{BTreeMap, HashSet};
use std::ffi::{c_void, OsString};
use std::fs::File;
use std::io;
use std::os::windows::ffi::OsStrExt;
use std::os::windows::io::{FromRawHandle, RawHandle};
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use windows_sys::core::HRESULT;
use windows_sys::Win32::Foundation::{
    CloseHandle, DuplicateHandle, DUPLICATE_SAME_ACCESS, ERROR_MORE_DATA, ERROR_NO_MORE_ITEMS,
    ERROR_SUCCESS, HANDLE, INVALID_HANDLE_VALUE, S_OK,
};
use windows_sys::Win32::System::Console::{COORD, HPCON};
use windows_sys::Win32::System::LibraryLoader::{GetProcAddress, LoadLibraryW};
use windows_sys::Win32::System::Pipes::CreatePipe;
use windows_sys::Win32::System::Registry::{
    RegCloseKey, RegEnumValueW, RegOpenKeyExW, HKEY, HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE,
    KEY_READ, REG_EXPAND_SZ, REG_SZ,
};
use windows_sys::Win32::System::Threading::{
    CreateProcessW, DeleteProcThreadAttributeList, GetCurrentProcess, GetExitCodeProcess,
    InitializeProcThreadAttributeList, TerminateProcess, UpdateProcThreadAttribute,
    WaitForSingleObject, CREATE_UNICODE_ENVIRONMENT, EXTENDED_STARTUPINFO_PRESENT, INFINITE,
    LPPROC_THREAD_ATTRIBUTE_LIST, PROCESS_INFORMATION, STARTF_USESTDHANDLES, STARTUPINFOEXW,
};

/// `PSEUDOCONSOLE_RESIZE_QUIRK` — preserves cursor/scrollback coherence during resize.
const PSEUDOCONSOLE_RESIZE_QUIRK: u32 = 0x2;
/// `PSEUDOCONSOLE_PASSTHROUGH_MODE` — passes VT/ANSI sequences (alternate screen,
/// cursor visibility `?25l`, SGR mouse `?1006h`, synchronized output `?2026h`, etc.)
/// straight through to the host terminal instead of rewriting frames in conhost.
/// Intentionally omits `PSEUDOCONSOLE_WIN32_INPUT_MODE` (0x4) because xterm3 sends
/// standard VT / Kitty keyboard sequences rather than Win32 `CSI ... _` input events.
const PSEUDOCONSOLE_PASSTHROUGH_MODE: u32 = 0x8;
/// `PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE`
const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE: usize = 0x0002_0016;

type CreatePseudoConsoleFn = unsafe extern "system" fn(
    size: COORD,
    h_input: HANDLE,
    h_output: HANDLE,
    dw_flags: u32,
    ph_pc: *mut HPCON,
) -> HRESULT;
type ResizePseudoConsoleFn = unsafe extern "system" fn(h_pc: HPCON, size: COORD) -> HRESULT;
type ClosePseudoConsoleFn = unsafe extern "system" fn(h_pc: HPCON);

struct ConPtyApi {
    create: CreatePseudoConsoleFn,
    resize: ResizePseudoConsoleFn,
    close: ClosePseudoConsoleFn,
    #[allow(dead_code)]
    sideloaded: bool,
}

unsafe impl Send for ConPtyApi {}
unsafe impl Sync for ConPtyApi {}

fn to_wide_null(s: &str) -> Vec<u16> {
    std::ffi::OsStr::new(s)
        .encode_wide()
        .chain(std::iter::once(0))
        .collect()
}

fn path_to_wide_null(p: &Path) -> Vec<u16> {
    p.as_os_str()
        .encode_wide()
        .chain(std::iter::once(0))
        .collect()
}

unsafe fn load_api_from_module(
    module: windows_sys::Win32::Foundation::HMODULE,
    sideloaded: bool,
) -> Option<ConPtyApi> {
    if module == 0 {
        return None;
    }
    let create_ptr = GetProcAddress(module, b"CreatePseudoConsole\0".as_ptr())?;
    let resize_ptr = GetProcAddress(module, b"ResizePseudoConsole\0".as_ptr())?;
    let close_ptr = GetProcAddress(module, b"ClosePseudoConsole\0".as_ptr())?;
    Some(ConPtyApi {
        create: std::mem::transmute::<_, CreatePseudoConsoleFn>(create_ptr),
        resize: std::mem::transmute::<_, ResizePseudoConsoleFn>(resize_ptr),
        close: std::mem::transmute::<_, ClosePseudoConsoleFn>(close_ptr),
        sideloaded,
    })
}

fn conpty_api() -> Result<&'static ConPtyApi, String> {
    static API: OnceLock<Result<ConPtyApi, String>> = OnceLock::new();
    API.get_or_init(|| unsafe {
        // 1. Prefer the bundled redistributable `conpty.dll` next to our executable.
        if let Ok(exe) = std::env::current_exe() {
            if let Some(dir) = exe.parent() {
                let bundled = dir.join("conpty.dll");
                if bundled.is_file() {
                    let wide = path_to_wide_null(&bundled);
                    let module = LoadLibraryW(wide.as_ptr());
                    if let Some(api) = load_api_from_module(module, true) {
                        return Ok(api);
                    }
                }
            }
        }

        // 2. Try `conpty.dll` on the DLL search path.
        let conpty_name = to_wide_null("conpty.dll");
        let module = LoadLibraryW(conpty_name.as_ptr());
        if let Some(api) = load_api_from_module(module, true) {
            return Ok(api);
        }

        // 3. Fallback to inbox `kernel32.dll` (Windows 10 1809+).
        let kernel_name = to_wide_null("kernel32.dll");
        let kernel = LoadLibraryW(kernel_name.as_ptr());
        load_api_from_module(kernel, false)
            .ok_or_else(|| "当前 Windows 系统不支持 ConPTY（需要 Windows 10 1809 或更新版本）".to_string())
    })
    .as_ref()
    .map_err(Clone::clone)
}

struct OwnedWinHandle(HANDLE);

impl OwnedWinHandle {
    fn raw(&self) -> HANDLE {
        self.0
    }

    fn into_raw(self) -> HANDLE {
        let h = self.0;
        std::mem::forget(self);
        h
    }
}

impl Drop for OwnedWinHandle {
    fn drop(&mut self) {
        if self.0 != 0 && self.0 != INVALID_HANDLE_VALUE {
            unsafe {
                CloseHandle(self.0);
            }
        }
    }
}

fn create_pipe_pair() -> Result<(OwnedWinHandle, OwnedWinHandle), String> {
    let mut read_h: HANDLE = 0;
    let mut write_h: HANDLE = 0;
    let ok = unsafe { CreatePipe(&mut read_h, &mut write_h, std::ptr::null(), 0) };
    if ok == 0 {
        return Err(format!("创建 ConPTY 管道失败: {}", io::Error::last_os_error()));
    }
    Ok((OwnedWinHandle(read_h), OwnedWinHandle(write_h)))
}

pub struct ConPtyMaster {
    hpcon: HPCON,
    api: &'static ConPtyApi,
    #[allow(dead_code)]
    passthrough_enabled: bool,
}

unsafe impl Send for ConPtyMaster {}
unsafe impl Sync for ConPtyMaster {}

impl ConPtyMaster {
    pub fn resize(&self, cols: u16, rows: u16) -> Result<(), String> {
        let size = COORD {
            X: cols.clamp(1, i16::MAX as u16) as i16,
            Y: rows.clamp(1, i16::MAX as u16) as i16,
        };
        let hr = unsafe { (self.api.resize)(self.hpcon, size) };
        if hr != S_OK {
            return Err(format!(
                "调整 ConPTY 尺寸到 {cols}x{rows} 失败 (HRESULT 0x{:08X})",
                hr as u32
            ));
        }
        Ok(())
    }

    #[cfg(test)]
    pub fn passthrough_enabled(&self) -> bool {
        self.passthrough_enabled
    }

    #[cfg(test)]
    pub fn is_sideloaded(&self) -> bool {
        self.api.sideloaded
    }
}

impl Drop for ConPtyMaster {
    fn drop(&mut self) {
        if self.hpcon != 0 && self.hpcon != INVALID_HANDLE_VALUE {
            unsafe {
                (self.api.close)(self.hpcon);
            }
            self.hpcon = 0;
        }
    }
}

pub struct ConPtyProcessKiller {
    handle: HANDLE,
}

unsafe impl Send for ConPtyProcessKiller {}
unsafe impl Sync for ConPtyProcessKiller {}

impl ConPtyProcessKiller {
    pub fn kill(&mut self) {
        if self.handle != 0 && self.handle != INVALID_HANDLE_VALUE {
            unsafe {
                TerminateProcess(self.handle, 1);
            }
        }
    }
}

impl Drop for ConPtyProcessKiller {
    fn drop(&mut self) {
        if self.handle != 0 && self.handle != INVALID_HANDLE_VALUE {
            unsafe {
                CloseHandle(self.handle);
            }
            self.handle = 0;
        }
    }
}

pub struct ConPtyChild {
    handle: HANDLE,
    pid: u32,
}

unsafe impl Send for ConPtyChild {}

impl ConPtyChild {
    pub fn process_id(&self) -> u32 {
        self.pid
    }

    pub fn clone_killer(&self) -> Result<ConPtyProcessKiller, String> {
        let mut dup: HANDLE = 0;
        let ok = unsafe {
            let current = GetCurrentProcess();
            DuplicateHandle(
                current,
                self.handle,
                current,
                &mut dup,
                0,
                0,
                DUPLICATE_SAME_ACCESS,
            )
        };
        if ok == 0 {
            return Err(format!(
                "复制子进程句柄失败: {}",
                io::Error::last_os_error()
            ));
        }
        Ok(ConPtyProcessKiller { handle: dup })
    }

    pub fn wait(&mut self) -> Option<u32> {
        if self.handle == 0 || self.handle == INVALID_HANDLE_VALUE {
            return None;
        }
        unsafe {
            WaitForSingleObject(self.handle, INFINITE);
            let mut code: u32 = 0;
            if GetExitCodeProcess(self.handle, &mut code) != 0 {
                Some(code)
            } else {
                None
            }
        }
    }
}

impl Drop for ConPtyChild {
    fn drop(&mut self) {
        if self.handle != 0 && self.handle != INVALID_HANDLE_VALUE {
            unsafe {
                CloseHandle(self.handle);
            }
            self.handle = 0;
        }
    }
}

pub struct SpawnedConPty {
    pub master: ConPtyMaster,
    pub reader: File,
    pub writer: File,
    pub child: ConPtyChild,
}

/// Quotes a single argument following Windows `CommandLineToArgvW` rules.
fn quote_windows_arg(arg: &str) -> String {
    if !arg.is_empty() && !arg.chars().any(|c| matches!(c, ' ' | '\t' | '\n' | '\x0b' | '"')) {
        return arg.to_string();
    }
    let mut out = String::with_capacity(arg.len() + 2);
    out.push('"');
    let mut backslashes = 0usize;
    for ch in arg.chars() {
        if ch == '\\' {
            backslashes += 1;
        } else if ch == '"' {
            for _ in 0..(backslashes * 2 + 1) {
                out.push('\\');
            }
            out.push('"');
            backslashes = 0;
        } else {
            for _ in 0..backslashes {
                out.push('\\');
            }
            backslashes = 0;
            out.push(ch);
        }
    }
    for _ in 0..(backslashes * 2) {
        out.push('\\');
    }
    out.push('"');
    out
}

fn build_command_line(program: &str, args: &[String]) -> Vec<u16> {
    let mut cmd = quote_windows_arg(program);
    for arg in args {
        cmd.push(' ');
        cmd.push_str(&quote_windows_arg(arg));
    }
    to_wide_null(&cmd)
}

/// Reads all `REG_SZ` and `REG_EXPAND_SZ` values from a Windows Registry key.
/// Dynamically resizes value buffers on `ERROR_MORE_DATA` so very long `PATH`
/// strings are never truncated.
fn read_registry_env_entries(root: HKEY, subkey: &str) -> Vec<(String, String, bool)> {
    let subkey_wide = to_wide_null(subkey);
    let mut hkey: HKEY = 0;
    let status = unsafe {
        RegOpenKeyExW(root, subkey_wide.as_ptr(), 0, KEY_READ, &mut hkey)
    };
    if status != ERROR_SUCCESS || hkey == 0 {
        return Vec::new();
    }

    let mut entries = Vec::new();
    let mut index: u32 = 0;
    let mut name_buf = vec![0u16; 512];
    let mut data_buf = vec![0u8; 4096];

    loop {
        let mut name_len = name_buf.len() as u32;
        let mut data_len = data_buf.len() as u32;
        let mut reg_type: u32 = 0;

        let status = unsafe {
            RegEnumValueW(
                hkey,
                index,
                name_buf.as_mut_ptr(),
                &mut name_len,
                std::ptr::null_mut(),
                &mut reg_type,
                data_buf.as_mut_ptr(),
                &mut data_len,
            )
        };

        if status == ERROR_NO_MORE_ITEMS {
            break;
        }
        if status == ERROR_MORE_DATA {
            let needed_data = (data_len as usize).saturating_add(4);
            if needed_data > data_buf.len() && needed_data <= 1024 * 1024 {
                data_buf.resize(needed_data, 0);
                continue;
            }
            if name_buf.len() < 65536 {
                name_buf.resize(name_buf.len().saturating_mul(2), 0);
                continue;
            }
            index += 1;
            continue;
        }
        index += 1;
        if status != ERROR_SUCCESS {
            continue;
        }
        if reg_type != REG_SZ && reg_type != REG_EXPAND_SZ {
            continue;
        }

        let name = String::from_utf16_lossy(&name_buf[..name_len as usize]);
        if name.is_empty() {
            continue;
        }

        let byte_count = (data_len as usize).min(data_buf.len());
        let u16s: Vec<u16> = data_buf[..byte_count]
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .collect();
        let trimmed_len = u16s.iter().position(|&c| c == 0).unwrap_or(u16s.len());
        let value = String::from_utf16_lossy(&u16s[..trimmed_len]);
        entries.push((name, value, reg_type == REG_EXPAND_SZ));
    }

    unsafe {
        RegCloseKey(hkey);
    }
    entries
}

/// Expands `%VAR%` references case-insensitively against `vars`, keeping
/// undefined `%VAR%` placeholders untouched (matching Windows semantics).
fn expand_win_env_vars(raw: &str, vars: &BTreeMap<String, (OsString, OsString)>) -> String {
    if !raw.contains('%') {
        return raw.to_string();
    }
    let bytes = raw.as_bytes();
    let mut out = String::with_capacity(raw.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' {
            if let Some(rel_end) = raw[i + 1..].find('%') {
                let end = i + 1 + rel_end;
                let var_name = &raw[i + 1..end];
                if !var_name.is_empty() {
                    if let Some((_, val)) = vars.get(&var_name.to_ascii_uppercase()) {
                        out.push_str(&val.to_string_lossy());
                        i = end + 1;
                        continue;
                    }
                }
            }
            out.push('%');
            i += 1;
            continue;
        }
        if let Some(ch) = raw[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            break;
        }
    }
    out
}

/// Merges parent process env with fresh Windows Registry System & User env
/// (so newly installed CLI tools such as `agy`, `node`, `uv`, etc. appear in
/// newly opened terminal tabs without restarting Nexus SSH).
fn merge_windows_environment(
    base: Vec<(OsString, OsString)>,
    system_entries: &[(String, String, bool)],
    user_entries: &[(String, String, bool)],
    overrides: &[(&str, &str)],
) -> BTreeMap<String, (OsString, OsString)> {
    let mut vars: BTreeMap<String, (OsString, OsString)> = BTreeMap::new();
    for (k, v) in base {
        let key_upper = k.to_string_lossy().to_ascii_uppercase();
        vars.insert(key_upper, (k, v));
    }

    let mut sys_path: Option<String> = None;
    let mut user_path: Option<String> = None;
    let mut expand_keys: HashSet<String> = HashSet::new();

    for (k, v, is_expand) in system_entries {
        let upper = k.to_ascii_uppercase();
        if upper == "PATH" {
            sys_path = Some(v.clone());
            continue;
        }
        // Avoid overwriting the user's TEMP/TMP with HKLM's `%SystemRoot%\TEMP`.
        if (upper == "TEMP" || upper == "TMP") && vars.contains_key(&upper) {
            continue;
        }
        vars.insert(upper.clone(), (OsString::from(k), OsString::from(v)));
        if *is_expand {
            expand_keys.insert(upper);
        } else {
            expand_keys.remove(&upper);
        }
    }

    for (k, v, is_expand) in user_entries {
        let upper = k.to_ascii_uppercase();
        if upper == "PATH" {
            user_path = Some(v.clone());
            continue;
        }
        vars.insert(upper.clone(), (OsString::from(k), OsString::from(v)));
        if *is_expand {
            expand_keys.insert(upper);
        } else {
            expand_keys.remove(&upper);
        }
    }

    // Expand non-PATH REG_EXPAND_SZ values (two passes resolve chained refs).
    for _ in 0..2 {
        let mut updates: Vec<(String, OsString)> = Vec::new();
        for upper in &expand_keys {
            if let Some((_, val)) = vars.get(upper) {
                let raw = val.to_string_lossy();
                let expanded = expand_win_env_vars(&raw, &vars);
                if expanded != raw {
                    updates.push((upper.clone(), OsString::from(expanded)));
                }
            }
        }
        if updates.is_empty() {
            break;
        }
        for (upper, new_val) in updates {
            if let Some(entry) = vars.get_mut(&upper) {
                entry.1 = new_val;
            }
        }
    }

    // Reconstruct PATH = System PATH + User PATH (expanding any `%VAR%` refs
    // even when an installer wrote them as REG_SZ) with case-insensitive dedup.
    if sys_path.is_some() || user_path.is_some() {
        let mut combined_parts: Vec<String> = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();

        for maybe_raw in [sys_path.as_deref(), user_path.as_deref()] {
            let Some(raw) = maybe_raw else { continue };
            let expanded = expand_win_env_vars(raw, &vars);
            for segment in expanded.split(';') {
                let trimmed = segment.trim();
                if trimmed.is_empty() {
                    continue;
                }
                let norm = trimmed.trim_end_matches('\\').to_ascii_lowercase();
                if seen.insert(norm) {
                    combined_parts.push(trimmed.to_string());
                }
            }
        }

        if !combined_parts.is_empty() {
            let path_key = vars
                .get("PATH")
                .map(|(k, _)| k.clone())
                .unwrap_or_else(|| OsString::from("Path"));
            vars.insert(
                "PATH".to_string(),
                (path_key, OsString::from(combined_parts.join(";"))),
            );
        }
    }

    for (k, v) in overrides {
        let key_upper = k.to_ascii_uppercase();
        vars.insert(key_upper, (OsString::from(k), OsString::from(v)));
    }
    vars
}

fn build_environment_block(overrides: &[(&str, &str)]) -> Vec<u16> {
    // Refresh System & User environment from the Windows Registry on every new
    // local terminal launch so tools installed while Nexus SSH is open are found
    // immediately in newly opened sessions without restarting the app.
    let system_entries = read_registry_env_entries(
        HKEY_LOCAL_MACHINE,
        r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment",
    );
    let user_entries = read_registry_env_entries(HKEY_CURRENT_USER, "Environment");
    let vars = merge_windows_environment(
        std::env::vars_os().collect(),
        &system_entries,
        &user_entries,
        overrides,
    );

    let mut block: Vec<u16> = Vec::new();
    for (_, (k, v)) in vars {
        block.extend(k.encode_wide());
        block.push(b'=' as u16);
        block.extend(v.encode_wide());
        block.push(0);
    }
    if block.is_empty() {
        block.push(0);
    }
    block.push(0);
    block
}

pub fn spawn_conpty(
    program: &str,
    args: &[String],
    cwd: Option<&Path>,
    cols: u16,
    rows: u16,
    env_overrides: &[(&str, &str)],
) -> Result<SpawnedConPty, String> {
    let api = conpty_api()?;
    let (pty_in_read, host_write) = create_pipe_pair()?;
    let (host_read, pty_out_write) = create_pipe_pair()?;

    let size = COORD {
        X: cols.clamp(1, i16::MAX as u16) as i16,
        Y: rows.clamp(1, i16::MAX as u16) as i16,
    };

    // Prefer PASSTHROUGH_MODE | RESIZE_QUIRK so modern TUIs (Textual, Ink, btop,
    // vim, tmux) get clean VT passthrough (cursor visibility, SGR mouse, sync
    // output). Gracefully fall back if an older inbox kernel32.dll rejects 0x8.
    let flag_candidates = [
        (PSEUDOCONSOLE_RESIZE_QUIRK | PSEUDOCONSOLE_PASSTHROUGH_MODE, true),
        (PSEUDOCONSOLE_RESIZE_QUIRK, false),
        (0u32, false),
    ];

    let mut hpcon: HPCON = INVALID_HANDLE_VALUE;
    let mut last_hr: HRESULT = 0;
    let mut passthrough_enabled = false;
    for (flags, is_passthrough) in flag_candidates {
        let hr = unsafe {
            (api.create)(
                size,
                pty_in_read.raw(),
                pty_out_write.raw(),
                flags,
                &mut hpcon,
            )
        };
        if hr == S_OK && hpcon != 0 && hpcon != INVALID_HANDLE_VALUE {
            passthrough_enabled = is_passthrough;
            break;
        }
        last_hr = hr;
        hpcon = INVALID_HANDLE_VALUE;
    }

    if hpcon == 0 || hpcon == INVALID_HANDLE_VALUE {
        return Err(format!(
            "初始化 Windows ConPTY 失败 (HRESULT 0x{:08X})",
            last_hr as u32
        ));
    }

    // ConPTY duplicated the slave pipe ends; drop ours immediately so EOF
    // propagates cleanly when ClosePseudoConsole is called later.
    drop(pty_in_read);
    drop(pty_out_write);

    let master = ConPtyMaster {
        hpcon,
        api,
        passthrough_enabled,
    };

    // Prepare STARTUPINFOEXW with PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE.
    let mut attr_size: usize = 0;
    unsafe {
        InitializeProcThreadAttributeList(std::ptr::null_mut(), 1, 0, &mut attr_size);
    }
    if attr_size == 0 {
        return Err("初始化 ConPTY 进程属性列表大小失败".to_string());
    }
    let mut attr_buf = vec![0u8; attr_size];
    let attr_list = attr_buf.as_mut_ptr() as LPPROC_THREAD_ATTRIBUTE_LIST;
    if unsafe { InitializeProcThreadAttributeList(attr_list, 1, 0, &mut attr_size) } == 0 {
        return Err(format!(
            "初始化 ConPTY 进程属性列表失败: {}",
            io::Error::last_os_error()
        ));
    }

    struct AttrListGuard(LPPROC_THREAD_ATTRIBUTE_LIST);
    impl Drop for AttrListGuard {
        fn drop(&mut self) {
            unsafe {
                DeleteProcThreadAttributeList(self.0);
            }
        }
    }
    let _attr_guard = AttrListGuard(attr_list);

    let update_ok = unsafe {
        UpdateProcThreadAttribute(
            attr_list,
            0,
            PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
            master.hpcon as *const c_void,
            std::mem::size_of::<HPCON>(),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        )
    };
    if update_ok == 0 {
        return Err(format!(
            "绑定 ConPTY 属性失败: {}",
            io::Error::last_os_error()
        ));
    }

    let mut si: STARTUPINFOEXW = unsafe { std::mem::zeroed() };
    si.StartupInfo.cb = std::mem::size_of::<STARTUPINFOEXW>() as u32;
    si.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    si.StartupInfo.hStdInput = INVALID_HANDLE_VALUE;
    si.StartupInfo.hStdOutput = INVALID_HANDLE_VALUE;
    si.StartupInfo.hStdError = INVALID_HANDLE_VALUE;
    si.lpAttributeList = attr_list;

    let mut pi: PROCESS_INFORMATION = unsafe { std::mem::zeroed() };
    let app_name_wide: Option<Vec<u16>> = Path::new(program)
        .is_file()
        .then(|| path_to_wide_null(Path::new(program)));
    let mut cmd_line = build_command_line(program, args);
    let mut env_block = build_environment_block(env_overrides);
    let cwd_wide: Option<Vec<u16>> = cwd
        .filter(|p| p.is_dir())
        .map(PathBuf::from)
        .map(|p| path_to_wide_null(&p));

    let created = unsafe {
        CreateProcessW(
            app_name_wide
                .as_ref()
                .map(|w| w.as_ptr())
                .unwrap_or(std::ptr::null()),
            cmd_line.as_mut_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            0,
            EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
            env_block.as_mut_ptr() as *const c_void,
            cwd_wide
                .as_ref()
                .map(|w| w.as_ptr())
                .unwrap_or(std::ptr::null()),
            &si.StartupInfo,
            &mut pi,
        )
    };
    if created == 0 {
        return Err(format!(
            "启动本地终端 ({program}) 失败: {}",
            io::Error::last_os_error()
        ));
    }

    if pi.hThread != 0 && pi.hThread != INVALID_HANDLE_VALUE {
        unsafe {
            CloseHandle(pi.hThread);
        }
    }

    let reader = unsafe { File::from_raw_handle(host_read.into_raw() as RawHandle) };
    let writer = unsafe { File::from_raw_handle(host_write.into_raw() as RawHandle) };
    let child = ConPtyChild {
        handle: pi.hProcess,
        pid: pi.dwProcessId,
    };

    Ok(SpawnedConPty {
        master,
        reader,
        writer,
        child,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::sync::mpsc;
    use std::time::{Duration, Instant};

    #[test]
    fn merges_fresh_registry_path_and_expands_new_variables() {
        let base = vec![
            (OsString::from("USERPROFILE"), OsString::from(r"C:\Users\dev")),
            (OsString::from("TEMP"), OsString::from(r"C:\Users\dev\Temp")),
            (OsString::from("Path"), OsString::from(r"C:\Windows\System32")),
        ];
        let system_entries = vec![
            (
                "Path".to_string(),
                r"C:\Windows\System32;C:\Program Files\Common".to_string(),
                true,
            ),
            ("TEMP".to_string(), r"%SystemRoot%\TEMP".to_string(), true),
        ];
        let user_entries = vec![
            ("AGY_HOME".to_string(), r"%USERPROFILE%\.agy".to_string(), true),
            (
                "Path".to_string(),
                r"%AGY_HOME%\bin;C:\Windows\System32\;C:\Users\dev\bin".to_string(),
                false,
            ),
        ];

        let merged = merge_windows_environment(
            base,
            &system_entries,
            &user_entries,
            &[("TERM", "xterm-256color")],
        );

        assert_eq!(
            merged.get("AGY_HOME").unwrap().1.to_string_lossy(),
            r"C:\Users\dev\.agy"
        );
        // System TEMP must not clobber user's TEMP when HKCU has no TEMP override.
        assert_eq!(
            merged.get("TEMP").unwrap().1.to_string_lossy(),
            r"C:\Users\dev\Temp"
        );
        // PATH merges System + User, expands `%AGY_HOME%`, and deduplicates System32.
        assert_eq!(
            merged.get("PATH").unwrap().1.to_string_lossy(),
            r"C:\Windows\System32;C:\Program Files\Common;C:\Users\dev\.agy\bin;C:\Users\dev\bin"
        );
        assert_eq!(
            merged.get("TERM").unwrap().1.to_string_lossy(),
            "xterm-256color"
        );
    }

    #[test]
    fn quotes_windows_arguments_cleanly() {
        assert_eq!(quote_windows_arg("pwsh.exe"), "pwsh.exe");
        assert_eq!(
            quote_windows_arg(r"C:\Program Files\PowerShell\7\pwsh.exe"),
            r#""C:\Program Files\PowerShell\7\pwsh.exe""#
        );
        assert_eq!(quote_windows_arg(r#"a"b"#), r#""a\"b""#);
    }

    #[test]
    fn conpty_runs_cmd_without_win32_input_mode_negotiation() {
        let mut spawned = spawn_conpty(
            r"C:\Windows\System32\cmd.exe",
            &["/Q".to_string()],
            None,
            100,
            30,
            &[
                ("TERM", "xterm-256color"),
                ("COLORTERM", "truecolor"),
                ("TERM_PROGRAM", "NexusSSH"),
            ],
        )
        .expect("spawn cmd.exe in ConPTY");

        let mut reader = spawned.reader;
        let (tx, rx) = mpsc::channel::<Vec<u8>>();
        let reader_thread = std::thread::spawn(move || {
            use std::io::Read;
            let mut buf = [0u8; 8192];
            while let Ok(n) = reader.read(&mut buf) {
                if n == 0 {
                    break;
                }
                let _ = tx.send(buf[..n].to_vec());
            }
        });

        spawned.master.resize(110, 32).expect("resize ConPTY");
        spawned
            .writer
            .write_all(b"echo CONPTY_PASSTHROUGH_OK\r\nexit\r\n")
            .expect("write command");
        spawned.writer.flush().expect("flush");

        let _ = spawned.child.wait();
        std::thread::sleep(Duration::from_millis(60));
        drop(spawned.master);
        drop(spawned.writer);
        let _ = reader_thread.join();

        let mut output = String::new();
        let deadline = Instant::now() + Duration::from_secs(2);
        while Instant::now() < deadline {
            match rx.try_recv() {
                Ok(chunk) => output.push_str(&String::from_utf8_lossy(&chunk)),
                Err(_) => break,
            }
        }
        assert!(
            output.contains("CONPTY_PASSTHROUGH_OK"),
            "Expected marker in output, got: {output:?}"
        );
        // Must NOT request Win32 Input Mode (`CSI ? 9001 h`) which xterm3 does not implement.
        assert!(
            !output.contains("\x1b[?9001h"),
            "ConPTY should not emit unsupported ?9001h win32-input-mode request"
        );
    }
}
