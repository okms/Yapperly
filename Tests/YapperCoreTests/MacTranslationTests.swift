import Foundation
import Testing

@testable import YapperCore

@Test func flowTranslationBeforeDelivery() throws {
  var flow = Flow()
  let token = try flow.begin()
  #expect(flow.beginTranslation(token) == false)
  #expect(flow.started(token) == true)
  #expect(flow.beginTranslation(token) == false)
  #expect(flow.stop() == true)
  #expect(flow.phase == .finishing)

  #expect(flow.beginTranslation(UUID()) == false)
  #expect(flow.phase == .finishing)

  #expect(flow.beginTranslation(token) == true)
  #expect(flow.phase == .translating)
  #expect(flow.beginTranslation(token) == false)
  #expect(flow.canCancel)
  #expect(flow.canExpire(token))
  #expect(!flow.canExpire(UUID()))
  #expect(flow.livePreview(route: .live, text: "Hei", draft: "der") == "Hei der")
  #expect(flow.livePreview(route: .batch, text: "Hei", draft: "der").isEmpty)
  #expect(flow.livePreview(route: .apple, text: "Hei", draft: "der").isEmpty)

  #expect(flow.beginDelivery(UUID()) == false)
  #expect(flow.beginDelivery(token) == true)
  #expect(flow.phase == .delivering)
  #expect(!flow.canCancel)
  #expect(flow.complete(token) == true)
  #expect(flow.phase == .idle)
  #expect(flow.id == nil)
}

@Test func flowCompletesOrCancelsWhileTranslating() throws {
  var flow = Flow()
  let token = try flow.begin()
  #expect(flow.started(token) == true)
  #expect(flow.stop() == true)
  #expect(flow.beginTranslation(token) == true)
  #expect(flow.complete(UUID()) == false)
  #expect(flow.phase == .translating)
  #expect(flow.complete(token) == true)
  #expect(flow.phase == .idle)
  #expect(flow.id == nil)

  let cancelled = try flow.begin()
  #expect(flow.started(cancelled) == true)
  #expect(flow.stop() == true)
  #expect(flow.beginTranslation(cancelled) == true)
  flow.cancel()
  #expect(flow.phase == .idle)
  #expect(flow.id == nil)
  #expect(flow.complete(cancelled) == false)
}

@Test func gestureTranslateResetsAcrossModes() {
  for mode in DictationMode.allCases {
    var gesture = DictationGesture()
    #expect(gesture.handle(.translate, mode: mode) == .translate)
    #expect(gesture.handle(.up, mode: mode) == .none)
    #expect(gesture.handle(.threshold, mode: mode) == .none)

    _ = gesture.handle(.down, mode: mode)
    #expect(gesture.handle(.translate, mode: mode) == .translate)
    #expect(gesture.handle(.up, mode: mode) == .none)
    #expect(gesture.handle(.threshold, mode: mode) == .none)

    if mode != .toggle {
      _ = gesture.handle(.down, mode: mode)
      #expect(gesture.handle(.threshold, mode: mode) == .begin)
      #expect(gesture.handle(.translate, mode: mode) == .translate)
      #expect(gesture.handle(.up, mode: mode) == .none)
      #expect(gesture.handle(.threshold, mode: mode) == .none)
    }
  }
}

@Test func translationTargetOverrideLeavesOptionsUnchanged() throws {
  var options = Options()
  options.editor = .compatible
  options.base = "https://text.example/v1"
  options.textModel = "text-model"
  options.translationTarget = .english

  let overridden = try options.translationRequest("Hei", to: .german)
  #expect(options.translationTarget == .english)
  let overriddenSystem = try translationSystemMessage(overridden)
  #expect(overriddenSystem.contains("German"))
  #expect(!overriddenSystem.contains("English"))

  let defaultRequest = try options.translationRequest("Hei")
  #expect(options.translationTarget == .english)
  #expect(overridden.url == defaultRequest.url)
  let defaultSystem = try translationSystemMessage(defaultRequest)
  #expect(defaultSystem.contains("English"))
  #expect(!defaultSystem.contains("German"))
}

@Test func clientTranslationUsesTargetOverride() async throws {
  var options = Options()
  options.editor = .compatible
  options.base = "https://text.example/v1"
  options.translationTarget = .english
  let reply = Data(#"{"choices":[{"message":{"content":"  Hallo.\n"}}]}"#.utf8)

  let text = try await Client.translate(
    "Hei", to: .german, options: options, key: "test-key"
  ) { request in
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    let system = try translationSystemMessage(request)
    #expect(system.contains("German"))
    return reply
  }
  #expect(text == "Hallo.")
  #expect(options.translationTarget == .english)

  let fallback = try await Client.translate(
    "Hei", options: options, key: "test-key"
  ) { request in
    let system = try translationSystemMessage(request)
    #expect(system.contains("English"))
    return reply
  }
  #expect(fallback == "Hallo.")
}

@Test func macTranslationAvailabilityFollowsSettingsAndKey() {
  var options = Options()
  var disabledQueries = [String]()
  let disabled = options.canTranslate { account in
    disabledQueries.append(account)
    return true
  }
  #expect(!disabled)
  #expect(disabledQueries.isEmpty)
  #expect(options.macTranslationTarget { _ in true } == nil)

  options.translate = true
  var queried = [String]()
  let missingKey = options.canTranslate { account in
    queried.append(account)
    return false
  }
  #expect(!missingKey)
  #expect(queried == ["google"])
  #expect(options.macTranslationTarget { _ in false } == nil)

  var invalid = Options()
  invalid.translate = true
  invalid.editor = .compatible
  invalid.base = "http://insecure.example/v1"
  var invalidQueried = [String]()
  let invalidResult = invalid.canTranslate { account in
    invalidQueried.append(account)
    return true
  }
  #expect(!invalidResult)
  #expect(invalidQueried.isEmpty)
  #expect(invalid.macTranslationTarget { _ in true } == nil)

  var google = Options()
  google.translate = true
  google.translationTarget = .french
  var googleAccounts = [String]()
  let googleResult = google.canTranslate { account in
    googleAccounts.append(account)
    return account == "google"
  }
  #expect(googleResult)
  #expect(googleAccounts == ["google"])
  #expect(google.macTranslationTarget { $0 == "google" } == .french)

  var compatible = Options()
  compatible.translate = true
  compatible.editor = .compatible
  compatible.base = "https://text.example/v1"
  compatible.translationTarget = .german
  var compatibleAccounts = [String]()
  let compatibleResult = compatible.canTranslate { account in
    compatibleAccounts.append(account)
    return account == "https://text.example/v1"
  }
  #expect(compatibleResult)
  #expect(compatibleAccounts == ["https://text.example/v1"])
  #expect(compatible.macTranslationTarget { $0 == "https://text.example/v1" } == .german)
  #expect(compatible.macTranslationTarget { _ in false } == nil)
}

@Test func postProcessResolutionMatrix() {
  var options = Options()
  #expect(DictationPostProcess.resolve(options: options, translateRequested: false) == .none)
  #expect(DictationPostProcess.resolve(options: options, translateRequested: true) == .none)

  options.polish = true
  #expect(DictationPostProcess.resolve(options: options, translateRequested: false) == .polish)
  #expect(DictationPostProcess.resolve(options: options, translateRequested: true) == .none)

  options.translate = true
  options.translationTarget = .spanish
  #expect(DictationPostProcess.resolve(options: options, translateRequested: false) == .polish)
  #expect(
    DictationPostProcess.resolve(options: options, translateRequested: true)
      == .translate(.spanish))
  #expect(
    DictationPostProcess.resolve(options: options, translateRequested: true, target: .danish)
      == .translate(.danish))

  options.polish = false
  #expect(DictationPostProcess.resolve(options: options, translateRequested: false) == .none)
  #expect(
    DictationPostProcess.resolve(options: options, translateRequested: true)
      == .translate(.spanish))

  options.translate = false
  #expect(DictationPostProcess.resolve(options: options, translateRequested: true) == .none)
  #expect(
    DictationPostProcess.resolve(options: options, translateRequested: true, target: .danish)
      == .none)

  var translationOnly = Options()
  translationOnly.translate = true
  translationOnly.translationTarget = .french
  #expect(
    DictationPostProcess.resolve(options: translationOnly, translateRequested: false) == .none)
  #expect(
    DictationPostProcess.resolve(options: translationOnly, translateRequested: true)
      == .translate(.french))
  #expect(
    DictationPostProcess.resolve(
      options: translationOnly, translateRequested: true, target: .norwegian)
      == .translate(.norwegian))
}

@Test func translationPairRejectsBlankText() {
  #expect(MacTranslationPair(original: "", translated: "Hallo", target: .german) == nil)
  #expect(MacTranslationPair(original: " \n\t ", translated: "Hallo", target: .german) == nil)
  #expect(MacTranslationPair(original: "Hei", translated: "", target: .german) == nil)
  #expect(MacTranslationPair(original: "Hei", translated: "\n  ", target: .german) == nil)
  #expect(MacTranslationPair(original: "Hei", translated: "Hallo", target: .german) != nil)
}

@Test func translationPairTogglesAndInvalidatesOnEdit() throws {
  var pair = try #require(
    MacTranslationPair(original: "Hei der", translated: "Hi there", target: .english))
  #expect(pair.showingTranslation)
  #expect(pair.activeText == "Hi there")
  #expect(pair.alternateText == "Hei der")
  #expect(pair.toggleTitle == "Original")
  #expect(pair.matches("Hi there"))
  #expect(!pair.matches("Hei der"))
  #expect(!pair.matches("Hi there!"))

  #expect(pair.toggle() == "Hei der")
  #expect(!pair.showingTranslation)
  #expect(pair.activeText == "Hei der")
  #expect(pair.alternateText == "Hi there")
  #expect(pair.toggleTitle == "English")
  #expect(pair.matches("Hei der"))
  #expect(!pair.matches("Hi there"))
  #expect(!pair.matches("Hei der!"))

  #expect(pair.toggle() == "Hi there")
  #expect(pair.showingTranslation)
  #expect(pair.activeText == "Hi there")
  #expect(pair.alternateText == "Hei der")
  #expect(pair.toggleTitle == "Original")
  #expect(pair.matches("Hi there"))
  #expect(!pair.matches("Hei der"))
}

@Test func disclosureMentionsTranslationWithoutKeyboardOnMacOS() {
  var google = Options()
  google.translate = true
  #if os(macOS)
    #expect(
      google.disclosure.contains("Google receives your transcript when you choose translation."))
    #expect(!google.disclosure.contains("on the keyboard"))
  #else
    #expect(
      google.disclosure.contains(
        "Google receives your transcript when you choose translation on the keyboard."))
  #endif

  var compatible = Options()
  compatible.translate = true
  compatible.editor = .compatible
  compatible.base = "https://text.example/v1"
  #if os(macOS)
    #expect(
      compatible.disclosure.contains(
        "text.example receives your transcript when you choose translation."))
    #expect(!compatible.disclosure.contains("on the keyboard"))
  #else
    #expect(
      compatible.disclosure.contains(
        "text.example receives your transcript when you choose translation on the keyboard."))
  #endif
}

@Test func translationTargetCompactLabels() {
  let expected: [(TranslationTarget, String, String)] = [
    (.english, "EN", "→ EN"),
    (.norwegian, "NO", "→ NO"),
    (.swedish, "SV", "→ SV"),
    (.danish, "DA", "→ DA"),
    (.german, "DE", "→ DE"),
    (.french, "FR", "→ FR"),
    (.spanish, "ES", "→ ES"),
  ]
  #expect(expected.count == TranslationTarget.allCases.count)
  for (target, shortCode, compactLabel) in expected {
    #expect(target.shortCode == shortCode)
    #expect(target.compactLabel == compactLabel)
  }
}

@Test func cursorSwapStatusTracksFieldInsertionAndToggle() throws {
  let pair = try #require(
    MacTranslationPair(original: "Hei der", translated: "Hi there", target: .english))

  let inserted = MacCursorSwap(pair: pair, insertedInField: true)
  #expect(inserted.swapButtonTitle == "Original")
  #expect(inserted.toastStatus == "Translated to English")

  let copied = MacCursorSwap(pair: pair, insertedInField: false)
  #expect(copied.swapButtonTitle == "Original")
  #expect(copied.toastStatus == "Copied English · ⌘V to paste")
}

@Test func cursorSwapTogglesBackAndForthInField() throws {
  let pair = try #require(
    MacTranslationPair(original: "Hei der", translated: "Hi there", target: .english))
  var swap = MacCursorSwap(pair: pair, insertedInField: true)

  #expect(swap.applySwap(replacedInField: true) == "Hei der")
  #expect(swap.pair.showingTranslation == false)
  #expect(swap.insertedInField)
  #expect(swap.swapButtonTitle == "English")
  #expect(swap.toastStatus == "Restored original")

  #expect(swap.applySwap(replacedInField: true) == "Hi there")
  #expect(swap.pair.showingTranslation)
  #expect(swap.insertedInField)
  #expect(swap.swapButtonTitle == "Original")
  #expect(swap.toastStatus == "Translated to English")
}

@Test func cursorSwapTransitionsToClipboardOnly() throws {
  let pair = try #require(
    MacTranslationPair(original: "Hei der", translated: "Hi there", target: .english))
  var swap = MacCursorSwap(pair: pair, insertedInField: true)

  #expect(swap.applySwap(replacedInField: false) == "Hei der")
  #expect(!swap.insertedInField)
  #expect(swap.swapButtonTitle == "English")
  #expect(swap.toastStatus == "Copied original · ⌘V to paste")

  #expect(swap.applySwap(replacedInField: false) == "Hi there")
  #expect(!swap.insertedInField)
  #expect(swap.swapButtonTitle == "Original")
  #expect(swap.toastStatus == "Copied English · ⌘V to paste")

  var copied = MacCursorSwap(pair: pair, insertedInField: false)
  #expect(copied.applySwap(replacedInField: false) == "Hei der")
  #expect(copied.toastStatus == "Copied original · ⌘V to paste")
}

@Test func cursorSwapReplacementRangeRequiresFieldInsertionAndMatchingCaret() throws {
  let pair = try #require(
    MacTranslationPair(original: "Hei der", translated: "Hi there", target: .english))
  let swap = MacCursorSwap(pair: pair, insertedInField: true)
  let atEnd = CursorState(selection: NSRange(location: 8, length: 0), count: 8)

  #expect(
    swap.replacementRange(in: atEnd, textBeforeCaret: "Hi there")
      == NSRange(location: 0, length: 8))

  let caretMoved = CursorState(selection: NSRange(location: 3, length: 0), count: 8)
  #expect(swap.replacementRange(in: caretMoved, textBeforeCaret: "Hi there") == nil)

  let selection = CursorState(selection: NSRange(location: 2, length: 4), count: 8)
  #expect(swap.replacementRange(in: selection, textBeforeCaret: "Hi there") == nil)

  #expect(swap.replacementRange(in: atEnd, textBeforeCaret: "Hi there!") == nil)
  #expect(swap.replacementRange(in: atEnd, textBeforeCaret: nil) == nil)
  #expect(swap.replacementRange(in: atEnd, textBeforeCaret: "Hei der") == nil)

  let copied = MacCursorSwap(pair: pair, insertedInField: false)
  #expect(copied.replacementRange(in: atEnd, textBeforeCaret: "Hi there") == nil)

  var restored = swap
  #expect(restored.applySwap(replacedInField: true) == "Hei der")
  #expect(
    restored.replacementRange(
      in: CursorState(selection: NSRange(location: 7, length: 0), count: 7),
      textBeforeCaret: "Hei der") == NSRange(location: 0, length: 7))
}

@Test func selectingMacTranslationTargetOnlyWhileIdle() throws {
  var options = Options()
  options.translate = true
  options.translationTarget = .english

  let updated = try options.selectingMacTranslationTarget(.german, phase: .idle)
  #expect(updated.translationTarget == .german)
  #expect(updated.translate)
  #expect(options.translationTarget == .english)

  let busyPhases: [Flow.Phase] = [
    .preparing, .recording, .finishing, .translating, .delivering,
  ]
  for phase in busyPhases {
    #expect(throws: Problem.self) {
      try options.selectingMacTranslationTarget(.german, phase: phase)
    }
  }
}

private func translationSystemMessage(_ request: URLRequest) throws -> String {
  let body = try #require(request.httpBody)
  let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
  let messages = try #require(object["messages"] as? [[String: String]])
  #expect(messages.first?["role"] == "system")
  return try #require(messages.first?["content"])
}

@Test func takesThatMayTranslateOrCleanUpWarmTheTextProvider() {
  var options = Options()
  options.polish = false
  options.translate = false
  #expect(!DictationPostProcess.mayUseText(options))

  options.translate = true
  #expect(DictationPostProcess.mayUseText(options))

  options.translate = false
  options.polish = true
  #expect(DictationPostProcess.mayUseText(options))
}
