import Foundation

/// Device operations stay in the app. A request can succeed without changing any text.
@MainActor public protocol CursorDestination {
  /// False means the edit was rejected and another method may be attempted safely.
  func requestInsertion(_ text: String) -> Bool
  func confirmInsertion(_ text: String) async -> Bool
  func copy(_ text: String, forPaste: Bool) -> Bool
  func requestPaste() -> Bool
  func ownsCopy(_ text: String) -> Bool
  func restoreClipboard()
}

public enum Delivery: Sendable {
  case insert, clipboard, review
  public static let defaultPasteFallback = true

  public static func choose(sameApp: Bool, sameField: Bool, secure: Bool, canInsert: Bool)
    -> Delivery
  {
    sameApp && sameField && !secure && canInsert ? .insert : .clipboard
  }

  @MainActor public func perform(
    _ text: String, to target: any CursorDestination, allowPaste: Bool
  ) async -> Delivery {
    guard self != .review, !Task.isCancelled,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return .review }

    var tryPaste = false
    if self == .insert {
      if target.requestInsertion(text) {
        if await target.confirmInsertion(text) { return .insert }
        // An acknowledged or timed-out write may still land later. Never duplicate it.
      } else {
        tryPaste = allowPaste
      }
    }
    guard !Task.isCancelled, target.copy(text, forPaste: tryPaste) else { return .review }
    if tryPaste, target.ownsCopy(text), target.requestPaste(),
      await target.confirmInsertion(text)
    {
      if target.ownsCopy(text) { target.restoreClipboard() }
      return .insert
    }
    return target.ownsCopy(text) ? .clipboard : .review
  }
}

/// AX text offsets are UTF-16. Retain only cursor metadata, never the editor's document.
public struct CursorState: Equatable, Sendable {
  public let selection: NSRange?
  public let count: Int?

  public init(selection: NSRange?, count: Int?) {
    self.selection = selection
    self.count = count
  }

  public func confirms(_ text: String, after: Self, inserted: String?) -> Bool {
    guard !text.isEmpty, inserted == nil || inserted == text else { return false }
    let added = text.utf16.count
    let replaced = selection?.length ?? 0
    if let count, let newCount = after.count {
      guard newCount - count == added - replaced else { return false }
      if count != newCount { return true }
    }
    guard let selection, let caret = after.selection, caret.length == 0 else { return false }
    return selection != caret && caret.location - selection.location == added
  }
}
