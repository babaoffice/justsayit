//! Launch at login: a value in `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` (per user, no administrator rights).
//! The command line has `--minimized` so the app starts in the tray without opening its window.

#[cfg(windows)]
mod imp {
    use windows::core::{w, PCWSTR};
    use windows::Win32::Foundation::ERROR_SUCCESS;
    use windows::Win32::System::Registry::*;

    const RUN: PCWSTR = w!("Software\\Microsoft\\Windows\\CurrentVersion\\Run");
    const NAME: PCWSTR = w!("JustSayIt");

    fn open(access: REG_SAM_FLAGS) -> Option<HKEY> {
        let mut key = HKEY::default();
        let r = unsafe { RegCreateKeyExW(HKEY_CURRENT_USER, RUN, None, PCWSTR::null(), REG_OPTION_NON_VOLATILE, access, None, &mut key, None) };
        if r == ERROR_SUCCESS { Some(key) } else { None }
    }

    pub fn is_enabled() -> bool {
        let Some(key) = open(KEY_READ) else { return false };
        let mut size = 0u32;
        let r = unsafe { RegQueryValueExW(key, NAME, None, None, None, Some(&mut size)) };
        unsafe { let _ = RegCloseKey(key); }
        r == ERROR_SUCCESS && size > 0
    }

    pub fn set(enabled: bool) -> Result<(), String> {
        let key = open(KEY_WRITE).ok_or_else(|| "Windows did not let JustSayIt change the start-up list.".to_string())?;
        let result = if enabled {
            let exe = std::env::current_exe().map_err(|e| e.to_string())?;
            let cmd = format!("\"{}\" --minimized", exe.display());
            let wide: Vec<u16> = cmd.encode_utf16().chain(std::iter::once(0)).collect();
            let bytes = unsafe { std::slice::from_raw_parts(wide.as_ptr() as *const u8, wide.len() * 2) };
            unsafe { RegSetValueExW(key, NAME, None, REG_SZ, Some(bytes)) }
        } else {
            let r = unsafe { RegDeleteValueW(key, NAME) };
            if r == ERROR_FILE_NOT_FOUND_CODE { ERROR_SUCCESS } else { r }
        };
        unsafe { let _ = RegCloseKey(key); }
        if result == ERROR_SUCCESS { Ok(()) } else { Err("Windows did not let JustSayIt change the start-up list.".into()) }
    }

    const ERROR_FILE_NOT_FOUND_CODE: windows::Win32::Foundation::WIN32_ERROR = windows::Win32::Foundation::ERROR_FILE_NOT_FOUND;
}

#[cfg(not(windows))]
mod imp {
    use std::sync::atomic::{AtomicBool, Ordering};
    static FLAG: AtomicBool = AtomicBool::new(false);
    pub fn is_enabled() -> bool {
        FLAG.load(Ordering::Relaxed)
    }
    pub fn set(enabled: bool) -> Result<(), String> {
        FLAG.store(enabled, Ordering::Relaxed);
        Ok(())
    }
}

pub use imp::{is_enabled, set};
