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

@Test func fallbackPasteRequiresFailedInsertionAndExplicitConsent() {
  var attempts = [String]()
  func deliver(_ choice: Delivery, enabled: Bool, inserted: Bool = false, pasted: Bool = true) -> Delivery {
    choice.perform(allowPaste: enabled, insert: {
      attempts.append("insert")
      return inserted
    }, paste: {
      attempts.append("paste")
      return pasted
    })
  }
  #expect(deliver(.review, enabled: true) == .review)
  #expect(deliver(.clipboard, enabled: true) == .clipboard)
  #expect(attempts.isEmpty)
  #expect(deliver(.insert, enabled: false) == .clipboard)
  #expect(deliver(.insert, enabled: true, inserted: true) == .insert)
  #expect(attempts == ["insert", "insert"])
  attempts.removeAll()
  #expect(deliver(.insert, enabled: true) == .pasteRequested)
  #expect(deliver(.insert, enabled: true, pasted: false) == .clipboard)
  #expect(attempts == ["insert", "paste", "insert", "paste"])
}
