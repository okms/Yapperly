import Foundation

/// What a finished Mac dictation sends to the text provider before it is delivered.
public enum DictationPostProcess: Sendable, Equatable {
  case none
  case polish
  case translate(TranslationTarget)

  public static func resolve(
    options: Options, translateRequested: Bool, target: TranslationTarget? = nil
  ) -> Self {
    if translateRequested {
      return options.translate ? .translate(target ?? options.translationTarget) : .none
    }
    if options.polish { return .polish }
    return .none
  }
}

/// A finished Mac dictation that can show the translation and the spoken words in turn.
public struct MacTranslationPair: Sendable, Equatable {
  public let original: String
  public let translated: String
  public let target: TranslationTarget
  public private(set) var showingTranslation: Bool

  public init?(original: String, translated: String, target: TranslationTarget) {
    guard !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !translated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return nil }
    self.original = original
    self.translated = translated
    self.target = target
    showingTranslation = true
  }

  public var activeText: String { showingTranslation ? translated : original }
  public var alternateText: String { showingTranslation ? original : translated }
  public var toggleTitle: String { showingTranslation ? "Original" : target.name }
  public mutating func toggle() -> String {
    showingTranslation.toggle()
    return activeText
  }
  public func matches(_ text: String) -> Bool { text == activeText }
}
