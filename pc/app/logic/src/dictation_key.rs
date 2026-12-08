//! The dictation key: which key starts and ends a dictation, what the hints say, how it is saved and checked.
//! Port of `DictationKey.swift` + `Hotkey.swift` (the Mac `HotkeyMonitor`), for Windows virtual-key codes.
//!
//! - A single modifier-like key (Right Ctrl by default) is read by the low-level keyboard hook (`WH_KEYBOARD_LL`).
//!   `KeyTracker` is the pure part of that hook: it turns raw key events into `Press` / `Release` / `Cancel` /
//!   `Escape` and says whether the event must be swallowed.
//! - A custom combination such as Ctrl+Alt+Space goes through `RegisterHotKey` (no hook needed for it).
//!
//! PRIVACY (same rule as the Mac file): the hook sees every key, so it learns as little as possible. A key code is used
//! only as the fact "some key was pressed" (and to see Esc and the modifiers); nothing is stored, logged or passed on.

use crate::state_machine::RecordingStyle;

pub const VK_ESCAPE: u32 = 0x1B;
pub const VK_CAPITAL: u32 = 0x14;
pub const VK_LSHIFT: u32 = 0xA0;
pub const VK_RSHIFT: u32 = 0xA1;
pub const VK_LCONTROL: u32 = 0xA2;
pub const VK_RCONTROL: u32 = 0xA3;
pub const VK_LMENU: u32 = 0xA4;
pub const VK_RMENU: u32 = 0xA5;
pub const VK_LWIN: u32 = 0x5B;
pub const VK_RWIN: u32 = 0x5C;

/// A single key that can be the dictation key.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ModifierKey {
    RightCtrl,
    RightAlt,
    RightShift,
    CapsLock,
}

impl ModifierKey {
    pub const ALL: [ModifierKey; 4] = [ModifierKey::RightCtrl, ModifierKey::RightAlt, ModifierKey::RightShift, ModifierKey::CapsLock];

    pub fn vk(self) -> u32 {
        match self {
            Self::RightCtrl => VK_RCONTROL,
            Self::RightAlt => VK_RMENU,
            Self::RightShift => VK_RSHIFT,
            Self::CapsLock => VK_CAPITAL,
        }
    }

    pub fn from_vk(vk: u32) -> Option<Self> {
        Self::ALL.into_iter().find(|k| k.vk() == vk)
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::RightCtrl => "Right Ctrl",
            Self::RightAlt => "Right Alt",
            Self::RightShift => "Right Shift",
            Self::CapsLock => "Caps Lock",
        }
    }

    /// A note for the settings page (None = nothing to say).
    pub fn note(self) -> Option<&'static str> {
        match self {
            Self::RightCtrl => None,
            Self::RightAlt => Some("On many keyboard layouts this is AltGr (used to type @, \u{20AC} and more): it would start a dictation every time."),
            Self::RightShift => None,
            Self::CapsLock => Some("While Caps Lock is the dictation key it no longer turns capital letters on or off."),
        }
    }
}

/// Modifiers of a custom shortcut.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct ShortcutMods(pub u8);

impl ShortcutMods {
    pub const CTRL: u8 = 1;
    pub const ALT: u8 = 2;
    pub const SHIFT: u8 = 4;
    pub const WIN: u8 = 8;

    pub fn new(ctrl: bool, alt: bool, shift: bool, win: bool) -> Self {
        Self((ctrl as u8) * Self::CTRL | (alt as u8) * Self::ALT | (shift as u8) * Self::SHIFT | (win as u8) * Self::WIN)
    }
    pub fn has(self, bit: u8) -> bool {
        self.0 & bit != 0
    }
    pub fn is_empty(self) -> bool {
        self.0 & 0x0F == 0
    }
    /// "Ctrl+Alt+Shift+Win" order, as Windows writes them in menus.
    pub fn names(self) -> Vec<&'static str> {
        let mut v = vec![];
        if self.has(Self::CTRL) {
            v.push("Ctrl");
        }
        if self.has(Self::ALT) {
            v.push("Alt");
        }
        if self.has(Self::SHIFT) {
            v.push("Shift");
        }
        if self.has(Self::WIN) {
            v.push("Win");
        }
        v
    }
    /// The `MOD_*` flags of `RegisterHotKey` (MOD_ALT 1, MOD_CONTROL 2, MOD_SHIFT 4, MOD_WIN 8) plus MOD_NOREPEAT (0x4000).
    pub fn register_hotkey_flags(self) -> u32 {
        let mut m = 0x4000u32;
        if self.has(Self::ALT) {
            m |= 1;
        }
        if self.has(Self::CTRL) {
            m |= 2;
        }
        if self.has(Self::SHIFT) {
            m |= 4;
        }
        if self.has(Self::WIN) {
            m |= 8;
        }
        m
    }
}

/// What starts and ends a dictation: one key (tap / hold) or a custom combination such as Ctrl+Alt+Space.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DictationKey {
    Modifier(ModifierKey),
    Custom { vk: u32, mods: ShortcutMods },
}

impl Default for DictationKey {
    fn default() -> Self {
        DictationKey::Modifier(ModifierKey::RightCtrl)
    }
}

impl DictationKey {
    pub fn is_custom(&self) -> bool {
        matches!(self, DictationKey::Custom { .. })
    }

    /// "Right Ctrl", "Ctrl+Alt+Space": what the hints show.
    pub fn symbol(&self) -> String {
        match self {
            DictationKey::Modifier(m) => m.name().to_string(),
            DictationKey::Custom { vk, mods } => {
                let mut parts: Vec<String> = mods.names().into_iter().map(String::from).collect();
                parts.push(key_name(*vk));
                parts.join("+")
            }
        }
    }

    /// The caps drawn on the Shortcuts card: `["Right Ctrl"]` or `["Ctrl", "Alt", "Space"]`.
    pub fn keycaps(&self) -> Vec<String> {
        match self {
            DictationKey::Modifier(m) => vec![m.name().to_string()],
            DictationKey::Custom { vk, mods } => {
                let mut v: Vec<String> = mods.names().into_iter().map(String::from).collect();
                v.push(key_name(*vk));
                v
            }
        }
    }

    /// "Hold Right Ctrl or tap Right Ctrl · Esc cancels" (the `Both` wording).
    pub fn help_line_both(&self) -> String {
        match self {
            DictationKey::Modifier(_) => format!("Hold {0} or tap {0} \u{b7} Esc cancels", self.symbol()),
            DictationKey::Custom { .. } => format!("Hold or tap {} \u{b7} Esc cancels", self.symbol()),
        }
    }

    /// The hint for the chosen recording style: tray menu, status line, Home.
    pub fn help_line(&self, style: RecordingStyle) -> String {
        match style {
            RecordingStyle::Both => self.help_line_both(),
            RecordingStyle::Tap => format!("Tap {} to start, tap again to finish \u{b7} Esc cancels", self.symbol()),
            RecordingStyle::Hold => format!("Hold {} to talk \u{b7} Esc cancels", self.symbol()),
        }
    }

    /// The overlay's second line while recording.
    pub fn finish_hint(&self, hands_free: bool) -> String {
        if hands_free {
            format!("Tap {} to finish \u{b7} Esc to cancel", self.symbol())
        } else {
            format!("Release {} to finish \u{b7} Esc to cancel", self.symbol())
        }
    }

    // storage ("mod:163" or "custom:32:3")

    pub fn storage(&self) -> String {
        match self {
            DictationKey::Modifier(m) => format!("mod:{}", m.vk()),
            DictationKey::Custom { vk, mods } => format!("custom:{}:{}", vk, mods.0),
        }
    }

    pub fn from_storage(s: &str) -> Option<Self> {
        let p: Vec<&str> = s.split(':').collect();
        if p.len() == 2 && p[0] == "mod" {
            let vk: u32 = p[1].parse().ok()?;
            return ModifierKey::from_vk(vk).map(DictationKey::Modifier);
        }
        if p.len() == 3 && p[0] == "custom" {
            let vk: u32 = p[1].parse().ok()?;
            let raw: u8 = p[2].parse().ok()?;
            let mods = ShortcutMods(raw & 0x0F);
            if validate_custom(vk, mods).is_none() {
                return Some(DictationKey::Custom { vk, mods });
            }
        }
        None
    }
}

/// nil when the combination may be used, else the sentence to show.
pub fn validate_custom(vk: u32, mods: ShortcutMods) -> Option<String> {
    if vk == VK_ESCAPE {
        return Some("Esc cancels a dictation, so it can't be the shortcut.".into());
    }
    if is_modifier_vk(vk) || vk == VK_CAPITAL {
        return Some("Press a normal key together with Ctrl, Alt or Win.".into());
    }
    let ctrl = mods.has(ShortcutMods::CTRL);
    let alt = mods.has(ShortcutMods::ALT);
    let win = mods.has(ShortcutMods::WIN);
    let shift = mods.has(ShortcutMods::SHIFT);
    if !ctrl && !alt && !win {
        return Some(if mods.is_empty() {
            "Hold Ctrl, Alt or Win and press a key.".into()
        } else {
            "Add Ctrl, Alt or Win: Shift alone would block normal typing.".into()
        });
    }
    let only_ctrl = ctrl && !alt && !win && !shift;
    if only_ctrl {
        let reserved: &[(u32, &str)] = &[
            (0x43, "C"), (0x56, "V"), (0x58, "X"), (0x5A, "Z"), (0x59, "Y"), (0x41, "A"), (0x53, "S"), (0x57, "W"),
            (0x46, "F"), (0x4E, "N"), (0x50, "P"), (0x09, "Tab"),
        ];
        if let Some((_, k)) = reserved.iter().find(|(c, _)| *c == vk) {
            return Some(format!("Ctrl+{k} is used by Windows and most apps. Pick another combination."));
        }
        if vk == 0x20 {
            return Some("Ctrl+Space switches the input method. Pick another combination.".into());
        }
    }
    let only_alt = alt && !ctrl && !win && !shift;
    if only_alt {
        let reserved: &[(u32, &str)] = &[(0x09, "Tab"), (0x73, "F4"), (0x1B, "Esc"), (0x20, "Space")];
        if let Some((_, k)) = reserved.iter().find(|(c, _)| *c == vk) {
            return Some(format!("Alt+{k} is used by Windows. Pick another combination."));
        }
    }
    if ctrl && alt && vk == 0x2E {
        return Some("Ctrl+Alt+Delete belongs to Windows. Pick another combination.".into());
    }
    if win && !ctrl && !alt && !shift && vk == 0x4C {
        return Some("Win+L locks the PC. Pick another combination.".into());
    }
    None
}

pub fn is_modifier_vk(vk: u32) -> bool {
    matches!(vk, 0x10 | 0x11 | 0x12 | VK_LSHIFT | VK_RSHIFT | VK_LCONTROL | VK_RCONTROL | VK_LMENU | VK_RMENU | VK_LWIN | VK_RWIN)
}

/// US-layout names for the common keys (virtual-key codes do not change with the layout).
pub fn key_name(vk: u32) -> String {
    match vk {
        0x30..=0x39 | 0x41..=0x5A => ((vk as u8) as char).to_string(),
        0x70..=0x87 => format!("F{}", vk - 0x6F),
        0x20 => "Space".into(),
        0x0D => "Enter".into(),
        0x09 => "Tab".into(),
        0x08 => "Backspace".into(),
        0x2E => "Delete".into(),
        0x2D => "Insert".into(),
        0x24 => "Home".into(),
        0x23 => "End".into(),
        0x21 => "Page Up".into(),
        0x22 => "Page Down".into(),
        0x25 => "\u{2190}".into(),
        0x26 => "\u{2191}".into(),
        0x27 => "\u{2192}".into(),
        0x28 => "\u{2193}".into(),
        0xC0 => "`".into(),
        0xBD => "-".into(),
        0xBB => "=".into(),
        0xDB => "[".into(),
        0xDD => "]".into(),
        0xDC => "\\".into(),
        0xBA => ";".into(),
        0xDE => "'".into(),
        0xBC => ",".into(),
        0xBE => ".".into(),
        0xBF => "/".into(),
        0x1B => "Esc".into(),
        _ => format!("Key {vk}"),
    }
}

/// The virtual-key code for a DOM `KeyboardEvent.code` ("KeyD", "Space", "F5"). The settings page records a new
/// shortcut in the window and sends this code; None = a key we do not know.
pub fn vk_from_dom_code(code: &str) -> Option<u32> {
    if let Some(l) = code.strip_prefix("Key") {
        let c = l.chars().next()?;
        if l.len() == 1 && c.is_ascii_uppercase() {
            return Some(c as u32);
        }
    }
    if let Some(d) = code.strip_prefix("Digit") {
        let c = d.chars().next()?;
        if d.len() == 1 && c.is_ascii_digit() {
            return Some(c as u32);
        }
    }
    if let Some(n) = code.strip_prefix('F') {
        if let Ok(n) = n.parse::<u32>() {
            if (1..=24).contains(&n) {
                return Some(0x6F + n);
            }
        }
    }
    Some(match code {
        "Space" => 0x20,
        "Enter" => 0x0D,
        "Tab" => 0x09,
        "Backspace" => 0x08,
        "Delete" => 0x2E,
        "Insert" => 0x2D,
        "Home" => 0x24,
        "End" => 0x23,
        "PageUp" => 0x21,
        "PageDown" => 0x22,
        "ArrowLeft" => 0x25,
        "ArrowUp" => 0x26,
        "ArrowRight" => 0x27,
        "ArrowDown" => 0x28,
        "Backquote" => 0xC0,
        "Minus" => 0xBD,
        "Equal" => 0xBB,
        "BracketLeft" => 0xDB,
        "BracketRight" => 0xDD,
        "Backslash" => 0xDC,
        "Semicolon" => 0xBA,
        "Quote" => 0xDE,
        "Comma" => 0xBC,
        "Period" => 0xBE,
        "Slash" => 0xBF,
        "Escape" => 0x1B,
        "CapsLock" => VK_CAPITAL,
        "ControlLeft" => VK_LCONTROL,
        "ControlRight" => VK_RCONTROL,
        "ShiftLeft" => VK_LSHIFT,
        "ShiftRight" => VK_RSHIFT,
        "AltLeft" => VK_LMENU,
        "AltRight" => VK_RMENU,
        "MetaLeft" => VK_LWIN,
        "MetaRight" => VK_RWIN,
        _ => return None,
    })
}

// ---------------------------------------------------------------------------------------------------------------
// The pure part of the keyboard hook

/// One raw key event as the hook sees it.
#[derive(Clone, Copy, Debug)]
pub struct RawKey {
    pub vk: u32,
    /// The scan code of `KBDLLHOOKSTRUCT` (0x21D marks the fake Left Ctrl that AltGr sends before Right Alt).
    pub scan: u32,
    pub down: bool,
    /// `LLKHF_INJECTED`: sent by software (our own Ctrl+V, other tools). Never counted.
    pub injected: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HookEvent {
    /// The dictation key went down (alone).
    Press,
    /// The dictation key went up.
    Release,
    /// Another key or modifier while the dictation key was held (a shortcut such as Ctrl+C).
    Cancel,
    /// Esc went down (only reported while the app wants Esc).
    Escape,
}

#[derive(Debug, Default, PartialEq, Eq)]
pub struct Feed {
    pub events: Vec<HookEvent>,
    /// The hook must eat this event (Caps Lock as the dictation key: no LED toggle).
    pub swallow: bool,
}

/// Turns raw key events into `HookEvent`s for a single-key dictation key. Mirrors the Mac `HotkeyMonitor`.
#[derive(Debug)]
pub struct KeyTracker {
    key: Option<ModifierKey>,
    held: bool,
    /// Modifier keys that are down right now (bit per `mod_bit`), not counting the dictation key itself.
    mods: u8,
}

const FAKE_ALTGR_CTRL_SCAN: u32 = 0x21D;

fn mod_bit(vk: u32) -> Option<u8> {
    Some(match vk {
        VK_LSHIFT => 1,
        VK_RSHIFT => 2,
        VK_LCONTROL => 4,
        VK_RCONTROL => 8,
        VK_LMENU => 16,
        VK_RMENU => 32,
        VK_LWIN => 64,
        VK_RWIN => 128,
        _ => return None,
    })
}

impl KeyTracker {
    /// `key` None: no single dictation key (a custom shortcut is used, or none): only Esc is reported.
    pub fn new(key: Option<ModifierKey>) -> Self {
        Self { key, held: false, mods: 0 }
    }

    pub fn set_key(&mut self, key: Option<ModifierKey>) {
        self.key = key;
        self.held = false;
    }

    pub fn is_held(&self) -> bool {
        self.held
    }

    /// Forgets what it thinks is down (after a lock screen, hook timeout...). `mods` is what the system says now.
    pub fn resync(&mut self, mods_down: u8) {
        self.mods = mods_down;
        self.held = false;
    }

    pub fn feed(&mut self, k: RawKey, esc_wanted: bool) -> Feed {
        let mut out = Feed::default();
        if k.injected {
            return out;
        }
        // The fake Left Ctrl of AltGr is not a key the user pressed.
        let fake = k.vk == VK_LCONTROL && k.scan == FAKE_ALTGR_CTRL_SCAN;
        if fake {
            return out;
        }
        let is_dict = self.key.map(|m| m.vk()) == Some(k.vk);
        if is_dict {
            if k.down {
                if !self.held && self.mods == 0 {
                    self.held = true;
                    out.events.push(HookEvent::Press);
                }
                // else: key repeat, or pressed together with another modifier (a shortcut): nothing
            } else if self.held {
                self.held = false;
                out.events.push(HookEvent::Release);
            }
            out.swallow = self.key == Some(ModifierKey::CapsLock);
            return out;
        }
        if let Some(bit) = mod_bit(k.vk) {
            if k.down {
                self.mods |= bit;
            } else {
                self.mods &= !bit;
            }
            if self.held {
                self.held = false;
                out.events.push(HookEvent::Cancel);
            }
            return out;
        }
        if k.down {
            // Esc first, so an Esc that arrives with a held key reads as "Cancelled", not as a shortcut.
            if k.vk == VK_ESCAPE && esc_wanted {
                out.events.push(HookEvent::Escape);
            }
            if self.held {
                self.held = false;
                out.events.push(HookEvent::Cancel);
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use HookEvent::*;

    fn key(vk: u32, down: bool) -> RawKey {
        RawKey { vk, scan: 0, down, injected: false }
    }
    fn feed_all(t: &mut KeyTracker, keys: &[RawKey], esc: bool) -> Vec<HookEvent> {
        keys.iter().flat_map(|k| t.feed(*k, esc).events).collect()
    }

    #[test]
    fn default_key_and_hints() {
        let k = DictationKey::default();
        assert_eq!(k, DictationKey::Modifier(ModifierKey::RightCtrl));
        assert_eq!(k.symbol(), "Right Ctrl");
        assert_eq!(k.help_line(RecordingStyle::Tap), "Tap Right Ctrl to start, tap again to finish \u{b7} Esc cancels");
        assert_eq!(k.help_line(RecordingStyle::Hold), "Hold Right Ctrl to talk \u{b7} Esc cancels");
        assert_eq!(k.help_line(RecordingStyle::Both), "Hold Right Ctrl or tap Right Ctrl \u{b7} Esc cancels");
        assert_eq!(k.finish_hint(true), "Tap Right Ctrl to finish \u{b7} Esc to cancel");
        assert_eq!(k.finish_hint(false), "Release Right Ctrl to finish \u{b7} Esc to cancel");
    }

    #[test]
    fn custom_key_reads_ctrl_alt_space() {
        let combo = DictationKey::Custom { vk: 0x20, mods: ShortcutMods::new(true, true, false, false) };
        assert_eq!(combo.symbol(), "Ctrl+Alt+Space");
        assert_eq!(combo.keycaps(), ["Ctrl", "Alt", "Space"]);
        assert_eq!(combo.help_line(RecordingStyle::Both), "Hold or tap Ctrl+Alt+Space \u{b7} Esc cancels");
    }

    #[test]
    fn keys_survive_saving() {
        for m in ModifierKey::ALL {
            assert_eq!(DictationKey::from_storage(&DictationKey::Modifier(m).storage()), Some(DictationKey::Modifier(m)));
        }
        let combo = DictationKey::Custom { vk: 0x20, mods: ShortcutMods::new(true, true, false, false) };
        assert_eq!(DictationKey::from_storage(&combo.storage()), Some(combo));
        assert_eq!(DictationKey::from_storage("junk"), None);
        assert_eq!(DictationKey::from_storage("mod:999"), None);
        assert_eq!(DictationKey::from_storage("custom:27:2"), None, "Esc can't be saved as a shortcut");
        assert_eq!(ModifierKey::ALL.map(|m| m.vk()), [163, 165, 161, 20]);
    }

    #[test]
    fn validation() {
        let m = ShortcutMods::new;
        assert_eq!(validate_custom(0x44, m(false, true, false, false)), None, "Alt+D");
        assert_eq!(validate_custom(0x20, m(true, true, false, false)), None, "Ctrl+Alt+Space");
        assert!(validate_custom(0x44, m(false, false, false, false)).is_some());
        assert!(validate_custom(0x44, m(false, false, true, false)).is_some());
        for (vk, name) in [(0x43, "C"), (0x56, "V"), (0x58, "X"), (0x5A, "Z"), (0x09, "Tab")] {
            assert_eq!(validate_custom(vk, m(true, false, false, false)), Some(format!("Ctrl+{name} is used by Windows and most apps. Pick another combination.")));
        }
        assert!(validate_custom(0x20, m(true, false, false, false)).is_some(), "Ctrl+Space");
        assert!(validate_custom(0x73, m(false, true, false, false)).is_some(), "Alt+F4");
        assert!(validate_custom(0x1B, m(true, false, false, false)).is_some(), "Esc");
        assert!(validate_custom(VK_RCONTROL, m(true, false, false, false)).is_some(), "a modifier is not the main key");
        assert_eq!(validate_custom(0x43, m(true, false, true, false)), None, "Ctrl+Shift+C is fine");
        assert!(validate_custom(0x2E, m(true, true, false, false)).is_some(), "Ctrl+Alt+Del");
    }

    #[test]
    fn register_hotkey_flags() {
        let all = ShortcutMods::new(true, true, true, true);
        assert_eq!(all.register_hotkey_flags(), 0x4000 | 1 | 2 | 4 | 8);
    }

    #[test]
    fn dom_codes() {
        assert_eq!(vk_from_dom_code("KeyD"), Some(0x44));
        assert_eq!(vk_from_dom_code("Digit5"), Some(0x35));
        assert_eq!(vk_from_dom_code("F5"), Some(0x74));
        assert_eq!(vk_from_dom_code("F24"), Some(0x87));
        assert_eq!(vk_from_dom_code("F25"), None);
        assert_eq!(vk_from_dom_code("Space"), Some(0x20));
        assert_eq!(vk_from_dom_code("Nonsense"), None);
        assert_eq!(key_name(0x44), "D");
        assert_eq!(key_name(0x74), "F5");
        assert_eq!(key_name(0x20), "Space");
    }

    #[test]
    fn tracker_press_and_release() {
        let mut t = KeyTracker::new(Some(ModifierKey::RightCtrl));
        assert_eq!(feed_all(&mut t, &[key(VK_RCONTROL, true), key(VK_RCONTROL, true), key(VK_RCONTROL, false)], false), [Press, Release]);
        assert!(!t.is_held());
    }

    #[test]
    fn tracker_shortcut_cancels() {
        let mut t = KeyTracker::new(Some(ModifierKey::RightCtrl));
        // Right Ctrl + C: Press, then the C key cancels; the release afterwards is silent.
        assert_eq!(feed_all(&mut t, &[key(VK_RCONTROL, true), key(0x43, true), key(0x43, false), key(VK_RCONTROL, false)], false), [Press, Cancel]);
        // Another modifier while held cancels too.
        assert_eq!(feed_all(&mut t, &[key(VK_RCONTROL, true), key(VK_LSHIFT, true), key(VK_LSHIFT, false), key(VK_RCONTROL, false)], false), [Press, Cancel]);
    }

    #[test]
    fn tracker_pressed_with_other_modifier_is_a_shortcut() {
        let mut t = KeyTracker::new(Some(ModifierKey::RightCtrl));
        // Left Shift is down first, then Right Ctrl: not a dictation.
        assert_eq!(feed_all(&mut t, &[key(VK_LSHIFT, true), key(VK_RCONTROL, true), key(VK_RCONTROL, false), key(VK_LSHIFT, false)], false), []);
        // After everything is released, it works again.
        assert_eq!(feed_all(&mut t, &[key(VK_RCONTROL, true), key(VK_RCONTROL, false)], false), [Press, Release]);
    }

    #[test]
    fn tracker_ignores_injected_keys() {
        let mut t = KeyTracker::new(Some(ModifierKey::RightCtrl));
        let inj = |vk, down| RawKey { vk, scan: 0, down, injected: true };
        // Our own Ctrl+V while the key is held must not cancel, and an injected Right Ctrl is no dictation.
        assert_eq!(feed_all(&mut t, &[key(VK_RCONTROL, true), inj(VK_LCONTROL, true), inj(0x56, true), inj(0x56, false), inj(VK_LCONTROL, false)], false), [Press]);
        let mut t2 = KeyTracker::new(Some(ModifierKey::RightCtrl));
        assert_eq!(feed_all(&mut t2, &[inj(VK_RCONTROL, true), inj(VK_RCONTROL, false)], false), []);
    }

    #[test]
    fn tracker_altgr_fake_ctrl() {
        let mut t = KeyTracker::new(Some(ModifierKey::RightAlt));
        let fake = |down| RawKey { vk: VK_LCONTROL, scan: 0x21D, down, injected: false };
        // AltGr sends a fake Left Ctrl before Right Alt: it must not stop Right Alt from being the dictation key.
        assert_eq!(feed_all(&mut t, &[fake(true), key(VK_RMENU, true), key(VK_RMENU, false), fake(false)], false), [Press, Release]);
    }

    #[test]
    fn tracker_escape() {
        let mut t = KeyTracker::new(Some(ModifierKey::RightCtrl));
        assert_eq!(feed_all(&mut t, &[key(VK_ESCAPE, true)], false), [], "not wanted: nothing");
        assert_eq!(feed_all(&mut t, &[key(VK_ESCAPE, true)], true), [Escape]);
        // Esc while the key is held: Esc first, then the cancel (the machine then reads "Cancelled").
        assert_eq!(feed_all(&mut t, &[key(VK_RCONTROL, true), key(VK_ESCAPE, true)], true), [Press, Escape, Cancel]);
    }

    #[test]
    fn tracker_other_keys_are_silent_when_idle() {
        let mut t = KeyTracker::new(Some(ModifierKey::RightCtrl));
        assert_eq!(feed_all(&mut t, &[key(0x41, true), key(0x41, false), key(VK_LCONTROL, true), key(0x43, true), key(0x43, false), key(VK_LCONTROL, false)], true), []);
    }

    #[test]
    fn tracker_caps_lock_is_swallowed() {
        let mut t = KeyTracker::new(Some(ModifierKey::CapsLock));
        let a = t.feed(key(VK_CAPITAL, true), false);
        assert_eq!(a.events, [Press]);
        assert!(a.swallow);
        let b = t.feed(key(VK_CAPITAL, false), false);
        assert_eq!(b.events, [Release]);
        assert!(b.swallow);
        let mut other = KeyTracker::new(Some(ModifierKey::RightCtrl));
        assert!(!other.feed(key(VK_CAPITAL, true), false).swallow);
    }

    #[test]
    fn tracker_without_key_only_reports_esc() {
        let mut t = KeyTracker::new(None);
        assert_eq!(feed_all(&mut t, &[key(VK_RCONTROL, true), key(VK_RCONTROL, false), key(VK_ESCAPE, true)], true), [Escape]);
    }
}
