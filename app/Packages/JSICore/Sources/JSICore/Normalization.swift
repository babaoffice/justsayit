import Foundation

// MARK: - Cantonese orthography

/// True when the text is written Cantonese: it has at least one character that only Cantonese uses
/// (嘅 唔 喺 咗 啲 嗰 哋 佢 冇 嚟 咁 㗎 喎 咩 乜 …). Mandarin and English text has none of them.
public func looksCantonese(_ text: String) -> Bool {
  let markers: Set<Unicode.Scalar> = ["嘅", "唔", "喺", "咗", "啲", "嗰", "哋", "佢", "冇", "嚟", "咁", "㗎", "喎", "咩", "乜", "囉", "啩", "嘢", "睇", "揾", "搵", "諗", "邊"]
  return text.unicodeScalars.contains(where: markers.contains)
}

/// SenseVoice writes Cantonese with some Mandarin look-alikes. When the text is Cantonese (see ``looksCantonese(_:)``):
/// - 系 is written 係 ("但系" → "但係", "真系" → "真係"), except inside the words 體系 學系 水系 語系 門系 系統 系列 系數 系譜,
/// - 噶 (not a word of its own) is the particle 㗎 ("得噶啦" → "得㗎啦").
/// Text with no Cantonese-only character is returned unchanged, so Mandarin 「系統」 and 「關系」 never change.
public func fixCantoneseOrthography(_ text: String) -> String {
  guard looksCantonese(text) else { return text }
  let scalars = Array(text.unicodeScalars)
  let nextBlock: Set<Unicode.Scalar> = ["統", "统", "列", "數", "数", "譜", "谱", "所"]
  let prevBlock: Set<Unicode.Scalar> = ["體", "体", "學", "学", "水", "語", "语", "門", "门", "銀", "银", "太", "陽", "阳"]
  var out = String.UnicodeScalarView()
  for (i, s) in scalars.enumerated() {
    switch s {
    case "系":
      let next = i + 1 < scalars.count ? scalars[i + 1] : nil
      let prev = i > 0 ? scalars[i - 1] : nil
      if (next.map(nextBlock.contains) ?? false) || (prev.map(prevBlock.contains) ?? false) { out.append(s) } else { out.append("係") }
    case "噶":
      out.append("㗎")
    default:
      out.append(s)
    }
  }
  return String(out)
}

// MARK: - Layout

/// The text without its layout: line breaks and list markers ("1. ", "2) ", "- ", "• ", "(a) ") removed, so length and
/// word checks compare the words only. A numbered list or paragraphs must never count as added or dropped content.
public func withoutLayout(_ text: String) -> String {
  guard text.contains("\n") else { return text }
  let marker = try? NSRegularExpression(pattern: #"^\s*(?:\d{1,2}[.)、]\s*|[-•*]\s+|\([a-z]\)\s*)"#)
  var parts: [String] = []
  for line in text.split(whereSeparator: \.isNewline) {
    var l = String(line)
    if let m = marker?.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)), let r = Range(m.range, in: l) { l.removeSubrange(r) }
    l = l.trimmingCharacters(in: .whitespaces)
    if !l.isEmpty { parts.append(l) }
  }
  return parts.joined(separator: " ")
}

// MARK: - Spoken letters and versions

/// SenseVoice spells acronyms out letter by letter and writes versions in words: "a d r" → "ADR", "c t o" → "CTO",
/// "v 四" → "V4", "v 一點八" → "V1.8". Only runs of two or more single Latin letters joined by one space (and one
/// "v" followed by a number) change; real English words ("a", "I") next to a longer word are left alone.
public func normalizeSpokenLetters(_ text: String) -> String {
  var t = text
  // v + number: "v 四", "v4", "v 一點八", "v 1.8"
  if let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z])[vV] ?([0-9零〇一二兩三四五六七八九十]+(?:[點.][0-9零〇一二三四五六七八九]+)?)(?![A-Za-z])"#) {
    let ns = t as NSString
    var result = "", last = 0
    for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
      result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
      var num = ns.substring(with: m.range(at: 1))
      if let d = chineseDigits(num) { num = d }
      result += "V" + num
      last = m.range.location + m.range.length
    }
    result += ns.substring(from: last)
    t = result
  }
  // runs of single letters: "a d r"
  if let re = try? NSRegularExpression(pattern: #"(?<![A-Za-z])(?:[A-Za-z] ){1,}[A-Za-z](?![A-Za-z])"#) {
    let ns = t as NSString
    var result = "", last = 0
    for m in re.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
      result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
      let run = ns.substring(with: m.range)
      let letters = run.replacingOccurrences(of: " ", with: "")
      // "I a" or "a I" in English text is not an acronym: need a Chinese neighbour, or 3+ letters
      var b = m.range.location - 1
      while b >= 0, ns.substring(with: NSRange(location: b, length: 1)) == " " { b -= 1 }
      let before = b >= 0 ? ns.substring(with: NSRange(location: b, length: 1)) : ""
      var a = m.range.location + m.range.length
      while a < ns.length, ns.substring(with: NSRange(location: a, length: 1)) == " " { a += 1 }
      let after = a < ns.length ? ns.substring(with: NSRange(location: a, length: 1)) : ""
      let cjkNeighbour = [before, after].contains { $0.unicodeScalars.first.map { (0x4E00...0x9FFF).contains($0.value) } ?? false }
      result += (letters.count >= 3 || cjkNeighbour) ? letters.uppercased() : run
      last = m.range.location + m.range.length
    }
    result += ns.substring(from: last)
    t = result
  }
  return t
}

// MARK: - Inverse text normalisation (Chinese numerals to digits)

private let numeralDigit: [Character: Int] = ["零": 0, "〇": 0, "一": 1, "二": 2, "兩": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9]
private let numeralUnit: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
private let numeralChars: Set<Character> = Set(numeralDigit.keys).union(numeralUnit.keys).union(["萬", "万", "億", "亿"])

/// "二零二六" → "2026" (digits only, no units); nil when the string has a unit or a non-digit.
func chineseDigits(_ s: String) -> String? {
  var out = ""
  var point = false
  for ch in s {
    if let d = numeralDigit[ch] { out += String(d) }
    else if ch == "點" || ch == "." { if point { return nil }; point = true; out += "." }
    else if ch.isASCII && ch.isNumber { out.append(ch) }
    else { return nil }
  }
  return out.isEmpty ? nil : out
}

/// Value of a Chinese numeral without 萬/億: 十二 → 12, 四十 → 40, 一百二十五 → 125, 二千零二十 → 2020, 一百二 → 120.
/// nil when it is not a well-formed number.
func chineseNumberValue(_ chars: [Character]) -> Int? {
  guard !chars.isEmpty else { return nil }
  // digits with no unit (二零二六, 一二) are positional, not a count
  if chars.count > 1, !chars.contains(where: { numeralUnit[$0] != nil }) { return nil }
  var total = 0, number = 0
  var lastUnit = 0
  var sawUnit = false
  for ch in chars {
    if let d = numeralDigit[ch] {
      number = d
    } else if let u = numeralUnit[ch] {
      if number == 0 && u != 10 { return nil }       // 百 / 千 alone is not a count
      total += (number == 0 ? 1 : number) * u
      number = 0; lastUnit = u; sawUnit = true
    } else { return nil }
  }
  if number > 0 {
    // 一百二 = 120, 一千二 = 1200: a last digit right after a unit is one step down
    if sawUnit, lastUnit >= 100, chars.count >= 2, let prev = chars.dropLast().last, numeralUnit[prev] != nil { total += number * lastUnit / 10 }
    else { total += number }
  }
  return total
}

private func isCJK(_ c: Character) -> Bool {
  guard let u = c.unicodeScalars.first else { return false }
  return (0x4E00...0x9FFF).contains(u.value) || (0x3400...0x4DBF).contains(u.value)
}

/// Writes Chinese numbers as digits where a reader expects them: dates (十二月七號 → 12 月 7 號), clock times (五點鐘),
/// durations (二十分鐘 → 20 分鐘, 三小時, 十秒), percentages (百分之十 → 10%), years (二零二六年 → 2026 年), and any
/// number of 10 or more (四十 → 40, 一百二十 → 120, 二十萬 → 20 萬), with a space between digits and Chinese characters.
/// Single digits (一個, 三次, 第二) stay as words, and so do 十分 (very), 十足, 一些 and the like.
public func inverseTextNormalize(_ text: String) -> String {
  let c = Array(text)
  var out = ""
  var i = 0
  var lastMonthEnd = -100
  func startsWith(_ s: String, at k: Int) -> Bool {
    let a = Array(s)
    return k + a.count <= c.count && Array(c[k..<(k + a.count)]) == a
  }
  /// Digits (and an optional 萬 / 億 / % after them) with a space against Chinese characters on either side.
  func emit(_ digits: String, big: String = "", percent: Bool = false, end: Int) {
    if let last = out.last, isCJK(last) { out += " " }
    out += digits
    if percent { out += "%"; return }
    if !big.isEmpty { out += " " + big; return }
    if end < c.count, isCJK(c[end]) { out += " " }
  }
  while i < c.count {
    // 百分之N
    if startsWith("百分之", at: i) {
      var j = i + 3
      while j < c.count, numeralChars.contains(c[j]) { j += 1 }
      if j > i + 3, let v = chineseNumberValue(Array(c[(i + 3)..<j])) {
        emit(String(v), percent: true, end: j)
        i = j
        continue
      }
    }
    guard numeralChars.contains(c[i]) else { out.append(c[i]); i += 1; continue }
    var j = i
    while j < c.count, numeralChars.contains(c[j]) { j += 1 }
    var run = Array(c[i..<j])
    let prev: Character? = i > 0 ? c[i - 1] : nil
    let next: Character? = j < c.count ? c[j] : nil
    var big = ""   // 萬 / 億 stays as text after the digits
    if let l = run.last, "萬万億亿".contains(l), run.count >= 2 { big = String(l); run.removeLast() }
    let rest = String(c[j...].prefix(3))
    func following(_ words: [String]) -> Bool { words.contains { rest.hasPrefix($0) } }

    var digits: String?
    // a lone 十 right before a Latin word is SenseVoice's "sub" (十 agent = subagent), not ten: the cleanup step fixes it
    let latinNext = j < c.count && ((c[j] == " " && j + 1 < c.count && c[j + 1].isASCII && c[j + 1].isLetter) || (c[j].isASCII && c[j].isLetter))
    if run == ["十"] && latinNext {
      digits = nil
    } else if prev == "第" {
      digits = nil   // 第三, 第二十: ordinals stay
    } else if let v = chineseNumberValue(run) {
      let hasHundred = run.contains { $0 == "百" || $0 == "千" }
      let isMonth = next == "月" && (1...12).contains(v) && !hasHundred
      let isDay = (next == "號" || next == "号") && (1...31).contains(v)
      let isDayAfterMonth = next == "日" && (1...31).contains(v) && i - lastMonthEnd <= 12
      let isClock = following(["點鐘", "點半", "点钟"]) && (1...24).contains(v)
      let isDuration = following(["分鐘", "分钟", "小時", "小时", "秒"]) && v >= 10
      if isMonth { digits = String(v); lastMonthEnd = j }
      else if isDay || isDayAfterMonth || isClock || isDuration { digits = String(v) }
      else if !big.isEmpty { digits = String(v) }
      else if v >= 10, !(next == "分" && !following(["分鐘", "分钟"])), next != "足", next != "全" { digits = String(v) }
    } else if big.isEmpty, run.count >= 4, next == "年", let d = chineseDigits(String(run)) {
      digits = d   // 二零二六年
    }
    if let d = digits {
      emit(d, big: big, end: j)
    } else {
      out += String(c[i..<j])
    }
    i = j
  }
  return out
}
