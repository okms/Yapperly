import Testing

@testable import YapperCore

@Test func shortcutModesAndGestureTransitions() {
  var gesture = DictationGesture()
  #expect(gesture.handle(.down, mode: .both) == .arm)
  #expect(gesture.handle(.down, mode: .both) == .none)
  #expect(gesture.handle(.up, mode: .both) == .toggle)
  #expect(gesture.handle(.threshold, mode: .both) == .none)
  #expect(gesture.handle(.down, mode: .both) == .arm)
  #expect(gesture.handle(.threshold, mode: .both) == .begin)
  #expect(gesture.handle(.up, mode: .both) == .end)
  #expect(gesture.handle(.up, mode: .both) == .none)

  for mode in DictationMode.allCases {
    var gesture = DictationGesture()
    _ = gesture.handle(.down, mode: mode)
    #expect(gesture.handle(.interrupt, mode: mode) == .none)
    #expect(gesture.handle(.up, mode: mode) == .none)
  }

  do {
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

  do {
    var gesture = DictationGesture()
    _ = gesture.handle(.down, mode: .both)
    #expect(gesture.handle(.send, mode: .both) == .send)
    #expect(gesture.handle(.up, mode: .both) == .none)
    _ = gesture.handle(.down, mode: .toggle)
    #expect(gesture.handle(.send, mode: .toggle) == .send)
    #expect(gesture.handle(.threshold, mode: .toggle) == .none)
  }
}

@Test func doubleTapDetectorSingleTap() {
  var detector = DoubleTapDetector()
  let base = ContinuousClock.now
  #expect(detector.handle(.down, at: base) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(60)) == .singleTap)
  #expect(detector.handle(.up, at: base + .milliseconds(70)) == .none)
}

@Test func doubleTapDetectorFastDoubleTap() {
  var detector = DoubleTapDetector()
  let base = ContinuousClock.now
  #expect(detector.handle(.down, at: base) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(50)) == .singleTap)
  #expect(detector.handle(.down, at: base + .milliseconds(150)) == .none)
  #expect(detector.handle(.down, at: base + .milliseconds(160)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(200)) == .doubleTap)
}

@Test func doubleTapDetectorExpiredIntervalYieldsSingleTap() {
  var detector = DoubleTapDetector()
  let base = ContinuousClock.now
  #expect(detector.handle(.down, at: base) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(50)) == .singleTap)
  #expect(detector.handle(.down, at: base + .milliseconds(400)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(450)) == .singleTap)
}

@Test func doubleTapDetectorLongHoldRejectedAndClearsChain() {
  var detector = DoubleTapDetector()
  let base = ContinuousClock.now
  #expect(detector.handle(.down, at: base) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(50)) == .singleTap)
  #expect(detector.handle(.down, at: base + .milliseconds(100)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(450)) == .none)
  #expect(detector.handle(.down, at: base + .milliseconds(500)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(550)) == .singleTap)
}

@Test func doubleTapDetectorInterruptBetweenTapsResets() {
  var detector = DoubleTapDetector()
  let base = ContinuousClock.now
  #expect(detector.handle(.down, at: base) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(50)) == .singleTap)
  #expect(detector.handle(.down, at: base + .milliseconds(100)) == .none)
  #expect(detector.handle(.interrupt, at: base + .milliseconds(120)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(140)) == .none)
  #expect(detector.handle(.down, at: base + .milliseconds(200)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(250)) == .singleTap)
}

@Test func doubleTapDetectorTripleTapYieldsDoubleThenSingle() {
  var detector = DoubleTapDetector()
  let base = ContinuousClock.now
  #expect(detector.handle(.down, at: base) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(40)) == .singleTap)
  #expect(detector.handle(.down, at: base + .milliseconds(100)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(140)) == .doubleTap)
  #expect(detector.handle(.down, at: base + .milliseconds(200)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(240)) == .singleTap)
}

@Test func doubleTapDetectorCustomThresholds() {
  var detector = DoubleTapDetector(maxInterval: .seconds(1), maxTapDuration: .milliseconds(100))
  let base = ContinuousClock.now
  #expect(detector.handle(.down, at: base) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(150)) == .none)
  #expect(detector.handle(.down, at: base + .milliseconds(200)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(250)) == .singleTap)
  #expect(detector.handle(.down, at: base + .milliseconds(900)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(950)) == .doubleTap)
}

@Test func doubleTapDetectorResetClearsState() {
  var detector = DoubleTapDetector()
  let base = ContinuousClock.now
  _ = detector.handle(.down, at: base)
  _ = detector.handle(.up, at: base + .milliseconds(50))
  detector.reset()
  #expect(detector.handle(.down, at: base + .milliseconds(100)) == .none)
  #expect(detector.handle(.up, at: base + .milliseconds(150)) == .singleTap)
}

@Test func shortcutConflictDetectsFnGlobeOnly() {
  #expect(ShortcutConflict.detect(keyRawValue: "Fn / Globe") == .fnSystemDictation)
  #expect(ShortcutConflict.detect(keyRawValue: "fn / globe") == nil)
  #expect(ShortcutConflict.detect(keyRawValue: "Control") == nil)
  #expect(ShortcutConflict.detect(keyRawValue: "") == nil)
  #expect(ShortcutConflict.fnSystemDictation.warning == "macOS uses Fn / Globe for Emoji & Symbols or System Dictation by default. Disable its system shortcut in System Settings → Keyboard if it conflicts.")
}
