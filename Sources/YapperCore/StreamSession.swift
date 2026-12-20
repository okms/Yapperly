#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Foundation

protocol Channel: Sendable {
  func send(_ text: String) async throws
  func receive() async throws -> Event
  func close() async
}

private final class GoogleChannel: Channel {
  private let socket: URLSessionWebSocketTask
  init(key: String) throws {
    let endpoint =
      "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
    let request = try Client.authorize(
      URLRequest(url: URL(string: endpoint)!), key: key, google: true)
    socket = Client.session.webSocketTask(with: request)
    socket.resume()
  }
  func send(_ text: String) async throws { try await socket.send(.string(text)) }
  func receive() async throws -> Event {
    switch try await socket.receive() {
    case .string(let text): return try Wire.event(Data(text.utf8))
    case .data(let bytes): return try Wire.event(bytes)
    @unknown default: return .other
    }
  }
  func close() { socket.cancel(with: .normalClosure, reason: nil) }
  deinit { close() }
}

public actor StreamSession {
  static let defaultSettleDelay: Duration = .milliseconds(350)
  private let channel: any Channel
  private let timeout: Duration
  private let settleDelay: Duration
  private var transcript = Transcript()
  private var reader: Task<Void, Never>?
  private var failure: Error?
  private var lastUpdate: ContinuousClock.Instant = .now
  private var turnCompleted = false
  private var finishWaiter: CheckedContinuation<String, Error>?
  private var finishTimeout: Task<Void, Never>?
  private var settleTimer: Task<Void, Never>?
  private enum Phase { case new, connecting, active, finishing, closed }
  private var phase = Phase.new

  public init(key: String) throws {
    channel = try GoogleChannel(key: key)
    timeout = .seconds(8)
    settleDelay = Self.defaultSettleDelay
  }
  init(
    channel: any Channel, timeout: Duration = .seconds(8),
    settleDelay: Duration = StreamSession.defaultSettleDelay
  ) {
    self.channel = channel
    self.timeout = timeout
    self.settleDelay = settleDelay
  }

  public func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void = { _ in })
    async throws
  {
    try await open(options, context: nil, update: update)
  }

  public func open(
    _ options: Options, context: CursorContext?,
    update: @escaping @Sendable (Transcript) -> Void = { _ in }
  ) async throws {
    guard options.route == .live else { throw Problem("Select a Live route.") }
    let activeContext = options.cursorContext ? context : nil
    let setup = try Wire.setup(
      options.model, languages: options.languageChoices,
      vocabulary: Wire.hintTerms(options.vocabularyHints, activeContext))
    guard phase == .new else { throw Problem("Create a new Live session.") }
    phase = .connecting
    let deadline = Task { [channel] in
      do {
        try await Task.sleep(for: .seconds(12))
        await channel.close()
      } catch {}
    }
    defer { deadline.cancel() }
    try await channel.send(setup)
    guard try await channel.receive() == .ready else {
      throw Problem("Missing Live acknowledgement.")
    }
    guard phase == .connecting else { throw CancellationError() }
    phase = .active
    reader = Task { [weak self, channel] in
      do {
        while !Task.isCancelled {
          let event = try await channel.receive()
          guard let self else { break }
          await self.accept(event, update)
        }
      } catch { await self?.failed(error) }
    }
  }

  private func accept(_ event: Event, _ update: @Sendable (Transcript) -> Void) {
    guard phase == .active || phase == .finishing, event != .other else { return }
    lastUpdate = .now
    if event == .turnComplete {
      turnCompleted = true
      if phase == .finishing, !transcript.text.isEmpty, transcript.draft.isEmpty {
        resolveFinish(.success(transcript.text))
      }
      return
    }
    turnCompleted = false
    transcript.accept(event)
    update(transcript)
    if phase == .finishing { scheduleSettleIfReady() }
  }
  private func failed(_ error: Error) {
    if phase == .active || phase == .finishing {
      failure = error
      resolveFinish(.failure(error))
    }
  }

  public func write(_ pcm: Data) async throws {
    if let failure { throw failure }
    guard phase == .active else { throw Problem("Live connection unavailable.") }
    guard !pcm.isEmpty else { return }
    let frame =
      #"{"realtimeInput":{"audio":{"mimeType":"audio/pcm;rate=16000","data":""#
      + pcm.base64EncodedString() + #""}}}"#
    try await channel.send(frame)
  }

  public func finish() async throws -> String {
    guard phase == .active else { throw Problem("Live connection unavailable.") }
    if let failure { throw failure }
    phase = .finishing
    try await channel.send(#"{"realtimeInput":{"audioStreamEnd":true}}"#)
    if let failure { throw failure }
    if turnCompleted && !transcript.text.isEmpty && transcript.draft.isEmpty {
      return transcript.text
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        if phase != .finishing {
          continuation.resume(throwing: CancellationError())
          return
        }
        if let failure {
          continuation.resume(throwing: failure)
          return
        }
        if turnCompleted && !transcript.text.isEmpty && transcript.draft.isEmpty {
          continuation.resume(returning: transcript.text)
          return
        }
        finishWaiter = continuation
        finishTimeout = Task { [weak self, timeout] in
          do { try await Task.sleep(for: timeout) } catch { return }
          await self?.resolveFinish(
            .failure(
              Problem(
                "No final transcription arrived. Check the connection and retry.",
                reason: .finalTimeout)))
        }
        scheduleSettleIfReady()
      }
    } onCancel: {
      Task { await self.resolveFinish(.failure(CancellationError())) }
    }
  }

  private func scheduleSettleIfReady() {
    settleTimer?.cancel()
    settleTimer = nil
    guard phase == .finishing, finishWaiter != nil, !transcript.text.isEmpty, transcript.draft.isEmpty
    else { return }
    // Some transcription sessions never emit a separate turnComplete; wait for a quiet window.
    settleTimer = Task { [weak self, settleDelay] in
      do { try await Task.sleep(for: settleDelay) } catch { return }
      await self?.finishIfSettled()
    }
  }

  private func finishIfSettled() {
    guard phase == .finishing, !transcript.text.isEmpty, transcript.draft.isEmpty else { return }
    resolveFinish(.success(transcript.text))
  }

  private func resolveFinish(_ result: Result<String, Error>) {
    finishTimeout?.cancel()
    finishTimeout = nil
    settleTimer?.cancel()
    settleTimer = nil
    guard let waiter = finishWaiter else { return }
    finishWaiter = nil
    waiter.resume(with: result)
  }

  public func close() async {
    guard phase != .closed else { return }
    phase = .closed
    resolveFinish(.failure(CancellationError()))
    reader?.cancel()
    reader = nil
    await channel.close()
  }
}
