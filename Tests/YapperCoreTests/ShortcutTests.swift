import Testing

@testable import YapperCore

@Test func tapAndHoldAreDistinct() {
  var gesture = DictationGesture()
  #expect(gesture.handle(.down, mode: .both) == .arm)
  #expect(gesture.handle(.down, mode: .both) == .none)
  #expect(gesture.handle(.up, mode: .both) == .toggle)
  #expect(gesture.handle(.threshold, mode: .both) == .none)
  #expect(gesture.handle(.down, mode: .both) == .arm)
  #expect(gesture.handle(.threshold, mode: .both) == .begin)
  #expect(gesture.handle(.up, mode: .both) == .end)
  #expect(gesture.handle(.up, mode: .both) == .none)
}
@Test func shortcutsDoNotDictateWhenTyping() {
  for mode in DictationMode.allCases {
    var gesture = DictationGesture()
    _ = gesture.handle(.down, mode: mode)
    #expect(gesture.handle(.interrupt, mode: mode) == .none)
    #expect(gesture.handle(.up, mode: mode) == .none)
  }
}
@Test func dedicatedDictationModes() {
  var gesture = DictationGesture()
  _ = gesture.handle(.down, mode: .toggle)
  #expect(gesture.handle(.threshold, mode: .toggle) == .none)
  #expect(gesture.handle(.up, mode: .toggle) == .toggle)
  _ = gesture.handle(.down, mode: .push)
  #expect(gesture.handle(.up, mode: .push) == .none)
  _ = gesture.handle(.down, mode: .push)
  #expect(gesture.handle(.threshold, mode: .push) == .begin)
  #expect(gesture.handle(.interrupt, mode: .push) == .cancel)
  #expect(gesture.handle(.up, mode: .push) == .none)
}

@Test func sendGestureStopsAndClearsPendingToggleState() {
  var gesture = DictationGesture()
  _ = gesture.handle(.down, mode: .both)
  #expect(gesture.handle(.send, mode: .both) == .send)
  #expect(gesture.handle(.up, mode: .both) == .none)
  _ = gesture.handle(.down, mode: .toggle)
  #expect(gesture.handle(.send, mode: .toggle) == .send)
  #expect(gesture.handle(.threshold, mode: .toggle) == .none)
}
