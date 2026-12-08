//! Putting the dictated text where the cursor is, and copying text for the user.
//!
//! Windows (`paste_win.rs`): checks the focused element with UI Automation (password field: nothing is pasted),
//! checks UIPI (an app running as administrator cannot be sent keys), saves the clipboard, sets the text, sends Ctrl+V
//! with `SendInput`, and puts the old clipboard back about a second later when nobody changed it meanwhile.
//! Other systems (development on a Mac): nothing is pasted; the result shows as "Not pasted" so the card can be tried.

use jsi_app_logic::deliver::PasteOutcome;

#[cfg(windows)]
#[path = "paste_win.rs"]
mod imp;

#[cfg(not(windows))]
mod imp {
    use super::*;
    pub fn paste(_text: &str) -> PasteOutcome {
        PasteOutcome::NoTarget
    }
    pub fn copy(_text: &str) -> bool {
        false
    }
    pub fn clear_if_unchanged_after(_text: &str, _after: std::time::Duration) {}
}

/// Pastes `text` into the app in front. Blocking (UI Automation answers within 300 ms; the old clipboard comes back
/// on a background thread).
pub fn paste(text: &str) -> PasteOutcome {
    imp::paste(text)
}

/// Copies `text` for the user (card, tray, History) and empties the clipboard again after 90 s if it is still ours.
pub fn copy(text: &str) -> bool {
    let done = imp::copy(text);
    if done {
        imp::clear_if_unchanged_after(text, jsi_app_logic::paste_text::COPY_CLEAR_DELAY);
    }
    done
}
