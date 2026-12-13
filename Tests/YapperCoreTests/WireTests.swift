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
  #expect(
    try Wire.event(Data(#"{"serverContent":{"turnComplete":true}}"#.utf8)) == .turnComplete)
  #expect(
    try Wire.event(Data(#"{"serverContent":{"generationComplete":true}}"#.utf8)) == .turnComplete)
  #expect(
    try Wire.event(Data(#"{"serverContent":{"turnComplete":false}}"#.utf8)) == .other)
  #expect(
    try Wire.event(
      Data(#"{"serverContent":{"inputTranscription":{"text":"Done."},"turnComplete":true}}"#.utf8))
      == .final("Done."))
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

@Test func wavHeaderAndPayloadAreExactForEmptyAndNonEmptyPCM() {
  let empty = Wire.wav(Data())
  #expect(empty.count == 44)
  let expectedEmpty: [UInt8] = [
    0x52, 0x49, 0x46, 0x46,  // "RIFF"
    36, 0, 0, 0,             // chunk size = 36
    0x57, 0x41, 0x56, 0x45,  // "WAVE"
    0x66, 0x6d, 0x74, 0x20,  // "fmt "
    16, 0, 0, 0,             // subchunk1 size = 16
    1, 0,                    // PCM format = 1
    1, 0,                    // channels = 1
    0x80, 0x3e, 0, 0,        // sample rate = 16000
    0x00, 0x7d, 0, 0,        // byte rate = 32000
    2, 0,                    // block align = 2
    16, 0,                   // bits per sample = 16
    0x64, 0x61, 0x74, 0x61,  // "data"
    0, 0, 0, 0,              // subchunk2 size = 0
  ]
  #expect(Array(empty) == expectedEmpty)

  for size in [1, 2, 3, 4, 5, 320] {
    let raw = Data((0..<size).map { UInt8(($0 * 37) & 0xff) })
    let slice = (Data([0xaa, 0xbb]) + raw).dropFirst(2)
    let wav = Wire.wav(slice)
    #expect(wav.count == 44 + size)
    #expect(String(decoding: wav.prefix(4), as: UTF8.self) == "RIFF")
    #expect(String(decoding: wav[8..<16], as: UTF8.self) == "WAVEfmt ")
    #expect(String(decoding: wav[36..<40], as: UTF8.self) == "data")
    let riffSize = wav[4..<8].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
    let dataSize = wav[40..<44].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }
    #expect(Int(riffSize) == 36 + size)
    #expect(Int(dataSize) == size)
    #expect(Data(wav.dropFirst(44)) == raw)
  }
}

@Test func geminiBatchRecordingProducesValidJSONWithExactBase64AndEscaping() throws {
  let samples: [Data] = [
    Data(),
    Data([0x01]),
    Data([0x01, 0x02]),
    Data([0x01, 0x02, 0x03]),
    Data((0..<129).map { UInt8(($0 * 19 + 7) & 0xff) }),
  ]
  for pcm in samples {
    let reqEmpty = try Wire.recording(
      .batch, model: "custom-\"q\"\\u\u{00f8}", base: "", languages: [], pcm: pcm)
    let bodyEmpty = try #require(reqEmpty.httpBody)
    let jsonEmpty = try #require(
      JSONSerialization.jsonObject(with: bodyEmpty) as? [String: Any])
    #expect(jsonEmpty["store"] as? Bool == false)
    #expect(jsonEmpty["model"] as? String == "custom-\"q\"\\u\u{00f8}")
    let configEmpty = try #require(jsonEmpty["generation_config"] as? [String: Any])
    let speechEmpty = try #require(configEmpty["transcription_config"] as? [String: Any])
    #expect(speechEmpty.keys.sorted() == ["mode"])
    let inputs = try #require(jsonEmpty["input"] as? [[String: Any]])
    #expect(inputs.count == 1)
    #expect(inputs[0]["type"] as? String == "audio")
    #expect(inputs[0]["mime_type"] as? String == "audio/wav")
    #expect(inputs[0]["data"] as? String == Wire.wav(pcm).base64EncodedString())
  }

  let pcm = Data([10, 20, 30, 40, 50, 60])
  let reqBilingual = try Wire.recording(
    .batch, model: "gemini-transcribe-1", base: "", languages: ["nb-NO", "en-US"], pcm: pcm)
  let bodyBilingual = try #require(reqBilingual.httpBody)
  let jsonBilingual = try #require(
    JSONSerialization.jsonObject(with: bodyBilingual) as? [String: Any])
  let genConfig = try #require(jsonBilingual["generation_config"] as? [String: Any])
  let transConfig = try #require(genConfig["transcription_config"] as? [String: Any])
  #expect(transConfig["language_codes"] as? [String] == ["nb-NO", "en-US"])
  // Recorded audio defaults to verbatim. Live already asks for smart transcription.
  #expect(transConfig["mode"] as? String == "smart")
  let inputs = try #require(jsonBilingual["input"] as? [[String: Any]])
  #expect(inputs[0]["data"] as? String == Wire.wav(pcm).base64EncodedString())
}

@Test func multipartRecordingsEmbedExactWavBytesWithoutCorruption() throws {
  let pcm = Data((0..<257).map { UInt8(($0 * 29) & 0xff) })
  let expectedWav = Wire.wav(pcm)
  let cases: [(Route, String, String)] = [
    (.openAIBatch, "gpt-transcribe", ""),
    (.xaiBatch, "grok-voice-transcribe-2.0", ""),
    (.compatible, "whisper-1", "https://example.org/v1"),
  ]
  for (route, model, base) in cases {
    let req = try Wire.recording(
      route, model: model, base: base, languages: ["nb-NO", "en-US"], pcm: pcm)
    let body = try #require(req.httpBody)
    let contentType = try #require(req.value(forHTTPHeaderField: "Content-Type"))
    let boundary = try #require(contentType.split(separator: "=").last).description
    let marker = Data("Content-Type: audio/wav\r\n\r\n".utf8)
    let startRange = try #require(body.range(of: marker))
    let trailer = Data("\r\n--\(boundary)--\r\n".utf8)
    #expect(body.suffix(trailer.count) == trailer)
    let embedded = body[startRange.upperBound..<(body.endIndex - trailer.count)]
    #expect(Data(embedded) == expectedWav)
  }
}
