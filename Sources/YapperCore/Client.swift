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
    case 429:
      throw throttle(data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
    default:
      throw Problem("Provider returned HTTP \(http.statusCode). Check the model and API endpoint.")
    }
  }

  // Keep provider response bodies private. Only classify documented error fields.
  static func throttle(_ data: Data, retryAfter: String?, now: Date = Date()) -> Problem {
    let body = try? JSONSerialization.jsonObject(with: data) as? Wire.Object
    let error = body?["error"] as? Wire.Object
    let details = error?["details"] as? [Wire.Object] ?? []
    let violations = details.flatMap { $0["violations"] as? [Wire.Object] ?? [] }
    if error?["code"] as? String == "insufficient_quota"
      || error?["type"] as? String == "insufficient_quota"
      || violations.contains(where: {
        ($0["quotaId"] as? String)?.localizedCaseInsensitiveContains("PerDay") == true
      })
    {
      return Problem("Provider quota exhausted. Check your plan or wait for a reset.",
                     reason: .quotaExhausted)
    }
    var delay: Int?
    if let value = retryAfter?.trimmingCharacters(in: .whitespacesAndNewlines) {
      if let seconds = Int(value), seconds >= 0 {
        delay = seconds
      } else {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = format.date(from: value) {
          delay = max(0, Int(ceil(date.timeIntervalSince(now))))
        }
      }
    }
    if delay == nil {
      for detail in details {
        if let hint = detail["retryDelay"] as? String, hint.last == "s",
          let seconds = Double(hint.dropLast()), (0...86400).contains(seconds)
        {
          delay = Int(ceil(seconds))
          break
        }
      }
    }
    return Problem("Provider rate or quota limit reached. Try later or check your plan.",
                   reason: .rateLimited(retryAfter: delay))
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
      pcm: pcm, context: activeContext, smart: smart,
      vocabulary: options.vocabularyHints, prompt: options.speechPrompt)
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
    _ text: String, options: Options, key: String, context: CursorContext? = nil,
    app: AppContext? = nil
  ) async throws -> String {
    let request = try authorize(
      options.cleanupRequest(text, context: context, app: app), key: key, google: false)
    return try Options.cleaned(await send(request))
  }

  public static func translate(
    _ text: String, to target: TranslationTarget? = nil, options: Options, key: String
  ) async throws -> String {
    try await translate(text, to: target, options: options, key: key) { request in
      try await send(request)
    }
  }

  static func translate(
    _ text: String, to target: TranslationTarget? = nil, options: Options, key: String,
    send response: @Sendable (URLRequest) async throws -> Data
  ) async throws -> String {
    let translation: URLRequest
    if let target {
      translation = try options.translationRequest(text, to: target)
    } else {
      translation = try options.translationRequest(text)
    }
    let request = try authorize(translation, key: key, google: false)
    return try Options.cleaned(await response(request)).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
