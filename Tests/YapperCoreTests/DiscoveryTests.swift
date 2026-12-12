import Foundation
import Testing

@testable import YapperCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func googleDiscoveryFiltersDedicatedTranscriptionModelsByMode() throws {
  let data = Data(
    #"""
    {"models":[
      {"name":"models/gemini-transcribe-live-1","supportedGenerationMethods":["generateContent"]},
      {"name":"models/gemini-transcribe-1","supportedGenerationMethods":["generateContent"]},
      {"name":"models/gemini-4-live","supportedGenerationMethods":["generateContent"]},
      {"name":"models/gemini-flash","supportedGenerationMethods":["generateContent"]}
    ]}
    """#.utf8)
  #expect(try ModelDiscovery.google(data, live: true) == ["gemini-transcribe-live-1"])
  #expect(try ModelDiscovery.google(data, live: false) == ["gemini-transcribe-1"])
}

@Test func googleDiscoveryRequiresModelCatalogAndAcceptsUnprefixedNames() throws {
  let data = Data(#"{"models":[{"name":"gemini-transcribe-live-1"}]}"#.utf8)
  #expect(try ModelDiscovery.google(data, live: true) == ["gemini-transcribe-live-1"])
  #expect(try ModelDiscovery.googleNextPage(Data(#"{"nextPageToken":"next"}"#.utf8)) == "next")
  #expect(throws: (any Error).self) { try ModelDiscovery.google(Data("[]".utf8), live: true) }
}

@Test func openAIDiscoverySeparatesLiveAndBatchSpeechModels() throws {
  let data = Data(
    #"{"data":[{"id":"whisper-1"},{"id":"gpt-4o-transcribe"},{"id":"gpt-4o-mini-transcribe"},{"id":"gpt-4o-audio-preview"},{"id":"gpt-4.1"}]}"#
      .utf8)
  #expect(
    try ModelDiscovery.openAI(data, live: true) == [
      "gpt-4o-mini-transcribe", "gpt-4o-transcribe", "whisper-1",
    ])
  let mixed = Data(
    #"{"data":[{"id":"gpt-live-transcribe"},{"id":"gpt-transcribe"},{"id":"gpt-realtime-whisper"},{"id":"gpt-4o-transcribe"},{"id":"gpt-6-mini-transcribe"}]}"#
      .utf8)
  #expect(
    try ModelDiscovery.openAI(mixed, live: true) == [
      "gpt-4o-transcribe", "gpt-live-transcribe", "gpt-realtime-whisper",
    ])
  #expect(
    try ModelDiscovery.openAI(mixed, live: false) == [
      "gpt-4o-transcribe", "gpt-6-mini-transcribe", "gpt-transcribe",
    ])
}

@Test func xAIDiscoveryReturnsOnlyTranscriptionModels() throws {
  let data = Data(#"{"data":[{"id":"grok-voice-transcribe-2.0"},{"id":"grok-4.7"}]}"#.utf8)
  #expect(try ModelDiscovery.xAI(data) == ["grok-voice-transcribe-2.0"])
}

@Test func deepgramDiscoveryFiltersByModeAndUsesCanonicalModelIDs() throws {
  let data = Data(
    #"""
    {"stt":[
      {"name":"nova-3","canonical_name":"nova-3-general","batch":true,"streaming":true},
      {"name":"flux-general-en","canonical_name":"flux-general-en","batch":false,"streaming":true},
      {"name":"custom","canonical_name":"custom-id","batch":true,"streaming":false}
    ],"tts":[{"name":"aura","canonical_name":"aura-en"}]}
    """#.utf8)
  #expect(try ModelDiscovery.deepgram(data, live: true) == ["flux-general-en", "nova-3-general"])
  #expect(try ModelDiscovery.deepgram(data, live: false) == ["custom-id", "nova-3-general"])
}

@Test func discoveryRequestUsesOnlyTheSelectedProvidersOriginAndCredentialHeader() throws {
  var options = Options()
  options.route = .compatible
  options.base = "https://api.example/v1"
  let request = try ModelDiscovery.request(options, key: "secret")
  #expect(request.url?.absoluteString == "https://api.example/v1/models")
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
  #expect(request.url?.absoluteString.contains("secret") == false)
  options.route = .batch
  let google = try ModelDiscovery.request(options, key: "secret")
  #expect(google.url?.host == "generativelanguage.googleapis.com")
  #expect(google.value(forHTTPHeaderField: "x-goog-api-key") == "secret")
  #expect(google.value(forHTTPHeaderField: "Authorization") == nil)
}

@Test func discoveryUsesProviderSpecificDefaultCatalogsAndAllowsManualFallback() throws {
  var liveOptions = Options()
  liveOptions.route = .live
  let live = try ModelDiscovery.request(liveOptions, key: "google")
  #expect(
    live.url?.absoluteString
      == "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000")
  var options = Options()
  options.route = .compatible
  options.base = "https://custom.example/api/v1/"
  #expect(
    try ModelDiscovery.request(options, key: "custom").url?.absoluteString
      == "https://custom.example/api/v1/models")
}
