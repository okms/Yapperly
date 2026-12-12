import Foundation
import Testing

@testable import YapperCore

@Test func modeSwitchAndKeyScope() throws {
  var draft = ProviderDraft()
  draft.secret = "google"
  draft.route = .openAILive
  #expect(draft.secret.isEmpty)
  draft.secret = "openai"
  draft.model = "custom-live"
  draft.route = .openAIBatch
  #expect(draft.secret == "openai")
  #expect(draft.model == "gpt-transcribe")
  draft.route = .xaiLive
  #expect(draft.secret.isEmpty)
  draft.route = .openAILive
  #expect(draft.model == "custom-live")
  #expect(draft.options.disclosure.contains("OpenAI"))
  #expect(
    try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(draft.options))
      == draft.options)
}

@Test func pinnedSpeechEndpoints() async throws {
  for (route, target) in [
    (Route.openAIBatch, "https://api.openai.com/v1/audio/transcriptions"),
    (.xaiBatch, "https://api.x.ai/v1/stt"), (.deepgramBatch, "https://api.deepgram.com/v1/listen"),
  ] {
    var o = Options()
    o.route = route
    o.base = "https://custom.invalid/v1"
    o.language = "en-US"
    let audio = Data([0, 0])
    let transcript = try await Client.batch(o, key: "mock", pcm: audio) { request in
      #expect(request.url?.absoluteString.split(separator: "?").first.map(String.init) == target)
      let token = route == .deepgramBatch ? "Token mock" : "Bearer mock"
      #expect(request.value(forHTTPHeaderField: "Authorization") == token)
      if route == .deepgramBatch {
        #expect(request.httpBody == Wire.wav(audio))
        #expect(request.url?.absoluteString.contains("model=nova-3") == true)
        return Data(
          #"{"results":{"channels":[{"alternatives":[{"transcript":"hello"},{"transcript":"wrong"}]}]}}"#
            .utf8)
      }
      #expect(
        String(decoding: request.httpBody ?? Data(), as: UTF8.self).contains(route.defaultModel))
      return Data(#"{"text":"hello"}"#.utf8)
    }
    #expect(transcript == "hello")
  }
}

@Test func legacyOptions() throws {
  let encoded = try JSONEncoder().encode(Options())
  #expect(!String(decoding: encoded, as: UTF8.self).contains("customModels"))
  let decoded = try JSONDecoder().decode(Options.self, from: encoded)
  #expect(decoded.route == .live)
  #expect(try decoded.account == "google")
}

@Test func languageChoicesPersistAndMigrateWithoutForcingOneLanguage() throws {
  var draft = ProviderDraft()
  #expect(draft.languageChoices == ["nb-NO", "en-US"])
  #expect(draft.options.language.isEmpty)
  #expect(draft.options.localLanguage == "nb-NO")
  draft.languageChoices = []
  let auto = try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(draft.options))
  #expect(auto.languageChoices.isEmpty)
  #expect(auto.localLanguage.isEmpty)
  draft.languageChoices = ["fr-FR", "fr-FR", "en-GB", "es-ES"]
  #expect(draft.options.languageChoices == ["fr-FR", "en-GB"])
  #expect(draft.options.language.isEmpty)
  draft.languageChoices = ["de-DE"]
  #expect(draft.options.language == "de-DE")
  let old = try JSONEncoder().encode(Options())
  var legacy = try #require(JSONSerialization.jsonObject(with: old) as? [String: Any])
  legacy["language"] = "da-DK"
  let migrated = try JSONDecoder().decode(Options.self, from: JSONSerialization.data(withJSONObject: legacy))
  #expect(migrated.languageChoices == ["da-DK"])
}

@Test func bilingualBatchUsesProviderSpecificLanguageHints() async throws {
  for route in [Route.batch, .openAIBatch, .deepgramBatch, .compatible, .xaiBatch] {
    var options = Options()
    options.route = route
    _ = try await Client.batch(options, key: "mock", pcm: Data([1, 2])) { request in
      let body = try #require(request.httpBody)
      switch route {
      case .batch:
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? Wire.Object)
        let config = try #require(payload["generation_config"] as? Wire.Object)
        let speech = try #require(config["transcription_config"] as? Wire.Object)
        #expect(speech["language_codes"] as? [String] == ["nb-NO", "en-US"])
      case .deepgramBatch:
        let url = try #require(request.url)
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.contains(URLQueryItem(name: "language", value: "multi")))
        #expect(query.filter { $0.name == "language_hint" }.compactMap(\.value) == ["no", "en"])
        return Data(#"{"results":{"channels":[{"alternatives":[{"transcript":"ok"}]}]}}"#.utf8)
      case .openAIBatch:
        let fields = String(decoding: body, as: UTF8.self)
        #expect(fields.contains("name=\"languages[]\"\r\n\r\nno\r\n"))
        #expect(fields.contains("name=\"languages[]\"\r\n\r\nen\r\n"))
      default:
        #expect(!String(decoding: body, as: UTF8.self).contains("name=\"language"))
      }
      return Data(#"{"text":"ok"}"#.utf8)
    }
  }
}

@Test func keyboardShortcutsUseOnlyCurrentProviderWithoutOptIn() throws {
  var options = Options()
  options.route = .openAIBatch
  options.model = "chosen-model"
  var queries = [String]()
  let profiles = try options.keyboardProfiles { account in
    queries.append(account)
    return "fixture"
  }
  #expect(queries == ["https://api.openai.com/v1"])
  #expect(profiles.map(\.choice) == [
    KeyboardChoice(route: .openAIBatch, model: "chosen-model"),
    KeyboardChoice(route: .openAILive, model: "gpt-live-transcribe")
  ])
  let labels = try JSONEncoder().encode(profiles.map(\.choice))
  #expect(!String(decoding: labels, as: UTF8.self).contains("fixture"))
  options.route = .compatible
  let custom = try options.keyboardProfiles { _ in "fixture" }
  #expect(custom.map(\.choice.route) == [.compatible])
}

@Test func keyboardShortcutOptInIsScopedToSavedRouteAndEndpoint() throws {
  var options = Options()
  options.base = "https://example.invalid/v1"
  options.setKeyboardShortcut(.compatible, enabled: true)
  options.setKeyboardShortcut(.deepgramLive, enabled: true)
  options.setKeyboardShortcut(.xaiLive, enabled: true)
  options = try JSONDecoder().decode(Options.self, from: JSONEncoder().encode(options))
  let profiles = try options.keyboardProfiles { account in
    switch account {
    case "google": "google-fixture"
    case "deepgram": "deepgram-fixture"
    case "https://example.invalid/v1": "custom-fixture"
    default: ""
    }
  }
  #expect(profiles.map(\.choice.route) == [.live, .batch, .deepgramLive, .compatible])
  #expect(profiles.map(\.key) == ["google-fixture", "google-fixture", "deepgram-fixture", "custom-fixture"])
  options.base = "https://replacement.invalid/v1"
  options.setKeyboardShortcut(.deepgramLive, enabled: false)
  options.setKeyboardShortcut(.xaiLive, enabled: false)
  let changed = try options.keyboardProfiles { _ in "fixture" }
  #expect(changed.map(\.choice.route) == [.live, .batch])
}

@Test func keyboardShortcutDoesNotReplaceMissingPrimaryOrEnableCloudForLocal() throws {
  var options = Options()
  options.setKeyboardShortcut(.openAILive, enabled: true)
  #expect(throws: KeyboardNotice.self) {
    try options.keyboardProfiles { account in account == "google" ? "" : "fixture" }
  }
  options.route = .apple
  let local = try options.keyboardProfiles { _ in
    Issue.record("Local dictation cannot request a key")
    return ""
  }
  #expect(local.map(\.choice.route) == [.apple])
}

@Test func keyboardShortcutSelectionRejectsStaleMenusAndUnknownRoutes() throws {
  let profiles = try Options().keyboardProfiles { _ in "fixture" }
  var menu = try KeyboardMenu(profiles: profiles)
  let original = menu.revision
  #expect(menu.route == .live)
  try menu.select(.live, revision: original)
  #expect(menu.revision == original)
  #expect(throws: KeyboardNotice.self) { try menu.select(.compatible, revision: original) }
  try menu.select(.batch, revision: original)
  #expect(menu.route == .batch)
  #expect(menu.revision != original)
  #expect(throws: KeyboardNotice.self) { try menu.select(.live, revision: original) }
  #expect(try menu.provider(in: profiles).options.route == .batch)
  #expect(throws: KeyboardNotice.self) { try menu.provider(in: [profiles[0]]) }
  let encoded = try JSONEncoder().encode(menu)
  #expect(!String(decoding: encoded, as: UTF8.self).contains("fixture"))
}

@Test func keyboardShortcutForgettingKeyRevokesBothModesWithoutAffectingOthers() {
  var options = Options()
  options.setKeyboardShortcut(.openAILive, enabled: true)
  options.setKeyboardShortcut(.openAIBatch, enabled: true)
  options.setKeyboardShortcut(.deepgramLive, enabled: true)
  options.revokeKeyboardShortcuts(for: "https://api.openai.com/v1")
  #expect(!options.hasKeyboardShortcut(.openAILive))
  #expect(!options.hasKeyboardShortcut(.openAIBatch))
  #expect(options.hasKeyboardShortcut(.deepgramLive))
}
