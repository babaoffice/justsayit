#![cfg_attr(all(not(debug_assertions), windows), windows_subsystem = "windows")]
//! JustSayIt for Windows (Tauri 2). Offline dictation: tap a key, speak, tap again, the cleaned text is pasted at the
//! cursor. See `docs/adr-005-windows.md`. Layout:
//!
//! - `jsi-app-logic` (`logic/`): everything that can be tested without Windows (state machine, stores, key tracker,
//!   paste rules, level meter, resampler).
//! - `hotkey.rs` keyboard hook, `audio.rs` microphone, `paste.rs` / `paste_win.rs` clipboard + Ctrl+V + UI Automation,
//!   `wins.rs` the three windows, `tray.rs`, `autostart.rs`: the Windows-only parts (macOS builds get stubs).
//! - `speech.rs` the engine behind a trait: a mock by default, the real one with `--features real-engine`.
//! - `controller.rs` ties them together on one thread; `app.rs` is the shared state; `commands.rs` is what the pages call.

mod app;
mod audio;
mod autostart;
mod commands;
mod controller;
mod hotkey;
mod paste;
mod speech;
#[cfg(feature = "real-engine")]
mod speech_real;
mod tray;
mod wins;

use app::App;
use jsi_app_logic::history::HistoryStore;
use jsi_app_logic::paths;
use jsi_app_logic::settings::Settings;
use jsi_app_logic::stats::StatsStore;
use jsi_app_logic::vocab::VocabularyStore;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::mpsc::channel;
use std::sync::{Arc, Mutex};
use tauri::{Manager, WindowEvent};

/// Leaves cleanly: models are freed first (llama.cpp and whisper.cpp must not be alive when the process exits).
pub fn quit(a: &Arc<App>) {
    if a.quitting.swap(true, Ordering::SeqCst) {
        return;
    }
    a.hotkeys.stop();
    let a = a.clone();
    std::thread::spawn(move || {
        a.speech.shutdown();
        a.handle.exit(0);
    });
}

fn main() {
    let minimized = std::env::args().any(|x| x == "--minimized");
    let _ = std::fs::create_dir_all(paths::support_directory());
    let settings = Settings::load(&paths::settings_file());

    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            wins::show_main(app, None);
        }))
        .invoke_handler(tauri::generate_handler![
            commands::get_snapshot,
            commands::set_mode,
            commands::select_key,
            commands::record_custom_key,
            commands::pause_keys,
            commands::set_style,
            commands::set_show_card,
            commands::set_card_position,
            commands::set_login,
            commands::set_retention,
            commands::history_delete,
            commands::history_clear,
            commands::stats_reset,
            commands::vocab_add,
            commands::vocab_rename,
            commands::vocab_delete,
            commands::vocab_open,
            commands::open_data_folder,
            commands::open_mic_settings,
            commands::copy_text,
            commands::welcome_done,
            commands::retry_models,
            commands::card_resize,
            commands::card_hide,
        ])
        .on_menu_event(|app, event| tray::on_menu_event(app, event.id().as_ref()))
        .on_window_event(|window, event| {
            // The main window's close button hides it: the app lives in the tray. "Quit" in the tray menu really quits.
            if let WindowEvent::CloseRequested { api, .. } = event {
                if window.label() == "main" {
                    let quitting = window.app_handle().try_state::<Arc<App>>().map(|a| a.quitting.load(Ordering::Relaxed)).unwrap_or(false);
                    if !quitting {
                        api.prevent_close();
                        let _ = window.hide();
                    }
                }
            }
        })
        .setup(move |tauri_app| {
            let handle = tauri_app.handle().clone();
            let (tx, rx) = channel();
            let esc_wanted = Arc::new(AtomicBool::new(false));
            let hotkeys = hotkey::Hotkeys::start(tx.clone(), esc_wanted.clone());
            let speech = speech::create();
            let retention = settings.history_retention;
            let a = Arc::new(App {
                handle: handle.clone(),
                history: Mutex::new(HistoryStore::new(Some(paths::history_file()), retention)),
                stats: Mutex::new(StatsStore::new(Some(paths::stats_file()))),
                vocab: Mutex::new(VocabularyStore::new(paths::vocab_file())),
                settings: Mutex::new(settings.clone()),
                speech: speech.clone(),
                tx,
                hotkeys,
                esc_wanted,
                card_sticky: AtomicBool::new(false),
                busy: AtomicU8::new(0),
                quitting: AtomicBool::new(false),
                started_minimized: minimized,
            });
            tauri_app.manage(a.clone());

            // Windows first-run: the window opens (it explains the model download and the microphone). Later runs from
            // "launch at login" stay in the tray.
            let show_main = settings.welcome_done.then_some(!minimized).unwrap_or(true);
            wins::create_all(&handle, show_main)?;
            tray::build(&handle)?;

            if let Err(why) = a.hotkeys.apply(settings.key()) {
                eprintln!("JustSayIt: dictation key: {why}");
                let _ = a.hotkeys.apply(Default::default());
            }
            controller::spawn(a.clone(), rx);
            speech.start();
            spawn_housekeeping(a.clone());
            tray::refresh(&a);
            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while building JustSayIt")
        .run(|_app, _event| {});
}

/// Watches the engine status (model download / loading) and applies the history retention every hour.
fn spawn_housekeeping(a: Arc<App>) {
    std::thread::Builder::new()
        .name("jsi-housekeeping".into())
        .spawn(move || {
            let mut last = a.engine_status();
            let mut ticks = 0u32;
            loop {
                std::thread::sleep(std::time::Duration::from_millis(400));
                if a.quitting.load(Ordering::Relaxed) {
                    return;
                }
                let now = a.engine_status();
                if now != last {
                    a.emit("status-changed", now.clone());
                    tray::refresh(&a);
                    last = now;
                }
                ticks += 1;
                if ticks % 9000 == 0 {
                    app::lock(&a.history).prune_expired();
                    a.emit("state-changed", ());
                }
            }
        })
        .ok();
}
