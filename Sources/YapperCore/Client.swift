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

private struct UncheckedSendable<T>: @unchecked Sendable {
  let value: T
}

struct TextStreamResponse: @unchecked Sendable {
  let statusCode: Int
  let contentType: String?
  let retryAfter: String?
  let chunks: AsyncThrowingStream<Data, Error>
  let cancel: @Sendable () -> Void

  init(
    statusCode: Int,
    contentType: String? = nil,
    retryAfter: String? = nil,
    chunks: AsyncThrowingStream<Data, Error>,
    cancel: @escaping @Sendable () -> Void = {}
  ) {
    self.statusCode = statusCode
    self.contentType = contentType
    self.retryAfter = retryAfter
    self.chunks = chunks
    self.cancel = cancel
  }
}

private enum TimeoutOutcome<T>: @unchecked Sendable {
  case success(T)
  case failure(Error)

  func get() throws -> T {
    switch self {
    case .success(let value): return value
    case .failure(let error): throw error
    }
  }
}

private final class TimeoutRaceBox<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var waiter: CheckedContinuation<TimeoutOutcome<T>, Never>?
  private var completed: TimeoutOutcome<T>?

  func wait() async -> TimeoutOutcome<T> {
    await withCheckedContinuation { continuation in
      lock.lock()
      if let completed {
        lock.unlock()
        continuation.resume(returning: completed)
      } else {
        waiter = continuation
        lock.unlock()
      }
    }
  }

  func complete(_ outcome: TimeoutOutcome<T>) {
    lock.lock()
    guard completed == nil else {
      lock.unlock()
      return
    }
    completed = outcome
    let continuation = waiter
    waiter = nil
    lock.unlock()
    continuation?.resume(returning: outcome)
  }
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
    try await sendWithRetry(request) { input in
      try await Client.session.data(for: input)
    }
  }

  static func sendWithRetry(
    _ request: URLRequest,
    retryDelay: Duration = .milliseconds(150),
    send attempt: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)
  ) async throws -> Data {
    var retried = false
    while true {
      do {
        let (data, response) = try await attempt(request)
        guard let http = response as? HTTPURLResponse else {
          throw Problem("Invalid provider response.")
        }
        if isTransientStatus(http.statusCode), !retried, !Task.isCancelled {
          retried = true
          try await retrySleep(retryDelay)
          continue
        }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw Problem("Access denied. Check your key and model permissions.")
        case 429:
          throw throttle(data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
        default:
          throw Problem("Provider returned HTTP \(http.statusCode). Check the model and API endpoint.")
        }
      } catch {
        if !retried, !Task.isCancelled, isTransientNetworkError(error) {
          retried = true
          try await retrySleep(retryDelay)
          continue
        }
        throw error
      }
    }
  }

  private static func isTransientStatus(_ status: Int) -> Bool {
    status == 502 || status == 503 || status == 504
  }

  static func isTransientNetworkError(_ error: Error) -> Bool {
    if error is CancellationError { return false }
    if let urlError = error as? URLError {
      return isTransientURLErrorCode(urlError.code)
    }
    let nsError = error as NSError
    guard nsError.domain == NSURLErrorDomain else { return false }
    return isTransientURLErrorCode(URLError.Code(rawValue: nsError.code))
  }

  private static func isTransientURLErrorCode(_ code: URLError.Code) -> Bool {
    switch code {
    case .networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed:
      return true
    default:
      return false
    }
  }

  private static func retrySleep(_ delay: Duration) async throws {
    if Task.isCancelled { throw CancellationError() }
    try await Task.sleep(for: delay)
    if Task.isCancelled { throw CancellationError() }
  }

  static func withSoftTimeout<T: Sendable>(
    _ timeout: Duration?,
    operation: @escaping @Sendable () async throws -> T
  ) async throws -> T {
    guard let timeout else { return try await operation() }
    let box = TimeoutRaceBox<T>()
    let work = Task {
      do {
        let value = try await operation()
        box.complete(.success(value))
      } catch {
        box.complete(.failure(error))
      }
    }
    let timer = Task {
      do {
        try await Task.sleep(for: timeout)
        box.complete(.failure(Problem("Text edit timed out.", reason: .finalTimeout)))
        work.cancel()
      } catch {}
    }
    let outcome = await withTaskCancellationHandler {
      await box.wait()
    } onCancel: {
      work.cancel()
      timer.cancel()
      box.complete(.failure(CancellationError()))
    }
    work.cancel()
    timer.cancel()
    return try outcome.get()
  }

  public static func preconnect(to url: URL) {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.scheme?.lowercased() == "https",
      let host = components.host, !host.isEmpty
    else { return }
    components.user = nil
    components.password = nil
    components.query = nil
    components.fragment = nil
    guard let safe = components.url else { return }
    Task.detached(priority: .utility) {
      var request = URLRequest(url: safe)
      request.httpMethod = "HEAD"
      request.timeoutInterval = 4
      _ = try? await Client.session.data(for: request)
    }
  }

  static func speechPreconnectURL(_ options: Options) -> URL? {
    switch options.route {
    case .apple:
      return nil
    case .live, .batch:
      return URL(string: "https://generativelanguage.googleapis.com")
    case .openAILive, .openAIBatch:
      return URL(string: "https://api.openai.com")
    case .xaiLive, .xaiBatch:
      return URL(string: "https://api.x.ai")
    case .deepgramLive, .deepgramBatch:
      return URL(string: "https://api.deepgram.com")
    case .compatible:
      guard let base = try? Wire.endpoint(options.base) else { return nil }
      return origin(of: base)
    }
  }

  static func textPreconnectURL(_ options: Options) -> URL? {
    switch options.editor {
    case .google:
      return URL(string: "https://generativelanguage.googleapis.com")
    case .compatible:
      guard let base = try? Wire.endpoint(options.base) else { return nil }
      return origin(of: base)
    }
  }

  private static func origin(of url: URL) -> URL? {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.path = ""
    components?.query = nil
    components?.fragment = nil
    components?.user = nil
    components?.password = nil
    return components?.url
  }

  public static func preconnectSpeech(_ options: Options) {
    guard let url = speechPreconnectURL(options) else { return }
    preconnect(to: url)
  }

  public static func preconnectText(_ options: Options) {
    guard let url = textPreconnectURL(options) else { return }
    preconnect(to: url)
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
    smart: Bool = true, preEncoded: EncodedAudio? = nil
  ) async throws -> String {
    try await batch(
      options, key: key, pcm: pcm, context: context, check: check, smart: smart,
      preEncoded: preEncoded
    ) { request in
      try await send(request)
    }
  }

  static func batch(
    _ options: Options, key: String, pcm: Data, context: CursorContext? = nil, check: Bool = false,
    smart: Bool = true, preEncoded: EncodedAudio? = nil,
    send response: @Sendable (URLRequest) async throws -> Data
  ) async throws -> String {
    let activeContext = (!check && options.cursorContext) ? context : nil
    let request = try Wire.recording(
      options.route, model: options.model, base: options.base, languages: options.languageChoices,
      pcm: pcm, context: activeContext, smart: smart,
      vocabulary: options.vocabularyHints, prompt: options.speechPrompt,
      preEncoded: preEncoded)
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

  static func networkTextResponse(_ request: URLRequest) async throws -> TextStreamResponse {
    #if !canImport(FoundationNetworking)
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw Problem("Invalid provider response.")
      }
      let boxedBytes = UncheckedSendable(value: bytes)
      let (chunks, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
      let producer = Task {
        do {
          var line = Data()
          line.reserveCapacity(256)
          for try await byte in boxedBytes.value {
            if Task.isCancelled { break }
            line.append(byte)
            if byte == 0x0A {
              continuation.yield(line)
              line.removeAll(keepingCapacity: true)
            }
          }
          if !Task.isCancelled, !line.isEmpty { continuation.yield(line) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in producer.cancel() }
      return TextStreamResponse(
        statusCode: http.statusCode,
        contentType: http.value(forHTTPHeaderField: "Content-Type"),
        retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
        chunks: chunks,
        cancel: {
          producer.cancel()
          continuation.finish()
        })
    #else
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw Problem("Invalid provider response.")
      }
      let chunks = AsyncThrowingStream<Data, Error> { continuation in
        if !data.isEmpty { continuation.yield(data) }
        continuation.finish()
      }
      return TextStreamResponse(
        statusCode: http.statusCode,
        contentType: http.value(forHTTPHeaderField: "Content-Type"),
        retryAfter: http.value(forHTTPHeaderField: "Retry-After"),
        chunks: chunks)
    #endif
  }

  static func collectChunks(_ chunks: AsyncThrowingStream<Data, Error>) async throws -> Data {
    var data = Data()
    for try await chunk in chunks { data.append(chunk) }
    return data
  }

  static func consumeSSE(_ chunks: AsyncThrowingStream<Data, Error>) async throws -> String {
    var accumulator = SSETextAccumulator()
    for try await chunk in chunks {
      accumulator.ingestBytes(chunk)
      if accumulator.isDone { break }
    }
    accumulator.ingestBytes(Data([0x0A]))
    return try accumulator.result()
  }

  static func consumeFlexible(
    _ chunks: AsyncThrowingStream<Data, Error>, contentType: String?
  ) async throws -> String {
    let type = contentType?.lowercased() ?? ""
    if type.contains("application/json") {
      let data = try await collectChunks(chunks)
      return try Options.cleanedStreamOrJSON(data, contentType: contentType)
    }
    if type.contains("text/event-stream") {
      return try await consumeSSE(chunks)
    }
    let marker = Data("data:".utf8)
    var mode = 0  // 0 undecided, 1 SSE, 2 JSON
    var buffered = Data()
    var accumulator = SSETextAccumulator()
    chunkLoop: for try await chunk in chunks {
      switch mode {
      case 0:
        buffered.append(chunk)
        let trimmed = Array(
          buffered.drop(while: {
            $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D
          }))
        if trimmed.count >= marker.count {
          let matches = trimmed[0..<marker.count].elementsEqual(marker)
          mode = matches ? 1 : 2
          if mode == 1 {
            accumulator.ingestBytes(buffered)
            buffered.removeAll(keepingCapacity: false)
            if accumulator.isDone { break chunkLoop }
          }
        } else if !trimmed.isEmpty && !marker.prefix(trimmed.count).elementsEqual(trimmed) {
          mode = 2
        }
      case 1:
        accumulator.ingestBytes(chunk)
        if accumulator.isDone { break chunkLoop }
      default:
        buffered.append(chunk)
      }
    }
    if mode == 1 {
      accumulator.ingestBytes(Data([0x0A]))
      return try accumulator.result()
    }
    return try Options.cleanedStreamOrJSON(buffered, contentType: contentType)
  }

  static func streamingText(
    _ request: URLRequest,
    softTimeout: Duration? = nil,
    transport: @escaping @Sendable (URLRequest) async throws -> TextStreamResponse
  ) async throws -> String {
    let boxedRequest = UncheckedSendable(value: request)
    return try await withSoftTimeout(softTimeout) {
      let response = try await transport(boxedRequest.value)
      defer { response.cancel() }
      switch response.statusCode {
      case 200..<300:
        break
      case 401, 403:
        throw Problem("Access denied. Check your key and model permissions.")
      case 429:
        let data = try await Client.collectChunks(response.chunks)
        throw Client.throttle(data, retryAfter: response.retryAfter)
      default:
        throw Problem(
          "Provider returned HTTP \(response.statusCode). Check the model and API endpoint.")
      }
      return try await Client.consumeFlexible(
        response.chunks, contentType: response.contentType)
    }
  }

  public static func polish(
    _ text: String, options: Options, key: String, context: CursorContext? = nil,
    app: AppContext? = nil, stream: Bool = true, softTimeout: Duration? = nil
  ) async throws -> String {
    try await polishStreaming(
      text, options: options, key: key, context: context, app: app, stream: stream,
      softTimeout: softTimeout,
      transport: { request in
        try await Client.networkTextResponse(request)
      })
  }

  static func polishStreaming(
    _ text: String, options: Options, key: String, context: CursorContext? = nil,
    app: AppContext? = nil, stream: Bool = true, softTimeout: Duration? = nil,
    transport: @escaping @Sendable (URLRequest) async throws -> TextStreamResponse
  ) async throws -> String {
    let request = try authorize(
      options.cleanupRequest(text, context: context, app: app, stream: stream), key: key,
      google: false)
    return try await streamingText(request, softTimeout: softTimeout, transport: transport)
  }

  static func polish(
    _ text: String, options: Options, key: String, context: CursorContext? = nil,
    app: AppContext? = nil, stream: Bool = true, softTimeout: Duration? = nil,
    send response: @escaping @Sendable (URLRequest) async throws -> Data
  ) async throws -> String {
    let request = try authorize(
      options.cleanupRequest(text, context: context, app: app, stream: stream), key: key,
      google: false)
    let boxedRequest = UncheckedSendable(value: request)
    return try await withSoftTimeout(softTimeout) {
      let data = try await response(boxedRequest.value)
      return try Options.cleanedStreamOrJSON(data, contentType: nil)
    }
  }

  public static func translate(
    _ text: String, to target: TranslationTarget? = nil, options: Options, key: String,
    stream: Bool = true, softTimeout: Duration? = nil
  ) async throws -> String {
    try await translateStreaming(
      text, to: target, options: options, key: key, stream: stream, softTimeout: softTimeout,
      transport: { request in
        try await Client.networkTextResponse(request)
      })
  }

  static func translateStreaming(
    _ text: String, to target: TranslationTarget? = nil, options: Options, key: String,
    stream: Bool = true, softTimeout: Duration? = nil,
    transport: @escaping @Sendable (URLRequest) async throws -> TextStreamResponse
  ) async throws -> String {
    let translation: URLRequest
    if let target {
      translation = try options.translationRequest(text, to: target, stream: stream)
    } else {
      translation = try options.translationRequest(text, stream: stream)
    }
    let request = try authorize(translation, key: key, google: false)
    let result = try await streamingText(
      request, softTimeout: softTimeout, transport: transport)
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func translate(
    _ text: String, to target: TranslationTarget? = nil, options: Options, key: String,
    stream: Bool = true, softTimeout: Duration? = nil,
    send response: @escaping @Sendable (URLRequest) async throws -> Data
  ) async throws -> String {
    let translation: URLRequest
    if let target {
      translation = try options.translationRequest(text, to: target, stream: stream)
    } else {
      translation = try options.translationRequest(text, stream: stream)
    }
    let request = try authorize(translation, key: key, google: false)
    let boxedRequest = UncheckedSendable(value: request)
    let result = try await withSoftTimeout(softTimeout) {
      let data = try await response(boxedRequest.value)
      return try Options.cleanedStreamOrJSON(data, contentType: nil)
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
