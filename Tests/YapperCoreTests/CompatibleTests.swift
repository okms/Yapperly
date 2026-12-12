#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation
import Testing

@testable import YapperCore

private func parts(_ request: URLRequest) throws -> [String: Data] {
  let header = try #require(request.value(forHTTPHeaderField: "Content-Type"))
  let boundary = try #require(header.components(separatedBy: "boundary=").last)
  let body = try #require(request.httpBody)
  let marker = Data(("--" + boundary).utf8)
  let delimiter = Data("\r\n".utf8)
  var result: [String: Data] = [:]
  var cursor = body.startIndex
  while let start = body.range(of: marker, in: cursor..<body.endIndex) {
    var index = start.upperBound
    if body[index...].starts(with: Data("--".utf8)) { break }
    #expect(body[index...].starts(with: delimiter))
    index += delimiter.count
    guard let headerEnd = body.range(of: Data("\r\n\r\n".utf8), in: index..<body.endIndex) else {
      Issue.record("multipart part is missing its header separator")
      break
    }
    let headerText = String(decoding: body[index..<headerEnd.lowerBound], as: UTF8.self)
    let regex = try NSRegularExpression(pattern: #"name="([^"]+)""#)
    let nsHeader = headerText as NSString
    let match = try #require(
      regex.firstMatch(in: headerText, range: NSRange(location: 0, length: nsHeader.length)))
    let name = nsHeader.substring(with: match.range(at: 1))
    let contentStart = headerEnd.upperBound
    guard let next = body.range(of: delimiter + marker, in: contentStart..<body.endIndex) else {
      Issue.record("multipart part is missing its closing boundary")
      break
    }
    result[name] = body.subdata(in: contentStart..<next.lowerBound)
    cursor = next.upperBound - marker.count
  }
  return result
}

@Test func transcriptionMultipartPreservesExactAudioAndFields() throws {
  let pcm = Data([0, 1, 13, 10, 255, 0, 42])
  let request = try Wire.recording(
    .compatible, model: "whisper-1", base: "https://api.example/v1/", language: "nb-NO", pcm: pcm)
  #expect(request.url?.absoluteString == "https://api.example/v1/audio/transcriptions")
  #expect(request.httpMethod == "POST")
  let fields = try parts(request)
  #expect(String(decoding: try #require(fields["model"]), as: UTF8.self) == "whisper-1")
  #expect(String(decoding: try #require(fields["language"]), as: UTF8.self) == "nb")
  let file = try #require(fields["file"])
  #expect(file.count == 44 + pcm.count)
  #expect(file.prefix(4) == Data("RIFF".utf8))
  #expect(file.suffix(pcm.count) == pcm)
}

@Test func cleanupSendsTranscriptOnlyToConfiguredTextRoute() throws {
  var options = Options()
  options.editor = .compatible
  options.base = "https://custom.example/v1"
  options.textModel = "editor-model"
  options.instruction = "Keep it short"
  let request = try options.cleanupRequest("speech with \"quotes\" and newlines\nnext line")
  #expect(request.url?.absoluteString == "https://custom.example/v1/chat/completions")
  #expect(request.httpMethod == "POST")
  #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
  let cleanupBody = try #require(request.httpBody)
  let object = try #require(JSONSerialization.jsonObject(with: cleanupBody) as? [String: Any])
  #expect(object["model"] as? String == "editor-model")
  let messages = try #require(object["messages"] as? [[String: String]])
  #expect(
    messages == [
      ["role": "system", "content": "Keep it short"],
      ["role": "user", "content": "speech with \"quotes\" and newlines\nnext line"],
    ])
  #expect(!String(decoding: request.httpBody!, as: UTF8.self).contains("api-key"))
}

@Test func authorizationIsSeparatedFromURLAndBody() throws {
  var options = Options()
  options.route = .compatible
  let compatible = try Wire.recording(
    .compatible, model: "whisper-1", base: "https://custom.example/v1", language: "", pcm: Data([1])
  )
  let bearer = try Client.authorize(compatible, key: "test-secret", google: false)
  #expect(bearer.value(forHTTPHeaderField: "Authorization") == "Bearer test-secret")
  #expect(bearer.value(forHTTPHeaderField: "x-goog-api-key") == nil)
  #expect(!bearer.url!.absoluteString.contains("test-secret"))
  #expect(!String(decoding: bearer.httpBody!, as: UTF8.self).contains("test-secret"))

  let google = try Wire.recording(
    .batch, model: "gemini-transcribe-1", base: "", language: "", pcm: Data([1]))
  let googleRequest = try Client.authorize(google, key: "test-secret", google: true)
  #expect(googleRequest.value(forHTTPHeaderField: "x-goog-api-key") == "test-secret")
  #expect(googleRequest.value(forHTTPHeaderField: "Authorization") == nil)
  #expect(!googleRequest.url!.absoluteString.contains("test-secret"))
  #expect(!String(decoding: googleRequest.httpBody!, as: UTF8.self).contains("test-secret"))
  #expect(throws: Problem.self) { try Client.authorize(compatible, key: " \n", google: false) }
}

@Test func cleanupReplyMustBeNonemptyPlainText() throws {
  #expect(
    try Options.cleaned(Data(#"{"choices":[{"message":{"content":"  Done.  "}}]}"#.utf8))
      == "  Done.  ")
  for reply in ["{}", #"{"choices":[]}"#, #"{"choices":[{"message":{"content":" \n "}}]}"#] {
    #expect(throws: Problem.self) { try Options.cleaned(Data(reply.utf8)) }
  }
}

@Test func batchConnectionCheckRequiresProviderResponseShape() async throws {
  var options = Options()
  options.route = .compatible
  options.base = "https://api.example/v1"
  options.compatibleID = "whisper-1"
  let invalid = Data(#"{"accepted":true}"#.utf8)
  await #expect(throws: Problem.self) {
    try await Client.batch(
      options, key: "test-key", pcm: Data([0, 0]), check: true, send: { _ in invalid })
  }
  let silence = Data(#"{"text":""}"#.utf8)
  #expect(
    try await Client.batch(
      options, key: "test-key", pcm: Data([0, 0]), check: true, send: { _ in silence }
    ).isEmpty)
}

@Test func batchConnectionCheckRequiresCompletedGeminiInteraction() async throws {
  var options = Options()
  options.route = .batch
  let incomplete = Data(#"{"status":"in_progress","steps":[]}"#.utf8)
  await #expect(throws: Problem.self) {
    try await Client.batch(
      options, key: "test-key", pcm: Data([0, 0]), check: true, send: { _ in incomplete })
  }
  let complete = Data(
    #"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":""}]}]}"#
      .utf8)
  #expect(
    try await Client.batch(
      options, key: "test-key", pcm: Data([0, 0]), check: true, send: { _ in complete }
    ).isEmpty)
}

@Test func batchSilenceReturnsAnEmptyTranscript() async throws {
  #expect(
    try Wire.transcript(
      Data(
        #"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":""}]}]}"#
          .utf8)
    ).isEmpty)
  #expect(try Wire.transcript(Data(#"{"text":""}"#.utf8)).isEmpty)
}

@Test func silenceIsSuccessfulAtCheckButNotAnAcceptedTranscript() async throws {
  var options = Options()
  options.route = .batch
  let noSpeech = Data(
    #"{"status":"completed","steps":[{"type":"model_output","content":[]},{"type":"finish","content":[]}] }"#
      .utf8)
  #expect(
    try await Client.batch(
      options, key: "test-key", pcm: Data([0, 0]), check: true, send: { _ in noSpeech }
    ).isEmpty)
  await #expect(throws: Problem.self) {
    try await Client.batch(options, key: "test-key", pcm: Data([0, 0]), send: { _ in noSpeech })
  }
  options.route = .compatible
  options.base = "https://api.example/v1"
  let emptyText = Data(#"{"text":"  "}"#.utf8)
  #expect(
    try await Client.batch(
      options, key: "test-key", pcm: Data([0, 0]), check: true, send: { _ in emptyText }
    ).isEmpty)
  await #expect(throws: Problem.self) {
    try await Client.batch(options, key: "test-key", pcm: Data([0, 0]), send: { _ in emptyText })
  }
}

@Test func completedGeminiSilenceMayOmitSteps() async throws {
  var options = Options()
  options.route = .batch
  let silent = Data(#"{"status":"completed"}"#.utf8)
  #expect(
    try await Client.batch(
      options, key: "test-key", pcm: Data([0, 0]), check: true, send: { _ in silent }
    ).isEmpty)
  await #expect(throws: Problem.self) {
    try await Client.batch(options, key: "test-key", pcm: Data([0, 0]), send: { _ in silent })
  }
}
