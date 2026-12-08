import Foundation

/// How the cleanup model should treat a transcript. (Mode "raw" skips cleanup, so it has no prompt.)
public enum CleanupMode: String, Sendable, CaseIterable {
  /// Fix recognition errors, punctuation and fillers; keep the speaker's own wording.
  case spoken
  /// Turn speech into clean written text.
  case written
}

/// The prompt files and helpers around them. The files live in the package resources (`prompts/*.txt`).
public enum Prompts {
  /// Experiments only (`--compare --cfg=prompt=DIR`): when set, prompt files are read from this folder first, so a
  /// prompt can be tried without a rebuild. The app never sets it.
  nonisolated(unsafe) public static var overrideDirectory: URL?

  /// The raw template for a prompt file, e.g. `template(named: "spoken_other")`. Throws if the resource is missing.
  public static func template(named name: String) throws -> String {
    if let dir = overrideDirectory {
      let f = dir.appendingPathComponent(name + ".txt")
      if let s = try? String(contentsOf: f, encoding: .utf8) { return s }
    }
    guard let url = JSIResources.bundle?.url(forResource: name, withExtension: "txt", subdirectory: "prompts") else {
      throw PromptError.missingResource(name)
    }
    return try String(contentsOf: url, encoding: .utf8)
  }
}

/// Errors from loading prompts.
public enum PromptError: Error, Equatable, CustomStringConvertible {
  case missingResource(String)
  public var description: String {
    switch self {
    case .missingResource(let n): return "missing prompt resource \(n).txt"
    }
  }
}

/// Builds the chat messages for the cleanup model.
///
/// The system prompt is `<mode>.txt` for Chinese and Cantonese (zh, yue) and `<mode>_other.txt` for every other
/// language, with `{vocab}` replaced by the vocabulary joined with ", " and `{lang}` by the language code
/// ("unknown" if empty). The user message is the transcript wrapped as `<<<text>>>`.
///
/// With `alt` (a second recogniser's transcript of the same speech, Chinese only) the prompt is `<mode>_fuse.txt` and
/// the user message holds both: `A: <<<text>>>` and `B: <<<alt>>>`. The reply is still the corrected A.
public func buildCleanupPrompt(mode: CleanupMode, lang: String, vocab: [String], text: String, alt: String? = nil) throws
  -> (system: String, user: String)
{
  let fused = alt != nil && isChinese(lang)
  let name = isChinese(lang) ? mode.rawValue + (fused ? "_fuse" : "") : "\(mode.rawValue)_other"
  let system = try Prompts.template(named: name)
    .replacingOccurrences(of: "{vocab}", with: Prompts.vocabList(vocab))
    .replacingOccurrences(of: "{lang}", with: lang.isEmpty ? "unknown" : lang)
  if fused, let alt { return (system, "A: <<<\(Prompts.defang(text))>>>\nB: <<<\(Prompts.defang(alt))>>>") }
  return (system, "<<<\(Prompts.defang(text))>>>")
}

extension Prompts {
  /// The vocabulary list that goes into the system prompt may not be longer than this many characters.
  public static let maxVocabChars = 1200

  /// Breaks up the start of a chat-template control token (`<|im_start|>`, `<|endoftext|>`...) so that text from the
  /// user or from `vocab.txt` can never be read by the model as one: `<|` becomes `< |`.
  public static func defang(_ s: String) -> String {
    s.replacingOccurrences(of: "<|", with: "< |")
  }

  /// The words joined with ", ", control tokens defanged, cut to `maxVocabChars` at a whole word (never mid-word).
  public static func vocabList(_ words: [String]) -> String {
    var out = ""
    for w in words {
      let word = defang(w)
      let next = out.isEmpty ? word : out + ", " + word
      if next.count > maxVocabChars { break }
      out = next
    }
    return out
  }
}

/// Cleans up what the model returned: removes `<think>…</think>` blocks, surrounding `<<<` `>>>` and whitespace.
public func stripModelOutput(_ output: String) -> String {
  var s = output
  // Complete think blocks, then an unclosed one (cut off by the token limit), then a stray closing tag.
  s = s.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: [.regularExpression, .caseInsensitive])
  if let r = s.range(of: "<think>", options: .caseInsensitive) { s = String(s[..<r.lowerBound]) }
  if let r = s.range(of: "</think>", options: [.caseInsensitive, .backwards]) { s = String(s[r.upperBound...]) }
  s = s.trimmingCharacters(in: .whitespacesAndNewlines)
  if s.hasPrefix("<<<") { s.removeFirst(3) }
  if s.hasSuffix(">>>") { s.removeLast(3) }
  return s.trimmingCharacters(in: .whitespacesAndNewlines)
}
