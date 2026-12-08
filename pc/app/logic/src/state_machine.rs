//! Which dictation phase we are in and what the dictation key, Esc and the recorder do to it. Port of
//! `DictationStateMachine.swift`: pure (no OS, no audio). The app feeds it events with a timestamp (seconds) and does
//! what the returned `Action` says.
//!
//! ```text
//!   idle --key down--> holding --release >= 0.3 s--> analysing                 (hold to talk)
//!                      holding --release <  0.3 s--> hands-free --key down--> confirming --key up--> analysing  (tap, tap)
//!   holding/hands-free/confirming/analysing --Esc--> idle (cancelled)
//! ```
//!
//! Recording style:
//! - `Both`: the flow above (hold >= 0.3 s = push-to-talk, a short tap = hands-free).
//! - `Tap` (default): key down starts, the release does nothing, the next key down finishes. While the key is still
//!   held in the first 0.3 s another key means a shortcut: quiet cancel. After that other keys never cancel.
//! - `Hold`: key down starts, key up finishes (any length; under 0.3 s of audio the app says "No speech heard").

use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum RecordingStyle {
    /// Tap to start, tap to finish (the default).
    #[default]
    Tap,
    /// Hold to talk, release finishes.
    Hold,
    /// Hold >= 0.3 s is push-to-talk, a short tap is hands-free.
    Both,
}

impl RecordingStyle {
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "tap" => Some(Self::Tap),
            "hold" => Some(Self::Hold),
            "both" => Some(Self::Both),
            _ => None,
        }
    }

    pub fn title(self) -> &'static str {
        match self {
            Self::Tap => "Tap to start, tap to finish",
            Self::Hold => "Hold to talk",
            Self::Both => "Both",
        }
    }

    pub fn detail(self) -> &'static str {
        match self {
            Self::Tap => "Tap the key to start, tap it again to finish.",
            Self::Hold => "Hold the key while you talk, let go to finish.",
            Self::Both => "Hold it to talk, or tap it once to start and again to finish.",
        }
    }
}

/// Holds shorter than this are taps.
pub const TAP_LIMIT: f64 = 0.3;

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Phase {
    Idle,
    Holding { since: f64 },
    HandsFree,
    Confirming,
    Analysing,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Input {
    KeyDown,
    KeyUp,
    /// A key or another modifier while the dictation key was held.
    OtherKey,
    Escape,
    /// The 5-minute cap.
    LimitReached,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    StartRecording,
    EnterHandsFree,
    /// Stop the recorder and send the audio to the engine.
    Finish,
    /// The key was part of a shortcut: drop the audio, no message.
    CancelQuietly,
    /// Esc while recording: drop the audio, show "Cancelled".
    CancelRecording,
    /// Esc while analysing: forget the result, show "Cancelled".
    CancelAnalysis,
}

#[derive(Clone, Debug)]
pub struct DictationStateMachine {
    /// Set before a recording starts (the app copies it from the settings when idle).
    pub style: RecordingStyle,
    phase: Phase,
}

impl Default for DictationStateMachine {
    fn default() -> Self {
        // The Mac machine starts as `.both` until the app sets the style; the app always sets it. Default to `Both`
        // here too so the ported scripted checks read the same.
        Self { style: RecordingStyle::Both, phase: Phase::Idle }
    }
}

impl DictationStateMachine {
    pub fn new(style: RecordingStyle) -> Self {
        Self { style, phase: Phase::Idle }
    }

    pub fn phase(&self) -> Phase {
        self.phase
    }

    pub fn is_recording(&self) -> bool {
        matches!(self.phase, Phase::Holding { .. } | Phase::HandsFree | Phase::Confirming)
    }

    pub fn is_idle(&self) -> bool {
        self.phase == Phase::Idle
    }

    /// Back to idle: the result arrived, or starting failed.
    pub fn reset(&mut self) {
        self.phase = Phase::Idle;
    }

    pub fn handle(&mut self, input: Input, time: f64) -> Option<Action> {
        use Phase::*;
        match (self.phase, input) {
            (Idle, Input::KeyDown) => {
                self.phase = Holding { since: time };
                Some(Action::StartRecording)
            }

            (Holding { since }, Input::KeyUp) => match self.style {
                RecordingStyle::Tap => {
                    self.phase = HandsFree; // released: recording goes on, the next key down finishes
                    None
                }
                RecordingStyle::Hold => {
                    self.phase = Analysing;
                    Some(Action::Finish)
                }
                RecordingStyle::Both => {
                    if time - since >= TAP_LIMIT {
                        self.phase = Analysing;
                        Some(Action::Finish)
                    } else {
                        self.phase = HandsFree;
                        Some(Action::EnterHandsFree)
                    }
                }
            },
            (Holding { since }, Input::OtherKey) => {
                if self.style == RecordingStyle::Tap && time - since >= TAP_LIMIT {
                    // Not a shortcut any more. The hook stops reporting this press, so no key up will come: treat
                    // it as released.
                    self.phase = HandsFree;
                    return None;
                }
                self.phase = Idle;
                Some(Action::CancelQuietly)
            }

            (HandsFree, Input::KeyDown) => {
                if self.style == RecordingStyle::Tap {
                    self.phase = Analysing; // the second tap finishes at once
                    return Some(Action::Finish);
                }
                self.phase = Confirming;
                None
            }
            (Confirming, Input::KeyUp) => {
                self.phase = Analysing;
                Some(Action::Finish)
            }
            (Confirming, Input::OtherKey) => {
                self.phase = HandsFree;
                None
            }

            (Holding { .. }, Input::LimitReached) | (HandsFree, Input::LimitReached) | (Confirming, Input::LimitReached) => {
                self.phase = Analysing;
                Some(Action::Finish)
            }

            (Holding { .. }, Input::Escape) | (HandsFree, Input::Escape) | (Confirming, Input::Escape) => {
                self.phase = Idle;
                Some(Action::CancelRecording)
            }
            (Analysing, Input::Escape) => {
                self.phase = Idle;
                Some(Action::CancelAnalysis)
            }

            _ => None, // e.g. the key pressed while analysing, Esc while idle
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use Action::*;
    use Input::*;

    fn play(steps: &[(Input, f64)], from: DictationStateMachine) -> (Vec<Action>, DictationStateMachine) {
        let mut m = from;
        let mut out = vec![];
        for (i, t) in steps {
            if let Some(a) = m.handle(*i, *t) {
                out.push(a);
            }
        }
        (out, m)
    }

    fn both() -> DictationStateMachine {
        DictationStateMachine::new(RecordingStyle::Both)
    }
    fn tap() -> DictationStateMachine {
        DictationStateMachine::new(RecordingStyle::Tap)
    }
    fn hold() -> DictationStateMachine {
        DictationStateMachine::new(RecordingStyle::Hold)
    }

    #[test]
    fn both_hold_then_release_confirms() {
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 1.2)], both());
        assert_eq!(a, [StartRecording, Finish]);
        assert_eq!(m.phase(), Phase::Analysing);
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.3)], both());
        assert_eq!(a, [StartRecording, Finish], "exactly 0.3 s confirms");
    }

    #[test]
    fn both_tap_is_hands_free() {
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 0.12)], both());
        assert_eq!(a, [StartRecording, EnterHandsFree]);
        assert_eq!(m.phase(), Phase::HandsFree);
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (KeyDown, 5.0), (KeyUp, 5.08)], both());
        assert_eq!(a, [StartRecording, EnterHandsFree, Finish]);
        assert_eq!(m.phase(), Phase::Analysing);
    }

    #[test]
    fn both_other_keys() {
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (OtherKey, 2.0), (KeyDown, 3.0), (OtherKey, 3.1), (KeyUp, 3.2)], both());
        assert_eq!(a, [StartRecording, EnterHandsFree], "other keys in hands-free do not cancel; key+other on the second press is a shortcut");
        assert_eq!(m.phase(), Phase::HandsFree);
        let (a, m) = play(&[(KeyDown, 0.0), (OtherKey, 0.5), (KeyUp, 0.6)], both());
        assert_eq!(a, [StartRecording, CancelQuietly]);
        assert!(m.is_idle());
    }

    #[test]
    fn escape_everywhere() {
        let (a, m) = play(&[(KeyDown, 0.0), (Escape, 0.5), (KeyUp, 0.6)], both());
        assert_eq!(a, [StartRecording, CancelRecording]);
        assert!(m.is_idle());
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (Escape, 2.0)], both());
        assert_eq!(a, [StartRecording, EnterHandsFree, CancelRecording]);
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (KeyDown, 2.0), (Escape, 2.05)], both());
        assert_eq!(a.last(), Some(&CancelRecording));
        assert!(m.is_idle());
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 1.0), (Escape, 1.5)], both());
        assert_eq!(a, [StartRecording, Finish, CancelAnalysis]);
        assert!(m.is_idle());
        let (a, m) = play(&[(Escape, 0.0), (KeyUp, 1.0), (OtherKey, 2.0)], both());
        assert!(a.is_empty() && m.is_idle(), "Esc, release and other keys do nothing while idle");
    }

    #[test]
    fn key_ignored_while_analysing_and_limit() {
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 1.0), (KeyDown, 2.0), (KeyUp, 2.2)], both());
        assert_eq!(a, [StartRecording, Finish]);
        assert_eq!(m.phase(), Phase::Analysing);
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (LimitReached, 300.0)], both());
        assert_eq!(a, [StartRecording, EnterHandsFree, Finish]);
    }

    #[test]
    fn reset_starts_again() {
        let mut m = both();
        m.handle(KeyDown, 0.0);
        m.handle(KeyUp, 2.0);
        m.reset();
        assert_eq!(m.handle(KeyDown, 3.0), Some(StartRecording));
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.9), (Escape, 1.4), (KeyDown, 2.0), (KeyUp, 2.8)], both());
        // the app resets the machine after Esc while analysing; the machine itself is idle again at once
        assert_eq!(a, [StartRecording, Finish, CancelAnalysis, StartRecording, Finish]);
    }

    #[test]
    fn tap_style() {
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 0.1)], tap());
        assert_eq!(a, [StartRecording]);
        assert_eq!(m.phase(), Phase::HandsFree);
        assert!(m.is_recording());
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (KeyDown, 6.0), (KeyUp, 6.1)], tap());
        assert_eq!(a, [StartRecording, Finish], "the second tap finishes on key down");
        assert_eq!(m.phase(), Phase::Analysing);
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 2.0)], tap());
        assert_eq!(a, [StartRecording], "a long first press is still just a start");
        assert!(m.is_recording());
        let (a, m) = play(&[(KeyDown, 0.0), (KeyDown, 0.02), (KeyDown, 0.04), (KeyUp, 0.1)], tap());
        assert_eq!(a, [StartRecording], "key repeat while held is ignored");
        assert_eq!(m.phase(), Phase::HandsFree);
    }

    #[test]
    fn tap_style_repeats_after_finish() {
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (KeyDown, 1.0), (KeyDown, 1.02), (KeyUp, 1.1), (KeyDown, 1.2)], tap());
        assert_eq!(a, [StartRecording, Finish], "repeats after the finishing tap do not start anything");
    }

    #[test]
    fn tap_style_esc_and_other_keys() {
        let (a, m) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (Escape, 3.0)], tap());
        assert_eq!(a, [StartRecording, CancelRecording]);
        assert!(m.is_idle());
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (OtherKey, 1.0), (OtherKey, 2.0), (KeyDown, 5.0)], tap());
        assert_eq!(a, [StartRecording, Finish], "typing while recording does not cancel");
        let (a, m) = play(&[(KeyDown, 0.0), (OtherKey, 0.1)], tap());
        assert_eq!(a, [StartRecording, CancelQuietly], "another key within 0.3 s is a shortcut");
        assert!(m.is_idle());
        let (a, _) = play(&[(KeyDown, 0.0), (OtherKey, 0.8), (KeyDown, 4.0)], tap());
        assert_eq!(a, [StartRecording, Finish], "another key after 0.3 s does not cancel (and the lost release does not matter)");
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.1), (LimitReached, 300.0)], tap());
        assert_eq!(a, [StartRecording, Finish]);
    }

    #[test]
    fn hold_style() {
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 0.1)], hold());
        assert_eq!(a, [StartRecording, Finish], "a short tap is not hands-free, it finishes");
        let (a, _) = play(&[(KeyDown, 0.0), (KeyUp, 2.0)], hold());
        assert_eq!(a, [StartRecording, Finish]);
    }

    #[test]
    fn style_names() {
        assert_eq!(RecordingStyle::parse("both"), Some(RecordingStyle::Both));
        assert_eq!(RecordingStyle::parse("x"), None);
        assert_eq!(RecordingStyle::default(), RecordingStyle::Tap);
    }
}
