//! Windows paste. Everything here is untested outside a real Windows PC (see the report).
//!
//! The clipboard is the one shared thing in this app, so: never keep it open longer than needed, retry when another
//! program holds it, mark our own writes so that Windows clipboard history, cloud clipboard and clipboard managers that
//! honour the flags do not keep dictated text, and put the user's clipboard back only if nobody has copied since.

use super::*;
use jsi_app_logic::paste_text::{self, Focus, PasteDecision, UiaFacts};
use std::sync::mpsc::channel;
use std::time::Duration;
use windows::core::{w, Interface, PWSTR};
use windows::Win32::Foundation::{CloseHandle, HANDLE, HGLOBAL, HWND};
use windows::Win32::Security::{GetTokenInformation, TokenElevation, TOKEN_ELEVATION, TOKEN_QUERY};
use windows::Win32::System::Com::{CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED};
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock, GMEM_MOVEABLE};
use windows::Win32::System::Threading::{GetCurrentProcess, OpenProcess, OpenProcessToken, QueryFullProcessImageNameW, PROCESS_NAME_WIN32, PROCESS_QUERY_LIMITED_INFORMATION};
use windows::Win32::UI::Accessibility::{CUIAutomation, IUIAutomation, IUIAutomationValuePattern, UIA_ValuePatternId};
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::{GetClassNameW, GetForegroundWindow, GetWindowThreadProcessId};

const CF_UNICODETEXT: u32 = 13;
/// Total size of the clipboard we are willing to keep while we paste (bigger: the old clipboard is not restored).
const MAX_SAVE_BYTES: usize = 64 << 20;

struct Front {
    exe: Option<String>,
    elevated: bool,
    shell: bool,
}

// ---------------------------------------------------------------------------------------------------------------
// The app in front

fn is_token_elevated(process: HANDLE) -> bool {
    unsafe {
        let mut token = HANDLE::default();
        if OpenProcessToken(process, TOKEN_QUERY, &mut token).is_err() {
            return true; // cannot even look: a protected or elevated process
        }
        let mut e = TOKEN_ELEVATION::default();
        let mut got = 0u32;
        let ok = GetTokenInformation(token, TokenElevation, Some(&mut e as *mut _ as *mut _), std::mem::size_of::<TOKEN_ELEVATION>() as u32, &mut got).is_ok();
        let _ = CloseHandle(token);
        !ok || e.TokenIsElevated != 0
    }
}

fn self_elevated() -> bool {
    unsafe { is_token_elevated(GetCurrentProcess()) }
}

fn front_info() -> (HWND, Front) {
    unsafe {
        let hwnd = GetForegroundWindow();
        let mut pid = 0u32;
        GetWindowThreadProcessId(hwnd, Some(&mut pid));
        let mut exe = None;
        let mut elevated = false;
        if pid != 0 {
            match OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) {
                Ok(p) => {
                    let mut buf = [0u16; 520];
                    let mut len = buf.len() as u32;
                    if QueryFullProcessImageNameW(p, PROCESS_NAME_WIN32, PWSTR(buf.as_mut_ptr()), &mut len).is_ok() {
                        let full = String::from_utf16_lossy(&buf[..len as usize]);
                        exe = full.rsplit(['\\', '/']).next().map(|s| s.to_string());
                    }
                    elevated = !self_elevated() && is_token_elevated(p);
                    let _ = CloseHandle(p);
                }
                Err(_) => elevated = !self_elevated(), // access denied: it runs at a higher level than we do
            }
        }
        let mut cls = [0u16; 64];
        let n = GetClassNameW(hwnd, &mut cls);
        let class = String::from_utf16_lossy(&cls[..n.max(0) as usize]);
        let shell = exe.as_deref().map(|e| e.eq_ignore_ascii_case("explorer.exe")).unwrap_or(false)
            && matches!(class.as_str(), "Progman" | "WorkerW" | "Shell_TrayWnd" | "Shell_SecondaryTrayWnd");
        (hwnd, Front { exe, elevated, shell })
    }
}

/// What UI Automation says about the focused element. On its own thread with a 300 ms limit: a hung app must not
/// freeze the dictation (an unanswered query counts as "no element", which pastes).
fn uia_facts() -> UiaFacts {
    let (tx, rx) = channel();
    std::thread::spawn(move || {
        let facts = unsafe {
            let inited = CoInitializeEx(None, COINIT_MULTITHREADED).is_ok();
            let mut f = UiaFacts::default();
            if let Ok(auto) = CoCreateInstance::<_, IUIAutomation>(&CUIAutomation, None, CLSCTX_INPROC_SERVER) {
                if let Ok(el) = auto.GetFocusedElement() {
                    f.has_element = true;
                    f.is_password = el.CurrentIsPassword().map(|b| b.as_bool()).unwrap_or(false);
                    f.control_type = el.CurrentControlType().map(|c| c.0).unwrap_or(0);
                    if let Ok(p) = el.GetCurrentPattern(UIA_ValuePatternId) {
                        if let Ok(vp) = p.cast::<IUIAutomationValuePattern>() {
                            f.value_settable = vp.CurrentIsReadOnly().map(|b| !b.as_bool()).unwrap_or(false);
                        }
                    }
                }
            }
            if inited {
                CoUninitialize();
            }
            f
        };
        let _ = tx.send(facts);
    });
    rx.recv_timeout(Duration::from_millis(300)).unwrap_or_default()
}

// ---------------------------------------------------------------------------------------------------------------
// Clipboard

struct Open;

impl Open {
    fn new() -> Option<Open> {
        for _ in 0..20 {
            if unsafe { OpenClipboard(None) }.is_ok() {
                return Some(Open);
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        None
    }
}

impl Drop for Open {
    fn drop(&mut self) {
        unsafe {
            let _ = CloseClipboard();
        }
    }
}

/// Formats whose data is a GDI handle or has owner-defined handle meaning: they cannot be copied as bytes.
fn skip_format(f: u32) -> bool {
    matches!(f, 2 | 3 | 9 | 14 | 0x80 | 0x82 | 0x83 | 0x8E) || (0x200..0x400).contains(&f)
}

fn save_clipboard() -> Option<Vec<(u32, Vec<u8>)>> {
    let _open = Open::new()?;
    let mut out = Vec::new();
    let mut total = 0usize;
    unsafe {
        let mut f = 0u32;
        loop {
            f = EnumClipboardFormats(f);
            if f == 0 {
                break;
            }
            if skip_format(f) {
                continue;
            }
            let Ok(h) = GetClipboardData(f) else { continue };
            let g = HGLOBAL(h.0);
            let size = GlobalSize(g);
            if size == 0 {
                continue;
            }
            total += size;
            if total > MAX_SAVE_BYTES {
                return None; // too big to keep: the clipboard is left as the paste makes it
            }
            let p = GlobalLock(g);
            if p.is_null() {
                continue;
            }
            out.push((f, std::slice::from_raw_parts(p as *const u8, size).to_vec()));
            let _ = GlobalUnlock(g);
        }
    }
    Some(out)
}

unsafe fn set_bytes(format: u32, bytes: &[u8]) -> bool {
    let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, bytes.len().max(1)) else { return false };
    let p = GlobalLock(g);
    if p.is_null() {
        return false;
    }
    std::ptr::copy_nonoverlapping(bytes.as_ptr(), p as *mut u8, bytes.len());
    let _ = GlobalUnlock(g);
    SetClipboardData(format, Some(HANDLE(g.0))).is_ok()
}

/// Windows keeps text out of clipboard history, the cloud clipboard and the monitors that honour these flags.
unsafe fn set_transient_flags() {
    let zero = 0u32.to_le_bytes();
    for name in [w!("ExcludeClipboardContentFromMonitorProcessing"), w!("CanIncludeInClipboardHistory"), w!("CanUploadToCloudClipboard")] {
        let id = RegisterClipboardFormatW(name);
        if id != 0 {
            set_bytes(id, &zero);
        }
    }
}

fn utf16_bytes(text: &str) -> Vec<u8> {
    let mut v: Vec<u8> = Vec::with_capacity(text.len() * 2 + 2);
    for u in text.encode_utf16().chain(std::iter::once(0)) {
        v.extend_from_slice(&u.to_le_bytes());
    }
    v
}

fn set_text(text: &str) -> bool {
    let Some(_open) = Open::new() else { return false };
    unsafe {
        if EmptyClipboard().is_err() {
            return false;
        }
        let ok = set_bytes(CF_UNICODETEXT, &utf16_bytes(&paste_text::to_clipboard_newlines(text)));
        set_transient_flags();
        ok
    }
}

fn restore_clipboard(saved: &[(u32, Vec<u8>)]) {
    let Some(_open) = Open::new() else { return };
    unsafe {
        if EmptyClipboard().is_err() {
            return;
        }
        for (f, bytes) in saved {
            set_bytes(*f, bytes);
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------
// Keys

fn key(vk: VIRTUAL_KEY, up: bool) -> INPUT {
    INPUT {
        r#type: INPUT_KEYBOARD,
        Anonymous: INPUT_0 { ki: KEYBDINPUT { wVk: vk, wScan: 0, dwFlags: if up { KEYEVENTF_KEYUP } else { KEYBD_EVENT_FLAGS(0) }, time: 0, dwExtraInfo: 0 } },
    }
}

fn send_ctrl_v() {
    let inputs = [key(VK_CONTROL, false), key(VK_V, false), key(VK_V, true), key(VK_CONTROL, true)];
    unsafe {
        SendInput(&inputs, std::mem::size_of::<INPUT>() as i32);
    }
}

// ---------------------------------------------------------------------------------------------------------------

pub fn paste(text: &str) -> PasteOutcome {
    let (_hwnd, front) = front_info();
    let terminal = paste_text::is_terminal(front.exe.as_deref());
    let focus = if front.elevated {
        Focus::Unknown // UI Automation cannot see into an elevated app anyway
    } else {
        paste_text::classify_focus(uia_facts(), front.shell)
    };
    match paste_text::decide(focus, front.elevated, terminal) {
        PasteDecision::Secure => PasteOutcome::SecureField,
        PasteDecision::Elevated => PasteOutcome::Elevated,
        PasteDecision::NoTarget => PasteOutcome::NoTarget,
        PasteDecision::Paste => {
            let target = paste_text::for_target(&paste_text::plain(text), terminal);
            let saved = save_clipboard();
            if !set_text(&target) {
                return PasteOutcome::NoTarget; // the clipboard is held by another program: show the card instead
            }
            let ours = unsafe { GetClipboardSequenceNumber() };
            send_ctrl_v();
            let delay = paste_text::restore_delay(front.exe.as_deref());
            std::thread::spawn(move || {
                std::thread::sleep(delay);
                // Only if nobody has copied anything since our own write.
                if unsafe { GetClipboardSequenceNumber() } == ours {
                    match saved {
                        Some(s) if !s.is_empty() => restore_clipboard(&s),
                        _ => {
                            if let Some(_o) = Open::new() {
                                unsafe {
                                    let _ = EmptyClipboard();
                                }
                            }
                        }
                    }
                }
            });
            PasteOutcome::Pasted
        }
    }
}

pub fn copy(text: &str) -> bool {
    set_text(&paste_text::plain(text))
}

pub fn clear_if_unchanged_after(_text: &str, after: Duration) {
    let seq = unsafe { GetClipboardSequenceNumber() };
    std::thread::spawn(move || {
        std::thread::sleep(after);
        if unsafe { GetClipboardSequenceNumber() } == seq {
            if let Some(_o) = Open::new() {
                unsafe {
                    let _ = EmptyClipboard();
                }
            }
        }
    });
}
