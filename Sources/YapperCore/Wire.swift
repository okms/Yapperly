import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum Event: Sendable, Equatable {
  case ready
  case draft(String)
  case final(String)
  case turnComplete
  case other
}

public enum Wire {
  typealias Object = [String: Any]
  static func json(_ object: Object) throws -> String {
    String(
      decoding: try JSONSerialization.data(
        withJSONObject: object, options: .withoutEscapingSlashes), as: UTF8.self)
  }

  public static func setup(_ model: String, language: String) throws -> String {
    try setup(model, languages: language.isEmpty ? [] : [language])
  }

  static func setup(_ model: String, languages: [String], vocabulary: [String] = []) throws -> String {
    let id = try Route.live.resolve(model)
    var settings: Object = ["mode": "SMART", "languageCodes": languages]
    let terms = geminiVocabulary(vocabulary)
    if !terms.isEmpty { settings["customVocabulary"] = terms }
    return try json([
      "setup": [
        "model": "models/" + id, "generationConfig": ["responseModalities": ["TEXT"]],
        "inputAudioTranscription": settings,
      ] as Object
    ])
  }

  public static func event(_ data: Data) throws -> Event {
    let obj = try JSONSerialization.jsonObject(with: data) as? Object
    if obj?["error"] != nil {
      throw Problem("Gemini rejected the Live request. Check the key, model and language.")
    }
    if obj?["setupComplete"] != nil { return .ready }
    if let content = obj?["serverContent"] as? Object {
      if let final = content["inputTranscription"] as? Object {
        return .final(final["text"] as? String ?? "")
      }
      if let interim = content["interimInputTranscription"] as? Object,
        let text = interim["text"] as? String
      {
        return .draft(text)
      }
      if content["turnComplete"] as? Bool == true || content["generationComplete"] as? Bool == true
      {
        return .turnComplete
      }
    }
    return .other
  }

  private static let base64Table: [UInt8] = Array(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

  @inline(__always)
  private static func storeLE16(_ value: UInt16, at dst: UnsafeMutablePointer<UInt8>) {
    dst[0] = UInt8(truncatingIfNeeded: value)
    dst[1] = UInt8(truncatingIfNeeded: value >> 8)
  }

  @inline(__always)
  private static func storeLE32(_ value: UInt32, at dst: UnsafeMutablePointer<UInt8>) {
    dst[0] = UInt8(truncatingIfNeeded: value)
    dst[1] = UInt8(truncatingIfNeeded: value >> 8)
    dst[2] = UInt8(truncatingIfNeeded: value >> 16)
    dst[3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func writeWavHeader(_ dst: UnsafeMutablePointer<UInt8>, pcmByteCount: Int) {
    dst[0] = 0x52; dst[1] = 0x49; dst[2] = 0x46; dst[3] = 0x46  // "RIFF"
    storeLE32(UInt32(truncatingIfNeeded: pcmByteCount + 36), at: dst + 4)
    dst[8] = 0x57; dst[9] = 0x41; dst[10] = 0x56; dst[11] = 0x45  // "WAVE"
    dst[12] = 0x66; dst[13] = 0x6d; dst[14] = 0x74; dst[15] = 0x20  // "fmt "
    storeLE32(16, at: dst + 16)
    storeLE16(1, at: dst + 20)
    storeLE16(1, at: dst + 22)
    storeLE32(16_000, at: dst + 24)
    storeLE32(32_000, at: dst + 28)
    storeLE16(2, at: dst + 32)
    storeLE16(16, at: dst + 34)
    dst[36] = 0x64; dst[37] = 0x61; dst[38] = 0x74; dst[39] = 0x61  // "data"
    storeLE32(UInt32(truncatingIfNeeded: pcmByteCount), at: dst + 40)
  }

  private static func appendWavHeader(into data: inout Data, pcmByteCount: Int) {
    withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 44) { buffer in
      guard let base = buffer.baseAddress else { return }
      writeWavHeader(base, pcmByteCount: pcmByteCount)
      data.append(base, count: 44)
    }
  }

  private static func encodeBase64(
    _ src: UnsafePointer<UInt8>, count: Int, into dst: UnsafeMutablePointer<UInt8>,
    table: UnsafePointer<UInt8>
  ) -> Int {
    var i = 0
    var o = 0
    let full = count - (count % 3)
    while i < full {
      let b0 = Int(src[i])
      let b1 = Int(src[i + 1])
      let b2 = Int(src[i + 2])
      dst[o] = table[b0 >> 2]
      dst[o + 1] = table[((b0 & 0x03) << 4) | (b1 >> 4)]
      dst[o + 2] = table[((b1 & 0x0f) << 2) | (b2 >> 6)]
      dst[o + 3] = table[b2 & 0x3f]
      i += 3
      o += 4
    }
    let rem = count - i
    if rem == 1 {
      let b0 = Int(src[i])
      dst[o] = table[b0 >> 2]
      dst[o + 1] = table[(b0 & 0x03) << 4]
      dst[o + 2] = 0x3d
      dst[o + 3] = 0x3d
      o += 4
    } else if rem == 2 {
      let b0 = Int(src[i])
      let b1 = Int(src[i + 1])
      dst[o] = table[b0 >> 2]
      dst[o + 1] = table[((b0 & 0x03) << 4) | (b1 >> 4)]
      dst[o + 2] = table[(b1 & 0x0f) << 2]
      dst[o + 3] = 0x3d
      o += 4
    }
    return o
  }

  private static func jsonStringLiteral(_ value: String) throws -> Data {
    let wrapped = try JSONSerialization.data(
      withJSONObject: [value], options: .withoutEscapingSlashes)
    return wrapped.dropFirst().dropLast()
  }

  public static func wav(_ pcm: Data) -> Data {
    var file = Data(capacity: 44 + pcm.count)
    appendWavHeader(into: &file, pcmByteCount: pcm.count)
    file.append(pcm)
    return file
  }

  public static func supportsM4ABatch(_ route: Route) -> Bool {
    route == .openAIBatch || route == .batch || route == .deepgramBatch
  }

  public static func endpoint(_ base: String) throws -> URL {
    guard let parts = URLComponents(string: base), parts.scheme == "https",
      parts.host?.isEmpty == false,
      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
      let url = parts.url
    else { throw Problem("Use an HTTPS API base without credentials, query or fragment.") }
    return url
  }

  public static func recording(
    _ route: Route, model: String, base: String, language: String, pcm: Data,
    preEncoded: EncodedAudio? = nil
  ) throws -> URLRequest {
    try recording(
      route, model: model, base: base, languages: language.isEmpty ? [] : [language], pcm: pcm,
      preEncoded: preEncoded)
  }

  private static func m4aForUpload(
    _ pcm: Data, preEncoded: EncodedAudio?, encode: ((Data) -> EncodedAudio?)?
  ) -> EncodedAudio? {
    guard pcm.count >= 16_000 else { return nil }
    if let preEncoded, preEncoded.data.count < 44 + pcm.count {
      return preEncoded
    }
    let encoder = encode ?? AudioEncoder.compressedM4A
    guard let candidate = encoder(pcm), candidate.data.count < 44 + pcm.count else { return nil }
    return candidate
  }

  static func languageHints(_ languages: [String]) -> [String] {
    var hints = [String]()
    for code in languages {
      let tag = code.lowercased()
      let base = String(tag.prefix { $0 != "-" })
      let hint = base == "nb" || base == "nn" ? "no" : (base == "zh" ? tag : base)
      if !hints.contains(hint) { hints.append(hint) }
    }
    return hints
  }

  static func deepgramLanguages(model: String, languages: [String]) -> [URLQueryItem] {
    if languages.count == 1 {
      let code = languages[0]
      let norwegian = ["nb", "nn", "no"].contains(String(code.lowercased().prefix(while: { $0 != "-" })))
      return [URLQueryItem(name: "language", value: norwegian ? "no" : code)]
    }
    guard model == "nova-3" || model == "nova-3-general" else { return [] }
    return [URLQueryItem(name: "language", value: "multi")]
      + languageHints(languages).map { URLQueryItem(name: "language_hint", value: $0) }
  }

  static func supportsDeepgramKeyterms(model: String) -> Bool {
    model == "nova-3" || model == "nova-3-general"
  }

  static func cleanedVocabulary(_ terms: [String]) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for raw in terms {
      let term = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !term.isEmpty else { continue }
      if seen.insert(term.lowercased()).inserted { result.append(term) }
    }
    return result
  }

  static func geminiVocabulary(_ terms: [String]) -> [String] {
    Array(cleanedVocabulary(terms).prefix(1000))
  }

  static func xaiKeyterms(_ terms: [String]) -> [String] {
    var result: [String] = []
    var totalChars = 0
    for term in cleanedVocabulary(terms) {
      guard result.count < 100 else { break }
      guard term.count <= 50 else { continue }
      guard totalChars + term.count <= 2500 else { break }
      result.append(term)
      totalChars += term.count
    }
    return result
  }

  /// User vocabulary first, then opted-in cursor terms, without duplicates.
  static func hintTerms(_ vocabulary: [String], _ context: CursorContext?) -> [String] {
    cleanedVocabulary(vocabulary + CursorContext.speechKeyterms(for: context))
  }

  /// Keyterms where the model takes them, with cursor terms added there only. Older models
  /// take single-word `keywords` from the vocabulary and never see cursor terms.
  static func deepgramVocabulary(
    model: String, vocabulary: [String], context: CursorContext?
  ) -> [URLQueryItem] {
    deepgramVocabulary(
      model: model,
      terms: supportsDeepgramKeyterms(model: model) ? hintTerms(vocabulary, context) : vocabulary)
  }

  static func deepgramVocabulary(model: String, terms: [String]) -> [URLQueryItem] {
    let lower = model.lowercased()
    let cleaned = cleanedVocabulary(terms)
    guard !cleaned.isEmpty else { return [] }
    if supportsDeepgramKeyterms(model: model) {
      var items: [URLQueryItem] = []
      var estimatedTokens = 0
      var totalChars = 0
      for term in cleaned {
        guard items.count < 100 else { break }
        let tokens = term.split(whereSeparator: \.isWhitespace).reduce(0) {
          $0 + max(1, ($1.count + 2) / 3)
        }
        guard estimatedTokens + tokens <= 400, totalChars + term.count <= 1500 else { break }
        items.append(URLQueryItem(name: "keyterm", value: term))
        estimatedTokens += tokens
        totalChars += term.count
      }
      return items
    }
    // Other Nova-3 variants take neither parameter.
    if !lower.hasPrefix("nova-3"),
      lower.hasPrefix("nova") || lower.hasPrefix("enhanced") || lower.hasPrefix("base")
    {
      var items: [URLQueryItem] = []
      var totalChars = 0
      for term in cleaned {
        guard items.count < 100 else { break }
        guard !term.contains(where: { $0.isWhitespace || $0 == ":" }) else { continue }
        guard totalChars + term.count <= 1500 else { break }
        items.append(URLQueryItem(name: "keywords", value: term))
        totalChars += term.count
      }
      return items
    }
    return []
  }

  /// Combines optional speech instructions and dictionary hints within model-safe bounds.
  public static func speechPrompt(model: String, prompt: String, vocabulary: [String]) -> String {
    let lower = model.lowercased()
    guard !lower.contains("diarize") else { return "" }
    let budget = lower.contains("whisper") ? 800 : 1600
    let base = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    let terms = cleanedVocabulary(vocabulary)
    if base.isEmpty {
      return StudioStyle.joinTerms(terms, limit: 200, maxCharacters: budget)
    }
    let clippedBase = base.count <= budget ? base : String(base.prefix(budget))
    guard !terms.isEmpty else { return clippedBase }
    let prefix = "\nVocabulary: "
    let remaining = budget - clippedBase.count - prefix.count
    guard remaining > 0 else { return clippedBase }
    let packed = StudioStyle.joinTerms(terms, limit: 200, maxCharacters: remaining)
    guard !packed.isEmpty else { return clippedBase }
    return clippedBase + prefix + packed
  }

  /// Speech instructions and dictionary hints, then the opted-in snippet from before the
  /// cursor. The snippet comes last because the model weighs the end of the prompt most.
  static func speechPrompt(
    model: String, prompt: String, vocabulary: [String], context: CursorContext?
  ) -> String {
    let hints = speechPrompt(model: model, prompt: prompt, vocabulary: vocabulary)
    let snippet = context?.speechPrompt ?? ""
    return [hints, snippet].filter { !$0.isEmpty }.joined(separator: "\n")
  }

  static func recording(
    _ route: Route, model: String, base: String, languages: [String], pcm: Data,
    context: CursorContext? = nil,
    smart: Bool = true,
    vocabulary: [String] = [], prompt: String = "",
    encode: ((Data) -> EncodedAudio?)? = nil,
    preEncoded: EncodedAudio? = nil
  ) throws -> URLRequest {
    let id = try route.resolve(model)
    guard !route.isLocal else { throw Problem("Apple speech runs on this device.") }
    let terms = hintTerms(vocabulary, context)
    switch route {
    case .apple: throw Problem("Apple speech runs on this device.")
    case .live, .openAILive, .deepgramLive, .xaiLive: throw Problem("Live requires a WebSocket.")
    case .batch:
      let compressed = m4aForUpload(pcm, preEncoded: preEncoded, encode: encode)
      let prefix: Data
      if compressed == nil {
        prefix = Data(#"{"input":[{"type":"audio","mime_type":"audio/wav","data":""#.utf8)
      } else {
        prefix = Data(#"{"input":[{"type":"audio","mime_type":"audio/mp4","data":""#.utf8)
      }
      let modelJSON = try jsonStringLiteral(id)
      var suffix = Data(capacity: 128 + modelJSON.count)
      suffix.append(contentsOf: #""}],"model":"#.utf8)
      suffix.append(modelJSON)
      suffix.append(contentsOf: #","store":false"#.utf8)
      // Recorded audio defaults to verbatim. Dictation matches the smart transcription Live
      // asks for. Meetings stay verbatim so spoken words are never taken as editing commands.
      var config: Object = smart ? ["mode": "smart"] : [:]
      if !languages.isEmpty { config["language_codes"] = languages }
      let geminiTerms = geminiVocabulary(terms)
      if !geminiTerms.isEmpty { config["custom_vocabulary"] = geminiTerms }
      if !config.isEmpty {
        suffix.append(contentsOf: #","generation_config":{"transcription_config":"#.utf8)
        suffix.append(
          try JSONSerialization.data(withJSONObject: config, options: .withoutEscapingSlashes))
        suffix.append(contentsOf: "}".utf8)
      }
      suffix.append(0x7d)  // '}'
      var body: Data
      if let compressed {
        let encoded = Data(compressed.data.base64EncodedString().utf8)
        body = Data(capacity: prefix.count + encoded.count + suffix.count)
        body.append(prefix)
        body.append(encoded)
        body.append(suffix)
      } else {
        let wavCount = 44 + pcm.count
        let b64Count = ((wavCount + 2) / 3) * 4
        body = Data(count: prefix.count + b64Count + suffix.count)
        body.withUnsafeMutableBytes { dstRaw in
          guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
          prefix.withUnsafeBytes { src in
            if let base = src.baseAddress { memcpy(dst, base, prefix.count) }
          }
          let b64Dst = dst + prefix.count
          base64Table.withUnsafeBufferPointer { tableBuf in
            guard let table = tableBuf.baseAddress else { return }
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 45) { headerBuf in
              guard let header = headerBuf.baseAddress else { return }
              writeWavHeader(header, pcmByteCount: pcm.count)
              if pcm.isEmpty {
                _ = encodeBase64(header, count: 44, into: b64Dst, table: table)
              } else {
                pcm.withUnsafeBytes { pcmRaw in
                  guard let pcmPtr = pcmRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return
                  }
                  header[44] = pcmPtr[0]
                  let written = encodeBase64(header, count: 45, into: b64Dst, table: table)
                  if pcm.count > 1 {
                    _ = encodeBase64(
                      pcmPtr + 1, count: pcm.count - 1, into: b64Dst + written, table: table)
                  }
                }
              }
            }
          }
          suffix.withUnsafeBytes { src in
            if let base = src.baseAddress { memcpy(b64Dst + b64Count, base, suffix.count) }
          }
        }
      }
      var request = URLRequest(
        url: try endpoint("https://generativelanguage.googleapis.com/v1beta/interactions"))
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = body
      return request
    case .deepgramBatch:
      var items = [
        URLQueryItem(name: "model", value: id), URLQueryItem(name: "smart_format", value: "true"),
      ]
      let hints = deepgramLanguages(model: id, languages: languages)
      if !hints.isEmpty {
        items += hints
      } else {
        items.append(URLQueryItem(name: "detect_language", value: "true"))
      }
      items += deepgramVocabulary(model: id, vocabulary: vocabulary, context: context)
      var request = URLRequest(
        url: URL(string: "https://api.deepgram.com/v1/listen")!.appending(queryItems: items))
      request.httpMethod = "POST"
      if let compressed = m4aForUpload(pcm, preEncoded: preEncoded, encode: encode) {
        request.httpBody = compressed.data
        request.setValue("audio/mp4", forHTTPHeaderField: "Content-Type")
      } else {
        request.httpBody = wav(pcm)
        request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
      }
      return request
    case .openAIBatch, .xaiBatch, .compatible:
      let url: URL
      if route == .xaiBatch {
        url = URL(string: "https://api.x.ai/v1/stt")!
      } else {
        url = try endpoint(route == .openAIBatch ? "https://api.openai.com/v1" : base).appending(
          path: "audio/transcriptions")
      }
      let compressed: EncodedAudio?
      if route == .openAIBatch {
        compressed = m4aForUpload(pcm, preEncoded: preEncoded, encode: encode)
      } else {
        compressed = nil
      }
      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      let boundary = UUID().uuidString
      request.setValue(
        "multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
      let filename = compressed?.filename ?? "voice.wav"
      let mimeType = compressed?.mimeType ?? "audio/wav"
      let audioSize = compressed?.data.count ?? (44 + pcm.count)
      var preamble = ""
      func field(_ name: String, _ value: String) {
        preamble +=
          "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
      }
      field("model", id)
      if languages.count == 1 {
        field("language", String(languages[0].prefix(while: { $0 != "-" })))
      } else if route == .openAIBatch && id == "gpt-transcribe" {
        for hint in languageHints(languages) { field("languages[]", hint) }
      }
      if route == .xaiBatch {
        for term in xaiKeyterms(terms) { field("keyterm", term) }
      } else {
        let combined = speechPrompt(model: id, prompt: prompt, vocabulary: vocabulary, context: context)
        if !combined.isEmpty { field("prompt", combined) }
      }
      preamble +=
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(mimeType)\r\n\r\n"
      let footer = "\r\n--\(boundary)--\r\n"
      var body = Data(capacity: preamble.utf8.count + audioSize + footer.utf8.count)
      body.append(contentsOf: preamble.utf8)
      if let compressed {
        body.append(compressed.data)
      } else {
        appendWavHeader(into: &body, pcmByteCount: pcm.count)
        body.append(pcm)
      }
      body.append(contentsOf: footer.utf8)
      request.httpBody = body
      return request
    }
  }

  static func post(_ url: String, _ body: Object) throws -> URLRequest {
    var request = URLRequest(url: try endpoint(url))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    return request
  }

  public static func transcript(_ data: Data) throws -> String {
    let obj = try JSONSerialization.jsonObject(with: data) as? Object
    if let status = obj?["status"] as? String, status != "completed" {
      throw Problem("The provider did not complete the transcription.")
    }
    func extract(_ node: Any?) -> [String] {
      if let list = node as? [Any] { return list.flatMap(extract) }
      guard let dict = node as? Object else { return [] }
      if let type = dict["type"] as? String,
        ["user_input", "thought", "model_thought"].contains(type)
      {
        return []
      }
      if let text = dict["text"] as? String ?? dict["transcript"] as? String { return [text] }
      return extract(dict["content"] ?? dict["parts"] ?? dict["outputs"] ?? dict["steps"])
    }
    let segments = extract(obj)
    guard !segments.isEmpty else {
      throw Problem("No transcript returned. Try speaking a little longer.", reason: .noSpeech)
    }
    return segments.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static func compatibleTranscript(_ data: Data) throws -> String {
    guard let object = try JSONSerialization.jsonObject(with: data) as? Object,
      let text = object["text"] as? String
    else { throw Problem("The transcription provider returned no text field.") }
    return text
  }

  private static func deepgramTranscript(_ data: Data) throws -> String {
    guard let obj = try JSONSerialization.jsonObject(with: data) as? Object,
      let results = obj["results"] as? Object,
      let channels = results["channels"] as? [Object],
      let alternatives = channels.first?["alternatives"] as? [Object],
      let text = alternatives.first?["transcript"] as? String
    else { throw Problem("Deepgram returned no transcription result.") }
    return text
  }

  static func validateConnection(_ data: Data, route: Route) throws {
    switch route {
    case .apple: throw Problem("Apple speech runs on this device.")
    case .live, .openAILive, .deepgramLive, .xaiLive:
      throw Problem("Live transcription uses a WebSocket response.")
    case .batch:
      guard let object = try JSONSerialization.jsonObject(with: data) as? Object,
        object["status"] as? String == "completed",
        object["error"] == nil
      else { throw Problem("Gemini did not complete the transcription request.") }
    case .deepgramBatch: _ = try deepgramTranscript(data)
    case .compatible, .openAIBatch, .xaiBatch:
      _ = try compatibleTranscript(data)
    }
  }

  static func recordingTranscript(_ data: Data, route: Route) throws -> String {
    let text: String
    switch route {
    case .apple: throw Problem("Apple speech runs on this device.")
    case .live, .openAILive, .deepgramLive, .xaiLive:
      throw Problem("Live transcription uses a WebSocket response.")
    case .batch: text = try transcript(data)
    case .deepgramBatch: text = try deepgramTranscript(data)
    case .compatible, .openAIBatch, .xaiBatch: text = try compatibleTranscript(data)
    }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw Problem("No speech was detected. Try speaking a little longer.", reason: .noSpeech)
    }
    return text
  }
}
