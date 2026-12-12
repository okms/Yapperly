import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

enum ModelDiscovery {
  static func request(_ options: Options, key: String) throws -> URLRequest {
    let url: URL
    let auth: Auth
    switch options.route {
    case .live, .batch:
      url = googleURL()
      auth = .google
    case .openAILive, .openAIBatch:
      url = URL(string: "https://api.openai.com/v1/models")!
      auth = .bearer
    case .xaiLive, .xaiBatch:
      url = URL(string: "https://api.x.ai/v1/models")!
      auth = .bearer
    case .deepgramLive, .deepgramBatch:
      url = URL(string: "https://api.deepgram.com/v1/models")!
      auth = .none
    case .compatible:
      url = try Wire.endpoint(options.base).appending(path: "models")
      auth = .bearer
    }

    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    switch auth {
    case .google: return try Client.authorize(request, key: key, google: true)
    case .bearer: return try Client.authorize(request, key: key, google: false)
    case .none: return request
    }
  }

  static func googleURL(pageToken: String? = nil) -> URL {
    var components = URLComponents(
      string: "https://generativelanguage.googleapis.com/v1beta/models")!
    var items = [URLQueryItem(name: "pageSize", value: "1000")]
    if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
    components.queryItems = items
    return components.url!
  }

  static func googleNextPage(_ data: Data) throws -> String? {
    try jsonObject(data)["nextPageToken"] as? String
  }

  static func google(_ data: Data, live: Bool) throws -> [String] {
    let object = try jsonObject(data)
    guard let models = object["models"] as? [[String: Any]] else {
      throw Problem("Google returned an invalid model catalog.")
    }
    return sortedUnique(
      models.compactMap { model in
        guard let resource = model["name"] as? String else { return nil }
        let id = resource.hasPrefix("models/") ? String(resource.dropFirst(7)) : resource
        let value = id.lowercased()
        guard value.contains("transcrib") else { return nil }
        guard live ? value.contains("live") : !value.contains("live") else { return nil }
        if let methods = model["supportedGenerationMethods"] as? [String], methods.isEmpty {
          return nil
        }
        return id
      })
  }

  static func openAI(_ data: Data, live: Bool) throws -> [String] {
    let object = try jsonObject(data)
    guard let data = object["data"] as? [[String: Any]] else {
      throw Problem("Provider returned an invalid model catalog.")
    }
    return sortedUnique(
      data.compactMap { entry in
        guard let id = entry["id"] as? String else { return nil }
        let value = id.lowercased()
        let isSpeech = value.contains("transcrib") || value.contains("whisper")
        guard isSpeech else { return nil }
        if live {
          guard value != "gpt-transcribe" else { return nil }
          return
            (value.contains("live") || value == "gpt-realtime-whisper"
            || value == "whisper-1" || value.hasPrefix("gpt-4o-")) ? id : nil
        }
        return (value.contains("live") || value.contains("realtime")) ? nil : id
      })
  }

  static func xAI(_ data: Data) throws -> [String] {
    let object = try jsonObject(data)
    guard let data = object["data"] as? [[String: Any]] else {
      throw Problem("xAI returned an invalid model catalog.")
    }
    return sortedUnique(
      data.compactMap { entry in
        guard let id = entry["id"] as? String, id.lowercased().contains("transcrib") else {
          return nil
        }
        return id
      })
  }

  static func deepgram(_ data: Data, live: Bool) throws -> [String] {
    let object = try jsonObject(data)
    guard let models = object["stt"] as? [[String: Any]] else {
      throw Problem("Deepgram returned an invalid speech model catalog.")
    }
    return sortedUnique(
      models.compactMap { model in
        let supported = (model[live ? "streaming" : "batch"] as? Bool) ?? false
        guard supported else { return nil }
        return model["canonical_name"] as? String ?? model["name"] as? String
      })
  }

  static func compatible(_ data: Data) throws -> [String] {
    let object = try jsonObject(data)
    guard let data = object["data"] as? [[String: Any]] else {
      throw Problem("Provider returned an invalid model catalog.")
    }
    return sortedUnique(data.compactMap { $0["id"] as? String })
  }

  static func jsonObject(_ data: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw Problem("Provider returned an invalid model catalog.")
    }
    return object
  }

  static func sortedUnique(_ models: [String]) -> [String] {
    Array(Set(models)).sorted()
  }

  private enum Auth { case google, bearer, none }
}

extension Client {
  /// Lists speech models for the selected route. The xAI voice API publishes one fixed
  /// transcription model outside its general model catalog. Deepgram's public model catalog
  /// needs no key and reports streaming and batch support. Model fields remain editable if a
  /// provider omits a speech model from its catalog.
  public static func models(_ options: Options, key: String) async throws -> [String] {
    switch options.route {
    case .xaiLive, .xaiBatch:
      let data = try await send(ModelDiscovery.request(options, key: key))
      let discovered = try ModelDiscovery.xAI(data)
      // The general catalog can omit voice models; use xAI's documented STT ID then.
      return discovered.isEmpty ? ["grok-voice-transcribe-2.0"] : discovered
    case .live, .batch:
      let live = options.route == .live
      var result: [String] = []
      var token: String?
      for _ in 0..<20 {
        let url = ModelDiscovery.googleURL(pageToken: token)
        let request = try authorize(URLRequest(url: url), key: key, google: true)
        let data = try await send(request)
        result += try ModelDiscovery.google(data, live: live)
        guard let next = try ModelDiscovery.googleNextPage(data), !next.isEmpty else { break }
        token = next
      }
      return ModelDiscovery.sortedUnique(result)
    case .openAILive, .openAIBatch:
      let data = try await send(ModelDiscovery.request(options, key: key))
      return try ModelDiscovery.openAI(data, live: options.route == .openAILive)
    case .deepgramLive:
      let data = try await send(ModelDiscovery.request(options, key: key))
      return try ModelDiscovery.deepgram(data, live: true)
    case .deepgramBatch:
      let data = try await send(ModelDiscovery.request(options, key: key))
      return try ModelDiscovery.deepgram(data, live: false)
    case .compatible:
      let data = try await send(ModelDiscovery.request(options, key: key))
      return try ModelDiscovery.compatible(data)
    }
  }
}
