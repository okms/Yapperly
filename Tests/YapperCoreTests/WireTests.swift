import Foundation
import Testing
@testable import YapperCore

@Test func openAIBatchUsesCompressedPayloadWhenSmallerAndFallsBackToWAV() throws {
  let pcm = Data(repeating: 0x20, count: 32_000)
  let compressed = EncodedAudio(data: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70]),
    filename: "voice.m4a", mimeType: "audio/mp4")
  let request = try Wire.recording(
    .openAIBatch, model: "gpt-transcribe", base: "", languages: ["nb-NO", "en-US"], pcm: pcm,
    encode: { _ in compressed })
  let body = try #require(request.httpBody)
  let text = String(decoding: body, as: UTF8.self)
  #expect(text.contains("filename=\"voice.m4a\""))
  #expect(text.contains("Content-Type: audio/mp4"))
  #expect(text.contains("name=\"languages[]\"\r\n\r\nno\r\n"))
  #expect(body.count < 1024)

  // If the compressed container is larger than WAV (e.g. tiny audio), fall back to WAV.
  let tiny = Data([1, 2, 3, 4])
  let fallback = try Wire.recording(
    .openAIBatch, model: "gpt-transcribe", base: "", languages: [], pcm: tiny,
    encode: { _ in EncodedAudio(data: Data(repeating: 1, count: 200), filename: "voice.m4a", mimeType: "audio/mp4") })
  let fallbackText = String(decoding: try #require(fallback.httpBody), as: UTF8.self)
  #expect(fallbackText.contains("filename=\"voice.wav\""))
  #expect(fallbackText.contains("Content-Type: audio/wav"))

  #if canImport(AudioToolbox)
    // 5 seconds of 16 kHz mono PCM16 tone (~160 KB WAV) should compress to < 25 KB M4A (>84% reduction).
    let sampleCount = 5 * 16_000
    var tone = Data(count: sampleCount * 2)
    tone.withUnsafeMutableBytes { raw in
      for i in 0..<sampleCount {
        let s = Int16(clamping: Int(sin(Double(i) * 0.15) * 12_000)).littleEndian
        raw.storeBytes(of: s, toByteOffset: i * 2, as: Int16.self)
      }
    }
    let encoded = try #require(AudioEncoder.compressedForOpenAI(tone))
    #expect(encoded.filename == "voice.m4a")
    #expect(encoded.mimeType == "audio/mp4")
    #expect(encoded.data.count < tone.count / 5)
    #expect(encoded.data.range(of: Data("ftyp".utf8)) != nil)
  #endif
}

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

@Test func batchUsesOnlyModelOutput() throws {
  let reply = Data(
    #"{"steps":[{"type":"user_input","content":[{"text":"do not echo"}]},{"type":"model_output","content":[{"text":"only this"}]}]}"#
      .utf8)
  #expect(try Wire.transcript(reply) == "only this")
  #expect(throws: Problem.self) {
    try Wire.transcript(Data(#"{"status":"failed","steps":[{"text":"ignore"}]}"#.utf8))
  }
}

@Test func refuseSecretsInsideBase() {
  for base in [
    "https://api.example.com/v1?key=oops", "https://example.org/#abc", "https://x:y@other.test/",
  ] {
    var options = Options()
    options.route = .compatible
    options.base = base
    #expect(throws: Problem.self) { try options.validate() }
  }
}
