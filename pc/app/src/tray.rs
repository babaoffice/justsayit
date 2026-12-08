//! The tray icon and its menu: last result (click = copy), status, Open JustSayIt…, Mode, Quit.
//! The menu is rebuilt whenever something it shows changes (it is small). While recording the icon gets a red dot.

use crate::app::{lock, App};
use jsi_app_logic::format;
use jsi_app_logic::Mode;
use std::sync::atomic::Ordering;
use tauri::image::Image;
use tauri::menu::{CheckMenuItem, Menu, MenuItem, PredefinedMenuItem, Submenu};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{AppHandle, Manager};

const TRAY_ID: &str = "jsi-tray";
const TRAY_PNG: &[u8] = include_bytes!("../icons/tray.png");

fn base_icon() -> Option<Image<'static>> {
    Image::from_bytes(TRAY_PNG).ok()
}

/// The tray icon with a red dot at the lower right (recording).
fn recording_icon() -> Option<Image<'static>> {
    let base = base_icon()?;
    let (w, h) = (base.width() as i32, base.height() as i32);
    let mut px = base.rgba().to_vec();
    let r = (w.min(h) as f32 * 0.22).max(3.0);
    let (cx, cy) = (w as f32 - r - 1.0, h as f32 - r - 1.0);
    for y in 0..h {
        for x in 0..w {
            let d = (((x as f32 + 0.5) - cx).powi(2) + ((y as f32 + 0.5) - cy).powi(2)).sqrt();
            let i = ((y * w + x) * 4) as usize;
            if d <= r + 1.0 {
                // white ring, then red
                let c = if d <= r - 1.0 { [229, 56, 74, 255] } else { [255, 255, 255, 255] };
                px[i..i + 4].copy_from_slice(&c);
            }
        }
    }
    Some(Image::new_owned(px, w as u32, h as u32))
}

pub fn build(app: &AppHandle) -> tauri::Result<()> {
    let menu = Menu::new(app)?;
    let mut b = TrayIconBuilder::with_id(TRAY_ID)
        .menu(&menu)
        .show_menu_on_left_click(false)
        .tooltip("JustSayIt")
        .on_tray_icon_event(|tray, event| {
            if let TrayIconEvent::Click { button: MouseButton::Left, button_state: MouseButtonState::Up, .. } = event {
                crate::wins::show_main(tray.app_handle(), None);
            }
        });
    if let Some(i) = base_icon() {
        b = b.icon(i);
    }
    b.build(app)?;
    Ok(())
}

pub fn on_menu_event(app: &AppHandle, id: &str) {
    let Some(state) = app.try_state::<std::sync::Arc<App>>() else { return };
    let a = state.inner().clone();
    match id {
        "open" => crate::wins::show_main(app, None),
        "last" => {
            let text = lock(&a.history).items.first().map(|i| i.text.clone());
            if let Some(t) = text {
                crate::paste::copy(&t);
            }
        }
        "mode:spoken" => a.set_mode(Mode::Spoken),
        "mode:written" => a.set_mode(Mode::Written),
        "mode:raw" => a.set_mode(Mode::Raw),
        "quit" => crate::quit(&a),
        _ => {}
    }
}

/// Rebuilds the menu, the tooltip and the icon from the current state.
pub fn refresh(a: &App) {
    let app = &a.handle;
    let Some(tray) = app.tray_by_id(TRAY_ID) else { return };
    let busy = a.busy.load(Ordering::Relaxed);
    let status = match busy {
        1 => "Recording\u{2026}".to_string(),
        2 => "Analysing\u{2026}".to_string(),
        _ => {
            let s = a.engine_status();
            if s.ready { a.key().help_line(a.style()) } else { s.text }
        }
    };
    let last = lock(&a.history).items.first().map(|i| format::one_line(&i.text, 44));
    let mode = a.mode();
    let built = (|| -> tauri::Result<Menu<tauri::Wry>> {
        let last_item = match &last {
            Some(t) => MenuItem::with_id(app, "last", format!("Copy: {t}"), true, None::<&str>)?,
            None => MenuItem::with_id(app, "last", "No results yet", false, None::<&str>)?,
        };
        let status_item = MenuItem::with_id(app, "status", &status, false, None::<&str>)?;
        let open = MenuItem::with_id(app, "open", "Open JustSayIt\u{2026}", true, None::<&str>)?;
        let spoken = CheckMenuItem::with_id(app, "mode:spoken", "Spoken", true, mode == Mode::Spoken, None::<&str>)?;
        let written = CheckMenuItem::with_id(app, "mode:written", "Written", true, mode == Mode::Written, None::<&str>)?;
        let raw = CheckMenuItem::with_id(app, "mode:raw", "Raw", true, mode == Mode::Raw, None::<&str>)?;
        let mode_menu = Submenu::with_items(app, "Mode", true, &[&spoken, &written, &raw])?;
        let quit = MenuItem::with_id(app, "quit", "Quit JustSayIt", true, None::<&str>)?;
        let sep1 = PredefinedMenuItem::separator(app)?;
        let sep2 = PredefinedMenuItem::separator(app)?;
        let sep3 = PredefinedMenuItem::separator(app)?;
        Menu::with_items(app, &[&last_item, &sep1, &status_item, &sep2, &open, &mode_menu, &sep3, &quit])
    })();
    if let Ok(m) = built {
        let _ = tray.set_menu(Some(m));
    }
    let _ = tray.set_tooltip(Some(format!("JustSayIt \u{2013} {status}")));
    let icon = if busy == 1 { recording_icon() } else { base_icon() };
    if let Some(i) = icon {
        let _ = tray.set_icon(Some(i));
    }
}
