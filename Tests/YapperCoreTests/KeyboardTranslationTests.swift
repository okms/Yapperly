import Foundation
import Testing

@testable import YapperCore

@Test func translationIsOfferedIndependentlyOfCleanup() throws {
  var options = Options()
  #expect(!options.translate)
  #expect(options.translationTarget == .english)
  #expect(!options.usesTextProvider)
  #expect(options.connectionChecks == [.live])

  options.translate = true
  options.translationTarget = .norwegian
  #expect(!options.polish)
  #expect(options.usesTextProvider)
  #expect(options.connectionChecks == [.live, .translation])
  #expect(options.disclosure.contains("Google") && options.disclosure.contains("translat"))
  let saved = try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(options))
  #expect(saved.translate && saved.translationTarget == .norwegian)
  #expect(saved == options)

  options.polish = true
  #expect(options.connectionChecks == [.live, .cleanup, .translation])
  options.translate = false
  #expect(options.usesTextProvider)
  #expect(options.translationTarget == .norwegian)

  var invalid = Options()
  invalid.editor = .compatible
  invalid.base = "http://insecure.example/v1"
  try invalid.validate()
  invalid.translate = true
  #expect(throws: (any Error).self) { try invalid.validate() }
}

@Test func translationRequestAndReply() async throws {
  var options = Options()
  options.editor = .compatible
  options.base = "https://text.example/v1"
  options.textModel = "text-model"
  options.instruction = "private cleanup instruction"
  options.translationTarget = .english
  let spoken = "Hei, kan du \"sende\" notatene?\nTakk"
  let request = try options.translationRequest(spoken)
  #expect(request.url?.absoluteString == "https://text.example/v1/chat/completions")
  #expect(request.httpMethod == "POST")
  let body = try #require(request.httpBody)
  let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
  #expect(object["model"] as? String == "text-model")
  let messages = try #require(object["messages"] as? [[String: String]])
  #expect(messages.count == 2)
  #expect(messages[0]["role"] == "system")
  let system = try #require(messages[0]["content"])
  #expect(system.contains("Translate") && system.contains("English"))
  #expect(!system.contains("private cleanup instruction"))
  #expect(messages[1] == ["role": "user", "content": spoken])

  options.translationTarget = .norwegian
  let norwegian = try options.translationRequest("Hello")
  #expect(String(decoding: try #require(norwegian.httpBody), as: UTF8.self).contains("Norwegian"))

  options.editor = .google
  #expect(try options.translationRequest("Hei").url?.host() == "generativelanguage.googleapis.com")

  let reply = Data(#"{"choices":[{"message":{"content":"  Hi there.\n"}}]}"#.utf8)
  let text = try await Client.translate("Hei der", options: options, key: "test-key") { request in
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    return reply
  }
  #expect(text == "Hi there.")
  let empty = Data(#"{"choices":[{"message":{"content":" \n "}}]}"#.utf8)
  await #expect(throws: Problem.self) {
    try await Client.translate("Hei der", options: options, key: "test-key") { _ in empty }
  }
}

@Test func keyboardTranslatorSharesOnlyTextProviderSettings() throws {
  var settings = Options()
  settings.route = .openAIBatch
  settings.polish = true
  settings.instruction = "private cleanup instruction"
  settings.cursorContext = true
  settings.editor = .compatible
  settings.base = "https://text.example/v1"
  settings.textModel = "text-model"
  settings.translationTarget = .german

  #expect(
    settings.keyboardTranslator { _ in
      Issue.record("Translation is off, so no key may be requested")
      return "text-key"
    } == nil)

  settings.translate = true
  var queries = [String]()
  let translator = try #require(
    settings.keyboardTranslator { account in
      queries.append(account)
      return " text-key\n"
    })
  #expect(queries == ["https://text.example/v1"])
  #expect(translator.key == "text-key")
  #expect(translator.target == .german)
  #expect(translator.options.textModel == "text-model")
  #expect(translator.options.base == "https://text.example/v1")
  #expect(translator.options.instruction == Options().instruction)
  #expect(translator.options.route == Options().route)
  #expect(!translator.options.polish && !translator.options.cursorContext)
  let stored = try JSONEncoder().encode(translator)
  #expect(try JSONDecoder().decode(KeyboardTranslator.self, from: stored) == translator)

  #expect(settings.keyboardTranslator { _ in "" } == nil)
  #expect(settings.keyboardTranslator { _ in throw Problem("locked") } == nil)

  settings.editor = .google
  let google = try #require(settings.keyboardTranslator { account in account == "google" ? "g-key" : "" })
  #expect(google.options.base == Options().base)

  let profiles = try Options().keyboardProfiles { _ in "fixture" }
  let plain = try KeyboardMenu(profiles: profiles)
  #expect(plain.translation == nil)
  let legacy = try JSONDecoder().decode(KeyboardMenu.self, from: JSONEncoder().encode(plain))
  #expect(legacy.translation == nil)
  var menu = try KeyboardMenu(profiles: profiles, translation: translator.target)
  #expect(menu.translation == .german)
  try menu.select(.batch, revision: menu.revision)
  #expect(menu.translation == .german)
  let published = try JSONEncoder().encode(menu)
  #expect(!String(decoding: published, as: UTF8.self).contains("text-key"))
  #expect(try JSONDecoder().decode(KeyboardMenu.self, from: published).translation == .german)
}

@Test func keyboardTakeTranslatesOnlyWhenAsked() throws {
  let document = UUID()
  var take = KeyboardTake()
  var id = try take.start(document: document, fullAccess: true, hostBusy: false)
  try take.append(Data([1, 2]), id: id)
  _ = try take.finish(id: id)
  #expect(take.beginTranslation("Hei der", id: id) == nil)
  #expect(take.phase == .transcribing)
  #expect(take.complete("Hei der", id: id, document: document) == "Hei der")

  id = try take.start(document: document, fullAccess: true, hostBusy: false, streaming: true)
  try take.append(Data([1, 2]), id: id)
  #expect(take.beginTranslation("Hei der", id: id) == nil)
  _ = try take.finish(id: id, translate: true)
  #expect(take.beginTranslation(" \n", id: id) == nil)
  #expect(take.beginTranslation("Hei der", id: UUID()) == nil)
  #expect(take.phase == .transcribing)
  #expect(take.beginTranslation("Hei der", id: id) == "Hei der")
  #expect(take.phase == .translating)
  #expect(take.previewText == "Hei der")
  #expect(take.beginTranslation("Hei der", id: id) == nil)
  var late = Transcript()
  late.accept(.final("Sen oppdatering"))
  take.preview(late, id: id)
  #expect(take.previewText == "Hei der")
  #expect(take.complete("Hi there", id: id, document: document) == "Hi there")
  #expect(take.phase == .idle)
  #expect(take.previewText.isEmpty)

  id = try take.start(document: document, fullAccess: true, hostBusy: false)
  try take.append(Data([1, 2]), id: id)
  _ = try take.finish(id: id, translate: true)
  let spoken = String(repeating: "a", count: 500) + " slutt"
  #expect(take.beginTranslation(spoken, id: id) == spoken)
  #expect(take.previewText.count <= 256 && take.previewText.hasSuffix(" slutt"))
  #expect(take.complete("Translated", id: id, document: UUID()) == nil)
  #expect(take.phase == .idle)
}

@Test func translatedInsertionRevertsOnlyWhileIntact() {
  let document = UUID()
  let revert = KeyboardRevert(document: document, inserted: " Hi there.", original: " Hei der.")
  #expect(revert.deletions(document: document, before: "Note: Hi there.") == 10)
  #expect(revert.deletions(document: UUID(), before: "Note: Hi there.") == nil)
  #expect(revert.deletions(document: document, before: nil) == nil)
  #expect(revert.deletions(document: document, before: "") == nil)
  #expect(revert.deletions(document: document, before: "Note: Hi there. More") == nil)
  #expect(revert.deletions(document: document, before: "there.") == nil)

  let long = KeyboardRevert(
    document: document, inserted: "First sentence here. Second sentence follows it.", original: "Norsk")
  #expect(long.deletions(document: document, before: "Second sentence follows it.") == long.inserted.count)
  #expect(long.deletions(document: document, before: "Another sentence follows it.") == nil)
  #expect(long.deletions(document: document, before: "follows it.") == nil)
}

@Test func translatedInsertionSwapsBackAndForth() {
  let document = UUID()
  let translated = KeyboardRevert(document: document, inserted: " Hi there.", original: " Hei der.")
  let spoken = translated.swapped
  #expect(spoken.document == document)
  #expect(spoken.inserted == " Hei der." && spoken.original == " Hi there.")
  #expect(spoken.deletions(document: document, before: "Note: Hei der.") == 9)
  #expect(spoken.deletions(document: document, before: "Note: Hi there.") == nil)
  #expect(spoken.swapped == translated)
}

private func systemPrompt(_ request: URLRequest) throws -> String {
  let body = try #require(request.httpBody)
  let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
  let messages = try #require(object["messages"] as? [[String: String]])
  #expect(messages.first?["role"] == "system")
  return try #require(messages.first?["content"])
}

@Test func writingRulesApplyToCleanupAndTranslationOnlyWhenSet() throws {
  var options = Options()
  #expect(options.writingRules.isEmpty)
  let cleanup = try systemPrompt(options.cleanupRequest("Hei"))
  let translation = try systemPrompt(options.translationRequest("Hei"))
  #expect(cleanup == options.instruction)

  options.writingRules = "Never use em dashes."
  let ruledCleanup = try systemPrompt(options.cleanupRequest("Hei"))
  #expect(ruledCleanup.hasPrefix(cleanup) && ruledCleanup.hasSuffix("Never use em dashes."))
  #expect(ruledCleanup != cleanup + "Never use em dashes.")
  let ruledTranslation = try systemPrompt(options.translationRequest("Hei"))
  #expect(ruledTranslation.hasPrefix(translation) && ruledTranslation.hasSuffix("Never use em dashes."))
  let saved = try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(options))
  #expect(saved.writingRules == "Never use em dashes.")

  options.cursorContext = true
  let context = CursorContext(before: "Dear team,", after: "")
  let withContext = try systemPrompt(options.cleanupRequest("Hei", context: context))
  #expect(withContext.contains("Never use em dashes.") && withContext.contains(CursorContext.cleanupSystemAddendum))
  options.cursorContext = false

  options.translate = true
  options.instruction = "private cleanup instruction"
  let translator = try #require(options.keyboardTranslator { _ in "text-key" })
  #expect(translator.options.writingRules == "Never use em dashes.")
  #expect(translator.options.instruction == Options().instruction)
  #expect(try systemPrompt(translator.options.translationRequest("Hei")) == ruledTranslation)
  #expect(try KeyboardProvider(options, key: "speech-key").options.writingRules.isEmpty)

  options.instruction = Options().instruction
  options.writingRules = " \n "
  #expect(options.writingRules.isEmpty)
  #expect(try systemPrompt(options.cleanupRequest("Hei")) == cleanup)
  #expect(try systemPrompt(options.translationRequest("Hei")) == translation)
  #expect(try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(options)) == options)
}
