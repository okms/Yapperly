import Foundation

/// What a finished dictation sends to the text provider before it is delivered.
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

  /// Whether a take may send its words to the text provider when it finishes,
  /// so recording can warm that connection while the user speaks.
  public static func mayUseText(_ options: Options) -> Bool {
    options.polish || options.translate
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

/// The Mac's last translation swap, whether it replaced text in a field or only updated the clipboard.
public struct MacCursorSwap: Sendable, Equatable {
  public private(set) var pair: MacTranslationPair
  public private(set) var insertedInField: Bool

  public init(pair: MacTranslationPair, insertedInField: Bool) {
    self.pair = pair
    self.insertedInField = insertedInField
  }

  public var swapButtonTitle: String { pair.toggleTitle }

  public var toastStatus: String {
    if insertedInField {
      return pair.showingTranslation
        ? "Translated to \(pair.target.name)" : "Restored original"
    }
    return pair.showingTranslation
      ? "Copied \(pair.target.name) · ⌘V to paste" : "Copied original · ⌘V to paste"
  }

  public func replacementRange(in state: CursorState, textBeforeCaret: String?) -> NSRange? {
    guard insertedInField,
      let range = state.transcriptRange(for: pair.activeText),
      textBeforeCaret == pair.activeText
    else { return nil }
    return range
  }

  public mutating func applySwap(replacedInField: Bool) -> String {
    let next = pair.toggle()
    insertedInField = replacedInField
    return next
  }
}

extension Options {
  public func selectingMacTranslationTarget(
    _ target: TranslationTarget, phase: Flow.Phase
  ) throws -> Options {
    guard phase == .idle else {
      throw Problem("Finish dictation before changing the translation language.")
    }
    var updated = self
    updated.translationTarget = target
    return updated
  }
}
