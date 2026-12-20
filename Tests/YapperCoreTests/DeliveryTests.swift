import Foundation
import Testing
import YapperCore

@Test func insertionRequiresTheOriginalFieldAndSelection() {
  let cursor = CursorState(selection: NSRange(location: 0, length: 0), count: 0)
  func destination(app: Bool = true, field: Bool = true, secure: Bool = false,
                   original: CursorState? = nil) -> Delivery {
    Delivery.choose(sameApp: app, sameField: field, secure: secure, original: original, current: cursor)
  }
  #expect(destination(original: cursor) == .insert)
  #expect(destination(app: false, original: cursor) == .clipboard)
  #expect(destination(field: false, original: cursor) == .clipboard)
  #expect(destination(secure: true, original: cursor) == .clipboard)
  #expect(destination() == .clipboard)
  #expect(destination(app: false, field: false) == .clipboard)

  let original = CursorState(selection: NSRange(location: 4, length: 0), count: 12)
  func choice(_ now: CursorState) -> Delivery {
    Delivery.choose(sameApp: true, sameField: true, secure: false, original: original, current: now)
  }
  #expect(choice(original) == .insert)
  #expect(choice(.init(selection: NSRange(location: 1, length: 0), count: 12)) == .clipboard)
  #expect(choice(.init(selection: NSRange(location: 4, length: 5), count: 12)) == .clipboard)
  #expect(choice(.init(selection: original.selection, count: 13)) == .clipboard)
}

@MainActor
private final class Editor: CursorDestination {
  var acceptsDirect = false
  var confirms = false
  var pasteAllowed = true
  var copyAllowed = true
  var newClipboardOwner = false
  var canRestore = true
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
  func requestPaste(_ text: String) -> Bool {
    guard text == clipboard else { return false }
    attempts.append("paste")
    return pasteAllowed
  }
  func ownsCopy(_ text: String) -> Bool { clipboard == text }
  func restoreClipboard() {
    attempts.append("restore")
    guard canRestore else { return }
    clipboard = "previous"
  }
}

@MainActor @Test func pasteOutcomesRespectClipboardOwnership() async {
  let target = Editor()
  target.confirms = true
  target.canRestore = false
  let result = await Delivery.insert.perform("words", to: target, allowPaste: true)
  #expect(result == .insertedAndCopied)
  #expect(target.clipboard == "words")

  do {
    let target = Editor()
    target.confirms = true
    #expect(await Delivery.insert.perform("five", to: target, allowPaste: true) == .insert)
    #expect(target.attempts == ["insert", "prepare", "paste", "verify", "restore"])
    #expect(target.clipboard == "previous")
  }

  for allowed in [true, false] {
    let target = Editor()
    target.pasteAllowed = allowed
    let result = await Delivery.insert.perform("six", to: target, allowPaste: true)
    #expect(result == (allowed ? .copiedUnconfirmed : .clipboard))
    #expect(target.clipboard == "six")
    #expect(!target.attempts.contains("restore"))
  }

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

@MainActor @Test func pasteFallbackRequiresSafeInsertionAndCopy() async {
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

  do {
    let target = Editor()
    target.acceptsDirect = true
    let result = await Delivery.insert.perform("four", to: target, allowPaste: true)
    #expect(result == .copiedUnconfirmed)
    #expect(target.attempts == ["insert", "verify", "copy"])
    #expect(target.clipboard == "four")
  }

  do {
    let target = Editor()
    target.copyAllowed = false
    #expect(await Delivery.insert.perform("eight", to: target, allowPaste: true) == .review)
    #expect(target.attempts == ["insert", "prepare"])
    #expect(target.clipboard == "previous")
    target.attempts = []
    #expect(await Delivery.insert.perform("  \n", to: target, allowPaste: true) == .review)
    #expect(target.attempts.isEmpty)
  }
}

@Test func insertionEvidenceAtTheCaret() {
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

  do {
    let before = CursorState(selection: NSRange(location: 5, length: 0), count: 9)
    let elsewhere = CursorState(selection: NSRange(location: 0, length: 0), count: 11)
    #expect(!before.confirms("hi", after: elsewhere, inserted: nil))
    let selected = CursorState(selection: NSRange(location: 5, length: 2), count: 9)
    let collapsed = CursorState(selection: NSRange(location: 7, length: 0), count: 9)
    #expect(!selected.confirms("hi", after: collapsed, inserted: nil))
    #expect(selected.confirms("hi", after: collapsed, inserted: "hi"))
    #expect(!selected.confirms("hi", after: collapsed, inserted: "no"))
    let countOnly = CursorState(selection: nil, count: 11)
    #expect(before.confirms("hi", after: countOnly, inserted: nil))
  }

  let signal = CursorState(selection: NSRange(location: 7, length: 0), count: 8)
  let filled = CursorState(selection: NSRange(location: 4, length: 0), count: 4)
  #expect(filled.transcriptRange(for: "test") == NSRange(location: 0, length: 4))
  #expect(signal.confirms("test", after: filled, inserted: "test"))
  #expect(!signal.confirms("test", after: filled, inserted: "else"))
  #expect(!signal.confirms("test", after: filled, inserted: nil))
  let draft = CursorState(selection: NSRange(location: 40, length: 0), count: 140)
  for count in [43, 143, 243] {
    let after = CursorState(selection: NSRange(location: 43, length: 0), count: count)
    #expect(after.transcriptRange(for: "🎙a") == NSRange(location: 40, length: 3))
    #expect(draft.confirms("🎙a", after: after, inserted: "🎙a"))
    #expect(!draft.confirms("🎙a", after: after, inserted: "abc"))
  }
}

@MainActor @Test func pastePreferenceDefaultsAndOverrides() async {
  let editor = Editor()
  editor.confirms = true
  #expect(await Delivery.insert.perform("text", to: editor, allowPaste: Delivery.defaultPasteFallback) == .insert)
  #expect(editor.attempts.contains("paste"))
  editor.attempts = []
  #expect(await Delivery.insert.perform("text", to: editor, allowPaste: false) == .clipboard)
  #expect(!editor.attempts.contains("paste"))

  let target = Editor()
  target.acceptsDirect = true
  target.confirms = true
  #expect(await Delivery.insert.perform("words", to: target, allowPaste: false, preferPaste: true) == .insert)
  #expect(target.attempts == ["insert", "verify"])
  target.attempts = []
  #expect(await Delivery.clipboard.perform("words", to: target, allowPaste: true, preferPaste: true) == .clipboard)
  #expect(target.attempts == ["copy"])
}

@Test func clipboardSnapshotPreservesReadableItemsWithoutPrompting() throws {
  let first = Data("first".utf8)
  let second = Data("second".utf8)
  let archived = try #require(ClipboardSnapshot.readable(allowRead: true) {
    [[("plain", first), ("promised", nil)], [("missing", nil)], [("plain", second)]]
  })
  #expect(archived.count == 2)
  #expect(archived.map { $0.map { $0.0 } } == [["plain"], ["plain"]])
  #expect(archived.map { $0.map { $0.1 } } == [[first], [second]])
  #expect(ClipboardSnapshot.readable(allowRead: true) { [[("missing", nil)]] } == nil)
  let empty: [[(String, Data?)]] = []
  #expect(ClipboardSnapshot.readable(allowRead: true) { empty }?.isEmpty == true)

  var reads = 0
  let stored = [[("plain", Optional(Data("previous".utf8)))]]
  for allowed in [false, true] {
    let saved = ClipboardSnapshot.readable(allowRead: allowed) {
      reads += 1
      return stored
    }
    #expect((saved != nil) == allowed)
    #expect(reads == (allowed ? 1 : 0))
  }
}

@MainActor @Test func pasteRoutingForElectronAndWebContent() async {
  let target = Editor()
  target.acceptsDirect = true
  let result = await Delivery.insert.perform("words", to: target, allowPaste: true, preferPaste: true)
  #expect(result == .copiedUnconfirmed)
  #expect(target.attempts == ["prepare", "paste", "verify"])

  // The Teams compose box is an AXTextArea below an AXWebArea in a WebView2 host.
  let teams = ["AXGroup", "AXGroup", "AXWebArea"]
  #expect(Delivery.prefersPaste(electron: false, ancestorRoles: teams))
  #expect(!Delivery.prefersPaste(electron: false, ancestorRoles: ["AXScrollArea", "AXWindow"]))
  #expect(!Delivery.prefersPaste(electron: false, ancestorRoles: []))
  #expect(Delivery.prefersPaste(electron: true, ancestorRoles: []))
}

@Test func placeholderReplacementRequiresExactEvidence() {
  let blank = CursorState(selection: NSRange(location: 0, length: 0), count: 1)
  let filled = CursorState(selection: NSRange(location: 4, length: 0), count: 4)
  #expect(blank.confirms("test", after: filled, inserted: "test"))
  #expect(!blank.confirms("test", after: filled, inserted: nil))
  #expect(!blank.confirms("test", after: filled, inserted: "else"))
  let unmoved = CursorState(selection: blank.selection, count: 4)
  #expect(!blank.confirms("test", after: unmoved, inserted: "test"))

  do {
    // The blank Teams compose box counts its 15-unit placeholder.
    let blank = CursorState(selection: NSRange(location: 0, length: 0), count: 15)
    let filled = CursorState(selection: NSRange(location: 4, length: 0), count: 4)
    #expect(blank.confirms("test", after: filled, inserted: "test"))
    #expect(!blank.confirms("test", after: filled, inserted: nil))
    #expect(!blank.confirms("test", after: filled, inserted: "else"))
    let leftover = CursorState(selection: filled.selection, count: 9)
    #expect(blank.confirms("test", after: leftover, inserted: "test"))
    let unmoved = CursorState(selection: blank.selection, count: 4)
    #expect(!blank.confirms("test", after: unmoved, inserted: "test"))
    let midway = CursorState(selection: NSRange(location: 3, length: 0), count: 15)
    #expect(midway.confirms("test", after: filled, inserted: "test"))
  }
}

@MainActor
private final class DeferredRestoreEditor: CursorDestination {
  var confirms = true
  var restoreResult = true
  var restoreCalls = 0
  var clipboard = "previous"

  func requestInsertion(_ text: String) -> Bool { false }
  func confirmInsertion(_ text: String) async -> Bool { confirms }
  func confirmInsertion(_ text: String, afterPaste: Bool) async -> Bool { confirms }
  func copy(_ text: String, forPaste: Bool) -> Bool {
    clipboard = text
    return true
  }
  func requestPaste(_ text: String) -> Bool { text == clipboard }
  func ownsCopy(_ text: String) -> Bool { clipboard == text }
  func restoreClipboard() { clipboard = "previous" }
  func finishPasteRestore(_ text: String) -> Bool {
    restoreCalls += 1
    return restoreResult
  }
}

@MainActor @Test func confirmedPasteReportsDeferredOrFailedRestore() async {
  // A deferred restore is scheduled while the transcript is still on the board: the panel
  // may dismiss immediately because restoration is on its way.
  let deferred = DeferredRestoreEditor()
  deferred.restoreResult = true
  #expect(await Delivery.insert.perform("hello", to: deferred, allowPaste: true) == .insert)
  #expect(deferred.restoreCalls == 1)
  #expect(deferred.ownsCopy("hello"))

  // No prior snapshot means the transcript stays on the board and the panel must not claim
  // a clean insertion.
  let failed = DeferredRestoreEditor()
  failed.restoreResult = false
  #expect(await Delivery.insert.perform("world", to: failed, allowPaste: true) == .insertedAndCopied)
  #expect(failed.restoreCalls == 1)
  #expect(failed.ownsCopy("world"))
}

@Test func pasteboardMarkersMatchTheConventionalTypes() {
  #expect(PasteboardMarker.transientType == "org.nspasteboard.TransientType")
  #expect(PasteboardMarker.autoGeneratedType == "org.nspasteboard.AutoGeneratedType")
  #expect(PasteboardMarker.pasteRestoreDelay == .milliseconds(120))
}

@MainActor
private final class PasteAwareEditor: CursorDestination {
  var acceptsDirect = false
  var confirms = true
  var clipboard = "previous"
  var confirmFlags = [Bool]()

  func requestInsertion(_ text: String) -> Bool { acceptsDirect }
  func confirmInsertion(_ text: String) async -> Bool {
    Issue.record("Expected paste-aware confirmInsertion(_:afterPaste:) to be called directly")
    return false
  }
  func confirmInsertion(_ text: String, afterPaste: Bool) async -> Bool {
    confirmFlags.append(afterPaste)
    return confirms
  }
  func copy(_ text: String, forPaste: Bool) -> Bool {
    clipboard = text
    return true
  }
  func requestPaste(_ text: String) -> Bool { text == clipboard }
  func ownsCopy(_ text: String) -> Bool { clipboard == text }
  func restoreClipboard() { clipboard = "previous" }
}

@MainActor @Test func deliveryPassesPasteContextToConfirmationAndKeepsDefaultForwarding() async {
  let direct = PasteAwareEditor()
  direct.acceptsDirect = true
  #expect(await Delivery.insert.perform("hello", to: direct, allowPaste: true) == .insert)
  #expect(direct.confirmFlags == [false])

  let pasted = PasteAwareEditor()
  pasted.acceptsDirect = false
  #expect(await Delivery.insert.perform("world", to: pasted, allowPaste: true) == .insert)
  #expect(pasted.confirmFlags == [true])

  // Existing conformers that only implement confirmInsertion(_:) continue to work via default forwarding.
  let legacy = Editor()
  legacy.acceptsDirect = false
  legacy.confirms = true
  #expect(await Delivery.insert.perform("compat", to: legacy, allowPaste: true) == .insert)
  #expect(legacy.attempts == ["insert", "prepare", "paste", "verify", "restore"])
}

@Test func onlyCleanConfirmedInsertionDismissesThePanelImmediately() {
  #expect(Delivery.insert.dismissesPanelImmediately)
  #expect(!Delivery.insertedAndCopied.dismissesPanelImmediately)
  #expect(!Delivery.clipboard.dismissesPanelImmediately)
  #expect(!Delivery.copiedUnconfirmed.dismissesPanelImmediately)
  #expect(!Delivery.review.dismissesPanelImmediately)
}
