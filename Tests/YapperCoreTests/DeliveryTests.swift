import Foundation
import Testing
import YapperCore

@Test func onlyTheOriginalUnprotectedFieldMayReceiveTextOtherwiseCopy() {
  #expect(
    Delivery.choose(sameApp: true, sameField: true, secure: false, canInsert: true) == .insert)
  #expect(
    Delivery.choose(sameApp: false, sameField: true, secure: false, canInsert: true) == .clipboard)
  #expect(
    Delivery.choose(sameApp: true, sameField: false, secure: false, canInsert: true) == .clipboard)
  #expect(Delivery.choose(sameApp: true, sameField: true, secure: true, canInsert: true) == .clipboard)
  #expect(
    Delivery.choose(sameApp: true, sameField: false, secure: false, canInsert: false) == .clipboard)
  #expect(
    Delivery.choose(sameApp: false, sameField: false, secure: false, canInsert: false) == .clipboard)
}

@MainActor
private final class Editor: CursorDestination {
  var acceptsDirect = false
  var confirms = false
  var pasteAllowed = true
  var copyAllowed = true
  var newClipboardOwner = false
  var clipboard = "previous"
  var attempts = [String]()

  func requestInsertion(_ text: String) -> Bool {
    attempts.append("insert")
    return acceptsDirect
  }
  func confirmInsertion(_ text: String) async -> Bool {
    attempts.append("verify")
    if newClipboardOwner { clipboard = "new copy" }
    return confirms
  }
  func copy(_ text: String, forPaste: Bool) -> Bool {
    attempts.append(forPaste ? "prepare" : "copy")
    guard copyAllowed else { return false }
    clipboard = text
    return true
  }
  func requestPaste() -> Bool {
    attempts.append("paste")
    return pasteAllowed
  }
  func ownsCopy(_ text: String) -> Bool { clipboard == text }
  func restoreClipboard() {
    attempts.append("restore")
    clipboard = "previous"
  }
}

@MainActor @Test func fallbackPasteRequiresFailedInsertionAndPermission() async {
  let target = Editor()
  #expect(await Delivery.clipboard.perform("one", to: target, allowPaste: true) == .clipboard)
  #expect(target.attempts == ["copy"])
  #expect(target.clipboard == "one")
  target.attempts = []
  #expect(await Delivery.insert.perform("two", to: target, allowPaste: false) == .clipboard)
  #expect(target.clipboard == "two")
  #expect(target.attempts == ["insert", "copy"])
  target.attempts = []
  target.acceptsDirect = true
  target.confirms = true
  #expect(await Delivery.insert.perform("three", to: target, allowPaste: true) == .insert)
  #expect(target.attempts == ["insert", "verify"])
  #expect(target.clipboard == "two")
}

@MainActor @Test func acceptedButUnconfirmedDirectWriteCopiesWithoutSendingTwice() async {
  let target = Editor()
  target.acceptsDirect = true
  #expect(await Delivery.insert.perform("four", to: target, allowPaste: true) == .clipboard)
  #expect(target.attempts == ["insert", "verify", "copy"])
  #expect(target.clipboard == "four")
}

@MainActor @Test func onlyConfirmedPasteRestoresThePreviousClipboard() async {
  let target = Editor()
  target.confirms = true
  #expect(await Delivery.insert.perform("five", to: target, allowPaste: true) == .insert)
  #expect(target.attempts == ["insert", "prepare", "paste", "verify", "restore"])
  #expect(target.clipboard == "previous")
}

@MainActor @Test func postingOrAbortingAPasteWithoutAnEditLeavesTheTranscriptOnTheClipboard() async {
  for allowed in [true, false] {
    let target = Editor()
    target.pasteAllowed = allowed
    #expect(await Delivery.insert.perform("six", to: target, allowPaste: true) == .clipboard)
    #expect(target.clipboard == "six")
    #expect(!target.attempts.contains("restore"))
  }
}

@MainActor @Test func newerClipboardWritesWinEvenWhenThePasteIsConfirmed() async {
  for confirmed in [true, false] {
    let target = Editor()
    target.newClipboardOwner = true
    target.confirms = confirmed
    let result = await Delivery.insert.perform("seven", to: target, allowPaste: true)
    #expect(result == (confirmed ? .insert : .review))
    #expect(target.clipboard == "new copy")
    #expect(!target.attempts.contains("restore"))
  }
}

@MainActor @Test func copyFailureDoesNotClaimSuccessOrPasteUnrelatedContent() async {
  let target = Editor()
  target.copyAllowed = false
  #expect(await Delivery.insert.perform("eight", to: target, allowPaste: true) == .review)
  #expect(target.attempts == ["insert", "prepare"])
  #expect(target.clipboard == "previous")
  target.attempts = []
  #expect(await Delivery.insert.perform("  \n", to: target, allowPaste: true) == .review)
  #expect(target.attempts.isEmpty)
}

@Test func cursorEvidenceUsesUTF16AndAccountsForReplacedText() {
  let before = CursorState(selection: NSRange(location: 5, length: 2), count: 9)
  let after = CursorState(selection: NSRange(location: 8, length: 0), count: 10)
  #expect(before.confirms("🎙a", after: after, inserted: "🎙a"))
  #expect(before.confirms("🎙a", after: after, inserted: nil))
  #expect(!before.confirms("🎙a", after: before, inserted: nil))
  #expect(!before.confirms("🎙a", after: after, inserted: "abc"))
  let unchanged = CursorState(selection: NSRange(location: 2, length: 0), count: 9)
  #expect(!unchanged.confirms("hi", after: unchanged, inserted: "hi"))
  let unavailable = CursorState(selection: nil, count: nil)
  #expect(!unavailable.confirms("hi", after: unavailable, inserted: nil))
  #expect(!before.confirms("hi", after: before, inserted: nil))
  #expect(before.confirms("hi", after: .init(selection: NSRange(location: 7, length: 0), count: 9), inserted: "hi"))
}

@MainActor @Test func anUnsetPastePreferenceTriesTheOriginalEditorAndHonorsOptOut() async {
  let editor = Editor()
  editor.confirms = true
  #expect(await Delivery.insert.perform("text", to: editor, allowPaste: Delivery.defaultPasteFallback) == .insert)
  #expect(editor.attempts.contains("paste"))
  editor.attempts = []
  #expect(await Delivery.insert.perform("text", to: editor, allowPaste: false) == .clipboard)
  #expect(!editor.attempts.contains("paste"))
}
