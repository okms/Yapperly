import Foundation
import Testing

@testable import YapperCore

@Test func smartReplacements() {
  var transcript = Transcript()
  transcript.accept(.final("The event is Friday."))
  transcript.accept(.draft("make that Saturday"))
  #expect(transcript.draft == "make that Saturday")
  #expect(transcript.text == "The event is Friday.")
  transcript.accept(.final("The event is Saturday."))
  #expect(transcript.text == "The event is Saturday.")
  #expect(transcript.draft.isEmpty)
  transcript.accept(.final(""))
  #expect(transcript.text.isEmpty)
}

@Test func credentialsAndCleanup() throws {
  var options = Options()
  options.route = .compatible
  let original = try options.account
  options.base = "https://alternate.example/v1"
  #expect(try options.account != original)
  options.route = .live
  #expect(try options.account == "google")
  let request = try options.cleanupRequest("Hello")
  #expect(request.url?.host == "generativelanguage.googleapis.com")
  #expect(!request.url!.absoluteString.contains("key="))
  #expect(
    try Options.cleaned(Data(#"{"choices":[{"message":{"content":"Hello!"}}]}"#.utf8)) == "Hello!")
  options.editor = .compatible
  #expect(try options.cleanupRequest("Hi").url?.path == "/v1/chat/completions")
  #expect(throws: Problem.self) { try Options.cleaned(Data("{}".utf8)) }
  #expect(throws: Problem.self) { try Client.authorize(request, key: "", google: true) }
  let auth = try Client.authorize(request, key: "fixture", google: true)
  #expect(auth.value(forHTTPHeaderField: "x-goog-api-key") == "fixture")
  #expect(auth.value(forHTTPHeaderField: "Authorization") == nil)
}

@Test func inactiveProviderCantBlockGoogleOrPersistASecret() throws {
  var draft = Options()
  draft.base = "https://api.example/v1?key=dummy"
  let safe = try draft.forStorage()
  #expect(safe.base == Options().base)
  draft.polish = true
  draft.editor = .compatible
  #expect(throws: Problem.self) { try draft.forStorage() }
}
