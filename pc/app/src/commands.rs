//! The commands the pages call (`window.__TAURI__.core.invoke`). All `async`, so Tauri runs them off the main thread
//! (a blocking command on the main thread would freeze every window).

use crate::app::{fail, ok, App};
use jsi_app_logic::history::HistoryRetention;
use jsi_app_logic::paths;
use jsi_app_logic::state_machine::RecordingStyle;
use jsi_app_logic::Mode;
use serde_json::Value;
use std::sync::Arc;
use tauri::State;

type S<'a> = State<'a, Arc<App>>;

#[tauri::command]
pub async fn get_snapshot(app: S<'_>) -> Result<Value, String> {
    Ok(app.snapshot())
}

#[tauri::command]
pub async fn set_mode(app: S<'_>, mode: String) -> Result<(), String> {
    if let Some(m) = Mode::parse(&mode) {
        app.set_mode(m);
    }
    Ok(())
}

#[tauri::command]
pub async fn select_key(app: S<'_>, storage: String) -> Result<Value, String> {
    Ok(app.select_key(&storage))
}

#[tauri::command]
pub async fn record_custom_key(app: S<'_>, code: String, ctrl: bool, alt: bool, shift: bool, win: bool) -> Result<Value, String> {
    Ok(app.record_custom_key(&code, ctrl, alt, shift, win))
}

/// While the settings page records a new shortcut, no dictation key may fire.
#[tauri::command]
pub async fn pause_keys(app: S<'_>, paused: bool) -> Result<(), String> {
    app.hotkeys.pause(paused);
    Ok(())
}

#[tauri::command]
pub async fn set_style(app: S<'_>, style: String) -> Result<(), String> {
    if let Some(s) = RecordingStyle::parse(&style) {
        app.set_style(s);
    }
    Ok(())
}

#[tauri::command]
pub async fn set_show_card(app: S<'_>, value: bool) -> Result<(), String> {
    app.set_show_card(value);
    Ok(())
}

#[tauri::command]
pub async fn set_card_position(app: S<'_>, value: String) -> Result<(), String> {
    app.set_card_position(&value);
    Ok(())
}

#[tauri::command]
pub async fn set_login(app: S<'_>, value: bool) -> Result<Value, String> {
    let r = match crate::autostart::set(value) {
        Ok(()) => ok(),
        Err(m) => fail(m),
    };
    app.changed();
    Ok(r)
}

#[tauri::command]
pub async fn set_retention(app: S<'_>, value: String) -> Result<(), String> {
    if let Some(r) = HistoryRetention::parse(&value) {
        app.set_retention(r);
    }
    Ok(())
}

#[tauri::command]
pub async fn history_delete(app: S<'_>, id: String) -> Result<(), String> {
    app.history_delete(&id);
    Ok(())
}

#[tauri::command]
pub async fn history_clear(app: S<'_>) -> Result<(), String> {
    app.history_clear();
    Ok(())
}

#[tauri::command]
pub async fn stats_reset(app: S<'_>) -> Result<(), String> {
    app.stats_reset();
    Ok(())
}

#[tauri::command]
pub async fn vocab_add(app: S<'_>, word: String) -> Result<Value, String> {
    let r = crate::app::lock(&app.vocab).add(&word);
    Ok(app.vocab_result(r))
}

#[tauri::command]
pub async fn vocab_rename(app: S<'_>, old: String, word: String) -> Result<Value, String> {
    let r = crate::app::lock(&app.vocab).rename(&old, &word);
    Ok(app.vocab_result(r))
}

#[tauri::command]
pub async fn vocab_delete(app: S<'_>, word: String) -> Result<(), String> {
    crate::app::lock(&app.vocab).delete(&word);
    app.changed();
    Ok(())
}

fn open_with(program: &str, args: &[&str]) {
    let mut c = std::process::Command::new(program);
    c.args(args);
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    }
    let _ = c.spawn();
}

#[tauri::command]
pub async fn vocab_open(app: S<'_>) -> Result<(), String> {
    crate::app::lock(&app.vocab).reload(); // makes sure the file exists
    let p = paths::vocab_file();
    let p = p.to_string_lossy().to_string();
    if cfg!(windows) { open_with("notepad.exe", &[&p]) } else { open_with("open", &["-t", &p]) }
    Ok(())
}

#[tauri::command]
pub async fn open_data_folder() -> Result<(), String> {
    let d = paths::support_directory();
    let _ = std::fs::create_dir_all(&d);
    let d = d.to_string_lossy().to_string();
    if cfg!(windows) { open_with("explorer.exe", &[&d]) } else { open_with("open", &[&d]) }
    Ok(())
}

#[tauri::command]
pub async fn open_mic_settings() -> Result<(), String> {
    if cfg!(windows) {
        open_with("explorer.exe", &["ms-settings:privacy-microphone"]);
    }
    Ok(())
}

/// Copy for the user (card, tray, History). Empties the clipboard again after 90 s when it is still this text.
#[tauri::command]
pub async fn copy_text(text: String) -> Result<(), String> {
    crate::paste::copy(&text);
    Ok(())
}

#[tauri::command]
pub async fn welcome_done(app: S<'_>) -> Result<(), String> {
    app.welcome_done();
    Ok(())
}

#[tauri::command]
pub async fn retry_models(app: S<'_>) -> Result<(), String> {
    app.speech.retry();
    Ok(())
}

#[tauri::command]
pub async fn card_resize(app: S<'_>, height: f64) -> Result<(), String> {
    crate::wins::resize_card(&app, height);
    Ok(())
}

#[tauri::command]
pub async fn card_hide(app: S<'_>) -> Result<(), String> {
    crate::wins::hide_card(&app);
    Ok(())
}
