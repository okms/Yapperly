import Testing
import YapperCore

@Suite struct MacDictationMenuTests {
  @Test func offersSavedProvidersAndOnDeviceWithTheirOwnModels() {
    var options = Options()
    options.route = .deepgramBatch
    options.model = "custom-batch"
    options.route = .live
    options.setKeyboardShortcut(.xaiLive, enabled: true)
    var lookups = [String]()
    let choices = options.macDictationChoices { account in
      lookups.append(account)
      return account == "google" || account == "deepgram"
    }
    #expect(choices.map(\.route) == [.live, .batch, .deepgramLive, .deepgramBatch, .apple])
    #expect(choices.map(\.model) == [
      "gemini-transcribe-live-1", "gemini-transcribe-1", "nova-3", "custom-batch", "apple-speech"
    ])
    #expect(choices.map(\.route.dictationTitle) == [
      "Google · Live", "Google · Batch", "Deepgram · Live", "Deepgram · Batch", "On-device"
    ])
    #expect(!lookups.contains("on-device"))
    #expect(Set(lookups).count == lookups.count)
  }

  @Test func skipsBrokenModelsAndUsesOnlyTheConfiguredCustomAccount() {
    var options = Options()
    options.base = "https://custom.invalid/v1"
    options.liveID = "gemini-transcribe-1"
    let choices = options.macDictationChoices { account in
      account == "google" || account == "https://custom.invalid/v1"
    }
    #expect(choices.map(\.route) == [.batch, .compatible, .apple])
    options.base = "http://custom.invalid/v1"
    #expect(!options.macDictationChoices { _ in true }.contains { $0.route == .compatible })
    #expect(options.macDictationChoices { _ in false }.map(\.route) == [.apple])
  }

  @Test func customAndNativeModesRemainSelectableAtTheSameEndpoint() throws {
    var options = Options()
    options.route = .compatible
    options.polish = true
    options.languageChoices = ["fr-FR", "en-GB"]
    options.setKeyboardShortcut(.xaiBatch, enabled: true)
    func hasKey(_ account: String) -> Bool { account == "https://api.openai.com/v1" }
    let choices = options.macDictationChoices(hasKey: hasKey)
    #expect(choices.map(\.route) == [.openAILive, .openAIBatch, .compatible, .apple])
    let live = try #require(choices.first { $0.route == .openAILive })
    let selected = try options.selectingMacDictation(live, phase: .idle, hasKey: hasKey)
    #expect(selected.route == .openAILive)
    #expect(selected.model == "gpt-live-transcribe")
    #expect(selected.languageChoices == ["fr-FR", "en-GB"])
    #expect(selected.polish)
    #expect(selected.hasKeyboardShortcut(.xaiBatch))
    let previous = try #require(selected.macDictationChoices(hasKey: hasKey).first {
      $0.route == .compatible
    })
    #expect(try selected.selectingMacDictation(previous, phase: .idle, hasKey: hasKey) == options)
  }

  @Test func rechecksCredentialsAndSettingsBeforeApplyingAnOpenMenuChoice() throws {
    var options = Options()
    options.base = "https://custom.invalid/v1"
    let choices = options.macDictationChoices { _ in true }
    let custom = try #require(choices.first { $0.route == .compatible })
    #expect(throws: Problem.self) { try options.selectingMacDictation(custom, phase: .idle) { _ in false } }
    options.base = "https://changed.invalid/v1"
    #expect(throws: Problem.self) { try options.selectingMacDictation(custom, phase: .idle) { _ in true } }
    let local = try #require(options.macDictationChoices { _ in false }.first)
    let selected = try options.selectingMacDictation(local, phase: .idle) { _ in
      Issue.record("On-device speech should not depend on a key.")
      return false
    }
    #expect(selected.route == .apple)
    #expect(selected.base == "https://changed.invalid/v1")
  }

  @Test func anOpenMenuCannotRedirectAnActiveRecording() throws {
    let options = Options()
    let choice = try #require(options.macDictationChoices { _ in true }.first { $0.route == .batch })
    var flow = Flow()
    let id = try flow.begin()
    func select() throws -> Options {
      try options.selectingMacDictation(choice, phase: flow.phase, hasKey: { _ in true })
    }
    #expect(throws: Problem.self) { try select() }
    #expect(flow.started(id) == true)
    #expect(throws: Problem.self) { try select() }
    #expect(flow.stop() == true)
    #expect(throws: Problem.self) { try select() }
    #expect(flow.complete(id) == true)
    #expect(try select().route == .batch)
  }
}
