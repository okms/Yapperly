import Foundation
import Testing
import YapperCore

@Test func liveWire() throws {
  let setup = try Wire.setup("models/custom", language: "nb-NO")
  #expect(setup.contains("models/custom"))
  #expect(!setup.contains("models/models/"))
  #expect(setup.contains("nb-NO") && setup.contains("TEXT") && setup.contains("SMART"))
  #expect(try Wire.event(Data(#"{"setupComplete":{}}"#.utf8)) == .ready)
  #expect(
    try Wire.event(Data(#"{"serverContent":{"interimInputTranscription":{"text":"hey"}}}"#.utf8))
      == .draft("hey"))
  #expect(
    try Wire.event(Data(#"{"serverContent":{"inputTranscription":{"text":"Hey!"}}}"#.utf8))
      == .final("Hey!"))
  #expect(throws: Problem.self) { try Wire.event(Data(#"{"error":{"message":"oops"}}"#.utf8)) }
}

@Test func batchWire() throws {
  let wav = Wire.wav(Data([1, 2, 3, 4]))
  #expect(wav.count == 48 && wav[4] == 40 && wav[40] == 4 && wav[47] == 4)
  #expect(
    try Wire.transcript(
      Data(#"{"steps":[{"type":"model_output","content":[{"type":"text","text":"done"}]}]}"#.utf8))
      == "done")
  #expect(throws: Problem.self) { try Wire.transcript(Data("{}".utf8)) }
  let request = try Wire.recording(
    .compatible, model: "custom", base: "https://example.org/v1", language: "no", pcm: Data([1, 2]))
  #expect(request.url?.path == "/v1/audio/transcriptions")
  #expect(String(decoding: request.httpBody!, as: UTF8.self).contains("audio/wav"))
  let google = try Wire.recording(
    .batch, model: "models/gemini-transcribe-1", base: "", language: "", pcm: Data([1, 2]))
  #expect(google.url?.path == "/v1beta/interactions")
  #expect(String(decoding: google.httpBody!, as: UTF8.self).contains("\"store\":false"))
  for url in ["http://example.org", "https://user@host", "https://example.org?q=a", "bad"] {
    #expect(throws: Problem.self) { try Wire.endpoint(url) }
  }
}
