//! What text may be sent to the focused app, in which shape, and where a paste may go. Port of `PasteText.swift` with
//! the Windows rules (process names instead of bundle IDs, UI Automation facts instead of Accessibility roles).
//! Pure functions: the real OS calls are in the app (`paste_win.rs`).

use std::time::Duration;

/// Terminal programs (lowercase process names). A line break pasted into one without bracketed-paste support runs as
/// Enter: a dictated "ls newline rm -rf x" would execute. Editors with an integrated terminal get the rule everywhere
/// (we cannot tell the editor pane from the terminal pane): a dictated line break becomes a space. Safe, at the price of
/// no line breaks in the editor.
pub const TERMINAL_EXES: &[&str] = &[
    "windowsterminal.exe", "wt.exe", "openconsole.exe", "conhost.exe", "cmd.exe", "powershell.exe", "pwsh.exe",
    "powershell_ise.exe", "wsl.exe", "wslhost.exe", "bash.exe", "git-bash.exe", "mintty.exe", "putty.exe",
    "kitty.exe", "ttermpro.exe", "mobaxterm.exe", "termius.exe", "alacritty.exe", "wezterm-gui.exe", "wezterm.exe",
    "hyper.exe", "tabby.exe", "warp.exe", "ghostty.exe", "rio.exe", "babaterm.exe", "bobterm.exe", "fluentterminal.exe",
    // Editors with a terminal pane
    "code.exe", "code - insiders.exe", "codium.exe", "vscodium.exe", "cursor.exe", "windsurf.exe", "zed.exe",
];

/// `exe` is the file name of the process in front ("WindowsTerminal.exe"); any case.
pub fn is_terminal(exe: Option<&str>) -> bool {
    let Some(e) = exe else { return false };
    let e = e.trim().to_lowercase();
    if e.is_empty() {
        return false;
    }
    TERMINAL_EXES.contains(&e.as_str()) || e.starts_with("code") && e.contains("insiders") || e.starts_with("warp") || e.contains("babaterm") || e.contains("bobterm")
}

/// Browsers and Electron apps read the clipboard late (after the key press went through their own processes), so the
/// old clipboard waits longer before it comes back.
const SLOW_EXES: &[&str] = &[
    "chrome.exe", "msedge.exe", "firefox.exe", "brave.exe", "opera.exe", "vivaldi.exe", "arc.exe", "chromium.exe",
    "slack.exe", "discord.exe", "teams.exe", "ms-teams.exe", "whatsapp.exe", "whatsapp.root.exe", "notion.exe",
    "obsidian.exe", "signal.exe", "figma.exe", "code.exe", "code - insiders.exe", "cursor.exe", "windsurf.exe",
    "claude.exe", "chatgpt.exe", "postman.exe", "msedgewebview2.exe", "lark.exe", "feishu.exe", "wechat.exe",
];

/// How long the old clipboard waits before it is put back after a paste (about 1 s; 1.5 s for browsers / Electron).
pub fn restore_delay(exe: Option<&str>) -> Duration {
    let slow = exe.map(|e| SLOW_EXES.contains(&e.trim().to_lowercase().as_str())).unwrap_or(false);
    Duration::from_millis(if slow { 1500 } else { 1000 })
}

/// How long a copy made by the card / tray / History stays on the clipboard if nothing else is copied.
pub const COPY_CLEAR_DELAY: Duration = Duration::from_secs(90);

/// Only plain text may go to the focused app: no control characters (escape sequences, NUL), no invisible
/// right-to-left overrides that make text read differently from what it is, no zero-width or "tag" characters that
/// hide text. Line breaks (CR, CR LF, NEL, LS, PS, VT, FF) become "\n"; "\n" and tab stay here (`for_target` decides).
/// ZWNJ / ZWJ (U+200C / U+200D) stay: Persian, Indic scripts and emoji sequences need them.
pub fn plain(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut after_cr = false;
    for c in text.chars() {
        let v = c as u32;
        let is_cr = v == 0x0D;
        match v {
            0x0A => {
                if !after_cr {
                    out.push(c)
                }
            }
            0x09 => out.push(c),
            0x0D | 0x0B | 0x0C | 0x85 | 0x2028 | 0x2029 => out.push('\n'),
            0x00..=0x1F | 0x7F..=0x9F => {}
            0x061C | 0x180E => {}
            0x200B | 0x200E | 0x200F => {}
            0x202A..=0x202E | 0x2066..=0x2069 => {}
            0x2060..=0x2064 => {}
            0xFEFF | 0xFFF9..=0xFFFB => {}
            0xE0000..=0xE007F => {}
            _ => out.push(c),
        }
        after_cr = is_cr;
    }
    out
}

/// The text as it is pasted into the app in front.
/// - Everywhere: no leading or trailing blank space or line breaks (a trailing Enter would send a chat message or run
///   a shell command).
/// - In a terminal: every line break and tab becomes one space, so the dictation can never become several commands.
pub fn for_target(text: &str, terminal: bool) -> String {
    let p = plain(text);
    let t = p.trim();
    if !terminal {
        return t.to_string();
    }
    t.split(|c| c == '\n' || c == '\t').map(|l| l.trim()).filter(|l| !l.is_empty()).collect::<Vec<_>>().join(" ")
}

/// Windows clipboard text uses CR LF line breaks.
pub fn to_clipboard_newlines(text: &str) -> String {
    text.replace("\r\n", "\n").replace('\n', "\r\n")
}

// ---------------------------------------------------------------------------------------------------------------
// Where a paste may go

/// What the focused UI element is, as far as pasting is concerned.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Focus {
    Editable,
    NotEditable,
    Secure,
    Unknown,
}

/// What UI Automation told us about the focused element (`IUIAutomationElement`).
#[derive(Clone, Copy, Debug, Default)]
pub struct UiaFacts {
    /// There is a focused element and we could read it. False on no answer, a timeout, or an elevated target.
    pub has_element: bool,
    /// `CurrentIsPassword`.
    pub is_password: bool,
    /// `CurrentControlType` (UIA_*ControlTypeId, 50000...).
    pub control_type: i32,
    /// The element has a Value pattern and it is not read-only.
    pub value_settable: bool,
}

pub const UIA_EDIT: i32 = 50004;
pub const UIA_COMBOBOX: i32 = 50003;

/// Classifies the focused element. When unsure the answer is `Unknown`, and `Unknown` pastes: Chromium / Electron apps
/// (WhatsApp, Slack, VS Code, browser pages) often report only a document or a pane, even while a text box has focus.
/// - `Secure`: UIA says it is a password box.
/// - `NotEditable`: only an explicit list of clearly non-text control types, or no focused element at all on the
///   desktop / taskbar (`front_is_shell`).
pub fn classify_focus(f: UiaFacts, front_is_shell: bool) -> Focus {
    if f.has_element && f.is_password {
        return Focus::Secure;
    }
    if !f.has_element {
        return if front_is_shell { Focus::NotEditable } else { Focus::Unknown };
    }
    if f.control_type == UIA_EDIT || f.control_type == UIA_COMBOBOX || f.value_settable {
        return Focus::Editable;
    }
    // Button, CheckBox, Hyperlink, Image, ListItem, List, Menu, MenuBar, MenuItem, ProgressBar, RadioButton, ScrollBar,
    // Slider, Spinner (not Edit), StatusBar, Tab, TabItem, Text, ToolBar, ToolTip, Tree, TreeItem, DataItem (no), Header,
    // HeaderItem, Table, TitleBar, Separator, SplitButton. Window, Pane, Group, Custom, Document stay unknown.
    const NEVER: &[i32] = &[
        50000, 50002, 50005, 50006, 50007, 50008, 50009, 50010, 50011, 50012, 50013, 50014, 50015, 50017, 50018, 50019,
        50020, 50021, 50022, 50023, 50024, 50034, 50035, 50036, 50037, 50038, 50031,
    ];
    if NEVER.contains(&f.control_type) {
        Focus::NotEditable
    } else {
        Focus::Unknown
    }
}

/// What a dictation does at the end. Order matters: a password field wins over everything (nothing is pasted, the
/// clipboard is not touched, the text is not saved); then an app running as administrator (Windows blocks the paste;
/// the card's Copy does the copying); then "no text box" (a terminal is never judged by this).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PasteDecision {
    Secure,
    Elevated,
    NoTarget,
    Paste,
}

pub fn decide(focus: Focus, target_elevated: bool, terminal: bool) -> PasteDecision {
    if focus == Focus::Secure {
        return PasteDecision::Secure;
    }
    if target_elevated {
        return PasteDecision::Elevated;
    }
    if !terminal && focus == Focus::NotEditable {
        return PasteDecision::NoTarget;
    }
    PasteDecision::Paste
}

#[cfg(test)]
mod tests {
    use super::*;

    fn facts(control_type: i32, password: bool, settable: bool) -> UiaFacts {
        UiaFacts { has_element: true, is_password: password, control_type, value_settable: settable }
    }

    #[test]
    fn terminal_rule() {
        for e in ["WindowsTerminal.exe", "conhost.exe", "Code.exe", "Code - Insiders.exe", "cursor.exe", "pwsh.exe", "OpenConsole.exe", "zed.exe"] {
            assert!(is_terminal(Some(e)), "{e}");
        }
        assert!(!is_terminal(Some("notepad.exe")) && !is_terminal(Some("chrome.exe")) && !is_terminal(None) && !is_terminal(Some("")));
    }

    #[test]
    fn terminal_flattens_line_breaks() {
        assert_eq!(for_target("ls\nrm -rf x\n", true), "ls rm -rf x");
        assert_eq!(for_target("a\nb", false), "a\nb");
        assert_eq!(for_target("  a\r\n\r\nb\tc \n", true), "a b c");
        assert_eq!(for_target("\n\n  hi  \n", false), "hi");
    }

    #[test]
    fn plain_text_only() {
        assert_eq!(plain("a\r\nb\rc"), "a\nb\nc");
        assert_eq!(plain("a\u{0}b\u{1b}[31mc"), "ab[31mc");
        assert_eq!(plain("x\u{202E}y\u{200B}z"), "xyz");
        assert_eq!(plain("e\u{200D}f\u{200C}g"), "e\u{200D}f\u{200C}g", "ZWJ / ZWNJ stay");
        assert_eq!(plain("a\u{E0041}b"), "ab", "tag characters go");
        assert_eq!(plain("a\u{2028}b"), "a\nb");
        assert_eq!(plain("tab\there"), "tab\there");
    }

    #[test]
    fn clipboard_uses_crlf() {
        assert_eq!(to_clipboard_newlines("a\nb"), "a\r\nb");
        assert_eq!(to_clipboard_newlines("a\r\nb"), "a\r\nb");
    }

    #[test]
    fn focus_classification() {
        assert_eq!(classify_focus(facts(UIA_EDIT, true, false), false), Focus::Secure, "password box");
        assert_eq!(classify_focus(facts(UIA_EDIT, false, false), false), Focus::Editable);
        assert_eq!(classify_focus(facts(UIA_COMBOBOX, false, false), false), Focus::Editable);
        assert_eq!(classify_focus(facts(50030, false, true), false), Focus::Editable, "a settable value is editable");
        for t in [50030, 50032, 50033, 50026, 50025] {
            assert_eq!(classify_focus(facts(t, false, false), false), Focus::Unknown, "control type {t} pastes");
        }
        for t in [50000, 50002, 50020, 50008, 50011, 50036, 50024, 50015] {
            assert_eq!(classify_focus(facts(t, false, false), false), Focus::NotEditable, "control type {t} is blocked");
        }
        assert_eq!(classify_focus(UiaFacts::default(), false), Focus::Unknown, "no answer: paste anyway");
        assert_eq!(classify_focus(UiaFacts::default(), true), Focus::NotEditable, "desktop / taskbar with nothing focused");
        assert_eq!(classify_focus(UiaFacts { is_password: true, ..Default::default() }, false), Focus::Unknown, "a password flag without an element is ignored");
    }

    #[test]
    fn decisions() {
        use PasteDecision::*;
        assert_eq!(decide(Focus::Secure, false, false), Secure);
        assert_eq!(decide(Focus::Secure, true, true), Secure, "a password field wins over everything");
        assert_eq!(decide(Focus::Editable, true, false), Elevated);
        assert_eq!(decide(Focus::NotEditable, false, false), NoTarget);
        assert_eq!(decide(Focus::NotEditable, false, true), Paste, "terminals are never judged by this");
        assert_eq!(decide(Focus::Editable, false, false), Paste);
        assert_eq!(decide(Focus::Unknown, false, false), Paste);
    }

    #[test]
    fn restore_delays() {
        assert_eq!(restore_delay(Some("notepad.exe")), Duration::from_millis(1000));
        assert_eq!(restore_delay(Some("Chrome.exe")), Duration::from_millis(1500));
        assert_eq!(restore_delay(Some("Slack.exe")), Duration::from_millis(1500));
        assert_eq!(restore_delay(None), Duration::from_millis(1000));
    }
}
