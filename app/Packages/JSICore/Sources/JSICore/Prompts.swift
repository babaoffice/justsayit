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
  /// The raw template for a prompt file, e.g. `template(named: "spoken_other")`. Throws if the resource is missing.
  public static func template(named name: String) throws -> String {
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
public func buildCleanupPrompt(mode: CleanupMode, lang: String, vocab: [String], text: String) throws
  -> (system: String, user: String)
{
  let name = isChinese(lang) ? mode.rawValue : "\(mode.rawValue)_other"
  let system = try Prompts.template(named: name)
    .replacingOccurrences(of: "{vocab}", with: vocab.joined(separator: ", "))
    .replacingOccurrences(of: "{lang}", with: lang.isEmpty ? "unknown" : lang)
  return (system, "<<<\(text)>>>")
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
