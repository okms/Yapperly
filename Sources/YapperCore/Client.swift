import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

private final class DirectOnly: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
  ) async -> URLRequest? { nil }
}

public enum Client {
  static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 120
    return URLSession(configuration: config, delegate: DirectOnly(), delegateQueue: nil)
  }()

  static func authorize(_ request: URLRequest, key: String, google: Bool, deepgram: Bool = false)
    throws -> URLRequest
  {
    let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, !value.contains(where: { $0.isWhitespace }) else {
      throw Problem("Enter an API key in Settings.")
    }
    var copy = request
    copy.setValue(
      google ? value : (deepgram ? "Token " : "Bearer ") + value,
      forHTTPHeaderField: google ? "x-goog-api-key" : "Authorization")
    return copy
  }

  static func send(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw Problem("Invalid provider response.")
    }
    switch http.statusCode {
    case 200..<300: return data
    case 401, 403: throw Problem("Access denied. Check your key and model permissions.")
    case 429: throw Problem("Provider quota or rate limit reached.")
    default:
      throw Problem("Provider returned HTTP \(http.statusCode). Check the model and API endpoint.")
    }
  }

  public static func batch(
    _ options: Options, key: String, pcm: Data, context: CursorContext? = nil, check: Bool = false,
    smart: Bool = true
  ) async throws -> String {
    try await batch(
      options, key: key, pcm: pcm, context: context, check: check, smart: smart
    ) { request in
      try await send(request)
    }
  }

  static func batch(
    _ options: Options, key: String, pcm: Data, context: CursorContext? = nil, check: Bool = false,
    smart: Bool = true,
    send response: @Sendable (URLRequest) async throws -> Data
  ) async throws -> String {
    let activeContext = (!check && options.cursorContext) ? context : nil
    let request = try Wire.recording(
      options.route, model: options.model, base: options.base, languages: options.languageChoices,
      pcm: pcm, context: activeContext, includeBuiltIn: !check, smart: smart)
    let data = try await response(
      authorize(
        request, key: key, google: options.route == .batch,
        deepgram: options.route == .deepgramBatch))
    if check {
      try Wire.validateConnection(data, route: options.route)
      return ""
    }
    return try Wire.recordingTranscript(data, route: options.route)
  }

  public static func polish(
    _ text: String, options: Options, key: String, context: CursorContext? = nil
  ) async throws -> String {
    let request = try authorize(
      options.cleanupRequest(text, context: context), key: key, google: false)
    return try Options.cleaned(await send(request))
  }
}
