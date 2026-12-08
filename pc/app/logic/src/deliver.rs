//! What a finished dictation does (port of `AppDelegate.deliver` in `App.swift`): paste, statistics, history, overlay,
//! result card. Pure: the app turns the plan into actions.

use serde::Serialize;

/// How a paste ended. Anything but `Pasted` makes the result card stay on screen until it is closed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PasteOutcome {
    Pasted,
    /// No text field has the focus (nothing was pasted, the clipboard was not touched).
    NoTarget,
    /// The app in front runs as administrator: Windows does not let us send keys to it (the clipboard was not touched).
    Elevated,
    /// A password field has the focus: nothing was pasted, the clipboard was not touched, the text is not saved or shown.
    SecureField,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", content = "reason", rename_all = "camelCase")]
pub enum CardKind {
    /// The text was pasted. Informational: fades by itself after a few seconds (hovering keeps it).
    Pasted,
    /// It could not be pasted. Stays until closed: "Not pasted: copy it".
    NotPasted(String),
}

impl CardKind {
    pub fn is_sticky(&self) -> bool {
        matches!(self, CardKind::NotPasted(_))
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum OverlayAction {
    Hide,
    Success,
    Notice(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct DeliveryPlan {
    /// Count the words in the daily stats (counts only, never text).
    pub record_stats: bool,
    /// Keep the text in the history (never for a password field).
    pub save_history: bool,
    pub overlay: OverlayAction,
    pub card: Option<CardKind>,
}

/// `clean` is the trimmed text. `show_card` is the "show result after pasting" setting.
pub fn plan(clean: &str, outcome: PasteOutcome, show_card: bool) -> DeliveryPlan {
    if clean.is_empty() {
        return DeliveryPlan { record_stats: false, save_history: false, overlay: OverlayAction::Notice("No speech heard".into()), card: None };
    }
    match outcome {
        PasteOutcome::SecureField => DeliveryPlan {
            record_stats: true,
            save_history: false,
            overlay: OverlayAction::Notice("Password field: nothing pasted".into()),
            card: None,
        },
        PasteOutcome::Pasted => DeliveryPlan {
            record_stats: true,
            save_history: true,
            overlay: OverlayAction::Success,
            card: if show_card { Some(CardKind::Pasted) } else { None },
        },
        PasteOutcome::NoTarget => DeliveryPlan {
            record_stats: true,
            save_history: true,
            overlay: OverlayAction::Hide,
            card: Some(CardKind::NotPasted("No text box is selected".into())),
        },
        PasteOutcome::Elevated => DeliveryPlan {
            record_stats: true,
            save_history: true,
            overlay: OverlayAction::Hide,
            card: Some(CardKind::NotPasted("That app runs as administrator: Windows blocks pasting".into())),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_text_is_no_speech() {
        let p = plan("", PasteOutcome::Pasted, true);
        assert_eq!(p.overlay, OverlayAction::Notice("No speech heard".into()));
        assert!(!p.save_history && !p.record_stats && p.card.is_none());
    }

    #[test]
    fn password_field_saves_nothing_and_shows_nothing() {
        let p = plan("secret words", PasteOutcome::SecureField, true);
        assert!(!p.save_history, "never in the history");
        assert!(p.card.is_none(), "no card that would show the text");
        assert!(p.record_stats, "the daily count (numbers only) still counts");
        assert_eq!(p.overlay, OverlayAction::Notice("Password field: nothing pasted".into()));
    }

    #[test]
    fn pasted_shows_tick_and_optional_card() {
        let p = plan("hi", PasteOutcome::Pasted, true);
        assert_eq!((p.overlay.clone(), p.card.clone(), p.save_history), (OverlayAction::Success, Some(CardKind::Pasted), true));
        assert_eq!(plan("hi", PasteOutcome::Pasted, false).card, None);
    }

    #[test]
    fn not_pasted_always_shows_a_sticky_card() {
        for o in [PasteOutcome::NoTarget, PasteOutcome::Elevated] {
            let p = plan("hi", o, false);
            assert!(p.card.as_ref().unwrap().is_sticky(), "card even when the setting is off");
            assert!(p.save_history);
            assert_eq!(p.overlay, OverlayAction::Hide);
        }
    }
}
