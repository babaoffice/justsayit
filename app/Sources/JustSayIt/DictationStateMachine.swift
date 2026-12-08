import Foundation

/// Which dictation phase we are in and what the Right Option key, Esc and the recorder do to it. Pure Swift (no
/// AppKit, no audio): the app feeds it events with a timestamp and does what the returned `Action` says, and
/// `--selftest-ui` replays scripted key sequences through it.
///
///   idle --⌥ down--> holding --release >= 0.3 s--> analysing                 (hold to talk)
///                    holding --release <  0.3 s--> handsFree --⌥ down--> confirming --⌥ up--> analysing  (tap, tap)
///   holding/handsFree/confirming/analysing --Esc--> idle (cancelled)
///   holding --any other key (⌥ is a shortcut)--> idle (quietly)
///   confirming --any other key--> handsFree (that ⌥ was a shortcut, the recording goes on)
struct DictationStateMachine {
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
      if time - since >= Self.tapLimit { phase = .analysing; return .finish }
      phase = .handsFree
      return .enterHandsFree
    case (.holding, .otherKey):
      phase = .idle
      return .cancelQuietly

    case (.handsFree, .keyDown):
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
