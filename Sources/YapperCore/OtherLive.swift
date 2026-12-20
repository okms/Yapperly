import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

protocol OtherChannel: Sendable {
  func send(_ message: URLSessionWebSocketTask.Message) async throws
  func receive() async throws -> URLSessionWebSocketTask.Message
  func ping() async throws
  var closeCode: URLSessionWebSocketTask.CloseCode { get }
  func close()
}

private final class OtherSocket: OtherChannel {
  let task: URLSessionWebSocketTask
  var closeCode: URLSessionWebSocketTask.CloseCode { task.closeCode }
  init(_ task: URLSessionWebSocketTask) {
    self.task = task
    task.resume()
  }
  func send(_ message: URLSessionWebSocketTask.Message) async throws {
    try await task.send(message)
  }
  func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
  func ping() async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      task.sendPing { error in
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
      }
    }
  }
  func close() { task.cancel(with: .normalClosure, reason: nil) }
  deinit { close() }
}

private final class OtherDeadline: @unchecked Sendable {
  private let lock = NSLock()
  private var didExpire = false
  var expired: Bool {
    lock.lock()
    defer { lock.unlock() }
    return didExpire
  }
  func expire() {
    lock.lock()
    didExpire = true
    lock.unlock()
  }
}

enum OtherProviderEvent: Equatable {
  case ready
  case partial(String, Bool)
  case finalized(String)
  case complete(String)
  case ignored
}

/// Live transcription for xAI and Deepgram. PCM arrives as signed 16-bit little-endian mono at 16 kHz.
actor OtherLive: LiveTransport {
  enum Provider { case xai, deepgram }
  private let key: String
  private var injectedChannel: (any OtherChannel)?
  private var provider: Provider?
  private var socket: (any OtherChannel)?
  private var reader: Task<Void, Never>?
  private var transcript = Transcript()
  private var committed = ""
  private var draft = ""
  private var failure: Error?
  private var onUpdate: @Sendable (Transcript) -> Void = { _ in }
  private var active = false
  private var finishing = false
  private var terminal = false
  private var finishWaiter: CheckedContinuation<String, Error>?
  private var finishTimeout: Task<Void, Never>?

  init(key: String) throws {
    guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !key.contains(where: { $0.isWhitespace })
    else { throw Problem("Enter a provider API key in Settings.") }
    self.key = key
  }

  init(channel: any OtherChannel) {
    self.key = "test-key"
    self.injectedChannel = channel
  }

  func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void = { _ in })
    async throws
  {
    try await open(options, context: nil, update: update)
  }

  func open(
    _ options: Options, context: CursorContext?,
    update: @escaping @Sendable (Transcript) -> Void = { _ in }
  ) async throws {
    guard socket == nil else { throw Problem("Create a new Live session.") }
    let model = try options.route.resolve(options.model)
    let selected: Provider
    switch options.route {
    case .xaiLive: selected = .xai
    case .deepgramLive: selected = .deepgram
    default: throw Problem("Select xAI or Deepgram Live.")
    }
    let connection: any OtherChannel
    if let injected = injectedChannel {
      injectedChannel = nil
      connection = injected
    } else {
      let activeContext = options.cursorContext ? context : nil
      let request = try Self.request(
        provider: selected, key: key, model: model, languages: options.languageChoices,
        context: activeContext, vocabulary: options.vocabularyHints)
      let task = Client.session.webSocketTask(with: request)
      connection = OtherSocket(task)
    }
    self.socket = connection
    self.provider = selected
    self.onUpdate = update
    do {
      if selected == .deepgram {
        try await Self.awaitDeepgramHandshake(connection)
      } else {
        try await Self.awaitXAIReady(connection)
      }
    } catch {
      connection.close()
      socket = nil
      throw error
    }
    active = true
    reader = Task { [weak self, connection] in
      do {
        while !Task.isCancelled {
          let message = try await connection.receive()
          let event = try Self.event(message, provider: selected)
          await self?.accept(event)
        }
      } catch {
        await self?.receiveFailed(error, closeCode: connection.closeCode)
      }
    }
  }

  func write(_ pcm: Data) async throws {
    if let failure { throw failure }
    guard active, let socket else { throw Problem("Live connection unavailable.") }
    try await socket.send(.data(pcm))
  }

  func finish() async throws -> String {
    guard active, let socket, let provider else { throw Problem("Live connection unavailable.") }
    if let failure { throw failure }
    finishing = true
    active = false
    switch provider {
    case .xai:
      try await socket.send(.string(#"{"type":"audio.done"}"#))
    case .deepgram:
      try await socket.send(.string(#"{"type":"Finalize"}"#))
      try await socket.send(.string(#"{"type":"CloseStream"}"#))
    }
    if let immediate = finishOutcome() { return try immediate.get() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if let immediate = finishOutcome() {
          continuation.resume(with: immediate)
          return
        }
        finishWaiter = continuation
        finishTimeout = Task { [weak self] in
          do { try await Task.sleep(for: .seconds(8)) } catch { return }
          await self?.expireFinish()
        }
      }
    } onCancel: {
      Task { await self.resolveFinish(.failure(CancellationError())) }
    }
  }

  func close() async {
    active = false
    finishing = false
    resolveFinish(.failure(CancellationError()))
    reader?.cancel()
    reader = nil
    socket?.close()
    socket = nil
  }

  private func finishOutcome() -> Result<String, Error>? {
    if let failure { return .failure(failure) }
    if terminal {
      guard !transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .failure(Problem("The provider returned no transcription.", reason: .noSpeech))
      }
      return .success(transcript.text)
    }
    return nil
  }

  private func expireFinish() {
    socket?.close()
    resolveFinish(
      .failure(Problem("The provider did not finish the transcription in time.", reason: .finalTimeout)))
  }

  private func resolveFinish(_ result: Result<String, Error>) {
    finishTimeout?.cancel()
    finishTimeout = nil
    guard let waiter = finishWaiter else { return }
    finishWaiter = nil
    waiter.resume(with: result)
  }

  private func accept(_ event: OtherProviderEvent) {
    guard active || finishing else { return }
    switch event {
    case .ready:
      if finishing && provider == .deepgram {
        terminal = true
        if let outcome = finishOutcome() { resolveFinish(outcome) }
      }
    case .ignored:
      return
    case .partial(let text, let isFinal):
      if isFinal {
        committed = Self.join(committed, text)
        draft = ""
      } else {
        draft = text
      }
      publish()
    case .finalized(let text):
      if !text.isEmpty { committed = Self.join(committed, text) }
      draft = ""
      publish()
      if finishing {
        terminal = true
        if let outcome = finishOutcome() { resolveFinish(outcome) }
      }
    case .complete(let text):
      if !text.isEmpty { committed = text }
      draft = ""
      publish()
      terminal = true
      if finishing, let outcome = finishOutcome() { resolveFinish(outcome) }
    }
  }

  private func publish() {
    transcript = Transcript()
    transcript.accept(.final(committed))
    if !draft.isEmpty { transcript.accept(.draft(draft)) }
    onUpdate(transcript)
  }

  private func receiveFailed(_ error: Error, closeCode: URLSessionWebSocketTask.CloseCode) {
    if finishing && provider == .deepgram && closeCode == .normalClosure {
      terminal = true
      if let outcome = finishOutcome() { resolveFinish(outcome) }
    } else if !terminal && !(error is CancellationError) {
      failure = error
      if finishing { resolveFinish(.failure(error)) }
    }
  }

  private static func join(_ first: String, _ next: String) -> String {
    guard !first.isEmpty else { return next }
    guard !next.isEmpty else { return first }
    return first + (first.last?.isWhitespace == true ? "" : " ") + next
  }

  private static func awaitDeepgramHandshake(_ socket: any OtherChannel) async throws {
    let deadline = OtherDeadline()
    let timer = Task {
      try? await Task.sleep(for: .seconds(8))
      guard !Task.isCancelled else { return }
      deadline.expire()
      socket.close()
    }
    defer { timer.cancel() }
    do {
      try await socket.ping()
    } catch {
      if deadline.expired { throw Problem("Deepgram did not open the Live connection in time.") }
      throw error
    }
  }

  private static func awaitXAIReady(_ socket: any OtherChannel) async throws {
    let deadline = OtherDeadline()
    let timer = Task {
      try? await Task.sleep(for: .seconds(8))
      guard !Task.isCancelled else { return }
      deadline.expire()
      socket.close()
    }
    defer { timer.cancel() }
    do {
      while true {
        let message = try await socket.receive()
        if try event(message, provider: .xai) == .ready { return }
      }
    } catch {
      if deadline.expired { throw Problem("xAI did not acknowledge the Live connection in time.") }
      throw error
    }
  }

  static func request(
    provider: Provider, key: String, model: String, languages: [String],
    context: CursorContext? = nil, vocabulary: [String] = []
  ) throws -> URLRequest {
    var components: URLComponents
    let terms = Wire.hintTerms(vocabulary, context)
    switch provider {
    case .xai:
      components = URLComponents(string: "wss://api.x.ai/v1/stt")!
      components.queryItems = [
        URLQueryItem(name: "model", value: model),
        URLQueryItem(name: "sample_rate", value: "16000"),
        URLQueryItem(name: "encoding", value: "pcm"),
        URLQueryItem(name: "interim_results", value: "true"),
        URLQueryItem(name: "endpointing", value: "400"),
      ]
      if languages.count == 1, let code = languages[0].split(separator: "-").first {
        components.queryItems?.append(URLQueryItem(name: "language", value: String(code)))
      }
      components.queryItems?.append(
        contentsOf: Wire.xaiKeyterms(terms).map { URLQueryItem(name: "keyterm", value: $0) })
    case .deepgram:
      components = URLComponents(string: "wss://api.deepgram.com/v1/listen")!
      components.queryItems = [
        URLQueryItem(name: "model", value: model),
        URLQueryItem(name: "encoding", value: "linear16"),
        URLQueryItem(name: "sample_rate", value: "16000"),
        URLQueryItem(name: "channels", value: "1"),
        URLQueryItem(name: "interim_results", value: "true"),
        URLQueryItem(name: "endpointing", value: "400"),
        URLQueryItem(name: "punctuate", value: "true"),
        URLQueryItem(name: "smart_format", value: "true"),
      ]
      components.queryItems?.append(contentsOf: Wire.deepgramLanguages(model: model, languages: languages))
      components.queryItems?.append(
        contentsOf: Wire.deepgramVocabulary(model: model, vocabulary: vocabulary, context: context))
    }
    guard let url = components.url else {
      throw Problem("Could not create the provider connection.")
    }
    var request = URLRequest(url: url)
    request.setValue(
      provider == .deepgram ? "Token \(key)" : "Bearer \(key)",
      forHTTPHeaderField: "Authorization")
    return request
  }

  static func event(_ message: URLSessionWebSocketTask.Message, provider: Provider) throws
    -> OtherProviderEvent
  {
    let data: Data
    switch message {
    case .string(let value): data = Data(value.utf8)
    case .data(let value): data = value
    @unknown default: return .ignored
    }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw Problem("Provider returned an invalid Live event.")
    }
    if object["error"] != nil || object["type"] as? String == "error" {
      throw Problem("Provider rejected the Live request. Check the key, model and language.")
    }
    let type = object["type"] as? String ?? ""
    switch provider {
    case .xai:
      if type == "transcript.created" { return .ready }
      if type == "transcript.done" { return .complete(object["text"] as? String ?? "") }
      if type == "transcript.partial" {
        return .partial(object["text"] as? String ?? "", object["is_final"] as? Bool ?? false)
      }
    case .deepgram:
      if type == "Metadata" { return .ready }
      if type == "Results" {
        let alternatives =
          (object["channel"] as? [String: Any])?["alternatives"] as? [[String: Any]]
        let text = alternatives?.first?["transcript"] as? String ?? ""
        if object["from_finalize"] as? Bool == true {
          return .finalized(text)
        }
        return .partial(text, object["is_final"] as? Bool ?? false)
      }
    }
    return .ignored
  }
}
