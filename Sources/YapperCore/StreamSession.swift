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
  private let channel: any Channel
  private let timeout: Duration
  private var transcript = Transcript()
  private var reader: Task<Void, Never>?
  private var failure: Error?
  private var lastUpdate: ContinuousClock.Instant = .now
  private var ready = false

  public init(key: String) throws {
    channel = try GoogleChannel(key: key)
    timeout = .seconds(8)
  }
  init(channel: any Channel, timeout: Duration = .seconds(8)) {
    self.channel = channel
    self.timeout = timeout
  }

  public func open(_ options: Options, update: @escaping @Sendable (Transcript) -> Void = { _ in })
    async throws
  {
    guard options.route == .live else { throw Problem("Select a Live route.") }
    let setup = try Wire.setup(options.model, language: options.language)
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
    ready = true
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
    guard ready, event != .other else { return }
    lastUpdate = .now
    transcript.accept(event)
    update(transcript)
  }
  private func failed(_ error: Error) { if ready { failure = error } }

  public func write(_ pcm: Data) async throws {
    if let failure { throw failure }
    guard ready else { throw Problem("Live connection unavailable.") }
    let audio = ["mimeType": "audio/pcm;rate=16000", "data": pcm.base64EncodedString()]
    try await channel.send(Wire.json(["realtimeInput": ["audio": audio]]))
  }

  public func finish() async throws -> String {
    guard ready else { throw Problem("Live connection unavailable.") }
    if let failure { throw failure }
    try await channel.send(Wire.json(["realtimeInput": ["audioStreamEnd": true]]))
    let end = ContinuousClock.now
    // Some transcription sessions never emit a separate turnComplete.
    while ContinuousClock.now - end < timeout {
      if let failure { throw failure }
      if !transcript.text.isEmpty && transcript.draft.isEmpty
        && ContinuousClock.now - max(end, lastUpdate) > .milliseconds(1200)
      {
        return transcript.text
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw Problem("No final transcription arrived. Check the connection and retry.")
  }

  public func close() async {
    ready = false
    reader?.cancel()
    reader = nil
    await channel.close()
  }
}
