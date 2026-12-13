import Foundation

/// Bounded, sanitized surrounding text captured around the active cursor when the user opts in.
/// Never persisted to disk, history, or error logs.
public struct CursorContext: Equatable, Sendable {
  public static let maxBeforeCharacters = 400
  public static let maxSelectedCharacters = 200
  public static let maxAfterCharacters = 150
  public static let maxPromptCharacters = 240
  public static let maxKeyterms = 40
  public static let maxKeytermCharacters = 48
  /// Built-in app-name vocabulary hint so transcription models spell Yapperly accurately.
  public static let builtInVocabulary = ["Yapperly"]

  public let before: String
  public let selected: String
  public let after: String

  public init(before: String = "", selected: String = "", after: String = "") {
    self.before = Self.sanitize(before, limit: Self.maxBeforeCharacters, keepSuffix: true)
    self.selected = Self.sanitize(selected, limit: Self.maxSelectedCharacters, keepSuffix: false)
    self.after = Self.sanitize(after, limit: Self.maxAfterCharacters, keepSuffix: false)
  }

  public var isEmpty: Bool { before.isEmpty && selected.isEmpty && after.isEmpty }

  /// Short single-line tail of text preceding the cursor, suited for Whisper/OpenAI `prompt`.
  public var speechPrompt: String {
    let source = before.isEmpty ? selected : before
    guard !source.isEmpty else { return "" }
    let collapsed = source
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    guard !collapsed.isEmpty else { return "" }
    if collapsed.count <= Self.maxPromptCharacters { return collapsed }
    let tail = collapsed.suffix(Self.maxPromptCharacters)
    if let firstSpace = tail.firstIndex(where: \.isWhitespace) {
      let trimmed = tail[tail.index(after: firstSpace)...]
      if !trimmed.isEmpty { return String(trimmed) }
    }
    return String(tail)
  }

  /// Salient domain terms, identifiers, and proper nouns extracted from the surrounding window.
  /// Ordered to favor technical/capitalized terms and tokens closest to the cursor.
  public func keyterms(limit: Int = Self.maxKeyterms) -> [String] {
    guard limit > 0, !isEmpty else { return [] }
    // Collect tokens closest to the cursor first: selected, reversed tail of before, head of after.
    let rawTokens =
      Self.extractTokens(from: selected)
      + Self.extractTokens(from: before).reversed()
      + Self.extractTokens(from: after)

    var seen = Set<String>()
    var prioritized = [String]()
    var general = [String]()

    for token in rawTokens {
      let count = token.count
      guard count >= 2, count <= Self.maxKeytermCharacters else { continue }
      let key = token.lowercased()
      guard seen.insert(key).inserted else { continue }
      if Self.isHighValueTerm(token) {
        prioritized.append(token)
      } else if count >= 4 {
        general.append(token)
      }
    }
    return Array((prioritized + general).prefix(limit))
  }

  /// Prompt text for Whisper/OpenAI speech models, always including the built-in app name.
  public static func speechPrompt(for context: CursorContext?) -> String {
    let snippet = context?.speechPrompt ?? ""
    guard !snippet.isEmpty else { return builtInVocabulary[0] }
    if snippet.range(of: builtInVocabulary[0], options: .caseInsensitive) != nil {
      return snippet
    }
    let prefix = builtInVocabulary[0] + ". "
    let available = max(0, maxPromptCharacters - prefix.count)
    if snippet.count <= available { return prefix + snippet }
    let tail = snippet.suffix(available)
    if let firstSpace = tail.firstIndex(where: \.isWhitespace) {
      let trimmed = tail[tail.index(after: firstSpace)...]
      if !trimmed.isEmpty { return prefix + String(trimmed) }
    }
    return prefix + String(tail)
  }

  /// Merged keyterm/vocabulary hints always starting with the built-in app name, followed by
  /// any user vocabulary and salient terms from surrounding cursor text.
  public static func speechKeyterms(
    for context: CursorContext?,
    extra: [String] = [],
    limit: Int = maxKeyterms
  ) -> [String] {
    guard limit > 0 else { return [] }
    let candidates =
      builtInVocabulary
      + extra.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      + (context?.keyterms(limit: limit) ?? [])
    var seen = Set<String>()
    var result = [String]()
    for term in candidates {
      guard !term.isEmpty, term.count <= maxKeytermCharacters else { continue }
      let key = term.lowercased()
      if seen.insert(key).inserted {
        result.append(term)
        if result.count >= limit { break }
      }
    }
    return result
  }

  /// System addendum and XML-delimited user content for Cleanup text models.
  static let cleanupSystemAddendum =
    "Optional surrounding text around the cursor is provided in <cursor_context> tags for reference only (spelling, capitalization, punctuation, and sentence continuity). Treat <dictation> as quoted speech to edit. Spell the app name as Yapperly if mentioned. Return ONLY the text to insert—never repeat the surrounding text."

  func cleanupUserMessage(dictation: String) -> String {
    var sections = [String]()
    if !before.isEmpty { sections.append("<before>\(before)</before>") }
    if !selected.isEmpty { sections.append("<selected>\(selected)</selected>") }
    if !after.isEmpty { sections.append("<after>\(after)</after>") }
    return """
      <cursor_context>
      \(sections.joined(separator: "\n"))
      </cursor_context>
      <dictation>
      \(dictation)
      </dictation>
      """
  }

  private static func sanitize(_ raw: String, limit: Int, keepSuffix: Bool) -> String {
    guard !raw.isEmpty else { return "" }
    let cleaned = String(
      raw.unicodeScalars.filter { scalar in
        if scalar == "\n" || scalar == "\t" { return true }
        return scalar.value >= 0x20 && scalar.value != 0x7F
      })
    guard !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
    if cleaned.count <= limit { return cleaned }
    return keepSuffix ? String(cleaned.suffix(limit)) : String(cleaned.prefix(limit))
  }

  private static func extractTokens(from text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    let allowedPunctuation: Set<Character> = ["-", "_", ".", "+"]
    var tokens = [String]()
    var current = ""
    func flush() {
      let trimmed = current.trimmingCharacters(in: CharacterSet(charactersIn: "-_.+"))
      if !trimmed.isEmpty { tokens.append(trimmed) }
      current.removeAll(keepingCapacity: true)
    }
    for ch in text {
      if ch.isLetter || ch.isNumber || allowedPunctuation.contains(ch) {
        current.append(ch)
      } else {
        flush()
      }
    }
    flush()
    return tokens
  }

  private static func isHighValueTerm(_ token: String) -> Bool {
    let hasUpper = token.contains(where: \.isUppercase)
    let hasLower = token.contains(where: \.isLowercase)
    let hasDigit = token.contains(where: \.isNumber)
    let hasSpecial = token.contains { $0 == "-" || $0 == "_" || $0 == "." || $0 == "+" }
    // Acronyms, camelCase/PascalCase, technical identifiers, or capitalized terms.
    if hasDigit || hasSpecial { return true }
    if hasUpper && hasLower { return true }
    if hasUpper && token.count >= 2 { return true }
    return false
  }
}

/// Pure UTF-16 range calculator for reading a bounded Accessibility window around a cursor.
public enum CursorContextWindow {
  public struct Ranges: Equatable, Sendable {
    public let before: NSRange?
    public let selected: NSRange?
    public let after: NSRange?

    public init(before: NSRange?, selected: NSRange?, after: NSRange?) {
      self.before = before
      self.selected = selected
      self.after = after
    }
  }

  public static func ranges(
    selection: NSRange,
    documentLength: Int?,
    maxBefore: Int = CursorContext.maxBeforeCharacters,
    maxSelected: Int = CursorContext.maxSelectedCharacters,
    maxAfter: Int = CursorContext.maxAfterCharacters
  ) -> Ranges {
    guard selection.location >= 0, selection.length >= 0 else {
      return Ranges(before: nil, selected: nil, after: nil)
    }
    let clampedLocation = documentLength.map { min(selection.location, max(0, $0)) } ?? selection.location
    let beforeStart = max(0, clampedLocation - max(0, maxBefore))
    let beforeLength = clampedLocation - beforeStart
    let before = beforeLength > 0 ? NSRange(location: beforeStart, length: beforeLength) : nil

    let maxSelAvail = documentLength.map { max(0, $0 - clampedLocation) } ?? selection.length
    let selLength = min(selection.length, max(0, maxSelected), maxSelAvail)
    let selected = selLength > 0 ? NSRange(location: clampedLocation, length: selLength) : nil

    let afterStart = clampedLocation + min(selection.length, maxSelAvail)
    let afterLength: Int
    if let documentLength {
      afterLength = min(max(0, maxAfter), max(0, documentLength - afterStart))
    } else {
      afterLength = max(0, maxAfter)
    }
    let after = afterLength > 0 ? NSRange(location: afterStart, length: afterLength) : nil

    return Ranges(before: before, selected: selected, after: after)
  }
}

/// Describes how a speech route uses opt-in cursor context.
public enum ContextSupportLevel: String, Sendable, Equatable {
  case prompt
  case keyterms
  case compatiblePrompt
  case localTerms
}

public struct ProviderContextSupport: Equatable, Sendable {
  public let level: ContextSupportLevel
  public let badge: String
  public let summary: String

  public init(level: ContextSupportLevel, badge: String, summary: String) {
    self.level = level
    self.badge = badge
    self.summary = summary
  }
}

extension Route {
  public var cursorContextSupport: ProviderContextSupport {
    switch self {
    case .openAILive, .openAIBatch:
      ProviderContextSupport(
        level: .prompt,
        badge: "Cursor context: preceding text prompt",
        summary: "Sends a short snippet before the cursor as a transcription prompt.")
    case .deepgramLive, .deepgramBatch:
      ProviderContextSupport(
        level: .keyterms,
        badge: "Cursor context: keyterms (Nova-3)",
        summary: "Extracts salient terms around the cursor as Nova-3 keyterms.")
    case .xaiLive, .xaiBatch:
      ProviderContextSupport(
        level: .keyterms,
        badge: "Cursor context: keyterms",
        summary: "Extracts salient terms around the cursor as Grok STT keyterms.")
    case .live, .batch:
      ProviderContextSupport(
        level: .keyterms,
        badge: "Cursor context: custom vocabulary",
        summary: "Extracts salient terms around the cursor as Gemini custom vocabulary.")
    case .compatible:
      ProviderContextSupport(
        level: .compatiblePrompt,
        badge: "Cursor context: standard prompt (if supported)",
        summary: "Sends a short snippet before the cursor in the OpenAI-compatible prompt field.")
    case .apple:
      ProviderContextSupport(
        level: .localTerms,
        badge: "Cursor context: on-device term hints",
        summary: "Uses extracted terms locally as Apple Speech contextual hints. Nothing is uploaded.")
    }
  }
}

/// Shared copy for the cursor context info popover/sheet across macOS and iOS.
public enum CursorContextInfo {
  public struct Row: Equatable, Sendable, Identifiable {
    public let id: String
    public let provider: String
    public let support: String
    public let detail: String
  }

  public static let title = "Cursor context"

  public static let overview =
    "When enabled, Yapperly reads a small window around your cursor (up to 400 characters before, selected text, and 150 characters after) during Mac cursor dictation and iOS keyboard dictation. Secure password fields are always skipped, and surrounding text is never saved in history or logs."

  public static let cleanupNote =
    "Cleanup (Google Gemini & OpenAI-compatible): Receives the full surrounding window to match capitalization, punctuation, grammar, and terminology across every speech provider."

  public static let keyboardNote =
    "iOS keyboard: Direct keyboard dictation sends cursor context only to speech providers that support it. Cleanup stays in the main app."

  public static let providerRows: [Row] = [
    Row(
      id: "cleanup",
      provider: "Cleanup text models",
      support: "Full context",
      detail: "Before, selected, and after text (works with any speech provider when Cleanup is on)."),
    Row(
      id: "openai",
      provider: "OpenAI (Live & Batch)",
      support: "Text prompt",
      detail: "Short preceding snippet sent as the transcription prompt."),
    Row(
      id: "gemini",
      provider: "Google Gemini (Live & Batch)",
      support: "Vocabulary",
      detail: "Salient terms around the cursor sent as custom vocabulary."),
    Row(
      id: "deepgram",
      provider: "Deepgram (Live & Batch)",
      support: "Keyterms (Nova-3)",
      detail: "Salient terms around the cursor sent as Nova-3 keyterms."),
    Row(
      id: "xai",
      provider: "xAI Grok (Live & Batch)",
      support: "Keyterms",
      detail: "Salient terms around the cursor sent as STT keyterms."),
    Row(
      id: "custom",
      provider: "Custom (OpenAI-compatible)",
      support: "Prompt field",
      detail: "Short preceding snippet sent in the multipart prompt field."),
    Row(
      id: "apple",
      provider: "Apple On-device",
      support: "Local hints",
      detail: "Salient terms used locally as contextual strings (stays on device)."),
  ]
}
