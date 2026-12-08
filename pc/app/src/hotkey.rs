//! The global dictation key.
//!
//! Windows: a low-level keyboard hook (`WH_KEYBOARD_LL`) on its own thread reads the single dictation key (Right Ctrl by
//! default) and Esc; a custom combination such as Ctrl+Alt+Space goes through `RegisterHotKey` on the same thread (the
//! app in front never sees it). Neither needs administrator rights.
//!
//! The hook callback must return within a few hundred ms or Windows drops the hook, so it only feeds the pure
//! `KeyTracker` and sends a message; everything else happens on the controller thread.
//!
//! PRIVACY: the hook sees every key press on the PC. It reads only the key code, the scan code and the injected flag,
//! stores nothing, logs nothing and passes nothing on except the facts "dictation key down / up", "another key while it
//! was held" and "Esc". Keep it that way.
//!
//! Other OSes (development on a Mac): no keys are read; `apply` always succeeds.

use crate::controller::Msg;
use jsi_app_logic::dictation_key::DictationKey;
use std::sync::atomic::AtomicBool;
use std::sync::mpsc::Sender;
use std::sync::Arc;

pub struct Hotkeys {
    inner: imp::Imp,
}

impl Hotkeys {
    /// `esc_wanted`: the controller sets it while a dictation runs or a "Not pasted" card is open; Esc is reported only then.
    pub fn start(tx: Sender<Msg>, esc_wanted: Arc<AtomicBool>) -> Self {
        Self { inner: imp::Imp::start(tx, esc_wanted) }
    }

    /// Makes `key` the live dictation key (no restart). Err = a sentence for the settings page.
    pub fn apply(&self, key: DictationKey) -> Result<(), String> {
        self.inner.apply(key)
    }

    /// While the settings page records a new shortcut no dictation key may fire.
    pub fn pause(&self, paused: bool) {
        self.inner.pause(paused)
    }

    pub fn stop(&self) {
        self.inner.stop()
    }
}

#[cfg(not(windows))]
mod imp {
    use super::*;
    pub struct Imp;
    impl Imp {
        pub fn start(_tx: Sender<Msg>, _esc: Arc<AtomicBool>) -> Self {
            Imp
        }
        pub fn apply(&self, _key: DictationKey) -> Result<(), String> {
            Ok(())
        }
        pub fn pause(&self, _p: bool) {}
        pub fn stop(&self) {}
    }
}

#[cfg(windows)]
mod imp {
    use super::*;
    use crate::controller::Msg;
    use jsi_app_logic::dictation_key::{HookEvent, KeyTracker, RawKey};
    use jsi_app_logic::state_machine::Input;
    use std::sync::atomic::{AtomicU32, Ordering};
    use std::sync::mpsc::{channel, Receiver};
    use std::sync::Mutex;
    use windows::Win32::Foundation::{HINSTANCE, LPARAM, LRESULT, WPARAM};
    use windows::Win32::System::LibraryLoader::GetModuleHandleW;
    use windows::Win32::System::Threading::GetCurrentThreadId;
    use windows::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, RegisterHotKey, UnregisterHotKey, HOT_KEY_MODIFIERS};
    use windows::Win32::UI::WindowsAndMessaging::*;

    const WM_JSI_CMD: u32 = WM_APP + 1;
    const HOTKEY_ID: i32 = 0x4A53;

    struct Ctx {
        tracker: KeyTracker,
        tx: Sender<Msg>,
        esc_wanted: Arc<AtomicBool>,
        paused: bool,
    }

    static CTX: Mutex<Option<Ctx>> = Mutex::new(None);
    static THREAD_ID: AtomicU32 = AtomicU32::new(0);

    enum Cmd {
        Apply(DictationKey, Sender<Result<(), String>>),
        Pause(bool),
        Stop,
    }

    pub struct Imp {
        cmds: Sender<Cmd>,
    }

    unsafe extern "system" fn ll_proc(code: i32, wparam: WPARAM, lparam: LPARAM) -> LRESULT {
        if code == HC_ACTION as i32 {
            let k = &*(lparam.0 as *const KBDLLHOOKSTRUCT);
            let m = wparam.0 as u32;
            let down = m == WM_KEYDOWN || m == WM_SYSKEYDOWN;
            let up = m == WM_KEYUP || m == WM_SYSKEYUP;
            if down || up {
                // try_lock: never wait inside the hook.
                if let Ok(mut g) = CTX.try_lock() {
                    if let Some(ctx) = g.as_mut() {
                        if !ctx.paused {
                            let raw = RawKey { vk: k.vkCode, scan: k.scanCode, down, injected: k.flags.0 & LLKHF_INJECTED.0 != 0 };
                            let feed = ctx.tracker.feed(raw, ctx.esc_wanted.load(Ordering::Relaxed));
                            for e in feed.events {
                                let msg = match e {
                                    HookEvent::Press => Msg::Input(Input::KeyDown),
                                    HookEvent::Release => Msg::Input(Input::KeyUp),
                                    HookEvent::Cancel => Msg::Input(Input::OtherKey),
                                    HookEvent::Escape => Msg::Input(Input::Escape),
                                };
                                let _ = ctx.tx.send(msg);
                            }
                            if feed.swallow {
                                return LRESULT(1);
                            }
                        }
                    }
                }
            }
        }
        CallNextHookEx(None, code, wparam, lparam)
    }

    /// Reports the custom shortcut's release (RegisterHotKey only tells about the press): polls the main key.
    fn watch_release(vk: u32, tx: Sender<Msg>) {
        std::thread::spawn(move || {
            // Up to 5 minutes (the recording cap), 15 ms steps.
            for _ in 0..20_000 {
                std::thread::sleep(std::time::Duration::from_millis(15));
                let state = unsafe { GetAsyncKeyState(vk as i32) } as u16;
                if state & 0x8000 == 0 {
                    break;
                }
            }
            let _ = tx.send(Msg::Input(Input::KeyUp));
        });
    }

    fn unregister() {
        unsafe {
            let _ = UnregisterHotKey(None, HOTKEY_ID);
        }
    }

    fn do_apply(key: DictationKey, paused: bool) -> Result<(), String> {
        unregister();
        let mut g = CTX.lock().map_err(|_| "keyboard state is locked".to_string())?;
        let ctx = g.as_mut().ok_or_else(|| "the keyboard hook is not running".to_string())?;
        match key {
            DictationKey::Modifier(m) => ctx.tracker.set_key(Some(m)),
            DictationKey::Custom { vk, mods } => {
                ctx.tracker.set_key(None);
                if !paused {
                    let flags = HOT_KEY_MODIFIERS(mods.register_hotkey_flags());
                    unsafe { RegisterHotKey(None, HOTKEY_ID, flags, vk) }.map_err(|_| {
                        format!("Windows did not accept {}: another app may already use it. Pick another combination.", key.symbol())
                    })?;
                }
            }
        }
        Ok(())
    }

    fn thread_main(tx: Sender<Msg>, esc: Arc<AtomicBool>, cmds: Receiver<Cmd>) {
        unsafe {
            THREAD_ID.store(GetCurrentThreadId(), Ordering::SeqCst);
            *CTX.lock().unwrap() = Some(Ctx { tracker: KeyTracker::new(None), tx: tx.clone(), esc_wanted: esc, paused: false });
            let module = GetModuleHandleW(None).map(|m| HINSTANCE(m.0)).unwrap_or_default();
            let hook = SetWindowsHookExW(WH_KEYBOARD_LL, Some(ll_proc), Some(module), 0);
            if hook.is_err() {
                eprintln!("JustSayIt: the keyboard hook could not be installed");
            }
            let mut current = DictationKey::default();
            let mut paused = false;
            let mut msg = MSG::default();
            while GetMessageW(&mut msg, None, 0, 0).as_bool() {
                if msg.message == WM_HOTKEY && msg.wParam.0 as i32 == HOTKEY_ID {
                    if let DictationKey::Custom { vk, .. } = current {
                        let _ = tx.send(Msg::Input(Input::KeyDown));
                        watch_release(vk, tx.clone());
                    }
                } else if msg.message == WM_JSI_CMD {
                    while let Ok(cmd) = cmds.try_recv() {
                        match cmd {
                            Cmd::Apply(k, reply) => {
                                current = k;
                                let r = do_apply(k, paused);
                                if r.is_err() {
                                    current = DictationKey::default();
                                    let _ = do_apply(current, paused);
                                }
                                let _ = reply.send(r);
                            }
                            Cmd::Pause(p) => {
                                paused = p;
                                if let Ok(mut g) = CTX.lock() {
                                    if let Some(c) = g.as_mut() {
                                        c.paused = p;
                                    }
                                }
                                let _ = do_apply(current, paused);
                            }
                            Cmd::Stop => {
                                unregister();
                                if let Ok(h) = hook {
                                    let _ = UnhookWindowsHookEx(h);
                                }
                                *CTX.lock().unwrap() = None;
                                return;
                            }
                        }
                    }
                } else {
                    let _ = TranslateMessage(&msg);
                    DispatchMessageW(&msg);
                }
            }
        }
    }

    impl Imp {
        pub fn start(tx: Sender<Msg>, esc: Arc<AtomicBool>) -> Self {
            let (ctx, crx) = channel::<Cmd>();
            std::thread::Builder::new().name("jsi-keys".into()).spawn(move || thread_main(tx, esc, crx)).ok();
            Imp { cmds: ctx }
        }

        fn wake(&self) {
            // The thread may not have created its message queue yet: retry briefly.
            for _ in 0..50 {
                let id = THREAD_ID.load(Ordering::SeqCst);
                if id != 0 && unsafe { PostThreadMessageW(id, WM_JSI_CMD, WPARAM(0), LPARAM(0)) }.is_ok() {
                    return;
                }
                std::thread::sleep(std::time::Duration::from_millis(20));
            }
        }

        pub fn apply(&self, key: DictationKey) -> Result<(), String> {
            let (rtx, rrx) = channel();
            self.cmds.send(Cmd::Apply(key, rtx)).map_err(|_| "keyboard thread stopped".to_string())?;
            self.wake();
            rrx.recv_timeout(std::time::Duration::from_secs(3)).map_err(|_| "the keyboard thread did not answer".to_string())?
        }

        pub fn pause(&self, p: bool) {
            let _ = self.cmds.send(Cmd::Pause(p));
            self.wake();
        }

        pub fn stop(&self) {
            let _ = self.cmds.send(Cmd::Stop);
            self.wake();
        }
    }
}
