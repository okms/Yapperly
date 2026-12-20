import Foundation
import Testing

@testable import YapperCore

@Test func googleTextCatalogKeepsGenerateContentModelsAndAllIDs() throws {
  let object: [String: Any] = [
    "models": [
      ["name": "models/gemini-flash-latest", "supportedGenerationMethods": ["generateContent", "countTokens"]],
      ["name": "models/gemini-2.5-pro", "supportedGenerationMethods": ["generateContent"]],
      ["name": "models/text-embedding-004", "supportedGenerationMethods": ["embedContent"]],
      ["name": "models/gemini-live-2.5-flash", "supportedGenerationMethods": ["generateContent", "bidiGenerateContent"]],
      ["name": "models/gemini-2.5-flash-preview-tts", "supportedGenerationMethods": ["generateContent"]],
      ["name": "models/gemini-2.5-flash-image", "supportedGenerationMethods": ["generateContent"]],
    ]
  ]
  let catalog = try ModelDiscovery.textCatalog(object, editor: .google)
  #expect(catalog.suggested == ["gemini-2.5-pro", "gemini-flash-latest"])
  #expect(catalog.all.count == 6)
  #expect(catalog.all.contains("text-embedding-004"))
}

@Test func compatibleTextCatalogDropsSpeechImageAndEmbeddingModelsFromSuggestions() throws {
  let ids = [
    "gpt-4o-mini", "gpt-5", "whisper-1", "gpt-4o-transcribe", "gpt-4o-mini-tts", "text-embedding-3-small",
    "dall-e-3", "gpt-image-1", "omni-moderation-latest", "gpt-realtime", "gpt-4o-audio-preview",
  ]
  let object: [String: Any] = ["data": ids.map { ["id": $0] }]
  let catalog = try ModelDiscovery.textCatalog(object, editor: .compatible)
  #expect(catalog.suggested == ["gpt-4o-mini", "gpt-5"])
  #expect(catalog.all == ids.sorted())
}

@Test func textCatalogFallsBackToEveryIDWhenNothingLooksLikeChat() throws {
  let catalog = try ModelDiscovery.textCatalog(["data": [["id": "whisper-1"]]], editor: .compatible)
  #expect(catalog.suggested.isEmpty)
  #expect(catalog.all == ["whisper-1"])
  #expect(catalog.preferred == ["whisper-1"])
}

@Test func textCatalogRequestsUseTheTextProviderAndItsKey() async throws {
  var google = Options()
  google.editor = .google
  let request = try ModelDiscovery.textRequest(google, key: "g-key")
  #expect(request.url?.host == "generativelanguage.googleapis.com")
  #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == "g-key")

  var other = Options()
  other.route = .live
  other.editor = .compatible
  other.base = "https://models.example.invalid/v1"
  let second = try ModelDiscovery.textRequest(other, key: "o-key")
  #expect(second.url?.absoluteString == "https://models.example.invalid/v1/models")
  #expect(second.value(forHTTPHeaderField: "Authorization") == "Bearer o-key")
}

@Test func textCatalogFollowsGooglePagesAndRejectsBadPayloads() async throws {
  var options = Options()
  options.editor = .google
  let calls = Counter()
  let catalog = try await Client.textCatalog(options, key: "k") { request in
    let page = await calls.next()
    if page == 0 {
      return Data(
        #"{"models":[{"name":"models/a","supportedGenerationMethods":["generateContent"]}],"nextPageToken":"t"}"#
          .utf8)
    }
    #expect(request.url?.absoluteString.contains("pageToken=t") == true)
    return Data(#"{"models":[{"name":"models/b","supportedGenerationMethods":["generateContent"]}]}"#.utf8)
  }
  #expect(catalog.suggested == ["a", "b"])

  options.editor = .compatible
  options.base = "https://models.example.invalid/v1"
  await #expect(throws: Problem.self) {
    _ = try await Client.textCatalog(options, key: "k") { _ in Data(#"{"nope":1}"#.utf8) }
  }
}

private actor Counter {
  private var value = 0
  func next() -> Int { defer { value += 1 }; return value }
}

@Test func textCatalogPickerChoicesKeepCurrentAndDistinguishExtraModels() {
  let catalog = TextCatalog(
    all: ["gemini-2.5-pro", "gemini-flash-latest", "text-embedding-004"],
    suggested: ["gemini-2.5-pro", "gemini-flash-latest"])
  #expect(catalog.hasExtraModels)
  #expect(catalog.containsModel("gemini-flash-latest"))
  #expect(catalog.containsModel("  text-embedding-004 \n"))
  #expect(!catalog.containsModel("custom-model"))
  #expect(catalog.choices(current: "gemini-flash-latest", showAll: false) == [
    "gemini-2.5-pro", "gemini-flash-latest",
  ])
  #expect(catalog.choices(current: "custom-model", showAll: false) == [
    "custom-model", "gemini-2.5-pro", "gemini-flash-latest",
  ])
  #expect(catalog.choices(current: "custom-model", showAll: true) == [
    "custom-model", "gemini-2.5-pro", "gemini-flash-latest", "text-embedding-004",
  ])
  #expect(catalog.choices(current: "", showAll: false) == [
    "gemini-2.5-pro", "gemini-flash-latest",
  ])

  let flat = TextCatalog(all: ["whisper-1"], suggested: [])
  #expect(!flat.hasExtraModels)
  #expect(flat.choices(current: "whisper-1", showAll: false) == ["whisper-1"])
}

@Test func textCatalogSourceTracksEditorAndCompatibleEndpoint() {
  var google = Options()
  google.editor = .google
  google.base = "https://one.example/v1"
  var googleOtherBase = google
  googleOtherBase.base = "https://two.example/v1"
  #expect(google.textCatalogSource == googleOtherBase.textCatalogSource)

  var compatOne = Options()
  compatOne.editor = .compatible
  compatOne.base = "https://one.example/v1"
  var compatTwo = compatOne
  compatTwo.base = "https://two.example/v1"
  #expect(compatOne.textCatalogSource != google.textCatalogSource)
  #expect(compatOne.textCatalogSource != compatTwo.textCatalogSource)
}
