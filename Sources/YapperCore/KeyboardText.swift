import Foundation

public enum KeyboardText {
  public static func dictation(_ text: String, before: String?) -> String {
    guard !text.isEmpty else { return text }
    let leading = text.first?.isWhitespace == true
    let tail = before?.last
    let significant = before?.reversed().first { !$0.isWhitespace }
    let needsSpace = !leading && tail.map { !$0.isWhitespace && !"([{\"'“‘/".contains($0) } == true
    var value = text
    if before == nil || significant.map({ ".!?…\n".contains($0) }) == true {
      if let first = value.first, first.isLetter {
        value.replaceSubrange(value.startIndex...value.startIndex, with: String(first).uppercased())
      }
    }
    return (needsSpace ? " " : "") + value
  }

  public static func punctuation(_ mark: String, before: String?) -> (remove: Int, insert: String) {
    guard let before else {
      return (0, mark + (mark == "," || mark == "." || mark == "?" || mark == "!" ? " " : ""))
    }
    let spaces = before.reversed().prefix { $0 == " " }.count
    let automaticSpace = [",", ".", "?", "!", ":", ";"].contains(mark) ? " " : ""
    return (spaces, mark + automaticSpace)
  }
}

public enum KeyboardLayout {
  public static let identifiers = ["en", "fr", "de", "es", "it", "nb", "nn", "da", "sv"]

  public enum Mode: Sendable { case letters, symbols, emoji }

  public static func identifier(for languageTag: String?) -> String {
    guard let languageTag else { return "en" }
    let language = languageTag.lowercased().split(separator: "-").first.map(String.init) ?? "en"
    if language == "no" { return "nb" }
    if identifiers.contains(language) { return language }
    return "en"
  }

  public static func next(after identifier: String) -> String {
    guard let index = identifiers.firstIndex(of: identifier) else { return identifiers[0] }
    return identifiers[(index + 1) % identifiers.count]
  }

  public static func rows(for identifier: String) -> [String] {
    switch identifier {
    case "fr": ["azertyuiop", "qsdfghjklm", "wxcvbn"]
    case "de": ["qwertzuiop", "asdfghjkl", "yxcvbnm"]
    case "es": ["qwertyuiop", "asdfghjklñ", "zxcvbnm"]
    case "it": ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    case "nb", "nn", "no": ["qwertyuiopå", "asdfghjkløæ", "zxcvbnm"]
    case "da": ["qwertyuiopå", "asdfghjklæø", "zxcvbnm"]
    case "sv": ["qwertyuiopå", "asdfghjklöä", "zxcvbnm"]
    default: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    }
  }

  public static func keyTitles(language: String, mode: Mode) -> [String] {
    let titles: [String]
    switch mode {
    case .letters:
      titles = rows(for: identifier(for: language)).enumerated().flatMap { index, row in
        Array(row.map(String.init)) + Array(repeating: "", count: max(0, [11, 11, 9][index] - row.count))
      }
    case .symbols: titles = Array("1234567890@#$&-+()/\\\"':;!?".map(String.init))
    case .emoji:
      titles = [
        "😀", "😂", "🙂", "😉", "😍", "🥰", "😎", "🤔", "😴", "😢", "😭", "😡", "👍", "👎", "👏", "🙏",
        "❤️", "🔥", "🎉", "💯", "✨", "🙌", "🤝", "✅", "❌", "👋",
      ]
    }
    return titles + Array(repeating: "", count: max(0, 31 - titles.count))
  }
}

public struct KeyboardUndoAction: Equatable, Sendable {
  public let deleteCount: Int
  public let restore: String
}

/// A single insertion can be undone only while both surrounding field contexts still match.
public struct KeyboardUndoState: Sendable {
  private var inserted = ""
  private var restore = ""
  private var expectedBeforeSuffix = ""
  private var expectedAfterPrefix = ""
  public init() {}
  public var isEmpty: Bool { inserted.isEmpty }

  public mutating func record(
    inserted: String, restore: String = "", beforeContext: String?, afterContext: String?,
    replacingTrailing: Int = 0
  ) {
    clear()
    guard !inserted.isEmpty, let beforeContext, let afterContext else { return }
    let retained = beforeContext.dropLast(min(replacingTrailing, beforeContext.count))
    self.inserted = inserted
    self.restore = restore
    expectedBeforeSuffix = String(retained.suffix(16))
    expectedAfterPrefix = String(afterContext.prefix(16))
  }

  public func matches(before: String?, after: String?) -> Bool {
    guard !inserted.isEmpty, let before, let after else { return false }
    let expected = expectedBeforeSuffix + inserted
    let beforeMatches = expectedBeforeSuffix.count < 16 ? before == expected : before.hasSuffix(expected)
    let afterMatches = expectedAfterPrefix.count < 16
      ? after == expectedAfterPrefix : after.hasPrefix(expectedAfterPrefix)
    return beforeMatches && afterMatches
  }

  public mutating func take(before: String?, after: String?) -> KeyboardUndoAction? {
    guard matches(before: before, after: after) else {
      clear()
      return nil
    }
    let result = KeyboardUndoAction(deleteCount: inserted.count, restore: restore)
    clear()
    return result
  }

  public mutating func clear() {
    inserted = ""
    restore = ""
    expectedBeforeSuffix = ""
    expectedAfterPrefix = ""
  }
}
