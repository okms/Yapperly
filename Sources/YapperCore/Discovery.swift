import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

enum ModelDiscovery {
  static func request(_ options: Options, key: String) throws -> URLRequest {
    let url: URL
    let auth: Auth
    switch options.route {
    case .apple: throw Problem("On-device speech does not use a model catalog.")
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

  static func googleNextPage(_ object: [String: Any]) -> String? {
    object["nextPageToken"] as? String
  }

  static func googleNextPage(_ data: Data) throws -> String? {
    googleNextPage(try jsonObject(data))
  }

  static func google(_ object: [String: Any], live: Bool) throws -> [String] {
    guard let models = object["models"] as? [[String: Any]] else {
      throw Problem("Google returned an invalid model catalog.")
    }
    return sortedUnique(
      models.compactMap { model in
        guard let resource = model["name"] as? String else { return nil }
        let id = resource.hasPrefix("models/") ? String(resource.dropFirst(7)) : resource
        let value = id.lowercased()
        let methods = (model["supportedGenerationMethods"] as? [String] ?? []).map {
          $0.lowercased()
        }
        if live && methods.contains("bidigeneratecontent") { return id }
        if !live && methods.contains(where: { $0.contains("interaction") }) { return id }
        // Google may omit Interactions even for its dedicated transcription models.
        return value.contains("transcrib") && value.contains("live") == live ? id : nil
      })
  }

  static func google(_ data: Data, live: Bool) throws -> [String] {
    try google(try jsonObject(data), live: live)
  }

  static func openAI(_ object: [String: Any], live: Bool) throws -> [String] {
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

  static func openAI(_ data: Data, live: Bool) throws -> [String] {
    try openAI(try jsonObject(data), live: live)
  }

  static func xAI(_ object: [String: Any]) throws -> [String] {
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

  static func xAI(_ data: Data) throws -> [String] {
    try xAI(try jsonObject(data))
  }

  static func deepgram(_ object: [String: Any], live: Bool) throws -> [String] {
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

  static func deepgram(_ data: Data, live: Bool) throws -> [String] {
    try deepgram(try jsonObject(data), live: live)
  }

  static func compatible(_ object: [String: Any]) throws -> [String] {
    guard let data = object["data"] as? [[String: Any]] else {
      throw Problem("Provider returned an invalid model catalog.")
    }
    return sortedUnique(data.compactMap { $0["id"] as? String })
  }

  static func compatible(_ data: Data) throws -> [String] {
    try compatible(try jsonObject(data))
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

public enum CatalogView: String, CaseIterable, Sendable {
  case recommended = "Recommended"
  case compatible = "Compatible"
  case all = "All models"
}

public struct SpeechCatalog: Sendable {
  public let route: Route
  public let all: [String]
  public let compatible: [String]
  private let compatibleSet: Set<String>

  public init(route: Route) { self.init(route: route, all: [], compatible: []) }
  fileprivate init(route: Route, all: [String], compatible: [String]) {
    self.route = route
    self.all = ModelDiscovery.sortedUnique(all)
    let uniqueCompatible = ModelDiscovery.sortedUnique(compatible)
    self.compatible = uniqueCompatible
    self.compatibleSet = Set(uniqueCompatible)
  }

  public func matches(_ view: CatalogView, query: String) -> [String] {
    let ids: [String] =
      switch view {
      case .recommended:
        route == .live ? [route.defaultModel, "gemini-3.5-transcribe-live"] : [route.defaultModel]
      case .compatible: compatible
      case .all: all
      }
    return query.isEmpty ? ids : ids.filter { $0.localizedCaseInsensitiveContains(query) }
  }

  public func warning(_ id: String) -> String? {
    do { _ = try route.resolve(id) } catch { return error.localizedDescription }
    if matches(.recommended, query: "").contains(id) { return nil }
    if !compatibleSet.contains(id) {
      return "No matching transcription capability listed for this mode."
    }
    if route == .live && !id.lowercased().contains("transcrib") {
      return "Supports Live sessions. Dedicated transcription may require a different model."
    }
    if route == .deepgramLive && id.lowercased().hasPrefix("flux") {
      return "Flux requires Deepgram Listen v2. Yapperly uses Listen v1."
    }
    return nil
  }
}

extension ModelDiscovery {
  static func catalog(_ object: [String: Any], route: Route) throws -> SpeechCatalog {
    let all: [String]
    let candidates: [String]
    switch route {
    case .apple: throw Problem("On-device speech does not use a model catalog.")
    case .live, .batch:
      candidates = try google(object, live: route.isLive)
      let entries = object["models"] as? [Wire.Object] ?? []
      all = entries.compactMap { entry in
        guard let name = entry["name"] as? String else { return nil }
        return name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
      }
    case .deepgramLive, .deepgramBatch:
      candidates = try deepgram(object, live: route.isLive)
      all = ["stt", "tts"].flatMap { kind in
        (object[kind] as? [Wire.Object] ?? []).compactMap {
          $0["canonical_name"] as? String ?? $0["name"] as? String
        }
      }
    case .xaiLive, .xaiBatch:
      all = try compatible(object)
      candidates = try xAI(object)
    case .openAILive, .openAIBatch, .compatible:
      all = try compatible(object)
      candidates = try openAI(object, live: route.isLive)
    }
    return SpeechCatalog(route: route, all: all, compatible: candidates)
  }

  static func catalog(_ data: Data, route: Route) throws -> SpeechCatalog {
    try catalog(try jsonObject(data), route: route)
  }
}

extension Client {
  public static func catalog(_ options: Options, key: String) async throws -> SpeechCatalog {
    try await catalog(options, key: key, fetch: { try await send($0) })
  }

  static func catalog(
    _ options: Options, key: String, fetch: @Sendable (URLRequest) async throws -> Data
  ) async throws -> SpeechCatalog {
    let route = options.route
    var request = try ModelDiscovery.request(options, key: key)
    var ids: [String] = []
    var candidates: [String] = []
    var tokens = Set<String>()
    while true {
      try Task.checkCancellation()
      let data = try await fetch(request)
      let object = try ModelDiscovery.jsonObject(data)
      let page = try ModelDiscovery.catalog(object, route: route)
      ids += page.all
      candidates += page.compatible
      guard route == .live || route == .batch, let next = ModelDiscovery.googleNextPage(object),
        !next.isEmpty
      else { break }
      guard tokens.insert(next).inserted, tokens.count < 100 else {
        throw Problem("Couldn’t retrieve the complete catalog. Try again.")
      }
      request.url = ModelDiscovery.googleURL(pageToken: next)
    }
    return SpeechCatalog(route: route, all: ids, compatible: candidates)
  }

  public static func models(_ options: Options, key: String) async throws -> [String] {
    try await catalog(options, key: key).compatible
  }
}

/// Models a text provider reports for cleanup and translation.
/// `all` is exactly what the provider returned. `suggested` leaves out models that are
/// plainly for speech, images, embeddings or live audio, and is a hint, not a guarantee.
public struct TextCatalog: Sendable, Equatable {
  public let all: [String]
  public let suggested: [String]

  public init(all: [String], suggested: [String]) {
    self.all = ModelDiscovery.sortedUnique(all)
    self.suggested = ModelDiscovery.sortedUnique(suggested)
  }

  /// What a picker shows first. Never empty when the provider returned anything.
  public var preferred: [String] { suggested.isEmpty ? all : suggested }

  /// Whether toggling "Show all models" reveals additional provider IDs.
  public var hasExtraModels: Bool { preferred.count != all.count }

  /// Whether the trimmed model ID appears anywhere in the provider's catalog.
  public func containsModel(_ model: String) -> Bool {
    all.contains(model.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Picker choices for the active view, keeping a saved non-empty model ID selectable.
  public func choices(current: String, showAll: Bool) -> [String] {
    var list = showAll ? all : preferred
    if !current.isEmpty, !list.contains(current) { list.insert(current, at: 0) }
    return list
  }
}

extension Options {
  /// Identifies the text provider and endpoint a fetched `TextCatalog` belongs to.
  public var textCatalogSource: String {
    "\(editor.rawValue)|\(editor == .compatible ? base : "")"
  }
}

extension ModelDiscovery {
  static func textRequest(_ options: Options, key: String) throws -> URLRequest {
    switch options.editor {
    case .google:
      return try Client.authorize(URLRequest(url: googleURL()), key: key, google: true)
    case .compatible:
      var request = URLRequest(url: try Wire.endpoint(options.base).appending(path: "models"))
      request.httpMethod = "GET"
      return try Client.authorize(request, key: key, google: false)
    }
  }

  private static let notChat = [
    "embed", "whisper", "transcrib", "tts", "speech", "dall-e", "image", "imagen", "veo", "moderation",
    "realtime", "audio", "live", "aqa", "rerank", "robotics",
  ]

  static func textCatalog(_ object: [String: Any], editor: Editor) throws -> TextCatalog {
    switch editor {
    case .google:
      guard let models = object["models"] as? [[String: Any]] else {
        throw Problem("Google returned an invalid model catalog.")
      }
      var all: [String] = []
      var suggested: [String] = []
      for model in models {
        guard let resource = model["name"] as? String else { continue }
        let id = resource.hasPrefix("models/") ? String(resource.dropFirst(7)) : resource
        all.append(id)
        let methods = (model["supportedGenerationMethods"] as? [String] ?? []).map { $0.lowercased() }
        let value = id.lowercased()
        if methods.contains("generatecontent"), !notChat.contains(where: value.contains) {
          suggested.append(id)
        }
      }
      return TextCatalog(all: all, suggested: suggested)
    case .compatible:
      let all = try compatible(object)
      return TextCatalog(
        all: all, suggested: all.filter { id in !notChat.contains(where: id.lowercased().contains) })
    }
  }
}

extension Client {
  public static func textCatalog(_ options: Options, key: String) async throws -> TextCatalog {
    try await textCatalog(options, key: key, fetch: { try await send($0) })
  }

  static func textCatalog(
    _ options: Options, key: String, fetch: @Sendable (URLRequest) async throws -> Data
  ) async throws -> TextCatalog {
    var request = try ModelDiscovery.textRequest(options, key: key)
    var all: [String] = []
    var suggested: [String] = []
    var tokens = Set<String>()
    while true {
      try Task.checkCancellation()
      let object = try ModelDiscovery.jsonObject(try await fetch(request))
      let page = try ModelDiscovery.textCatalog(object, editor: options.editor)
      all += page.all
      suggested += page.suggested
      guard options.editor == .google, let next = ModelDiscovery.googleNextPage(object), !next.isEmpty
      else { break }
      guard tokens.insert(next).inserted, tokens.count < 100 else {
        throw Problem("Couldn’t retrieve the complete catalog. Try again.")
      }
      request.url = ModelDiscovery.googleURL(pageToken: next)
    }
    return TextCatalog(all: all, suggested: suggested)
  }
}
