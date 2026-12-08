//! The three windows: the main window, the overlay pill and the result card.
//!
//! Overlay and card must never take the keyboard focus from the app the user is typing in. On Windows that means:
//! `WS_EX_NOACTIVATE` (a click does not activate the window), `WS_EX_TOOLWINDOW` (no taskbar button, not in Alt+Tab),
//! `SW_SHOWNOACTIVATE` (showing does not activate), and a subclass that answers `WM_MOUSEACTIVATE` with
//! `MA_NOACTIVATE` (the WebView2 child would otherwise pull focus on a click). The overlay is also click-through.
//! Both are hidden from screen capture and recordings (`WDA_EXCLUDEFROMCAPTURE`), because the card shows dictated text.

use crate::app::App;
use serde_json::Value;
use tauri::{AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

pub const OVERLAY_W: f64 = 420.0;
pub const OVERLAY_H: f64 = 140.0;
pub const CARD_W: f64 = 528.0;
const CARD_DEFAULT_H: f64 = 260.0;
/// How far above the bottom edge of the work area a bottom card sits (clear of the overlay pill).
const CARD_BOTTOM_MARGIN: f64 = 24.0;

pub fn create_all(app: &AppHandle, show_main: bool) -> tauri::Result<()> {
    WebviewWindowBuilder::new(app, "main", WebviewUrl::App("index.html".into()))
        .title("JustSayIt")
        .inner_size(1000.0, 720.0)
        .min_inner_size(820.0, 560.0)
        .center()
        .visible(show_main)
        .build()?;

    let overlay = floating(app, "overlay", "overlay.html", OVERLAY_W, OVERLAY_H)?;
    harden(&overlay, true);
    let card = floating(app, "card", "card.html", CARD_W, CARD_DEFAULT_H)?;
    harden(&card, false);
    Ok(())
}

fn floating(app: &AppHandle, label: &str, page: &str, w: f64, h: f64) -> tauri::Result<WebviewWindow> {
    WebviewWindowBuilder::new(app, label, WebviewUrl::App(page.into()))
        .title("JustSayIt")
        .inner_size(w, h)
        .decorations(false)
        .transparent(true)
        .shadow(false)
        .resizable(false)
        .always_on_top(true)
        .skip_taskbar(true)
        .focused(false)
        .visible(false)
        .build()
}

pub fn main_window(app: &AppHandle) -> Option<WebviewWindow> {
    app.get_webview_window("main")
}

/// Opens the main window (and goes to `page` when given). This one may take the focus: the user asked for it.
pub fn show_main(app: &AppHandle, page: Option<&str>) {
    if let Some(w) = main_window(app) {
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
        if let Some(p) = page {
            let _ = w.emit("open-page", p);
        }
    }
}

// ---- overlay -----------------------------------------------------------------------------------------------------

pub fn show_overlay(app: &AppHandle) {
    if let Some(w) = app.get_webview_window("overlay") {
        let (x, y, ww, wh) = work_area(app);
        let scale = w.scale_factor().unwrap_or(1.0);
        let (pw, ph) = ((OVERLAY_W * scale).round() as i32, (OVERLAY_H * scale).round() as i32);
        let _ = w.set_size(LogicalSize::new(OVERLAY_W, OVERLAY_H));
        let _ = w.set_position(PhysicalPosition::new(x + (ww - pw) / 2, y + wh - ph));
        show_without_focus(&w);
    }
}

pub fn hide_overlay(app: &AppHandle) {
    if let Some(w) = app.get_webview_window("overlay") {
        let _ = w.hide();
    }
}

// ---- card --------------------------------------------------------------------------------------------------------

pub fn show_card(app: &App, event: Value) {
    let Some(w) = app.handle.get_webview_window("card") else { return };
    let bottom = crate::app::lock(&app.settings).card_at_bottom();
    place_card(&app.handle, &w, CARD_DEFAULT_H, bottom);
    show_without_focus(&w);
    app.emit("card-show", event);
}

/// The card page measured itself: make the window that high and put it where the setting says.
pub fn resize_card(app: &App, height: f64) {
    if let Some(w) = app.handle.get_webview_window("card") {
        let bottom = crate::app::lock(&app.settings).card_at_bottom();
        place_card(&app.handle, &w, height.clamp(120.0, 900.0), bottom);
    }
}

pub fn hide_card(app: &App) {
    if let Some(w) = app.handle.get_webview_window("card") {
        let _ = w.hide();
    }
    app.card_sticky.store(false, std::sync::atomic::Ordering::Relaxed);
    let _ = app.tx.send(crate::controller::Msg::Sync);
}

fn place_card(app: &AppHandle, w: &WebviewWindow, height: f64, bottom: bool) {
    let (x, y, ww, wh) = work_area(app);
    let scale = w.scale_factor().unwrap_or(1.0);
    let (pw, ph) = ((CARD_W * scale).round() as i32, (height * scale).round() as i32);
    let _ = w.set_size(LogicalSize::new(CARD_W, height));
    let py = if bottom { y + wh - ph - (CARD_BOTTOM_MARGIN * scale).round() as i32 } else { y + (wh - ph) / 2 };
    let _ = w.set_position(PhysicalPosition::new(x + (ww - pw) / 2, py.max(y)));
}

// ---- helpers -----------------------------------------------------------------------------------------------------

/// The usable area of the main screen (without the taskbar) in physical pixels: x, y, width, height.
fn work_area(app: &AppHandle) -> (i32, i32, i32, i32) {
    #[cfg(windows)]
    {
        use windows::Win32::Foundation::RECT;
        use windows::Win32::UI::WindowsAndMessaging::{SystemParametersInfoW, SPI_GETWORKAREA, SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS};
        let mut r = RECT::default();
        if unsafe { SystemParametersInfoW(SPI_GETWORKAREA, 0, Some(&mut r as *mut _ as *mut _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0)) }.is_ok() && r.right > r.left {
            return (r.left, r.top, r.right - r.left, r.bottom - r.top);
        }
    }
    match app.primary_monitor().ok().flatten() {
        Some(m) => (m.position().x, m.position().y, m.size().width as i32, m.size().height as i32),
        None => (0, 0, 1920, 1080),
    }
}

#[cfg(windows)]
fn raw_hwnd(w: &WebviewWindow) -> Option<windows::Win32::Foundation::HWND> {
    // Tauri may link another version of the `windows` crate: pass the raw handle value across.
    w.hwnd().ok().map(|h| windows::Win32::Foundation::HWND(h.0 as _))
}

#[cfg(windows)]
unsafe extern "system" fn no_activate_proc(
    hwnd: windows::Win32::Foundation::HWND,
    msg: u32,
    wparam: windows::Win32::Foundation::WPARAM,
    lparam: windows::Win32::Foundation::LPARAM,
    _id: usize,
    _data: usize,
) -> windows::Win32::Foundation::LRESULT {
    use windows::Win32::UI::Shell::DefSubclassProc;
    const WM_MOUSEACTIVATE: u32 = 0x0021;
    const MA_NOACTIVATE: isize = 3;
    if msg == WM_MOUSEACTIVATE {
        return windows::Win32::Foundation::LRESULT(MA_NOACTIVATE);
    }
    DefSubclassProc(hwnd, msg, wparam, lparam)
}

/// Window styles that keep the window from ever taking the focus, and out of screen capture.
fn harden(w: &WebviewWindow, click_through: bool) {
    if click_through {
        let _ = w.set_ignore_cursor_events(true);
    }
    #[cfg(windows)]
    unsafe {
        use windows::Win32::UI::Shell::SetWindowSubclass;
        use windows::Win32::UI::WindowsAndMessaging::*;
        if let Some(hwnd) = raw_hwnd(w) {
            let ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
            SetWindowLongPtrW(hwnd, GWL_EXSTYLE, ex | (WS_EX_NOACTIVATE.0 | WS_EX_TOOLWINDOW.0) as isize);
            let _ = SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
            let _ = SetWindowSubclass(hwnd, Some(no_activate_proc), 1, 0);
        }
    }
    #[cfg(not(windows))]
    let _ = w;
}

/// Shows a window on top of the others without activating it.
fn show_without_focus(w: &WebviewWindow) {
    #[cfg(windows)]
    unsafe {
        use windows::Win32::UI::WindowsAndMessaging::*;
        if let Some(hwnd) = raw_hwnd(w) {
            let _ = ShowWindow(hwnd, SW_SHOWNOACTIVATE);
            let _ = SetWindowPos(hwnd, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
            return;
        }
    }
    let _ = w.show();
}
