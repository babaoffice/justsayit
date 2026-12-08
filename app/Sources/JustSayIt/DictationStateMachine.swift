import Foundation

/// Which dictation phase we are in and what the Right Option key, Esc and the recorder do to it. Pure Swift (no
/// AppKit, no audio): the app feeds it events with a timestamp and does what the returned `Action` says, and
/// `--selftest-ui` replays scripted key sequences through it.
///
///   idle --⌥ down--> holding --release >= 0.3 s--> analysing                 (hold to talk)
///                    holding --release <  0.3 s--> handsFree --⌥ down--> confirming --⌥ up--> analysing  (tap, tap)
///   holding/handsFree/confirming/analysing --Esc--> idle (cancelled)
///
/// Recording style (`style`):
///   .both  the flow above (hold >= 0.3 s = push-to-talk, a short tap = hands-free).
///   .tap   idle --key down--> holding (recording starts) --key up--> handsFree (nothing happens) --key down--> analysing.
///          While the key is still held in the first 0.3 s another key means a shortcut (⌥ + arrow): quiet cancel.
///          After that, and after the release, other keys never cancel (he may be typing while he records).
///   .hold  idle --key down--> holding --key up--> analysing (any length; under 0.3 s of audio the app says "No speech heard").
///   holding --any other key (⌥ is a shortcut)--> idle (quietly)
///   confirming --any other key--> handsFree (that ⌥ was a shortcut, the recording goes on)
/// How the dictation key starts and ends a recording. Saved in UserDefaults `recordingStyle`.
enum RecordingStyle: String, CaseIterable, Equatable {
  /// Tap to start, tap to finish (the default).
  case tap
  /// Hold to talk, release finishes.
  case hold
  /// Hold >= 0.3 s is push-to-talk, a short tap is hands-free.
  case both

  static let `default` = RecordingStyle.tap
  static let defaultsKey = "recordingStyle"

  var title: String {
    switch self {
    case .tap: return "Tap to start, tap to finish"
    case .hold: return "Hold to talk"
    case .both: return "Both"
    }
  }

  var detail: String {
    switch self {
    case .tap: return "Tap the key to start, tap it again to finish."
    case .hold: return "Hold the key while you talk, let go to finish."
    case .both: return "Hold it to talk, or tap it once to start and again to finish."
    }
  }
}

struct DictationStateMachine {
  /// Set before a recording starts (the app copies it from the settings when idle).
  var style: RecordingStyle = .both

  /// Holds shorter than this are taps.
  static let tapLimit: TimeInterval = 0.3

  enum Phase: Equatable {
    case idle
    case holding(since: TimeInterval)
    case handsFree
    case confirming
    case analysing
  }

  enum Input: Equatable {
    case keyDown
    case keyUp
    /// A key or another modifier while ⌥ was held (reported by `HotkeyMonitor.onCancel`).
    case otherKey
    case escape
    /// The 5-minute cap.
    case limitReached
  }

  enum Action: Equatable {
    case startRecording
    case enterHandsFree
    /// Stop the recorder and send the audio to the engine.
    case finish
    /// ⌥ was part of a shortcut: drop the audio, no message.
    case cancelQuietly
    /// Esc while recording: drop the audio, show "Cancelled".
    case cancelRecording
    /// Esc while analysing: forget the result, show "Cancelled".
    case cancelAnalysis
  }

  private(set) var phase: Phase = .idle

  var isRecording: Bool {
    switch phase {
    case .holding, .handsFree, .confirming: return true
    case .idle, .analysing: return false
    }
  }

  /// Back to idle: the result arrived, or starting failed.
  mutating func reset() { phase = .idle }

  mutating func handle(_ input: Input, at time: TimeInterval) -> Action? {
    switch (phase, input) {
    case (.idle, .keyDown):
      phase = .holding(since: time)
      return .startRecording

    case (.holding(let since), .keyUp):
      switch style {
      case .tap: phase = .handsFree; return nil   // released: recording goes on, the next key down finishes
      case .hold: phase = .analysing; return .finish
      case .both:
        if time - since >= Self.tapLimit { phase = .analysing; return .finish }
        phase = .handsFree
        return .enterHandsFree
      }
    case (.holding(let since), .otherKey):
      if style == .tap, time - since >= Self.tapLimit {
        // Not a shortcut any more. The monitor stops reporting this press, so no key up will come: treat it as released.
        phase = .handsFree
        return nil
      }
      phase = .idle
      return .cancelQuietly

    case (.handsFree, .keyDown):
      if style == .tap { phase = .analysing; return .finish }   // the second tap finishes at once
      phase = .confirming
      return nil
    case (.confirming, .keyUp):
      phase = .analysing
      return .finish
    case (.confirming, .otherKey):
      phase = .handsFree
      return nil

    case (.holding, .limitReached), (.handsFree, .limitReached), (.confirming, .limitReached):
      phase = .analysing
      return .finish

    case (.holding, .escape), (.handsFree, .escape), (.confirming, .escape):
      phase = .idle
      return .cancelRecording
    case (.analysing, .escape):
      phase = .idle
      return .cancelAnalysis

    default:
      return nil   // e.g. ⌥ pressed while analysing, Esc while idle
    }
  }
}
