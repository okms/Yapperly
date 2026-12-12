import Foundation
import Testing

@testable import YapperCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func xaiLiveRequestUsesOfficialRealtimeTranscriptionEndpoint() throws {
  let request = try OtherLive.request(
    provider: .xai, key: "test-key", model: "grok-voice-transcribe-2.0", languages: ["nb-NO"]
  )
  let url = try #require(request.url)
  #expect(url.host == "api.x.ai")
  #expect(url.path == "/v1/stt")
  let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
  let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
  #expect(values["model"] == "grok-voice-transcribe-2.0")
  #expect(values["sample_rate"] == "16000")
  #expect(values["encoding"] == "pcm")
  #expect(values["interim_results"] == "true")
  #expect(values["language"] == "nb")
  #expect(!url.absoluteString.contains("test-key"))
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
}

@Test func deepgramLiveRequestUsesRawLinearPCMAndTokenAuthentication() throws {
  let request = try OtherLive.request(
    provider: .deepgram, key: "test-key", model: "nova-3", languages: ["nb-NO"]
  )
  let url = try #require(request.url)
  #expect(url.host == "api.deepgram.com")
  #expect(url.path == "/v1/listen")
  let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
  let values = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
  #expect(values["model"] == "nova-3")
  #expect(values["encoding"] == "linear16")
  #expect(values["sample_rate"] == "16000")
  #expect(values["channels"] == "1")
  #expect(values["interim_results"] == "true")
  #expect(values["endpointing"] == "400")
  #expect(values["language"] == "no")
  #expect(!url.absoluteString.contains("test-key"))
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Token test-key")
}

@Test func xaiLiveEventsDistinguishReadyInterimFinalAndCompletion() throws {
  #expect(
    try OtherLive.event(.string(#"{"type":"transcript.created"}"#), provider: .xai) == .ready)
  #expect(
    try OtherLive.event(
      .string(
        #"{"type":"transcript.partial","text":"hello","is_final":false,"speech_final":false}"#),
      provider: .xai) == .partial("hello", false))
  #expect(
    try OtherLive.event(
      .string(
        #"{"type":"transcript.partial","text":"hello there","is_final":true,"speech_final":true}"#),
      provider: .xai) == .partial("hello there", true))
  #expect(
    try OtherLive.event(
      .string(#"{"type":"transcript.done","text":"hello there"}"#), provider: .xai)
      == .complete("hello there"))
}

@Test func deepgramLiveEventsParseFinalizedAndInterimResults() throws {
  #expect(
    try OtherLive.event(
      .string(#"{"type":"Metadata","request_id":"fixture"}"#), provider: .deepgram) == .ready)
  let interim =
    #"{"type":"Results","is_final":false,"speech_final":false,"channel":{"alternatives":[{"transcript":"hello"}]}}"#
  let final =
    #"{"type":"Results","is_final":true,"speech_final":true,"channel":{"alternatives":[{"transcript":"hello there"}]}}"#
  #expect(try OtherLive.event(.string(interim), provider: .deepgram) == .partial("hello", false))
  #expect(try OtherLive.event(.string(final), provider: .deepgram) == .partial("hello there", true))
}

@Test func bilingualLiveUsesNovaHintsAndKeepsSingleLanguageProvidersAutomatic() throws {
  for codes in [["nb-NO", "en-US"], []] {
    let nova = try OtherLive.request(provider: .deepgram, key: "mock", model: "nova-3", languages: codes)
    let url = try #require(nova.url)
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(query.contains(URLQueryItem(name: "language", value: "multi")))
    let hints = query.filter { $0.name == "language_hint" }.compactMap(\.value)
    #expect(hints == (codes.isEmpty ? [] : ["no", "en"]))
    let grok = try OtherLive.request(
      provider: .xai, key: "mock", model: "grok-voice-transcribe-2.0", languages: codes)
    #expect(grok.url?.absoluteString.contains("language=") == false)
  }
}

@Test func novaGeneralAliasPreservesBilingualHints() throws {
  let request = try OtherLive.request(provider: .deepgram, key: "mock", model: "nova-3-general",
    languages: ["nb-NO", "en-US"])
  let url = try #require(request.url)
  let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
  #expect(items.filter { $0.name == "language_hint" }.compactMap(\.value) == ["no", "en"])
}
