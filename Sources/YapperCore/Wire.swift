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

  static func setup(_ model: String, languages: [String]) throws -> String {
    let id = try Route.live.resolve(model)
    let settings: Object = ["mode": "SMART", "languageCodes": languages]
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
      if content["turnComplete"] as? Bool == true {
        return .turnComplete
      }
    }
    return .other
  }

  private static func appendWAVHeader(pcmCount: Int, to buffer: inout Data) {
    buffer.append(contentsOf: "RIFF".utf8)
    func word(_ n: Int, _ size: Int = 4) {
      withUnsafeBytes(of: UInt32(n).littleEndian) { buffer.append(contentsOf: $0.prefix(size)) }
    }
    word(pcmCount + 36)
    buffer.append(contentsOf: "WAVEfmt ".utf8)
    word(16)
    word(1, 2)
    word(1, 2)
    word(16000)
    word(32000)
    word(2, 2)
    word(16, 2)
    buffer.append(contentsOf: "data".utf8)
    word(pcmCount)
  }

  public static func wav(_ pcm: Data) -> Data {
    var file = Data(capacity: 44 + pcm.count)
    appendWAVHeader(pcmCount: pcm.count, to: &file)
    file.append(pcm)
    return file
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
    _ route: Route, model: String, base: String, language: String, pcm: Data
  ) throws -> URLRequest {
    try recording(route, model: model, base: base, languages: language.isEmpty ? [] : [language], pcm: pcm)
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

  static func recording(
    _ route: Route, model: String, base: String, languages: [String], pcm: Data,
    encode: ((Data) -> EncodedAudio?)? = nil
  ) throws -> URLRequest {
    let id = try route.resolve(model)
    guard !route.isLocal else { throw Problem("Apple speech runs on this device.") }
    switch route {
    case .apple: throw Problem("Apple speech runs on this device.")
    case .live, .openAILive, .deepgramLive, .xaiLive: throw Problem("Live requires a WebSocket.")
    case .batch:
      // Build JSON directly around base64 WAV bytes to avoid double-copying multi-MB strings.
      let base64 = wav(pcm).base64EncodedData()
      let modelData = try JSONSerialization.data(withJSONObject: [id])
      let modelJSON = modelData.dropFirst().dropLast()
      var suffix = Data()
      if !languages.isEmpty {
        let configData = try JSONSerialization.data(
          withJSONObject: ["transcription_config": ["language_codes": languages]])
        suffix.append(contentsOf: #","generation_config":"#.utf8)
        suffix.append(configData)
      }
      suffix.append(contentsOf: "}".utf8)
      let prefix = Data(#"{"input":[{"type":"audio","mime_type":"audio/wav","data":""#.utf8)
      let middle = Data(#""}],"model":"#.utf8)
      let storeFlag = Data(#","store":false"#.utf8)
      var body = Data(
        capacity: prefix.count + base64.count + middle.count + modelJSON.count + storeFlag.count
          + suffix.count)
      body.append(prefix)
      body.append(base64)
      body.append(middle)
      body.append(modelJSON)
      body.append(storeFlag)
      body.append(suffix)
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
      var request = URLRequest(
        url: URL(string: "https://api.deepgram.com/v1/listen")!.appending(queryItems: items))
      request.httpMethod = "POST"
      request.httpBody = wav(pcm)
      request.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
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
        let encoder = encode ?? AudioEncoder.compressedForOpenAI
        if let candidate = encoder(pcm), candidate.data.count < 44 + pcm.count {
          compressed = candidate
        } else {
          compressed = nil
        }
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
      let tail = "\r\n--\(boundary)--\r\n"
      var body = Data(capacity: 512 + audioSize + tail.utf8.count)
      func field(_ name: String, _ value: String) {
        body.append(contentsOf:
          "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n"
            .utf8)
      }
      field("model", id)
      if languages.count == 1 {
        field("language", String(languages[0].prefix(while: { $0 != "-" })))
      } else if route == .openAIBatch && id == "gpt-transcribe" {
        for hint in languageHints(languages) { field("languages[]", hint) }
      }
      body.append(contentsOf:
        "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\nContent-Type: \(mimeType)\r\n\r\n"
          .utf8)
      if let compressed {
        body.append(compressed.data)
      } else {
        appendWAVHeader(pcmCount: pcm.count, to: &body)
        body.append(pcm)
      }
      body.append(contentsOf: tail.utf8)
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
