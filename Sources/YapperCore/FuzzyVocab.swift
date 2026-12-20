import Foundation

/// Corrects near-miss spellings of dictionary terms in transcribed text. Exact and close matches
/// receive the canonical casing; anything ambiguous or far away is left exactly as spoken.
public struct FuzzyVocabMatcher: Sendable {
  /// Canonical terms: trimmed, deduplicated case-insensitively, kept only when at least four
  /// characters long so short common words are never rewritten.
  public let terms: [String]
  /// Fraction of the longer word allowed as edit distance, clamped to 0...0.5.
  public let maxEditRatio: Double

  public init(terms: [String], maxEditRatio: Double = 0.25) {
    var seen = Set<String>()
    var kept: [String] = []
    for raw in terms {
      let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard term.count >= 4 else { continue }
      if seen.insert(term.lowercased()).inserted { kept.append(term) }
    }
    self.terms = kept
    self.maxEditRatio = Swift.min(Swift.max(maxEditRatio, 0), 0.5)
  }

  /// Optimal string alignment distance on lowercased characters: insert, delete, substitute and
  /// transpose adjacent characters, each costing one.
  public static func damerauLevenshtein(_ lhs: String, _ rhs: String) -> Int {
    let a = Array(lhs.lowercased())
    let b = Array(rhs.lowercased())
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var rowTwoBack: [Int]?
    var previous = Array(0...b.count)
    var current = [Int](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
      current[0] = i
      for j in 1...b.count {
        let substitution = a[i - 1] == b[j - 1] ? 0 : 1
        var value = Swift.min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + substitution)
        if i > 1, let rowTwoBack, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
          value = Swift.min(value, rowTwoBack[j - 2] + 1)
        }
        current[j] = value
      }
      rowTwoBack = previous
      swap(&previous, &current)
    }
    return previous[b.count]
  }

  /// Deterministic ASCII-safe phonetic skeleton: preserves the initial letter, folds diacritics,
  /// drops vowels and duplicate sounds after the first letter, and maps consonant groups the way
  /// Soundex does, so similar-sounding spellings share a key.
  public static func phoneticKey(_ word: String) -> String {
    var key = ""
    var lastCode: Character?
    for character in word.lowercased() {
      let folded = String(character).folding(
        options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
      let letter = folded.first ?? character
      guard letter.isASCII, letter.isLetter else { continue }
      if key.isEmpty {
        key.append(letter)
        lastCode = nil
        continue
      }
      guard let code = phoneticCode(letter) else { continue }
      if code != lastCode {
        key.append(code)
        lastCode = code
      }
    }
    return key
  }

  /// Soundex-style sound group for a lowercased consonant, or nil for vowels and letters Soundex
  /// ignores.
  private static func phoneticCode(_ letter: Character) -> Character? {
    switch letter {
    case "b", "f", "p", "v": return "1"
    case "c", "g", "j", "k", "q", "s", "x", "z": return "2"
    case "d", "t": return "3"
    case "l": return "4"
    case "m", "n": return "5"
    case "r": return "6"
    default: return nil
    }
  }

  /// Rewrites near-miss spellings of dictionary terms while every separator, punctuation mark and
  /// untouched word stays verbatim. Two adjacent words may join into one canonical term when the
  /// join is within one edit; ambiguous or distant candidates are left exactly as spoken.
  public func apply(_ input: String) -> String {
    guard !terms.isEmpty, !input.isEmpty else { return input }
    let tokens = Self.tokens(in: input)
    guard !tokens.isEmpty else { return input }
    var output = ""
    var cursor = input.startIndex
    var index = 0
    while index < tokens.count {
      let token = tokens[index]
      output.append(contentsOf: input[cursor..<token.range.lowerBound])
      if let join = join(at: index, tokens: tokens, input: input) {
        output += join.canonical
        cursor = join.end
        index = join.nextIndex
        continue
      }
      output += replacement(for: token.text) ?? token.text
      cursor = token.range.upperBound
      index += 1
    }
    output.append(contentsOf: input[cursor...])
    return output
  }

  private struct Token {
    let range: Range<String.Index>
    let text: String
  }

  private struct Join {
    let canonical: String
    let end: String.Index
    let nextIndex: Int
  }

  /// Splits into word tokens: runs of letters and digits plus internal hyphens and apostrophes.
  /// Leading and trailing hyphens or apostrophes stay with the surrounding punctuation.
  private static func tokens(in input: String) -> [Token] {
    var result: [Token] = []
    var index = input.startIndex
    let end = input.endIndex
    while index < end {
      guard isWordStart(input[index]) else {
        index = input.index(after: index)
        continue
      }
      var stop = input.index(after: index)
      while stop < end, isWordContinuation(input[stop]) {
        stop = input.index(after: stop)
      }
      // A trailing hyphen or apostrophe belongs to punctuation, not the word.
      while stop > input.index(after: index), isJoiner(input[input.index(before: stop)]) {
        stop = input.index(before: stop)
      }
      result.append(Token(range: index..<stop, text: String(input[index..<stop])))
      index = stop
    }
    return result
  }

  private static func isWordStart(_ character: Character) -> Bool {
    character.isLetter || character.isNumber
  }

  private static func isWordContinuation(_ character: Character) -> Bool {
    isWordStart(character) || isJoiner(character)
  }

  private static func isJoiner(_ character: Character) -> Bool {
    switch character {
    case "-", "'", "\u{2010}", "\u{2011}", "\u{2018}", "\u{2019}", "\u{02BC}", "\u{FF07}":
      return true
    default:
      return false
    }
  }

  /// Matches the next token pair against single-word canonical terms of at least six characters:
  /// an exact case-insensitive hit, or a one-edit hit for terms of at least eight characters
  /// (with a joined length of at least seven, first token >= 3, second token >= 2, and strictly
  /// closer than either token alone) that start or sound alike, never ambiguous.
  private func join(at index: Int, tokens: [Token], input: String) -> Join? {
    guard index + 1 < tokens.count else { return nil }
    let first = tokens[index]
    let second = tokens[index + 1]
    guard String(input[first.range.upperBound..<second.range.lowerBound]) == " " else {
      return nil
    }
    let joined = first.text + second.text
    let joinedKey = joined.lowercased()
    let joinedPhonetic = Self.phoneticKey(joined)
    var bestDistance = Int.max
    var matches: [String] = []
    for term in terms where term.count >= 6 && !term.contains(where: \.isWhitespace) {
      let termKey = term.lowercased()
      let distance = termKey == joinedKey ? 0 : Self.damerauLevenshtein(joined, term)
      guard distance <= 1 else { continue }
      if distance == 1 {
        guard maxEditRatio > 0, term.count >= 8, joined.count >= 7,
          first.text.count >= 3, second.text.count >= 2,
          Self.damerauLevenshtein(first.text, term) > 1,
          Self.damerauLevenshtein(second.text, term) > 1
        else { continue }
        let startsAlike = joinedKey.first == termKey.first
        let soundsAlike = !joinedPhonetic.isEmpty && joinedPhonetic == Self.phoneticKey(term)
        guard startsAlike || soundsAlike else { continue }
      }
      if distance < bestDistance {
        bestDistance = distance
        matches = [term]
      } else if distance == bestDistance {
        matches.append(term)
      }
    }
    guard let canonical = Self.unique(matches) else { return nil }
    return Join(canonical: canonical, end: second.range.upperBound, nextIndex: index + 2)
  }

  /// The canonical spelling of `token`: exact hits take the stored casing, near misses must be
  /// close, sound alike or start alike, and unique at the smallest distance.
  private func replacement(for token: String) -> String? {
    let tokenKey = token.lowercased()
    if let exact = terms.first(where: { $0.lowercased() == tokenKey }) { return exact }
    guard maxEditRatio > 0, token.count >= 4 else { return nil }
    let tokenPhonetic = Self.phoneticKey(token)
    var bestDistance = Int.max
    var matches: [String] = []
    for term in terms where term.count >= 4 && !term.contains(where: \.isWhitespace) {
      let maximum = Swift.min(
        Swift.max(1, Int(floor(Double(Swift.max(token.count, term.count)) * maxEditRatio))), 2)
      let distance = Self.damerauLevenshtein(token, term)
      guard distance <= maximum else { continue }
      let startsAlike = tokenKey.first == term.lowercased().first
      let soundsAlike = !tokenPhonetic.isEmpty && tokenPhonetic == Self.phoneticKey(term)
      guard startsAlike || soundsAlike else { continue }
      if distance < bestDistance {
        bestDistance = distance
        matches = [term]
      } else if distance == bestDistance {
        matches.append(term)
      }
    }
    return Self.unique(matches)
  }

  /// One canonical spelling, or nil when nothing or several different terms claim the match.
  private static func unique(_ matches: [String]) -> String? {
    let keys = Set(matches.map { $0.lowercased() })
    return keys.count == 1 ? matches[matches.startIndex] : nil
  }
}

/// Parses and merges dictionary imports: one term per row, or two columns as phrase,replacement.
/// Accepts RFC 4180 CSV and TSV, skips headers, comments and blanks, and never exceeds the
/// storage limits the writing settings enforce.
public enum VocabCSV: Sendable {
  public struct Parsed: Sendable, Equatable {
    public let vocabulary: [String]
    public let rules: [WritingRules.Entry]
    public init(vocabulary: [String], rules: [WritingRules.Entry]) {
      self.vocabulary = vocabulary
      self.rules = rules
    }
  }

  /// Hard ceiling for one import file, matching a 64 KB upload budget.
  public static let maxBytes = 65_536

  private static let vocabularyByteLimit = 16_000
  private static let headerRows: Set<[String]> = [
    ["term"], ["word"], ["vocabulary"],
    ["phrase", "replacement"], ["spoken", "replacement"], ["from", "to"], ["find", "replace"],
  ]

  /// Splits one import into dictionary terms and replacement rules. Rows keep their first
  /// spelling; duplicates within the import are dropped case-insensitively.
  public static func parse(_ source: String, maxEntries: Int = 500) throws -> Parsed {
    guard source.utf8.count <= maxBytes else {
      throw Problem("Import file is too large (maximum 64 KB).")
    }
    let cleanSource = source.hasPrefix("\u{FEFF}") ? String(source.dropFirst()) : source
    var vocabulary: [String] = []
    var terms = Set<String>()
    var rules: [WritingRules.Entry] = []
    var phrases = Set<String>()
    var headerChecked = false
    for rawLine in cleanSource.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.hasPrefix("#") { continue }
      let columns = splitRow(line)
      let nonEmpty = columns.map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      if !headerChecked, !nonEmpty.isEmpty {
        headerChecked = true
        if headerRows.contains(nonEmpty.map { $0.lowercased() }) { continue }
      }
      switch nonEmpty.count {
      case 0:
        continue
      case 1:
        let term = nonEmpty[0]
        let key = term.lowercased()
        if terms.contains(key) { continue }
        guard vocabulary.count + rules.count < maxEntries else {
          throw Problem("Import at most \(maxEntries) entries at a time.")
        }
        terms.insert(key)
        vocabulary.append(term)
      case 2:
        let phrase = nonEmpty[0]
        let replacement = nonEmpty[1]
        guard !phrase.contains("="), !phrase.contains(where: \.isNewline),
          !replacement.contains(where: \.isNewline)
        else {
          throw Problem("Replacement phrases cannot contain '=' or line breaks.")
        }
        let key = phrase.lowercased()
        if phrases.contains(key) { continue }
        guard vocabulary.count + rules.count < maxEntries else {
          throw Problem("Import at most \(maxEntries) entries at a time.")
        }
        phrases.insert(key)
        rules.append(WritingRules.Entry(phrase: phrase, replacement: replacement))
      default:
        throw Problem(
          "Use one column for dictionary terms or two columns for phrase,replacement.")
      }
    }
    return Parsed(vocabulary: vocabulary, rules: rules)
  }

  /// Combines an import with what the device already stores. Existing spellings and rules win;
  /// the merged result is validated against the same limits the settings enforce.
  public static func merge(
    existingVocabulary: String, existingRules: String, imported: Parsed
  ) throws -> (vocabulary: String, rules: String) {
    var terms: [String] = []
    var seen = Set<String>()
    for raw in (existingVocabulary + "\n" + imported.vocabulary.joined(separator: "\n"))
      .split(whereSeparator: \.isNewline)
    {
      let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !term.isEmpty else { continue }
      if seen.insert(term.lowercased()).inserted { terms.append(term) }
    }
    let vocabulary = terms.joined(separator: "\n")
    guard vocabulary.utf8.count <= vocabularyByteLimit else {
      throw Problem("Use at most 16 KB of dictionary terms.")
    }
    var existing = try WritingRules.parse(existingRules)
    var seenPhrases = Set(existing.map { $0.phrase.lowercased() })
    for rule in imported.rules {
      guard !rule.phrase.contains("="), !rule.phrase.contains(where: \.isNewline),
        !rule.replacement.contains(where: \.isNewline)
      else {
        throw Problem("Replacement phrases cannot contain '=' or line breaks.")
      }
      if seenPhrases.insert(rule.phrase.lowercased()).inserted {
        existing.append(rule)
      }
    }
    let rules = existing.map { "\($0.phrase) = \($0.replacement)" }.joined(separator: "\n")
    _ = try WritingRules(rules)
    return (vocabulary: vocabulary, rules: rules)
  }

  /// One RFC 4180 row: quoted fields keep commas and doubled quotes, and a line with tabs but no
  /// unquoted comma is treated as tab-delimited.
  private static func splitRow(_ line: String) -> [String] {
    if line.contains("\t"), !hasUnquotedComma(line) {
      return splitFields(line, separator: "\t")
    }
    return splitFields(line, separator: ",")
  }

  private static func splitFields(_ line: String, separator: Character) -> [String] {
    let characters = Array(line)
    var fields: [String] = []
    var field = ""
    var quoted = false
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if quoted {
        if character == "\"" {
          if index + 1 < characters.count, characters[index + 1] == "\"" {
            field.append("\"")
            index += 1
          } else {
            quoted = false
          }
        } else {
          field.append(character)
        }
      } else if character == "\"" {
        quoted = true
      } else if character == separator {
        fields.append(field)
        field = ""
      } else {
        field.append(character)
      }
      index += 1
    }
    fields.append(field)
    return fields
  }

  private static func hasUnquotedComma(_ line: String) -> Bool {
    let characters = Array(line)
    var quoted = false
    var index = 0
    while index < characters.count {
      let character = characters[index]
      if character == "\"" {
        if quoted, index + 1 < characters.count, characters[index + 1] == "\"" {
          index += 1
        } else {
          quoted.toggle()
        }
      } else if character == ",", !quoted {
        return true
      }
      index += 1
    }
    return false
  }
}
