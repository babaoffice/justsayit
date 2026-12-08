import Foundation

/// The languages the user speaks ("Languages you speak" in Settings), as Whisper language codes.
/// An empty list means Auto: Whisper detects among all of its languages. Saved in UserDefaults under
/// `LanguagePreference.defaultsKey`; the engine reads it for every dictation, so a change applies to the next one.
public enum LanguagePreference {
  public static let defaultsKey = "preferredLanguages"

  public struct Language: Hashable, Sendable, Identifiable {
    public let code: String
    public let english: String
    public let native: String
    public var id: String { code }

    public init(code: String, english: String, native: String) {
      self.code = code; self.english = english; self.native = native
    }

    /// "Cantonese 廣東話"; just "English" when the native name is the same.
    public var display: String { native == english || native.isEmpty ? english : "\(english) \(native)" }

    /// What a chip shows: both names for Cantonese and Mandarin, the native name for Japanese and Korean
    /// ("日本語", "한국어"), the English name for the rest.
    public var chipTitle: String {
      switch code {
      case "yue", "zh": return display
      case "ja", "ko": return native
      default: return english
      }
    }
  }

  /// The quick-pick chips, in order.
  public static let quickPicks = ["yue", "zh", "en", "ja", "ko"]

  /// All of Whisper's languages (99) plus Cantonese ("yue", which Whisper large-v3 and SenseVoice know).
  public static let all: [Language] = [
    ("yue", "Cantonese", "廣東話"), ("zh", "Mandarin", "普通話"), ("en", "English", "English"),
    ("ja", "Japanese", "日本語"), ("ko", "Korean", "한국어"),
    ("af", "Afrikaans", "Afrikaans"), ("sq", "Albanian", "Shqip"), ("am", "Amharic", "አማርኛ"), ("ar", "Arabic", "العربية"),
    ("hy", "Armenian", "Հայերեն"), ("as", "Assamese", "অসমীয়া"), ("az", "Azerbaijani", "Azərbaycanca"),
    ("ba", "Bashkir", "Башҡортса"), ("eu", "Basque", "Euskara"), ("be", "Belarusian", "Беларуская"),
    ("bn", "Bengali", "বাংলা"), ("bs", "Bosnian", "Bosanski"), ("br", "Breton", "Brezhoneg"),
    ("bg", "Bulgarian", "Български"), ("my", "Burmese", "မြန်မာ"), ("ca", "Catalan", "Català"),
    ("hr", "Croatian", "Hrvatski"), ("cs", "Czech", "Čeština"), ("da", "Danish", "Dansk"),
    ("nl", "Dutch", "Nederlands"), ("et", "Estonian", "Eesti"), ("fo", "Faroese", "Føroyskt"),
    ("fi", "Finnish", "Suomi"), ("fr", "French", "Français"), ("gl", "Galician", "Galego"),
    ("ka", "Georgian", "ქართული"), ("de", "German", "Deutsch"), ("el", "Greek", "Ελληνικά"),
    ("gu", "Gujarati", "ગુજરાતી"), ("ht", "Haitian Creole", "Kreyòl ayisyen"), ("ha", "Hausa", "Hausa"),
    ("haw", "Hawaiian", "ʻŌlelo Hawaiʻi"), ("he", "Hebrew", "עברית"), ("hi", "Hindi", "हिन्दी"),
    ("hu", "Hungarian", "Magyar"), ("is", "Icelandic", "Íslenska"), ("id", "Indonesian", "Bahasa Indonesia"),
    ("it", "Italian", "Italiano"), ("jw", "Javanese", "Basa Jawa"), ("kn", "Kannada", "ಕನ್ನಡ"),
    ("kk", "Kazakh", "Қазақша"), ("km", "Khmer", "ខ្មែរ"), ("lo", "Lao", "ລາວ"), ("la", "Latin", "Latina"),
    ("lv", "Latvian", "Latviešu"), ("ln", "Lingala", "Lingála"), ("lt", "Lithuanian", "Lietuvių"),
    ("lb", "Luxembourgish", "Lëtzebuergesch"), ("mk", "Macedonian", "Македонски"), ("mg", "Malagasy", "Malagasy"),
    ("ms", "Malay", "Bahasa Melayu"), ("ml", "Malayalam", "മലയാളം"), ("mt", "Maltese", "Malti"),
    ("mi", "Maori", "Te Reo Māori"), ("mr", "Marathi", "मराठी"), ("mn", "Mongolian", "Монгол"),
    ("ne", "Nepali", "नेपाली"), ("no", "Norwegian", "Norsk"), ("nn", "Nynorsk", "Nynorsk"),
    ("oc", "Occitan", "Occitan"), ("ps", "Pashto", "پښتو"), ("fa", "Persian", "فارسی"), ("pl", "Polish", "Polski"),
    ("pt", "Portuguese", "Português"), ("pa", "Punjabi", "ਪੰਜਾਬੀ"), ("ro", "Romanian", "Română"),
    ("ru", "Russian", "Русский"), ("sa", "Sanskrit", "संस्कृतम्"), ("sr", "Serbian", "Српски"),
    ("sn", "Shona", "ChiShona"), ("sd", "Sindhi", "سنڌي"), ("si", "Sinhala", "සිංහල"), ("sk", "Slovak", "Slovenčina"),
    ("sl", "Slovenian", "Slovenščina"), ("so", "Somali", "Soomaali"), ("es", "Spanish", "Español"),
    ("su", "Sundanese", "Basa Sunda"), ("sw", "Swahili", "Kiswahili"), ("sv", "Swedish", "Svenska"),
    ("tl", "Tagalog", "Tagalog"), ("tg", "Tajik", "Тоҷикӣ"), ("ta", "Tamil", "தமிழ்"), ("tt", "Tatar", "Татарча"),
    ("te", "Telugu", "తెలుగు"), ("th", "Thai", "ไทย"), ("bo", "Tibetan", "བོད་སྐད་"), ("tr", "Turkish", "Türkçe"),
    ("tk", "Turkmen", "Türkmençe"), ("uk", "Ukrainian", "Українська"), ("ur", "Urdu", "اردو"),
    ("uz", "Uzbek", "Oʻzbekcha"), ("vi", "Vietnamese", "Tiếng Việt"), ("cy", "Welsh", "Cymraeg"),
    ("yi", "Yiddish", "ייִדיש"), ("yo", "Yoruba", "Yorùbá"),
  ].map { Language(code: $0.0, english: $0.1, native: $0.2) }

  private static let byCode: [String: Language] = Dictionary(uniqueKeysWithValues: all.map { ($0.code, $0) })

  public static func language(for code: String) -> Language? { byCode[code] }

  /// "Cantonese 廣東話" for a known code, the code itself otherwise.
  public static func displayName(_ code: String) -> String { byCode[code]?.display ?? code }

  /// The English name only ("Cantonese"), for sentences.
  public static func englishName(_ code: String) -> String { byCode[code]?.english ?? code }

  /// Lower-cases the codes and drops empty and repeated ones (keeping the first of each).
  public static func normalized(_ codes: [String]) -> [String] {
    var seen = Set<String>(), out: [String] = []
    for c in codes {
      let code = c.lowercased()
      if !code.isEmpty && seen.insert(code).inserted { out.append(code) }
    }
    return out
  }

  /// The saved choice: only codes Whisper knows, no repeats. Empty = Auto.
  public static func stored(_ defaults: UserDefaults = .standard) -> [String] {
    normalized(defaults.stringArray(forKey: defaultsKey) ?? []).filter { byCode[$0] != nil }
  }

  /// True once the user has chosen (also when they chose Auto, which is saved as an empty list): the first-run
  /// language step is shown only while this is false.
  public static func isSet(_ defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: defaultsKey) != nil
  }

  /// The Primary language: the first of the saved list (nil = Auto).
  public static func primary(_ defaults: UserDefaults = .standard) -> String? { stored(defaults).first }

  public static func save(_ codes: [String], to defaults: UserDefaults = .standard) {
    defaults.set(normalized(codes).filter { byCode[$0] != nil }, forKey: defaultsKey)
  }

  /// Languages suggested by the Mac's language list (`Locale.preferredLanguages`), for the "Use these" line.
  /// A Hong Kong or Macau locale (`en-HK`, `zh-Hant-HK`) means Cantonese; other Chinese is Mandarin. Empty when
  /// nothing maps to a language Whisper knows. At most 4, in the order of the Mac's list.
  public static func suggestion(fromLocales locales: [String]) -> [String] {
    var out: [String] = []
    func add(_ c: String) { if byCode[c] != nil && !out.contains(c) { out.append(c) } }
    for id in locales {
      let parts = id.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
      guard var lang = parts.first?.lowercased() else { continue }
      let region = parts.dropFirst().first { $0.count == 2 }?.uppercased()
      let hongKong = region == "HK" || region == "MO"
      switch lang {
      case "zh": lang = hongKong ? "yue" : "zh"
      case "nb": lang = "no"
      case "fil": lang = "tl"
      case "iw": lang = "he"
      default: break
      }
      if hongKong && lang != "yue" { add("yue") }
      add(lang)
    }
    return Array(out.prefix(4))
  }

  /// SenseVoice-only mode (Whisper not loaded yet): keeps SenseVoice's reported language inside the user's set.
  /// Returns the language to use, or nil when nothing in `preferred` is something SenseVoice transcribes
  /// (zh, yue, en, ja, ko), so the caller keeps its old fallback.
  public static func restrictSenseVoice(reported: String, preferred: [String]) -> String? {
    let supported: Set<String> = ["zh", "yue", "en", "ja", "ko"]
    let usable = normalized(preferred).filter { supported.contains($0) }
    if usable.isEmpty { return nil }
    if usable.contains(reported) { return reported }
    // SenseVoice said Mandarin but only Cantonese is preferred (or the other way round): they are one group.
    if chineseLanguages.contains(reported), usable.contains(where: { chineseLanguages.contains($0) }) {
      return usable.contains("yue") ? "yue" : "zh"
    }
    return usable[0]
  }
}
