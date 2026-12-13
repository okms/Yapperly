import Foundation

/// Device operations stay in the app. A request can succeed without changing any text.
@MainActor public protocol CursorDestination {
  /// False means the edit was rejected and another method may be attempted safely.
  func requestInsertion(_ text: String) -> Bool
  func confirmInsertion(_ text: String) async -> Bool
  func confirmInsertion(_ text: String, afterPaste: Bool) async -> Bool
  func copy(_ text: String, forPaste: Bool) -> Bool
  func requestPaste(_ text: String) -> Bool
  func ownsCopy(_ text: String) -> Bool
  func restoreClipboard()
}

public extension CursorDestination {
  func confirmInsertion(_ text: String, afterPaste: Bool) async -> Bool {
    await confirmInsertion(text)
  }
}

public enum Delivery: Sendable {
  case insert, insertedAndCopied, clipboard, copiedUnconfirmed, review
  public static let defaultPasteFallback = true
  public static let webAreaRole = "AXWebArea"

  /// Electron and other web editors may acknowledge a direct write without applying it.
  public static func prefersPaste(electron: Bool, ancestorRoles: [String]) -> Bool {
    electron || ancestorRoles.contains(webAreaRole)
  }

  /// Only a clean confirmed insertion leaves nothing for the user to read on the panel.
  public var dismissesPanelImmediately: Bool { self == .insert }

  public static func choose(
    sameApp: Bool, sameField: Bool, secure: Bool, original: CursorState?, current: CursorState?
  ) -> Delivery {
    guard sameApp, sameField, !secure, let original, original == current else { return .clipboard }
    return .insert
  }

  @MainActor public func perform(
    _ text: String, to target: any CursorDestination, allowPaste: Bool, preferPaste: Bool = false
  ) async -> Delivery {
    guard self == .insert || self == .clipboard, !Task.isCancelled,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return .review }

    let sentEdit = self == .insert && !(preferPaste && allowPaste) && target.requestInsertion(text)
    if sentEdit, await target.confirmInsertion(text, afterPaste: false) { return .insert }

    // An acknowledged or timed-out write may still land later. Never duplicate it.
    let tryPaste = self == .insert && !sentEdit && allowPaste
    guard !Task.isCancelled, target.copy(text, forPaste: tryPaste) else { return .review }
    let sentPaste = tryPaste && target.ownsCopy(text) && target.requestPaste(text)
    if sentPaste, await target.confirmInsertion(text, afterPaste: true) {
      if target.ownsCopy(text) {
        target.restoreClipboard()
        if target.ownsCopy(text) { return .insertedAndCopied }
      }
      return .insert
    }
    guard target.ownsCopy(text) else { return .review }
    return sentEdit || sentPaste ? .copiedUnconfirmed : .clipboard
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

  /// Web editors can discard a placeholder and reset the insertion point during paste.
  public func transcriptRange(for text: String) -> NSRange? {
    let length = text.utf16.count
    guard length > 0, let selection, selection.length == 0, selection.location >= length
    else { return nil }
    return NSRange(location: selection.location - length, length: length)
  }

  /// inserted is the range immediately preceding the resulting caret.
  public func confirms(_ text: String, after: Self, inserted: String?) -> Bool {
    guard !text.isEmpty, after != self else { return false }
    if let inserted {
      return after.transcriptRange(for: text) != nil && inserted == text
    }
    // Editors that do not expose range text still need consistent cursor metadata.
    let added = text.utf16.count
    let replaced = selection?.length ?? 0
    var lengthChanged = false
    if let count, let newCount = after.count {
      guard newCount - count == added - replaced else { return false }
      lengthChanged = count != newCount
    }
    guard let selection, let caret = after.selection else { return lengthChanged }
    // A selection can collapse to its end without replacing anything.
    if added == replaced { return false }
    return caret.length == 0 && caret.location - selection.location == added
  }
}

public enum ClipboardSnapshot {
  /// A promised format may never materialize. Keep all readable formats in their original order.
  /// An empty board can be restored by clearing it. An unreadable board cannot.
  public static func readable<Format>(
    allowRead: Bool, read: () -> [[(Format, Data?)]]?
  ) -> [[(Format, Data)]]? {
    guard allowRead, let items = read() else { return nil }
    let snapshot = items.compactMap { item -> [(Format, Data)]? in
      let available = item.compactMap { type, data in data.map { (type, $0) } }
      return available.isEmpty ? nil : available
    }
    return snapshot.isEmpty && !items.isEmpty ? nil : snapshot
  }
}
