import Testing
import YapperCore

@Test func protectFocusedField() {
  #expect(
    Delivery.choose(sameApp: true, sameField: true, secure: false, canInsert: true) == .insert)
  #expect(
    Delivery.choose(sameApp: false, sameField: true, secure: false, canInsert: true) == .review)
  #expect(
    Delivery.choose(sameApp: true, sameField: false, secure: false, canInsert: true) == .review)
  #expect(Delivery.choose(sameApp: true, sameField: true, secure: true, canInsert: true) == .review)
  #expect(
    Delivery.choose(sameApp: true, sameField: false, secure: false, canInsert: false) == .clipboard)
  #expect(
    Delivery.choose(sameApp: false, sameField: false, secure: false, canInsert: false) == .review)
}
